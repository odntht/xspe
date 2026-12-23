;;;; waitturn.lisp - a program that only waits: one turn of its loop run and proved to change nothing, the others counted.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A program waits by asking again: it reads a device's register, or nothing at all, and branches back. Every turn is the
;;;; same until something from outside happens, which the machine's clock knows. So one turn is run, and when it shows that
;;;; it changes nothing, the turns up to that moment are counted at once: the same instructions, the same time.
;;;;
;;;; No shape of a loop is looked for. A turn is a proof when
;;;;   - each instruction in it only computes in the registers that are compared (DEFINE-WAIT-INSNS: read off its body), so it
;;;;     stores nothing and asks no clock of the CPU's;
;;;;   - each read of a device changes nothing and gives a value that stands still (the device's table, DEFINE-QUIET-READS of
;;;;     devreg.lisp): the machine's bus sets *WAIT-BROKEN* at every other access of a device;
;;;;   - it comes back to the pc it began at with every compared register as it was.
;;;; Then the next turn begins as this one did and reads what this one read. The caller gives the instructions there are until
;;;; something from outside may happen (BUDGET), and calls it only while nothing else runs beside the CPU that could change what
;;;; it reads. The turn that is run is really run: when it proves nothing, it was the program's own next instructions.
;;;;
;;;;   (define-wait-insns NAME ISA :files (gpr hi lo) :decode FN :expand FN :calls (f ...))
;;;;       (NAME insn) -> 1 for an instruction that may stand in such a turn. FILES are the register files that are compared,
;;;;       EXPAND a function of a body that expands the ISA's own macros, CALLS its functions that read the state and at most
;;;;       raise an exception. Anything that is not known to be harmless refuses the instruction (WAIT-REFUSAL says what).
;;;;   (define-wait-turn NAME (cpu TYPE) ISA :files (...) :slots (FORM ...) :pc FORM :fetch FORM :insns NAME :step FORM
;;;;                     :stop FORM :most N)
;;;;       (NAME cpu budget) -> the instructions run or counted, 0 when the first may not stand in a turn. SLOTS are the other
;;;;       places that a turn has to leave alone (a delay slot's, the next pc's), PC the pc, FETCH the word there, STEP runs one
;;;;       instruction, STOP says after it that the turn is over (an exception); MOST bounds a turn (128: a boot program waits
;;;;       in 33, most of them NOPs). *WAIT-COUNTED* is then what was counted and not run.
;;;;   (wait-worth-p)   may a hint be followed by a turn? A loop that asks a quiet register and yet does something else is hinted
;;;;       again and again, and a turn in the interpreter costs more than the program's own way: after each turn that proved
;;;;       nothing, twice as many hints as before are let pass, up to 1024. One that proved something ends that.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-wait-insns define-wait-turn wait-refusal wait-worth-p *wait-broken* *wait-counted* *wait-turns-run* *wait-misses*))

  (defparameter *wait-harmless*
    '(let let* progn if when unless cond case and or not declare ignorable type the
      + - * = /= < > <= >= min max abs floor truncate ceiling mod rem ash logand logior logxor logandc2 lognot ldb byte logbitp
      zerop plusp minusp evenp oddp aref wrap sext b2i build-case raise branch-to nullify link-address)
    "the operators that compute, and those whose effect is the pc's or an exception's")

  (defun wait-refusal (body files &key calls)
    "why BODY, an instruction's forms with its ISA's macros expanded, may not stand in a turn that proves a wait: the first
     form found that is not known to be harmless; nil when there is none"
    (labels ((file-p (x) (and (symbolp x) (member x files :test #'same-name-p)))
             (walk (x)
               (cond ((or (atom x) (eq (car x) 'quote)) nil)
                     ((eq (car x) 'build-case) (walk (macroexpand-1 x)))
                     ((member (car x) '(let let*))
                      (dolist (b (second x)) (when (consp b) (walk (second b))))
                      (mapc #'walk (cddr x)))
                     ((eq (car x) 'declare) nil)
                     ((member (car x) '(cond))
                      (dolist (c (cdr x)) (mapc #'walk c)))
                     ((eq (car x) 'case)
                      (walk (second x))
                      (dolist (c (cddr x)) (mapc #'walk (cdr c))))
                     ;; a register: one of the files compared
                     ((member (car x) '(reg set-reg set-reg-ext set-reg-load))
                      (unless (file-p (second x)) (return-from wait-refusal x))
                      (mapc #'walk (cddr x)))
                     ;; a load: the bus says what it read
                     ((eq (car x) 'mem) (mapc #'walk (cdr x)))
                     ;; a slot of the state, read: nothing in the turn writes one that is not compared
                     ((and (symbolp (car x)) (null (cddr x)) (symbolp (second x)) (second x) (same-name-p (second x) 'cpu)
                           (not (macro-function (car x))))
                      nil)
                     ((or (member (car x) *wait-harmless*) (member (car x) calls :test #'same-name-p)) (mapc #'walk (cdr x)))
                     (t (return-from wait-refusal x)))
               nil))
      (mapc #'walk body)
      nil))

  (defun wait-insn-list (isa files calls expand)
    "the instructions of ISA that may stand in a turn"
    (remove-if (lambda (i) (wait-refusal (funcall expand (insn-body i)) files :calls calls)) (isa-insn-list isa))))

(declaim (type u8 *wait-broken*) (type u32 *wait-counted*))
(defparameter *wait-broken* 0 "1: since it was 0, a device was asked for more than a quiet, still value")
(defparameter *wait-counted* 0 "of the last turn's instructions, those that were counted and not run")

(declaim (type u32 *wait-pause* *wait-pass*) (type u64 *wait-turns-run* *wait-misses*))
(defparameter *wait-pause* 0 "the hints let pass after the last turn that proved nothing, 0: the last one proved something")
(defparameter *wait-pass* 0 "of them, those still to pass")
(defparameter *wait-turns-run* 0 "turns begun")
(defparameter *wait-misses* 0 "turns that proved nothing")

(defun wait-worth-p ()
  "may this hint be followed by a turn?"
  (if (= *wait-pass* 0) t (progn (setq *wait-pass* (- *wait-pass* 1)) nil)))

(defun wait-turn-ended ()
  "a turn ended: it proved something (*WAIT-COUNTED*), or the next hints pass"
  (setq *wait-turns-run* (wrap 64 (+ *wait-turns-run* 1)))
  (if (/= *wait-counted* 0)
      (setq *wait-pause* 0)
      (setq *wait-misses* (wrap 64 (+ *wait-misses* 1)) *wait-pause* (min 1024 (max 1 (* 2 *wait-pause*)))))
  (setq *wait-pass* *wait-pause*)
  nil)

(defmacro define-wait-insns (name isa &key files calls expand decode)
  `(defun ,name (insn)
     ,(format nil "1 when INSN, a word of ~(~A~), may stand in a turn that proves a wait (waitturn.lisp)" isa)
     (declare (type u32 insn))
     (case (,decode insn)
       (,(sort (mapcar #'insn-index (wait-insn-list isa files calls expand)) #'<) 1)
       (t 0))))

(defmacro define-wait-turn (name (cpu type) isa &key files slots pc fetch insns step stop (most 128))
  (let* ((saved (intern (format nil "*~A-SAVED*" name))) (at 0) (save nil) (same nil))
    (flet ((one (form) (push `(setf (aref ,saved ,at) (wrap 64 ,form)) save) (push `(= (aref ,saved ,at) (wrap 64 ,form)) same) (incf at)))
      (dolist (f files)
        (let ((n (rf-count (regs-file isa f))))
          (if n
              (progn (push `(dotimes (k ,n) (setf (aref ,saved (+ ,at k)) (wrap 64 (reg ,f k)))) save)
                     (push `(dotimes (k ,n t) (unless (= (aref ,saved (+ ,at k)) (wrap 64 (reg ,f k))) (return nil))) same)
                     (incf at n))
              (one `(reg ,f)))))
      (mapc #'one slots))
    `(progn
       (declaim (type (simple-array u64 (,at)) ,saved))
       (defparameter ,saved (make-array ,at :element-type '(unsigned-byte 64) :initial-element 0))
       (defun ,name (,cpu budget)
         ,(format nil "a turn of the loop that ~(~A~) is in, and the turns after it that it proves the same, of at most BUDGET~%~
                       instructions (waitturn.lisp) -> how many; 0: not begun" isa)
         (declare (type ,type ,cpu) (type u32 budget))
         (with-isa (,isa)
           (let ((pc0 ,pc) (n 0))
             (declare (type u32 n))
             (setq *wait-counted* 0 *wait-broken* 0)
             ,@(reverse save)
             (loop
               ;; the budget may end in the middle of a turn: that is no miss
               (when (>= n budget) (return n))
               (when (or (>= n ,most) (= (,insns ,fetch) 0)) (wait-turn-ended) (return n))
               ,step
               (setq n (+ n 1))
               (when (or ,stop (/= *wait-broken* 0)) (wait-turn-ended) (return n))
               (when (= ,pc pc0)
                 (if (and ,@(reverse same))
                     (progn (setq *wait-counted* (* n (floor (- budget n) n)))
                            (when (/= *wait-counted* 0) (wait-turn-ended)))
                     (wait-turn-ended))
                 (return (+ n *wait-counted*))))))))))
