;;;; verify.lisp - a hook judged by the program's own code, call by call (--hook-verify).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; After ScarletNX's src/nx/nn/verify.c and its docs/platforms/nx/hooks.md
;;;; ("Verify mode") ([SCARLETNX]).
;;;;
;;;; A hook replaces code that the program carries with it, so that code can
;;;; judge the hook. With the judge on, a call of a function whose
;;;; declaration says what it may touch (:effects, src/core/hook.lisp) runs
;;;; twice: the program's own code first, through the site's trampoline,
;;;; then, with the memory and the registers as they were, the hook. The two
;;;; must return the same bits (a bool: the same truth) and leave the same
;;;; bytes in all the memory that the declaration lets the call write. The
;;;; program goes on from the hook's answer. The first differences are said
;;;; with the function, its caller and its arguments; the run's end says how
;;;; many calls agreed.
;;;;
;;;; ScarletNX runs the own code on copies of its buffers. Here it runs in
;;;; place, and only what it may write is kept and put back, so a function
;;;; that only reads (strlen, strcmp) needs no length declared. For that no
;;;; other thread may run in between: the judge runs the threads on the
;;;; deterministic scheduler (sys/nx/main.lisp), where HOOK-CALL-GUEST gives
;;;; no other thread a turn.
;;;;
;;;; Not judged, and counted: a call that may write more than +HV-BYTES+ or
;;;; in more than four places, one whose own code is not there to run (no
;;;; trampoline) or did not come back, and one that the hook itself hands to
;;;; the program's own code. Not seen: what a call writes beside its
;;;; declared effects (errno), and the hooks the own code calls meanwhile,
;;;; which run unjudged.

(in-package :os.horizon.nn)

