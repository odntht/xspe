;;;; aotrecolour.lisp - a function's registers numbered again by live range (tools/cbcaot/recolour.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; First small functions, each word before and after the pass: two live ranges of one register apart, short ones in
;;;; one register, what a call, a host call, a return and a block entered from outside read by number left alone, a
;;;; word that reads and writes one field, a copy into its own register emptied, a division that goes on. Then random
;;;; functions with loops, branches, calls, host calls, divisions and atomics, run before and after it. A word does
;;;; nothing there but mix what it reads (AOT-LV-TABLE says which fields) into what it writes, so the two runs read
;;;; the same values, by field and, where a word leaves the function, by register number, only where each read still
;;;; has its own write.

(in-package :rec)

;; the recompiler's (src/rec/emit.lisp, not loaded here): these functions keep no register for their caller
(declaim (type u8 *rec-aot-nkept*))
(defparameter *rec-aot-nkept* 0)

(defun rclt-load (program)
  "PROGRAM (cbc-assemble's) as the image's code, one function, its blocks marked and its liveness worked out"
  (let ((words (isa.cbc::cbc-assemble program #x10000)))
    (setq *aot-base* #x10000 *aot-ncode* (length words) *aot-words* (length words) *aot-entry* #x10000 *aot-nsyms* 1)
    (loop for w in words for i from 0 do (aot-put-word (+ +aot-load+ (* 8 i)) w))
    ;; its symbol: the address, a function's flag, no name, no signature
    (loop for x in '(#x10000 1 0 0) for i from 0 do (aot-put-word (+ +aot-syms+ (* 8 i)) x))
    (aot-mark-all)
    (aot-live-fn 0 (length words))
    words))

(defun rclt-words ()
  (loop for i below *aot-ncode* collect (if (rcl-emptied-p i) nil (aot-word (+ +aot-load+ (* 8 i))))))

(defun rclt-show (name program)
  (let* ((old (rclt-load program)) (did (rec-aot-recolour 0 *aot-ncode*)))
    (format t "~A:~:[ as it was~;~]~%" name (= did 1))
    (loop for w in old for n in (rclt-words)
          do (format t "  ~A~44T~A~%" (isa-listing 'isa.cbc::cbc w) (if n (isa-listing 'isa.cbc::cbc n) "(emptied)")))))

(rclt-show "two values of one register, a third across both"
           '((ld64 16 0 0) (ld64 90 8 0) (st64 16 16 0) (ld64 16 24 0) (st64 16 32 0) (st64 90 40 0) (jr 254)))
(rclt-show "values that follow each other"
           '((ld64 81 0 0) (st64 81 8 0) (ld64 82 16 0) (st64 82 24 0) (ld64 83 32 0) (st64 83 40 0) (jr 254)))
(rclt-show "an argument, a result, what a callee keeps"
           '((ld64 100 0 0) (zext64 0 100) (li 245 7) (call f) (add64 101 0 245) (zext64 0 101) (jr 254) f (jr 254)))
(rclt-show "a host call reads by number"
           '((ld64 100 0 0) (li 1 3) (hcall 5) (jr 254)))
(rclt-show "a word that reads and writes one field"
           '((li 100 1) (lih 100 2) (st64 100 0 0) (jr 254)))
(rclt-show "a loop's value and its body's"
           '((li 100 0) (li 101 9) top (ld64 16 0 0) (add64 100 100 16) (addi 101 101 -1) (bnz 101 top) (zext64 0 100)
             (jr 254)))
(rclt-show "a copy whose source dies in it"
           '((ld64 100 0 0) (zext64 101 100) (st64 101 8 0) (jr 254)))
(rclt-show "a division goes on to the next word"
           '((ld64 16 0 0) (ld64 17 8 0) (divu32 18 16 17) (add64 16 17 18) (st64 16 0 0) (jr 254)))

(rclt-show "a call that never returns: no way on from it"
           '((ld64 100 0 0) (ld64 101 8 0) (bnz 100 on) (zext64 0 101) (hcall 5) (halt) on (add64 0 100 100) (jr 254)))

;;; ---- random functions

(defvar *rclt-seed* 1)
(defun rclt-random (n)
  (setq *rclt-seed* (logand (+ (* *rclt-seed* 1103515245) 12345) #x7fffffff))
  (mod (ash *rclt-seed* -12) n))

(defun rclt-reg ()
  (nth (rclt-random 20) '(0 1 2 16 17 18 19 20 21 80 81 82 83 84 100 101 243 244 245 255)))

(defun rclt-insn ()
  (let ((d (rclt-reg)) (a (rclt-reg)) (b (rclt-reg)))
    (case (rclt-random 24)
      ((0 1 2) (list 'ld64 d 8 a))
      ((3 4 5) (list 'st64 b 8 a))
      ((6 7 8 9) (list 'add64 d a b))
      ((10 11) (list 'fmul64 d a b))
      (12 (list 'ltu64 d a b))
      ((13 14 15 16) (list 'zext64 d a))
      ((17 18) (list 'li d 5))
      (19 (list 'lih d 5))
      (20 (list 'divu32 d a b))
      (21 (list 'cas64 d a b))
      (22 (list 'hcall 3))
      (t (list 'call 'f)))))

(defun rclt-program ()
  "3 to 8 blocks of 1 to 7 words, each going on to the next, to any, to either, or nowhere; then a return, and what it calls"
  (let* ((labels '(b0 b1 b2 b3 b4 b5 b6 b7)) (n (+ 3 (rclt-random 6))) (words nil))
    (dotimes (i n)
      (push (nth i labels) words)
      (dotimes (j (+ 1 (rclt-random 7))) (push (rclt-insn) words))
      (let ((to (nth (rclt-random n) labels)))
        (case (rclt-random 6)
          (0 (push (list 'br to) words))
          ((1 2) (push (list 'bnz (rclt-reg) to) words))
          (3 (push (list 'bz (rclt-reg) to) words))
          (4 (push (list 'halt) words)))))
    (append (nreverse words) '((jr 254) f (jr 254)))))

(defun rclt-live (n)
  "the registers read by number at each of N words that leaves the function, nil at any other: those live there; at a
   division, which ends the program or goes on, r252 to r255 alone (its operands are compared as any word's, and a value
   alive over it where it is read)"
  (loop for i below n
        collect (let* ((w (aot-word (+ +aot-load+ (* 8 i)))) (k (aot-lv-insn w)))
                  (when (>= (aot-lv-flow k) 3)
                    (loop for r from (if (= (aot-lv-exit k w) 3) 252 0) below 256 when (logbitp (logand r 63) (aot-live-in i (ash r -6))) collect r)))))

(defun rclt-mix (x list)
  (dolist (v list x) (setq x (logand (+ (* x 1000003) v 7) #xffffffffffff))))

(defun rclt-run (live seed)
  "what the words of the image read, in order: the values of each word's fields, and at a word that leaves the
   function those of the registers LIVE there. A word's result is a value of its place, its turn and what it read;
   a copy's is its source; which way a branch goes comes from SEED"
  (setq *rclt-seed* seed)
  (let ((v (make-array 256)) (i 0) (trace nil))
    (dotimes (r 256) (setf (aref v r) (+ r 1)))
    (dotimes (turn 300 (nreverse trace))
      (let* ((w (aot-word (+ +aot-load+ (* 8 i)))) (k (aot-lv-insn w)) (e (nth (1- k) (aot-lv-table)))
             (flow (aot-lv-flow k)) (exit (aot-lv-exit k w)) (got nil))
        (flet ((reg (f) (let ((l (find f (insn-fields (car e)) :key #'first))) (ldb (byte (third l) (second l)) w))))
          (dolist (f (fourth e)) (push (aref v (reg f)) got))
          (push got trace)
          (when (>= flow 3) (push (mapcar (lambda (r) (aref v r)) (nth i live)) trace))
          (unless (rcl-emptied-p i)
            (let ((x (if (string-equal (symbol-name (insn-name (car e))) "ZEXT64")
                         (car got)
                         (rclt-mix (+ (* turn 512) i) got))))
              (dolist (f (sixth e)) (setf (aref v (reg f)) x))
              (dolist (r (seventh e)) (setf (aref v r) x))))
          (when (= exit 1)                              ; what the callee does not keep
            (dotimes (r 244) (setf (aref v r) (rclt-mix turn (list r)))))
          (when (or (= exit 2) (= flow 4) (and (= flow 3) (= exit 0) (string-equal (symbol-name (insn-name (car e))) "JR")))
            (return (nreverse trace)))
          (setq i (if (or (= flow 1) (and (= flow 2) (= (rclt-random 2) 1)))
                      (floor (- (aot-lv-target k (+ *aot-base* (* 8 i)) w) *aot-base*) 8)
                      (+ i 1))))))))

(let ((changed 0) (emptied 0) (wrong 0) (count 40))
  (dotimes (p count)
    (setq *rclt-seed* (+ 1 (* 7919 p)))
    (let* ((words (rclt-load (rclt-program))) (live (rclt-live (length words)))
           (before (loop for s from 1 to 3 collect (rclt-run live s))))
      (incf changed (rec-aot-recolour 0 (length words)))
      (incf emptied (count nil (rclt-words)))
      (unless (equal before (loop for s from 1 to 3 collect (rclt-run live s)))
        (incf wrong)
        (when (= wrong 1)
          (format t "random function ~D reads other values:~%" p)
          (loop for w in words for n in (rclt-words)
                do (format t "  ~A~44T~A~%" (isa-listing 'isa.cbc::cbc w)
                           (if n (isa-listing 'isa.cbc::cbc n) "(emptied)")))))))
  (format t "~D random functions: ~D numbered again, ~D copies emptied, ~D that read other values~%"
          count changed emptied wrong))
