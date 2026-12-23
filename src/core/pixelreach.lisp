;;;; pixelreach.lisp - the rectangle of a memory that a pixel's instruction can read, and whether a primitive's box meets it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine that draws into a memory from which it also reads its textures can draw over what it is reading. What a pixel
;;;; sees then depends on which pixels came before it, and a graphics chip runs them at once. So who draws a primitive has
;;;; to know beforehand whether that can happen. The rule beside the instruction says where it can read, whatever the
;;;; pixel's own registers hold:
;;;;
;;;;   (define-pixel-reach NAME ISA (MEMORY COLUMNS ROWS)         ; the memory as rows of so many words, both powers of two
;;;;     (texel-4 (ash tbx 6) (ash tby 8) 64 256) ...)            ; an instruction: its rectangle's corner, words across, rows,
;;;;                                                              ; forms of the word's fields; it may wrap at the edges
;;;;
;;;;   (NAME word x0 y0 x1 y1)     1 when what the instruction WORD can read meets the box from X0 Y0 to before X1 Y1, else 0
;;;;
;;;; DEFINE-PIXEL-NODES (grvpixel.lisp), which a build expands once, proves each rectangle on the instruction's own body, for
;;;; every value of its registers' widths; a place outside stops the build, and so does an instruction that reads the memory
;;;; and is not named here. So the proof costs a kit nothing.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-pixel-reach *pixel-reaches* pixel-spans-meet))

  (defvar *pixel-reaches* nil "((isa memory columns rows (insn x y w h) ...) ...)")

  (defun pixel-reach-of (isa memory)
    "ISA's declared reach into MEMORY, or nil"
    (find-if (lambda (r) (and (eq (first r) isa) (same-name-p (second r) memory))) *pixel-reaches*)))

(defmacro pixel-spans-meet (a na b nb size)
  "do NA places from A and NB from B, both around SIZE (a power of two), have one in common?"
  `(or (< (logand (- ,b ,a) ,(- size 1)) ,na) (< (logand (- ,a ,b) ,(- size 1)) ,nb)))

(defmacro define-pixel-reach (name isa (memory columns rows) &rest insns)
  (dolist (n (list columns rows)) (unless (= (logcount n) 1) (error "define-pixel-reach ~S: ~D is no power of two" name n)))
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *pixel-reaches* (cons '(,isa ,memory ,columns ,rows ,@insns)
                                   (remove-if (lambda (r) (and (eq (first r) ',isa) (same-name-p (second r) ',memory))) *pixel-reaches*))))
     (defun ,name (insn x0 y0 x1 y1)
       ,(format nil "1 when what ~(~A~)'s instruction INSN can read of ~(~A~) meets the box from X0 Y0 to before X1 Y1" isa memory)
       (declare (type (unsigned-byte ,(isa-word-bits (find-isa isa))) insn) (type s32 x0 y0 x1 y1))
       ,(decode-tree (isa-insn-list isa) 0
                     (lambda (i)
                       (let ((r (assoc (insn-name i) insns :test #'same-name-p)))
                         (if (null r)
                             0
                             (destructuring-bind (x y w h) (rest r)
                               `(let* (,@(loop for (f at n) in (insn-fields i) collect `(,f (ldb (byte ,n ,at) insn)))
                                       (rx ,x) (ry ,y) (rw ,w) (rh ,h))
                                  (declare (type u32 rx ry rw rh ,@(mapcar #'first (insn-fields i))) (ignorable ,@(mapcar #'first (insn-fields i))))
                                  (if (and (pixel-spans-meet rx rw x0 (- x1 x0) ,columns) (pixel-spans-meet ry rh y0 (- y1 y0) ,rows)) 1 0))))))
                     0))))
