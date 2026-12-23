;;;; sputidy.lisp - random straight pieces of the SPU's instructions, as written and after SPU-TIDY, in its executor.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each piece is made of any of the SPU's instructions that only compute (src/isel/cellvec.lisp's tiles), over twelve
;;;; registers, half of the targets among the operands. What the registers must hold afterwards is worked out from the
;;;; instructions' bodies in Lisp. The piece then runs in src/isa/spu's executor twice: as SPU-EMIT-PLAN writes it, and
;;;; as SPU-TIDY gives it back (src/rec/emitspu.lisp), with room for constants and without. Every register is compared.

(in-package :rec)

(defvar *seed* 1)
(defun next () (setq *seed* (ldb (byte 31 0) (+ (* *seed* 1103515245) 12345))) (ldb (byte 16 12) *seed*))
(defun pick (list) (nth (mod (next) (length list)) list))
(defun next-register () (let ((v 0)) (dotimes (k 8 v) (setq v (logior (ash v 16) (if (= 0 (mod (next) 4)) (pick '(0 #xFFFF #x8000 #x7FFF 1)) (next)))))))

(defparameter *names* '(a b c d e f g h i j k l))
(defparameter *constants* (list 0 #x00FF00FF00FF00FF00FF00FF00FF00FF #x0000000F0000000F0000000F0000000F #x000102030405060708090A0B0C0D0E0F))
;; those whose bodies are whole numbers: a float's value in Lisp is not the SPU's own
(defparameter *tiles*
  (remove-if (lambda (x) (labels ((float-p (b) (cond ((consp b) (or (float-p (car b)) (float-p (cdr b)))) ((symbolp b) (member b '(:f32 :f64)))))) (float-p (getf x :body))))
             ;; (a tile may stand for more than one instruction: those are the cover's)
             (remove-if-not (lambda (x) (member (getf x :op) (isa-insn-list 'isa.spu::spu) :key #'insn-name)) (spu-vec-tiles))))

(defun random-piece (n)
  "N instructions: ((target tile operand ...) ...), an operand a name, a constant's bits as (:constant v), or a number"
  (loop repeat n
        collect (let* ((tile (pick *tiles*))
                       (operands (loop for k in (getf tile :okinds)
                                       collect (cond ((consp k) (ldb (byte (second k) 0) (next))) ((= 0 (mod (next) 6)) (list :constant (pick *constants*))) (t (pick *names*)))))
                       (named (remove-if-not #'symbolp operands)))
                  (list* (if (and named (= 0 (mod (next) 2))) (pick named) (pick *names*)) tile operands))))

(defun value-after (piece state)
  "STATE ((name . value) ...) after PIECE, by the instructions' bodies"
  (let ((state (mapcar (lambda (e) (cons (car e) (cdr e))) state)))
    (dolist (p piece state)
      (destructuring-bind (to tile &rest operands) p
        (let ((v (spu-tile-value tile (mapcar (lambda (o) (cond ((integerp o) o) ((consp o) (second o)) (t (cdr (assoc o state))))) operands))))
          (setf (cdr (assoc to state)) (ldb (byte 128 0) v)))))))

(defun ran (code state)
  "the registers of the names after CODE, last first, from STATE; and the instructions"
  (setq *spu-code* (spu-with-pool code) *spu-registers* (append (loop for (name . nil) in state for r from 3 collect (cons name r)) (list (cons 'link 0))))
  (spu-do :jump 'link)
  (spu-number-registers)
  ;; the pool behind it
  (let ((pool nil))
    (dolist (item *spu-code*) (dolist (o (cdr item)) (when (and (consp o) (consp (cdr o)) (eq (cadr o) :pool)) (pushnew (third o) pool :test #'equal))))
    (push '(:align 16) *spu-code*)
    (dolist (name pool)
      (push (list (list :pool name)) *spu-code*)
      (push (cons :data (loop for k from 3 downto 0 collect (ldb (byte 32 (* 32 k)) (second name)))) *spu-code*)))
  (let ((cpu (isa.spu::make-spu)))
    (isa.spu::spu-load-words cpu (spu-program-words #x4000) #x4000)
    (isa.spu::spu-load-words cpu (isa.spu::spu-assemble '((isa.spu::stop 0))) #x3000)
    (loop for (name . r) in *spu-registers*
          do (setf (aref (isa.spu::spu-gpr cpu) r)
                   (cond ((eq name 'link) (ash #x3000 96)) ((cdr (assoc name state))) ((and (consp name) (eq (car name) :constant)) (second name)) (t #xDEADBEEF))))
    (isa.spu::spu-start cpu #x4000)
    (let ((n (isa.spu::spu-run cpu 100000)))
      (values (loop for (name . nil) in state collect (cons name (aref (isa.spu::spu-gpr cpu) (cdr (assoc name *spu-registers*))))) (- n 2)))))

(defun judge (what pieces length resident most)
  (let ((bad 0) (first nil) (before 0) (after 0))
    (dotimes (i pieces)
      (setq *seed* (+ 1 i (* 1000 length)))
      (let* ((piece (random-piece length)) (state (mapcar (lambda (n) (cons n (next-register))) *names*)) (want (value-after piece state)))
        (setq *spu-code* nil *spu-cold* nil *spu-resident* (if resident :all (make-hash-table :test 'equal)))
        (loop for (to tile . operands) in piece
              do (spu-emit-plan `(:op ,(getf tile :op) :v128 ,(getf tile :okinds)
                                      ,@(mapcar (lambda (o) (cond ((integerp o) `(:leaf ,o)) ((consp o) `(:leaf ,(second o))) (t `(:leaf (:reg ,o))))) operands))
                                to))
        (let ((code *spu-code*))
          (flet ((right-p (code) (multiple-value-bind (got n) (ran code state)
                                   (values (every (lambda (e) (eql (cdr e) (cdr (assoc (car e) got)))) want) n))))
            (multiple-value-bind (plain n) (right-p code)
              (multiple-value-bind (tidy m) (right-p (reverse (spu-tidy (reverse code) (lambda (name) (member name *names*)) most)))
                (incf before n) (incf after m)
                (unless (and plain tidy)
                  (incf bad)
                  (unless first (setq first (list (if plain "after SPU-TIDY" "as written") i))))))))))
    (format t "~A: ~D pieces of ~D, ~D wrong~@[, the first ~{~A, piece ~D~}~]; ~D instructions as written, ~D after~%" what pieces length bad first before after)))

(let ((*print-pretty* nil))
  (format t "~D instructions that compute whole numbers, ~D of them read the register they write~%" (length *tiles*)
          (count-if (lambda (x) (member (cdr (spu-facts (getf x :op))) (getf x :params))) *tiles*))
  (judge "one instruction" 300 1 t 36)
  (judge "three" 200 3 t 36)
  (judge "twelve" 100 12 t 36)
  (judge "twelve, constants from the pool" 60 12 nil 36)
  (judge "eighty" 12 80 t 36)
  (judge "eighty, constants from the pool, few temporaries" 12 80 nil 4))
