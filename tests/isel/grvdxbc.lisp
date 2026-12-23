;;;; grvdxbc.lisp - grv's minimal DXBC back end (src/isel/grvdxbc.lisp): straight-line graphs compiled, read back by isa.dxbc's decoder; what it refuses, by name.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(defun gxt-load (s i) (grv "load" s (grv "const" :imm (* 4 i)) :imm 0))

(defun gxt-line (name)
  "compile the graph made (its root given), decode its container: one line"
  (let ((n (grvdxbc-compile)))
    (if (= n 0)
        (format t "~A: refused, why ~D kind ~A~%" name *grvdxbc-why*
                (first (nth (1- *grvdxbc-why-kind*) (grv-kind-list))))
        (let* ((dec (isa.dxbc::make-dxbc-decoded))
               (insns (isa.dxbc::dxbc-decode-container (isa.dxbc::dxbcm-out *gx-m*) n dec)))
          (unless (and (> insns 0) (= (isa.dxbc::dxbcd-err dec) 0))
            (error "isel_grvdxbc: ~A: the decoder reads no stream (error ~D)" name (isa.dxbc::dxbcd-err dec)))
          (format t "~A: ~D bytes, ~D instructions decoded, ~D temporaries~%" name n insns
                  (isa.dxbc::dxbcd-temp-count dec))))))

(defmacro gxt (name &body body)
  "the graph BODY makes (it returns the stored value; its loads read binding 0's words 0 ..), compiled"
  `(progn (grv-reset)
          (let* ((*grv-group-log2* 0) (s (grv "state0" :imm 0)) (a (gxt-load s 0)) (b (gxt-load s 1)))
            (declare (ignorable a b))
            (grv-stage 0 s) (grv-stage 1 a) (grv-stage 2 b)
            (grv-root (grv "store" (grv-join 3) (grv "const" :imm 8) (progn ,@body) :imm 0))
            (gxt-line ,name))))

;; integers: arithmetic, logic, shifts (counts below 32), compares as masks into a select, a division expanded
;; where its divisor is no 0 (or-ed with 1), popcnt and clz
(gxt "int" (grv "select" (grv "ult" a b)
                (grv "add" (grv "mul" a b) (grv "xor" a (grv "shl" b (grv "and" a (grv "const" :imm 31)))))
                (grv "add" (grv "udiv" a (grv "or" b (grv "const" :imm 1))) (grv "add" (grv "popcnt" a) (grv "clz" b)))))
;; floats: exact forms, a NaN made the kit's quiet one; fdiv and fsqrt (DXBC's div and sqrt are bounded only)
;; expanded; i2f and u2f compiled via grvexp.lisp's exact RNE expansions when no native tile is present
(gxt "float" (grv "select" (grv "flt" a b) (grv "fmul" (grv "fadd" a b) b) (grv "fdiv" (grv "fsqrt" a) b)))
(let ((prev-i2f (aref *grvdxbc-expanded* (grv-kind "i2f")))
      (prev-u2f (aref *grvdxbc-expanded* (grv-kind "u2f"))))
  (setf (aref *grvdxbc-expanded* (grv-kind "i2f")) 1
        (aref *grvdxbc-expanded* (grv-kind "u2f")) 1)
  (grv-register-expand-table :dxbc *grvdxbc-expanded*)
  (unwind-protect
      (gxt "i2f-u2f-exp" (grv "fadd" (grv "i2f" a) (grv "u2f" b)))
    (setf (aref *grvdxbc-expanded* (grv-kind "i2f")) prev-i2f
          (aref *grvdxbc-expanded* (grv-kind "u2f")) prev-u2f)
    (grv-register-expand-table :dxbc *grvdxbc-expanded*)))
;; refused by name: a decision (γ), an address that is not a constant, a kind with no exact DXBC form
(gxt "gamma" (let ((r (grv-region-open)))
               (grv-stage 0 (grv "add" a b)) (grv-region-close r 1)
               (let ((e (grv-region-open)))
                 (grv-stage 0 (grv "sub" a b)) (grv-region-close e 1)
                 (grv-out (grv-gamma (grv "ult" a b) r e) 0 +grv-u32+))))
(gxt "dynamic address" (grv "load" (grv "state0" :imm 0) a :imm 0))
(gxt "fsin" (grv "fsin" a))
