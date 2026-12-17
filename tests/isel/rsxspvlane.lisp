;;;; rsxspvlane.lisp - RSX lane functions via *RSXGRV-LANES*, GRVRUN, and GRVSPV (isel_rsxspvlane).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(setq *print-pretty* nil)

(defun rnd32 ()
  (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
  (ldb (byte 32 16) *seed*))

(defparameter *lane-specials*
  '(#x00000000 #x80000000 #x3F800000 #xBF800000 #x7F800000 #xFF800000 #x7FC00000 #xFFC00000 #x7F800001
    #x00000001 #x80000001 #x007FFFFF #x00800000 #x80800000 #x38800000 #x387FFFFF #xB8800000 #x477FE000
    #x47800000 #xC7800000 #x40000000 #xC0000000 #x40000001 #xBF7FFFFF #x3F000000 #x33800000 #x33000000))

(defun same-lane (a b)
  (or (= a b) (and (fnan-p :f32 a) (fnan-p :f32 b))))

(defun lane-samples (n)
  (append *lane-specials* (loop repeat n collect (rnd32))))

;;; 1. Every lane function in *RSXGRV-LANES* covers all static choices
(dolist (e *rsxgrv-lanes*)
  (destructuring-bind (name params nlanes kind body) e
    (multiple-value-bind (cost plan) (rsxgrv-cover body kind (subseq params 0 nlanes))
      (unless cost (error "rsxgrv-lane ~A: no cover" name))
      (let ((miss (rsxgrv-uncovered plan)))
        (when miss (error "rsxgrv-lane ~A: uncovered ~S" name miss))
        (format t "~(~A~): cost ~A, uncovered choices: none~%" name cost)))))

;;; 2. GRVRUN + GRVSPV verify the compiled lane emitter on every choice and sample
(defun choices (ranges)
  (if (null ranges)
      (list nil)
      (loop for v in (cdr (first ranges)) append (mapcar (lambda (c) (cons v c)) (choices (rest ranges))))))

(defparameter *lane-choices*
  '((isa.rsx::fp-operand-lane (isa.rsx::prec 0 1 2 3 4 5) (isa.rsx::abs 0 1) (isa.rsx::neg 0 1))
    (isa.rsx::fp-scale-lane (isa.rsx::scale 0 1 2 3 4 5 6 7))
    (isa.rsx::fp-half-if (isa.rsx::dh 0 1))
    (isa.rsx::fp-result-precision (isa.rsx::dh 0 1) (isa.rsx::prec 0 1 2 3) (isa.rsx::sat 0 1) (isa.rsx::ex 0 1))))

(let ((samples (lane-samples 12))
      (frame (make-array +gf-size+ :element-type 'u32 :initial-element 0))
      (banks (make-array 4096 :element-type 'u32 :initial-element 0)))
  (setf (aref frame +gf-ctl+) #xFF (aref frame (+ +gf-ctl+ 1)) #xFF)
  (dolist (entry *lane-choices*)
    (destructuring-bind (name &rest ranges) entry
      (let ((fn (symbol-function (intern (format nil "RSXGRV-LANE-~A" (symbol-name name)) :isel)))
            (cases 0) (bad nil))
        (dolist (c (choices ranges))
          (grv-reset)
          (let ((s (grv "state0" :imm 0))
                (r (apply fn (grv "input" :imm 0) c)))
            (grv-root (grv "output" s r :imm 0))
            (when (= (grvspv-compile-ps) 0)
              (error "~(~A~): grvspv-compile-ps failed on ~S (why ~D kind ~D)" name c *grvspv-why* *grvspv-why-kind*))
            (grv-dead)
            (loop for off from 0 below (length samples) by 8 do
              (let ((cnt (min 8 (- (length samples) off))))
                (dotimes (l cnt)
                  (setf (aref frame (+ +gf-in+ l)) (nth (+ off l) samples)))
                (unless (= (grvrun frame banks) 0)
                  (error "~(~A~): grvrun failed (why ~D)" name *grvrun-why*))
                (dotimes (l cnt)
                  (let* ((x (nth (+ off l) samples))
                         (want (apply (symbol-function name) x c))
                         (got (aref frame (+ +gf-out+ l))))
                    (incf cases)
                    (unless (or bad (same-lane want got))
                      (setq bad (list c x want got)))))))))
        (format t "~(~A~): ~D choices x lanes, the cover computes the lane function on all~:[~;~:*, but not at ~S~]~%"
                name cases bad)
        (when bad (error "lane mismatch on ~(~A~): ~S" name bad))))))

;;; 3. Old precision functions match isa.rsx lane functions
(defun old-fp-half (x)
  (cond ((>= (ldb (byte 31 0) x) #x7F800000) x)
        ((>= (ldb (byte 31 0) x) #x47800000) (logior (logand x #x80000000) #x7F800000))
        ((< (ldb (byte 31 0) x) #x38800000)
         (logior (logand x #x80000000)
                 (fdiv :f32 :rne (fround-int :f32 :rtz (fmul :f32 :rne (fabs :f32 x) (fconst :f32 16777216.0)))
                       (fconst :f32 16777216.0))))
        (t (logand x #xFFFFE000))))
(defun old-fp-f16-32 (x)
  (cond ((>= (ldb (byte 31 0) x) #x7F800000) x)
        ((= (ldb (byte 8 23) x) 0) (logand x #x80000000))
        ((>= (ldb (byte 31 0) x) #x47800000) (logior (logand x #x80000000) #x7F800000))
        (t x)))
(defun old-fp-clamp (x lo hi)
  (if (or (fnan-p :f32 x) (fzero-p :f32 x) (fsubnormal-p :f32 x)) (fclamp 0 lo hi) (fclamp x lo hi)))

(let ((lanes (lane-samples 20000)) (differ 0) (first-bad nil))
  (dolist (x lanes)
    (dolist (pair (list (list (old-fp-half x) (isa.rsx::fp-half x) 'fp-half)
                        (list (old-fp-f16-32 x) (isa.rsx::fp-f16-32 x) 'fp-f16-32)
                        (list (old-fp-clamp x (fconst :f32 -2.0) (fconst :f32 2.0))
                              (isa.rsx::fp-clamp x (fconst :f32 -2.0) (fconst :f32 2.0)) 'fp-clamp-2)
                        (list (old-fp-clamp x (fconst :f32 -1.0) (fconst :f32 1.0))
                              (isa.rsx::fp-clamp x (fconst :f32 -1.0) (fconst :f32 1.0)) 'fp-clamp-1)
                        (list (old-fp-clamp x 0 (fconst :f32 1.0)) (isa.rsx::fp-clamp x 0 (fconst :f32 1.0)) 'fp-clamp-0)))
      (unless (= (first pair) (second pair))
        (incf differ)
        (unless first-bad (setq first-bad (list (third pair) x (first pair) (second pair)))))))
  (format t "~D lanes (the specials and random bits): the lane functions and the old precision functions differ on ~D~:[~;~:*, first ~S~]~%"
          (length lanes) differ first-bad)
  (when (/= differ 0) (error "old precision mismatch")))
