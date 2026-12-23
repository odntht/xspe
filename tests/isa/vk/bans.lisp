;;;; bans.lisp - verify configure-time bans and OpSRem fallback (tests/isa/vk/bans.cmake).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.vk)

(defun bans-spv-opcodes (words nwords)
  "collect all SPIR-V opcodes in the finished module WORDS[0..NWORDS)"
  (let ((i 5) (ops nil))
    (loop while (< i nwords) do
      (let* ((hdr (aref words i))
             (wc (ash hdr -16))
             (op (logand hdr #xFFFF)))
        (when (zerop wc) (error "zero word count at word ~D" i))
        (push op ops)
        (incf i wc)))
    (nreverse ops)))

(defun bans-plan-ops (plan)
  "collect all :op names in an isel plan"
  (cond ((atom plan) nil)
        ((eq (car plan) :op) (cons (second plan) (mapcan #'bans-plan-ops (cddddr plan))))
        ((eq (car plan) :static) (append (bans-plan-ops (third plan)) (bans-plan-ops (fourth plan))))
        (t nil)))

(defun bans-gp108-model ()
  "return loaded gp108 model or a gp108-equivalent cost-model where OpSRem is cheaper than OpSDiv+OpIMul+OpISub"
  (or (find-cost-model 'isa.spirv::gp108 nil)
      (let* ((base (find-cost-model *cost-gpu*))
             (classes (make-hash-table :test 'eq))
             (m (core::make-cost-model :name "GP108" :isa (costm-isa base) :role :gpu
                                       :unit (costm-unit base) :doc "gp108 test model"
                                       :props (costm-props base) :classes classes)))
        (maphash (lambda (k v) (setf (gethash k classes) v)) (core::costm-classes base))
        (dolist (spec '((:iadd 6.1 1 :listed)
                        (:imul 13.6 3 :listed)
                        (:sdiv nil 36 :listed)
                        (:srem nil 39.75 :derived)))
          (destructuring-bind (cls lat rtp src) spec
            (setf (gethash cls classes)
                  (list (cons :x (make-cost-entry :lat lat :rtp rtp :src src))))))
        m)))

(defun bans-cover-rem-ops ()
  "cover (wrap 32 (rem (sext 32 (:reg a)) 977)) on :spv-scalar and return (values cost ops)"
  (multiple-value-bind (cost plan)
      (isel::with-isel-host ((isel::isel-host :spv-scalar))
        (isel::cover '(wrap 32 (rem (sext 32 (:reg a)) 977))
                     :u32 '((:reg a)) (make-hash-table :test 'equal)))
    (values cost (and plan (bans-plan-ops plan)))))

(let ((banned (and (driver-banned :spirv "OpSRem") t))
      (stof-banned (and (driver-banned :spirv "OpConvertSToF") t))
      (failures 0))
  (flet ((check (cond msg &rest args)
           (unless cond
             (incf failures)
             (apply #'format t (concatenate 'string "FAIL: " msg "~%") args))))
    (when stof-banned
      (check (string-equal core:*departure-driver* "turnip")
             "turnip vklimits should set *departure-driver* to \"turnip\", got ~S" core:*departure-driver*)
      (check (string= core:*departure-version* "26.2.99")
             "turnip vklimits should set *departure-version* to \"26.2.99\", got ~S" core:*departure-version*)
      (check (null (isa.spirv::spv-op-cost-units "OpConvertSToF" 'isa.spirv::f32))
             "banned OpConvertSToF spv-op-cost-units should be nil")
      (check (= (isel:spv-tile-cost "OpConvertSToF" :f32) 1000000)
             "banned OpConvertSToF spv-tile-cost should be 1000000")
      (check (null (isa.spirv::spv-op-cost-units "OpConvertUToF" 'isa.spirv::f32))
             "banned OpConvertUToF spv-op-cost-units should be nil")
      (check (and (member "u2f" (core:grv-expansion-kinds) :test #'string=)
                  (member "i2f" (core:grv-expansion-kinds) :test #'string=))
             "grvexp should provide u2f and i2f expansions for turnip fallback")
      (let ((isel::*grvspv-tiles* nil))
        (let ((tl (isel::grvspv-tiles)))
          (check (not (find "OpConvertSToF" tl :key (lambda (x) (getf x :op)) :test #'equal))
                 "live turnip grvspv-tiles should drop OpConvertSToF")
          (check (not (find "OpConvertUToF" tl :key (lambda (x) (getf x :op)) :test #'equal))
                 "live turnip grvspv-tiles should drop OpConvertUToF"))))
    (when banned
      (check (string-equal core:*departure-driver* "nvidia")
             "banned vklimits should set *departure-driver* to \"nvidia\", got ~S" core:*departure-driver*)
      (check (and core:*departure-version*
                  (= (core::departure-version-cmp (core::departure-version-parse core:*departure-version*)
                                                  '(621 1 0 0)) 0))
             "banned vklimits should set *departure-version* to 621.1.0, got ~S" core:*departure-version*))
    (when (and (not banned) (not stof-banned))
      (check (null core:*departure-driver*)
             "unbanned vklimits should leave *departure-driver* nil, got ~S" core:*departure-driver*))
    ;; 1. Cost model
    (let ((u (isa.spirv::spv-op-cost-units "OpSRem" 'isa.spirv::i32))
          (tc (isel:spv-scalar-tile-cost "OpSRem" :u32)))
      (if banned
          (progn
            (check (null u) "banned OpSRem spv-op-cost-units should be nil, got ~S" u)
            (check (= tc 1000000) "banned OpSRem spv-scalar-tile-cost should be 1000000, got ~S" tc))
          (progn
            (check (and (integerp u) (< u 1000000)) "unbanned OpSRem cost should be < 1000000, got ~S" u)
            (check (= tc u) "unbanned OpSRem tile cost ~S /= ~S" tc u))))

    ;; 2. isel matcher covering for signed remainder
    (flet ((fallback-ops-p (ops)
             (and (not (member "OpSRem" ops :test #'equal))
                  (member "OpSDiv" ops :test #'equal)
                  (member "OpIMul" ops :test #'equal)
                  (member "OpISub" ops :test #'equal))))
      (multiple-value-bind (cost ops) (bans-cover-rem-ops)
        (check (and cost ops) "isel:cover produced no plan for rem")
        (if banned
            (check (fallback-ops-p ops)
                   "expected OpSDiv/OpIMul/OpISub fallback without OpSRem, got ~S" ops)
            (let ((srem-cost (isel:spv-scalar-tile-cost "OpSRem" :u32))
                  (fallback-cost (+ (isel:spv-scalar-tile-cost "OpSDiv" :u32)
                                    (isel:spv-scalar-tile-cost "OpIMul" :u32)
                                    (isel:spv-scalar-tile-cost "OpISub" :u32))))
              (if (<= srem-cost fallback-cost)
                  (check (member "OpSRem" ops :test #'equal)
                         "unbanned isel plan should choose OpSRem (~D <= ~D), got ~S"
                         srem-cost fallback-cost ops)
                  (check (or (member "OpSRem" ops :test #'equal) (fallback-ops-p ops))
                         "unbanned isel plan should choose OpSRem or cheaper OpSDiv/OpIMul/OpISub (~D > ~D), got ~S"
                         srem-cost fallback-cost ops))
              (let ((prev-gpu *cost-gpu*))
                (unwind-protect
                    (progn
                      (setq *cost-gpu* (bans-gp108-model))
                      (multiple-value-bind (gc gops) (bans-cover-rem-ops)
                        (check (and gc gops (member "OpSRem" gops :test #'equal))
                               "unbanned gp108 isel plan should choose OpSRem, got ~S (cost ~S)"
                               gops gc)))
                  (setq *cost-gpu* prev-gpu)))))))

    ;; 3. present:sx 64-bit rem emission (the present_sxgpu path via sxgrv -> grvspv)
    (present:sx-begin)
    (let* ((a (present:sx (present:param 0)))
           (b (present:sx (present:param 1)))
           (p (present:sx (* (present:i64 a) (present:i64 b))))
           (r (present:sx (rem p 977))))
      (present:sx-mem-write (present:sx-gid 0) (present:sx-gid 1) (present:sx (present:i32 r))))
    (present:sx-end)
    (let* ((nw (present::present-raster-compile-spv))
           (words isel:*gs-words*)
           (ops (bans-spv-opcodes words nw))
           (op-srem (isa.spirv::spvi-opcode (isa.spirv::spv-find-inst "OpSRem")))
           (op-sdiv (isa.spirv::spvi-opcode (isa.spirv::spv-find-inst "OpSDiv")))
           (op-imul (isa.spirv::spvi-opcode (isa.spirv::spv-find-inst "OpIMul")))
           (op-isub (isa.spirv::spvi-opcode (isa.spirv::spv-find-inst "OpISub"))))
      (check (> nw 5) "spv-finish failed (~D words)" nw)
      (if banned
          (progn
            (check (= (count op-srem ops) 0) "banned OpSRem was emitted in sx module")
            (check (>= (count op-sdiv ops) 1) "sx fallback missing OpSDiv")
            (check (>= (count op-imul ops) 1) "sx fallback missing OpIMul")
            (check (>= (count op-isub ops) 1) "sx fallback missing OpISub"))
          (check (>= (count op-srem ops) 1) "unbanned sx module should emit OpSRem"))
      (when (and banned (boundp '*vk-bans-spv-out*) (symbol-value '*vk-bans-spv-out*))
        (with-open-file (f (symbol-value '*vk-bans-spv-out*)
                           :direction :output :element-type '(unsigned-byte 8)
                           :if-exists :supersede)
          (dotimes (i nw)
            (let ((w (aref words i)))
              (write-byte (ldb (byte 8 0) w) f)
              (write-byte (ldb (byte 8 8) w) f)
              (write-byte (ldb (byte 8 16) w) f)
              (write-byte (ldb (byte 8 24) w) f))))))

    ;; 4. Unified defdeparture registry and tile transformation (:off, :gives, :open, :when, driver/version/chip)
    (let ((sample-tiles (list (list :op "OpConvertSToF" :rkind :f32 :okinds '(:u32) :params '(a) :body '(int-to-f :f32 :rne (sext 32 a)))
                              (list :op "OpConvertUToF" :rkind :f32 :okinds '(:u32) :params '(a) :body '(int-to-f :f32 :rne a))
                              (list :op "OpSRem" :rkind :u32 :okinds '(:u32 :u32) :params '(a b) :body '(wrap 32 (rem (sext 32 a) (sext 32 b))))
                              (list :op "OpIAdd" :rkind :u32 :okinds '(:u32 :u32) :params '(a b) :body '(wrap 32 (+ a b))))))
      ;; Default (no active driver/chip) leaves all tiles untouched
      (check (= (length (apply-departures-to-tiles 'isa.spirv sample-tiles :driver nil :version nil :chip nil)) 4)
             "defdeparture default should keep all 4 tiles")
      ;; Turnip drops OpConvertSToF and OpConvertUToF, keeps OpSRem and OpIAdd
      (let ((tt (apply-departures-to-tiles 'isa.spirv sample-tiles :driver "turnip" :version "25.0.0")))
        (check (= (length tt) 2) "turnip should drop 2 off tiles, got ~D" (length tt))
        (check (not (find "OpConvertSToF" tt :key (lambda (x) (getf x :op)) :test #'equal))
               "turnip should drop OpConvertSToF")
        (check (not (find "OpConvertUToF" tt :key (lambda (x) (getf x :op)) :test #'equal))
               "turnip should drop OpConvertUToF")
        (check (find "OpSRem" tt :key (lambda (x) (getf x :op)) :test #'equal)
               "turnip should keep OpSRem"))
      ;; NVIDIA >= 621.1.0 drops OpSRem; NVIDIA 620.0.0 keeps OpSRem
      (let ((nt-new (apply-departures-to-tiles 'isa.spirv sample-tiles :driver "nvidia" :version "621.47.00"))
            (nt-old (apply-departures-to-tiles 'isa.spirv sample-tiles :driver "nvidia" :version "620.0.0")))
        (check (= (length nt-new) 3) "nvidia 621.47.00 should drop OpSRem, got ~D" (length nt-new))
        (check (not (find "OpSRem" nt-new :key (lambda (x) (getf x :op)) :test #'equal))
               "nvidia 621.47.00 should drop OpSRem")
        (check (= (length nt-old) 4) "nvidia 620.0.0 should keep all 4 tiles, got ~D" (length nt-old)))
      ;; Test :gives, :open, :chip, and :when guard without mutating global *departures*
      (let ((*departures*
              (list (list :isa 'isa.test :op "op_gives" :params '(a b) :chip '(chip-a chip-b)
                          :gives '(wrap 16 (* a b)) :seen "test")
                    (list :isa 'isa.test :op "op_open" :driver '("drv1" "drv2") :versions "< 5.0.0"
                          :open '(:ulp 2) :seen "test")
                    (list :isa 'isa.test :op "op_when" :when '(operand grad) :driver "drv1" :versions "*"
                          :off t :seen "test")))
            (test-tiles (list (list :op "op_gives" :params '(x y) :body '(wrap 32 (* x y)))
                              (list :op "op_open" :params '(x) :body '(f32-rcp x))
                              (list :op "op_when" :params '(x) :body '(tex-sample x)))))
        (let ((res-chip (apply-departures-to-tiles 'isa.test test-tiles :chip 'chip-a :driver "drv2" :version "4.2.0")))
          (check (= (length res-chip) 3) "inactive :when departure (drv1 != drv2) must leave tile untouched")
          (check (equal (getf (first res-chip) :body) '(wrap 16 (* a b)))
                 ":gives should replace tile body, got ~S" (getf (first res-chip) :body))
          (check (and (getf (second res-chip) :approx) (equal (getf (second res-chip) :open) '(:ulp 2)))
                 ":open should mark tile :approx with bound, got ~S" (second res-chip)))
        (let ((wdep (core::find-when-departure 'isa.test "op_when" :driver "drv1" :version "1.0.0"))
              (wmiss (core::find-when-departure 'isa.test "op_when" :driver "drv2" :version "1.0.0")))
          (check (and wdep (equal (getf wdep :when) '(operand grad)))
                 "active :when departure must be detected so apply-departures-to-tiles refuses it by name")
          (check (null wmiss) "inactive :when departure must not trigger refusal"))
        (let ((res-miss (apply-departures-to-tiles 'isa.test test-tiles :chip 'chip-c :driver "drv2" :version "5.0.0")))
          (check (equal (getf (first res-miss) :body) '(wrap 32 (* x y)))
                 "non-matching chip must leave :body untouched")
          (check (null (getf (second res-miss) :approx))
                 "non-matching version must leave :approx nil"))
        ;; Unmeasured vendor-guide departures report one summary line; measured stay silent
        (let ((core::*departure-unmeasured-reported* nil))
          (check (null (core:report-unmeasured-departures 'isa.test :chip 'chip-a :driver "drv2" :version "4.2.0" :stream nil))
                 "measured departures must stay silent")
          (let ((*departures*
                  (list (list :isa 'isa.test :op "op_g1" :chip 'chip-u :guide t :off t)
                        (list :isa 'isa.test :op "op_g2" :chip 'chip-u :off t))))
            (let ((line1 (core:report-unmeasured-departures 'isa.test :chip 'chip-u :stream nil))
                  (line2 (core:report-unmeasured-departures 'isa.test :chip 'chip-u :stream nil)))
              (check (and (stringp line1) (search "Build GPU:" line1) (search "2 departures" line1)
                          (search "op_g1" line1) (search "op_g2" line1))
                     "unmeasured departures must emit one summary line, got ~S" line1)
              (check (null line2) "repeat call for same chip must stay silent (reported once)"))))))

    (format t "vk_bans (~:[unbanned~;banned~]): ~D failures~%" banned failures)
    (when (> failures 0)
      (error "vk_bans failed"))))