(defconstant +hv-bytes+ #x400000)       ; the bytes a judged call may write: ScarletNX's slot of scratch memory
(defconstant +hv-places+ 4)
(defconstant +hv-said-max+ 16)          ; the differences said; the others are counted

(declaim (type (simple-array (unsigned-byte 64) (524288)) *hv-before* *hv-own*)
         (type (simple-array (unsigned-byte 64) (4)) *hv-at* *hv-len*)
         (type (simple-array (unsigned-byte 32) (4)) *hv-word*)
         (type (unsigned-byte 32) *hv-n* *hv-words* *hv-big* *hv-said*)
         (type (simple-array (unsigned-byte 64) (2048)) *hv-agreed* *hv-differed*)
         (type (unsigned-byte 64) *hv-too-big* *hv-no-own* *hv-no-return* *hv-handed*))
(defparameter *hv-before* (make-array 524288 :element-type '(unsigned-byte 64) :initial-element 0)) ; as the call found it
(defparameter *hv-own* (make-array 524288 :element-type '(unsigned-byte 64) :initial-element 0))    ; as the own code left it
(defparameter *hv-at* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0))   ; a written place's address
(defparameter *hv-len* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0))  ; its bytes
(defparameter *hv-word* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)) ; its first word above
(defparameter *hv-n* 0)
(defparameter *hv-words* 0)
(defparameter *hv-big* 0)               ; 1: the call may write more than is kept
(defparameter *hv-said* 0)
(defparameter *hv-agreed* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0))   ; calls, by entry
(defparameter *hv-differed* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *hv-too-big* 0)           ; the calls not judged, by reason
(defparameter *hv-no-own* 0)
(defparameter *hv-no-return* 0)
(defparameter *hv-handed* 0)

;;; ---- the memory a call may write -------------------------------------------------------------------------------

(defun hv-text (at step)
  "the bytes of the string at AT before its end, of characters of STEP bytes (1 or 4); 0 for a null pointer, and no
   more than +HV-BYTES+"
  (declare (type (unsigned-byte 64) at) (type (unsigned-byte 32) step))
  (let ((n 0))
    (declare (type (unsigned-byte 64) n))
    (when (/= at 0)
      (if (= step 1)
          (loop while (and (< n +hv-bytes+) (/= (wr8 (+ at n)) 0)) do (setq n (+ n 1)))
          (loop while (and (< n +hv-bytes+) (/= (wr32 (+ at n)) 0)) do (setq n (+ n 4)))))
    n))

(defun hv-place (at len)
  "the LEN bytes at AT are among what the call may write"
  (declare (type (unsigned-byte 64) at len))
  (when (and (/= at 0) (/= len 0))
    (if (or (> len +hv-bytes+) (= *hv-n* +hv-places+)
            (> (+ *hv-words* (ash (+ len 7) -3)) (ash +hv-bytes+ -3)))
        (setq *hv-big* 1)
        (progn
          (setf (aref *hv-at* *hv-n*) at (aref *hv-len* *hv-n*) len (aref *hv-word* *hv-n*) *hv-words*)
          (setq *hv-n* (+ *hv-n* 1)
                *hv-words* (wrap 32 (+ *hv-words* (ash (+ len 7) -3)))))))
  nil)

(defmacro define-hook-verify ()
  "HV-PLACES, a branch for each entry with declared effects: its places noted, and how its result is compared"
  (flet ((extent (x)
           (cond ((integerp x) x)
                 ((atom x) `(wrap 64 ,x))
                 ((eq (first x) '*) `(if (> (wrap 64 ,(second x)) +hv-bytes+) (+ +hv-bytes+ 1) (* (wrap 64 ,(second x)) ,(third x))))
                 (t (let ((step (if (eq (first x) :text) 1 4)))
                      `(+ ,step ,@(mapcar (lambda (p) `(hv-text ,p ,step)) (rest x))))))))
    `(defun hv-places (cpu k)
       "note what the call of entry K in CPU's registers may write -> how its result is compared: 0 no result, 1 a
        bool, 8 to 64 the low bits of X0, 132 and 164 those of V0; 255 when nothing is declared of its effects"
       (declare (type a64 cpu) (type (unsigned-byte 32) k) (ignorable cpu))
       (setq *hv-n* 0 *hv-words* 0 *hv-big* 0)
       (case k
         ,@(loop for d in (hook-decl-list) for i from 0
                 for p = (second d) for effects = (getf p :effects) for ret = (getf p :ret)
                 when (and (hook-described-decl-p d) (not (eq effects :any)))
                   collect
                   (let* ((writes (if (listp effects) (remove-if-not (lambda (e) (eq (first e) :writes)) effects) nil))
                          (names (remove-duplicates
                                  (loop for e in writes
                                        append (cons (second e) (if (consp (third e)) (rest (third e)) (list (third e)))))))
                          (places (hook-layout :aapcs64 (getf p :args)))
                          (binds (loop for a in (getf p :args) for place in places
                                       when (member (first a) names)
                                         collect (list (first a) (hook-arg-form (second a) place)))))
                     `(,i (let ,binds
                            ,@(mapcar (lambda (e) `(hv-place ,(second e) ,(extent (third e)))) writes)
                            ,(cond ((eq ret :void) 0) ((eq ret :bool) 1) ((eq ret :f32) 132) ((eq ret :f64) 164)
                                   (t (hook-int-bits ret)))))))
         (t 255)))))

(define-hook-verify)

;;; ---- a place's bytes, a word at a time --------------------------------------------------------------------------

(defun hv-word (at n)
  "the N bytes at AT, 8 at most, as a word"
  (declare (type (unsigned-byte 64) at n))
  (if (>= n 8)
      (wr64 at)
      (let ((w 0) (i 0))
        (declare (type (unsigned-byte 64) w) (type (unsigned-byte 32) i))
        (loop while (< i n) do
          (setq w (logior w (wrap 64 (ash (the (unsigned-byte 64) (wr8 (+ at i))) (* 8 (logand i 7))))) i (+ i 1)))
        w)))

(defun hv-keep-before ()
  (dotimes (p *hv-n*)
    (let ((at (aref *hv-at* p)) (n (aref *hv-len* p)) (w (aref *hv-word* p)) (i 0))
      (declare (type (unsigned-byte 64) at n i) (type (unsigned-byte 32) w))
      (loop while (< i n) do
        (setf (aref *hv-before* w) (hv-word (+ at i) (- n i)))
        (setq i (+ i 8) w (+ w 1)))))
  nil)

(defun hv-keep-own ()
  (dotimes (p *hv-n*)
    (let ((at (aref *hv-at* p)) (n (aref *hv-len* p)) (w (aref *hv-word* p)) (i 0))
      (declare (type (unsigned-byte 64) at n i) (type (unsigned-byte 32) w))
      (loop while (< i n) do
        (setf (aref *hv-own* w) (hv-word (+ at i) (- n i)))
        (setq i (+ i 8) w (+ w 1)))))
  nil)

(defun hv-put-back ()
  "the bytes the call found, where they were: the places kept last first, as two may share bytes"
  (let ((p *hv-n*))
    (declare (type (unsigned-byte 32) p))
    (loop while (> p 0) do
      (setq p (- p 1))
      (let ((at (aref *hv-at* p)) (n (aref *hv-len* p)) (w (aref *hv-word* p)) (i 0))
        (declare (type (unsigned-byte 64) at n i) (type (unsigned-byte 32) w))
        (loop while (< i n) do
          (if (>= (- n i) 8)
              (ww64 (+ at i) (aref *hv-before* w))
              (let ((v (aref *hv-before* w)) (j 0))
                (declare (type (unsigned-byte 64) v) (type (unsigned-byte 32) j))
                (loop while (< (+ i j) n) do
                  (ww8 (+ at i j) (wrap 8 (ash v (- (* 8 (logand j 7)))))) (setq j (+ j 1)))))
          (setq i (+ i 8) w (+ w 1))))))
  nil)

;;; ---- the judge ---------------------------------------------------------------------------------------------------

(defun hv-result (v kind)
  "the bits of the register value V that a result of KIND has"
  (declare (type (unsigned-byte 64) v) (type (unsigned-byte 32) kind))
  (case kind
    (0 0)
    (1 (if (= (wrap 8 v) 0) 0 1))
    (8 (wrap 8 v))
    (16 (wrap 16 v))
    ((32 132) (wrap 32 v))
    (t v)))

(defun hv-say-call (k a0 a1 a2 a3 caller)
  "the start of a difference's line: entry K, its first arguments and its caller"
  (declare (type (unsigned-byte 32) k) (type (unsigned-byte 64) a0 a1 a2 a3 caller))
  (host-write-string "hooks: ")
  (hook-say-name k)
  (host-write-string " (x0 ") (host-write-hex a0 10)
  (host-write-string ", x1 ") (host-write-hex a1 10)
  (host-write-string ", x2 ") (host-write-hex a2 10)
  (host-write-string ", x3 ") (host-write-hex a3 10)
  (host-write-string ", called from ") (host-write-hex caller 10)
  (host-write-string ")")
  nil)

(defun hook-verify-run (cpu site k)
  "the call of entry K, trapped at SITE, judged: the program's own code, then the hook, on the same memory and
   registers; the program goes on from the hook's"
  (declare (type a64 cpu) (type (unsigned-byte 32) site k))
  (let ((kind (hv-places cpu k))
        (a0 (aref (a64-x cpu) (hook-arg-reg 0))) (a1 (aref (a64-x cpu) (hook-arg-reg 1)))
        (a2 (aref (a64-x cpu) (hook-arg-reg 2))) (a3 (aref (a64-x cpu) (hook-arg-reg 3)))
        (caller (aref (a64-x cpu) (hook-link-reg)))
        (own 0) (ok 0))
    (declare (type (unsigned-byte 32) kind ok) (type (unsigned-byte 64) a0 a1 a2 a3 caller own))
    (cond ((or (= kind 255) (= *hook-resumed* 1)))
          ((= *hv-big* 1) (setq *hv-too-big* (wrap 64 (+ *hv-too-big* 1))))
          ((/= (aref *hook-site-tramp* site) 1) (setq *hv-no-own* (wrap 64 (+ *hv-no-own* 1))))
          (t
           (hv-keep-before)
           (setq *hook-verify* 2
                 ok (hook-call-guest (hook-tramp-at site) a0 a1 a2 a3)
                 *hook-verify* 1)
           (setq own (hv-result (if (> kind 100) *hook-call-vres* (aref (a64-x cpu) (hook-res-reg))) kind))
           (hv-keep-own)
           (hv-put-back)
           (setf (aref (a64-x cpu) (hook-arg-reg 0)) a0)
           (when (= ok 0) (setq *hv-no-return* (wrap 64 (+ *hv-no-return* 1))))))
    (hook-run cpu k)
    (when (= ok 1)
      (if (= *hook-pc-set* 1)
          (setq *hv-handed* (wrap 64 (+ *hv-handed* 1)))
          (hv-compare k kind own
                      (hv-result (if (> kind 100)
                                     (wrap 64 (aref (a64-v cpu) (hook-res-vreg)))
                                     (aref (a64-x cpu) (hook-res-reg)))
                                 kind)
                      a0 a1 a2 a3 caller))))
  nil)

(defun hv-compare (k kind own ours a0 a1 a2 a3 caller)
  "the hook's result OURS and the bytes there are now against the own code's; the difference counted, and said"
  (declare (type (unsigned-byte 32) k kind) (type (unsigned-byte 64) own ours a0 a1 a2 a3 caller) (ignorable kind))
  (let ((say-p (if (< *hv-said* +hv-said-max+) 1 0)) (same 1))
    (declare (type (unsigned-byte 32) say-p same))
    (when (/= own ours)
      (setq same 0)
      (when (= say-p 1)
        (hv-say-call k a0 a1 a2 a3 caller)
        (say 0 " returns " (hex ours 16) ", the program's own code " (hex own 16))))
    (dotimes (p *hv-n*)
      (let ((at (aref *hv-at* p)) (n (aref *hv-len* p)) (w (aref *hv-word* p)) (i 0) (done 0))
        (declare (type (unsigned-byte 64) at n i) (type (unsigned-byte 32) w done))
        (loop while (and (= done 0) (< i n)) do
          (let ((now (hv-word (+ at i) (- n i))) (was (aref *hv-own* w)))
            (declare (type (unsigned-byte 64) now was))
            (when (/= now was)
              (setq same 0 done 1)
              (when (= say-p 1)
                (let ((b 0))              ; the first byte of the word that differs
                  (declare (type (unsigned-byte 32) b))
                  (loop while (= (wrap 8 (ash (logxor now was) (- b))) 0) do (setq b (+ b 8)))
                  (hv-say-call k a0 a1 a2 a3 caller)
                  (say 0 " leaves " (hex (wrap 8 (ash now (- b))) 2) " at " (hex (+ at i (ash b -3)) 10) ", byte "
                       (udec (+ i (ash b -3))) " of the " (udec n) " it may write, the program's own code "
                       (hex (wrap 8 (ash was (- b))) 2))))))
          (setq i (+ i 8) w (+ w 1)))))
    (if (= same 1)
        (setf (aref *hv-agreed* k) (wrap 64 (+ (aref *hv-agreed* k) 1)))
        (progn (setf (aref *hv-differed* k) (wrap 64 (+ (aref *hv-differed* k) 1)))
               (when (= say-p 1) (setq *hv-said* (+ *hv-said* 1))))))
  nil)

(defun hook-verify-say ()
  "the run's end: the calls that agreed and those that differed, a line for each function, and what was not judged"
  (when (/= *hook-verify* 0)
    (let ((agreed 0) (differed 0) (functions 0))
      (declare (type (unsigned-byte 64) agreed differed) (type (unsigned-byte 32) functions))
      (dotimes (k +hook-entries+)
        (let ((a (aref *hv-agreed* k)) (d (aref *hv-differed* k)))
          (declare (type (unsigned-byte 64) a d))
          (when (/= (+ a d) 0)
            (setq agreed (wrap 64 (+ agreed a)) differed (wrap 64 (+ differed d)) functions (+ functions 1))
            (host-write-string "hooks:   ")
            (hook-say-name k)
            (say 0 ": " (udec a) " agreed, " (udec d) " differed"))))
      (say 0 "hooks: " (udec (+ agreed differed)) " calls of " (udec functions)
           " functions judged by the program's own code: " (udec agreed) " agreed, " (udec differed) " differed")
      (say 0 "hooks: not judged: " (udec *hv-too-big*) " may write more than " (udec +hv-bytes+) " bytes, " (udec *hv-no-own*)
           " have no own code to run, " (udec *hv-no-return*) " did not come back from it, " (udec *hv-handed*)
           " were handed to it by the hook")))
  nil)
