;;;; draw.lisp - the raw draw (src/isa/adreno/draw.lisp) and its programs (drawprog.lisp) against turnip's own on the a830.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The reference is turnip's draw of tests/isa/adreno/bringup/tudraw.c (a 64 x 64 target, six vertices), captured
;;;; in sysmem with no UBWC on the POCO F8 Pro (a830: 282 register values, tudraw-a830.lisp) and on the Poco M3 (a610:
;;;; 236, tudraw-a610.lisp), decoded by Mesa's cffdump. Ours, given the capture's addresses, is compared register by register (the last value our
;;;; stream writes to each): a line for each that differs, ours and turnip's, then the count that is turnip's. The
;;;; differences are the design's: one varying where turnip's program has two (the VS outputs, the VPC's stride and
;;;; locations), a linear target where turnip's is tiled, no preamble and no texture prefetch, our programs'
;;;; registers. The bary.f encoding is checked against turnip's word on each chip.

(in-package :isa.adreno)

(setq *kmd-trace* nil)
(defvar *k* (make-kmd))
(setf (aref (kmd-map *k*) 0) (host-adreno-map 0 0 16384))

(if (= (adreno-chip) 8)
    (format t "(rpt3)bary.f (ei)r1.z, (r)0, (last)r0.x: ~:[MISMATCH ~16,'0X~;turnip's word~]~%"
            (= (drp-bary 6 1) #x47308b0604002000) (drp-bary 6 1))
    ;; the a610's turnip program has our fragment program's very instruction
    (format t "(rpt3)bary.f (ei)r1.x, (r)0, r0.x: ~:[MISMATCH ~16,'0X~;turnip's word~]~%"
            (= (drp-bary 4 0) #x47308b0400002000) (drp-bary 4 0)))

(defun stream-writes (from to)
  "the registers a stream writes: ((offset . value) ...) in order"
  (let ((m (aref (kmd-map *k*) 0)) (i from) (out nil))
    (loop while (< i to)
          do (let ((h (host-adreno-map-read32 m (* 4 i))))
               (cond ((= (ldb (byte 4 28) h) 4)
                      (let ((reg (ldb (byte 19 8) h)) (n (ldb (byte 7 0) h)))
                        (dotimes (j n) (push (cons (+ reg j) (host-adreno-map-read32 m (* 4 (+ i 1 j)))) out))
                        (setq i (+ i 1 n))))
                     ((= (ldb (byte 4 28) h) 7) (setq i (+ i 1 (ldb (byte 14 0) h))))
                     (t (format t "dword ~D: ~8,'0X is no packet~%" i h) (setq i to)))))
    (nreverse out)))

(defun reg-offset (name)
  "the offset of a register named as cffdump names it: NAME, or ARRAY[I].MEMBER"
  (let ((lb (position #\[ name)))
    (if lb
        (let* ((rb (position #\] name)) (a (adreno-array-spec (subseq name 0 lb)))
               (is (subseq name (1+ lb) rb))
               (idx (if (and (> (length is) 2) (string= (subseq is 0 2) "0x"))
                        (parse-integer is :start 2 :radix 16)
                        (parse-integer is)))
               (mem (adreno-member-spec (subseq name 0 lb) (subseq name (+ rb 2)))))
          (+ (third a) (* idx (fourth a)) (third mem)))
        (third (adreno-reg-spec name)))))

(progn
  ;; the capture's addresses (the a830's at 0x40_0000_0000, the a610's at 0x5_0000_0000): target 0x..5d000 (256 bytes a row),
  ;; vertices 0x..56000, VS 0x..35680, FS 0x..35d80, descriptors 0x..62000
  (let* ((hi (if (= (adreno-chip) 8) #x4000000000 #x500000000))
         (end (adreno-draw *k* 0 0 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi #x35680) 16 (+ hi #x35d80) 16 2 0 0 4 *adr-no-consts* 0 0
                           (+ hi #x62000) *adr-no-st*)))
    (if (= end 0)
        (format t "draw: refused~%")
        (let* ((w (stream-writes 0 end)) (same 0) (differ 0) (lines *tudraw*))
          (dolist (l lines)
            (let* ((name (car l)) (v (cdr l)) (off (reg-offset name)) (wide (> v #xffffffff))
                   (lo (cdr (find off w :key #'car :from-end t)))
                   (hi (and wide (cdr (find (1+ off) w :key #'car :from-end t))))
                   (ours (and lo (if wide (logior lo (ash (or hi 0) 32)) lo))))
              (if (eql ours v)
                  (incf same)
                  (progn (incf differ)
                         (format t "~A: ours ~A, turnip's ~X~%" name (if ours (format nil "~X" ours) "unwritten") v)))))
          (format t "draw: ~D dwords; ~D of turnip's ~D registers the same, ~D differ~%" end same (length lines)
                  differ)
          (when (= (adreno-chip) 8)
            (format t "a8xx gmem vpc: attr ~X, pos ~X, bv-pos ~X~%"
                    (or (cdr (find (reg-offset "VPC_ATTR_BUF_GMEM_BASE") w :key #'car :from-end t)) 0)
                    (or (cdr (find (reg-offset "VPC_POS_BUF_GMEM_BASE") w :key #'car :from-end t)) 0)
                    (or (cdr (find (reg-offset "VPC_BV_POS_BUF_GMEM_BASE") w :key #'car :from-end t)) 0))))))
  ;; depth-only (rt = 3): colour output masks zeroed
  (let* ((hi (if (= (adreno-chip) 8) #x4000000000 #x500000000))
         (end (adreno-draw *k* 0 0 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi #x35680) 16 (+ hi #x35d80) 16 2 0 0 4
                           *adr-no-consts* 0 3 (+ hi #x62000) *adr-no-st*))
         (w (stream-writes 0 end)))
    (format t "depth-only rt=3: ~D dwords, rb-mask ~X, sp-mask ~X, mrt-ctl ~X~%"
            end
            (or (cdr (find (reg-offset "RB_PS_OUTPUT_MASK") w :key #'car :from-end t)) #xffffffff)
            (or (cdr (find (reg-offset "SP_PS_OUTPUT_MASK") w :key #'car :from-end t)) #xffffffff)
            (or (cdr (find (reg-offset "RB_MRT[0].CONTROL") w :key #'car :from-end t)) #xffffffff))))

;; the depth buffer and the blending (ZB): on the a610 against turnip's zblend capture, on the a830 verifying
;; TILE6_3 on RB_DEPTH_BUFFER_INFO and COLOR_BLEND_EN/ALPHA_BLEND_EN on SP_MRT_BLEND_CNTL[0].REG (proven on F8 by drawzrun)
(let* ((zb (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
       (hi (if (= (adreno-chip) 8) #x4000000000 #x500000000))
       (want (if (= (adreno-chip) 6)
                 '(("GRAS_SU_DEPTH_CNTL" . #x1) ("GRAS_SU_DEPTH_BUFFER_INFO" . #x4) ("RB_DEPTH_BUFFER_INFO" . #x4)
                   ("RB_DEPTH_CNTL" . #x47) ("RB_DEPTH_BUFFER_PITCH" . #x4) ("RB_DEPTH_BUFFER_ARRAY_PITCH" . #x100)
                   ("RB_DEPTH_BUFFER_BASE" . #x00062000) ("RB_DEPTH_BOUND_MAX" . #x3f800000) ("SP_BLEND_CNTL" . #x101)
                   ("RB_BLEND_CNTL" . #xffff0101) ("RB_MRT[0].CONTROL" . #x7e3) ("RB_MRT[0].BLEND_CONTROL" . #x10706))
                 '(("GRAS_SU_DEPTH_CNTL" . #x1) ("GRAS_SU_DEPTH_BUFFER_INFO" . #x4) ("RB_DEPTH_BUFFER_INFO" . #x64)
                   ("RB_DEPTH_CNTL" . #x47) ("RB_DEPTH_BUFFER_PITCH" . #x4) ("RB_DEPTH_BUFFER_ARRAY_PITCH" . #x100)
                   ("RB_DEPTH_BUFFER_BASE" . #x00062000) ("RB_DEPTH_BOUND_MAX" . #x3f800000) ("SP_BLEND_CNTL" . #x101)
                   ("SP_MRT_BLEND_CNTL[0].REG" . #x783) ("RB_BLEND_CNTL" . #xffff0101) ("RB_MRT[0].CONTROL" . #x7e3)
                   ("RB_MRT[0].BLEND_CONTROL" . #x10706))))
       (end 0) (last (make-hash-table)) (bad 0))
  (setf (aref zb +adr-st-func+) 2 (aref zb +adr-st-write+) 1 (aref zb +adr-st-lo+) #x00062000
        (aref zb +adr-st-hi+) (ash hi -32) (aref zb +adr-st-pitch+) 256 (aref zb +adr-st-rows+) 64
        (aref zb +adr-st-blend+) #x10706)
  (setq end (adreno-draw *k* 0 0 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi #x35680) 16 (+ hi #x35d80) 16 2 0 0 4
                         *adr-no-consts* 0 0 (+ hi #x62000) zb))
  (dolist (w (stream-writes 0 end)) (setf (gethash (car w) last) (cdr w)))
  (dolist (r want)
    (let ((got (gethash (reg-offset (car r)) last)))
      (unless (eql got (cdr r))
        (format t "depth and blending: ~A ~:[unwritten~;~:*~8,'0X~], want ~8,'0X~%" (car r) got (cdr r))
        (incf bad))))
  (format t "depth and blending: ~D of ~D registers ~A~%" (- (length want) bad) (length want)
          (if (= (adreno-chip) 6) "turnip's" "expected"))
  (setf (aref zb +adr-st-pitch+) 200)
  (format t "a pitch of 200: ~D~%" (adreno-draw *k* 0 0 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi #x35680) 16
                                                (+ hi #x35d80) 16 2 0 0 4 *adr-no-consts* 0 0 (+ hi #x62000) zb))
  ;; a program 64 bytes beside a unit of 16 instructions: the a830 would run others
  (setf (aref zb +adr-st-pitch+) 256)
  (flet ((full (vs fs) (adreno-draw *k* 0 0 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi vs) 16 (+ hi fs) 16 2 0 0 4
                                    *adr-no-consts* 0 0 (+ hi #x62000) zb))
         (delta (vs fs) (adreno-draw-delta *k* 100 0 #xC0 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi vs) 16 (+ hi fs) 16
                                           2 0 0 4 *adr-no-consts* 0 0 (+ hi #x62000) zb)))
    (format t "programs in their places: ~:[refused~;taken~] ~:[refused~;taken~]~%" (> (full #x35680 #x35d80) 0) (> (delta #x35680 #x35d80) 0))
    (format t "the vertex program beside: ~D ~D~%" (full #x356C0 #x35d80) (delta #x356C0 #x35d80))
    (format t "the fragment program beside: ~D ~D~%" (full #x35680 #x35dC0) (delta #x35680 #x35dC0))))

;; the guard band of a viewport: the first three Mesa's own examples (freedreno_guardband.h: 127, 127, 126 times), then a target of
;; 1280 x 720 seen with y down, one 4096 wide, one 64 wide; and the register as the two writers leave it
(dolist (v '((255.0 255.0) (255.5 255.5) (256.0 256.0) (640.0 640.0) (360.0 -360.0) (2048.0 2048.0) (32.0 32.0)))
  (let ((g (adr-guard-of (f32-bits (first v)) (f32-bits (second v)))))
    (format t "guard band at ~A, scale ~A: ~D, ~A times~%" (first v) (second v) g (* (ash 1 (ash g -6)) (+ 1.0 (/ (logand g 63) 64.0))))))
(let ((st (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)) (hi (ash (if (= (adreno-chip) 6) 5 #x40) 32)))
  (flet ((viewport (x y)
           (setf (aref st +adr-st-view+) 1 (aref st +adr-st-xoff+) (f32-bits x) (aref st +adr-st-xscale+) (f32-bits x)
                 (aref st +adr-st-yoff+) (f32-bits y) (aref st +adr-st-yscale+) (f32-bits (- y)) (aref st +adr-st-sc-br+) (logior 63 (ash 63 16))))
         (guard (from end)
           (let ((w nil)) (dolist (x (stream-writes from end)) (when (= (car x) (reg-offset "GRAS_CL_GUARDBAND_CLIP_ADJ")) (push (cdr x) w))) (reverse w))))
    (viewport 640.0 360.0)
    (let* ((a (adreno-draw *k* 0 0 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi #x35680) 16 (+ hi #x35d80) 16 2 0 0 4 *adr-no-consts* 0 0 0 st))
           (b (adreno-draw-delta *k* a 0 16 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi #x35680) 16 (+ hi #x35d80) 16 2 0 0 4 *adr-no-consts* 0 0 0 st)))
      (viewport 32.0 32.0)
      (let ((c (adreno-draw-delta *k* b 0 16 (+ hi #x5d000) 256 64 64 (+ hi #x56000) 6 1 (+ hi #x35680) 16 (+ hi #x35d80) 16 2 0 0 4 *adr-no-consts* 0 0 0 st)))
        (format t "its register: ~{~8,'0X~^ ~}; the next draw with that viewport: ~:[~{~8,'0X~^ ~}~;not written again~*~]; with another: ~{~8,'0X~^ ~}~%"
                (guard 0 a) (null (guard a b)) (guard a b) (guard b c))))))
