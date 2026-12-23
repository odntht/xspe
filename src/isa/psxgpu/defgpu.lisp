;;;; defgpu.lisp - GP0 as an ISA: DEFGP0, the words each command takes, the executor.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A GP0 command is an instruction of 1 to 12 words: the first word's top
;;;; byte (bits 29-31 the command class, [PSXSPX] "GPU Command Summary") and
;;;; its flag bits decode it, the further words are its parameters. DEFGP0
;;;; is DEFINSN on the first word plus the number of words the command
;;;; takes, a form over the encoding's fields:
;;;;
;;;;   (defgp0 polygon "001 iip:1 vtx:1 tme:1 abe:1 tge:1 color:24"
;;;;       (:words (+ 1 (* (if (= vtx 1) 4 3) (+ 1 tme)) (* iip (if (= vtx 1) 3 2))))
;;;;     (:doc "Render Polygon")
;;;;     ...)                               ; (word i): parameter word i, 0 the command
;;;;
;;;; GP0-WORDS (the words a first word needs) and GP0-EXECUTE (run the
;;;; complete command in the FIFO) are decision trees generated from the
;;;; table, as a CPU's decoder (src/core/isa.lisp). A command's body sees
;;;; CPU (the GPU, state.lisp), GFX (its abstract state, for GS), INSN (the
;;;; first word) and its fields. Words not covered by any encoding are the
;;;; NOPs of [PSXSPX] "GP0(04h..1Eh,E0h,E7h..EFh) - Mirrors of GP0(00h)".

(in-package :isa.psxgpu)

(defisa gp0 :width 32 :endian :little :state prim
  :doc "the PS1 GPU's GP0 commands (first word), [PSXSPX] \"GPU Command Summary\"")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *gp0-words* nil "((name . words-form) ...): the words each GP0 command takes"))

(defmacro defgp0 (name encoding (&key (words 1)) &body body)
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *gp0-words* (cons (cons ',name ',words) (remove ',name *gp0-words* :key #'car))))
     (definsn gp0 ,name ,encoding
       ,@(loop for b in body while (and (consp b) (keywordp (car b))) collect b)
       (let ((gfx (gpu-gfx cpu)))
         (declare (ignorable gfx))
         ,@(loop for b on body unless (and (consp (car b)) (keywordp (caar b))) return b)))))

;; parameter word I of the command in the FIFO
(defmacro word (i) `(aref (gpu-fifo cpu) ,i))

(defmacro define-gp0-words ()
  `(defun gp0-words (insn)
     "the number of words of the GP0 command whose first word is INSN"
     (declare (type u32 insn))
     ,(decode-tree (isa-insn-list 'gp0) 0
                   (lambda (i)
                     (let ((form (cdr (assoc (insn-name i) *gp0-words*))))
                       `(let ,(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn)))
                                      (insn-fields i))
                          (declare (ignorable ,@(mapcar #'first (insn-fields i))))
                          ,form)))
                   1)))

(defmacro define-gp0-names ()
  `(defun gp0-command-name (insn)
     "the index of INSN's command in definition order, or -1 (a NOP)"
     (declare (type u32 insn))
     ,(decode-tree (isa-insn-list 'gp0) 0 (lambda (i) (insn-index i)) -1)))

(defun gp0-nop (cpu insn)
  (declare (type prim cpu) (type u32 insn) (ignore cpu insn))
  nil)
