;;;; pixelpicture.lisp - a machine's picture made by the graphics chip from the machine's own rules, its memory in a buffer.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For the machines whose picture is one program with one set of values over the whole screen, out of memory that the
;;;; processor sends each frame: a bitmap, cells of text, a frame buffer. A machine that draws many primitives into a
;;;; picture that it reads again, from memory that stays on the card (the PS2, the N64, the DS's 3D engine), takes over the
;;;; nodes' function, PIXEL-WORD and the pipelines kept by a program's words, and not DEFINE-PIXEL-PICTURE.
;;;;
;;;; Such a machine describes a pixel as a program of instructions (src/core/grvpixel.lisp; src/isa/mc6847/pixel.lisp is the smallest). This makes the program's
;;;; graph, lets the host's back end compile it, and runs it over the picture, on every host that has the compute
;;;; rasterizer's calls (PRESENT-RASTER-*: raster.lisp on Vulkan, amraster.lisp, swgrvraster.lisp, i9raster.lisp):
;;;;
;;;;   (define-pixel-picture NAME
;;;;     :nodes core::mc6847-vdg-nodes             ; the nodes' function that the kit's build wrote
;;;;     :size (256 192) :x isa.mc6847::x :y isa.mc6847::y   ; the picture, and the registers that are the pixel's place
;;;;     :program (4 k WORD)                       ; so many instructions, number K the form WORD
;;;;     :values ((isa.mc6847::base FORM) ...)     ; the registers that a picture gives its pixels
;;;;     :memories ((isa.mc6847::memory 65536 i FORM) ...)   ; each memory's words, number I the form FORM
;;;;     :colour isa.mc6847::rgb)                  ; the register that has the colour at the end, #xRRGGBB
;;;;
;;;; (NAME) shows the picture as the frame -> 1, or 0 when this host does not make it: the caller shows the processor's.
;;;; A program is compiled when it is first met; its words are its key, so what chooses an instruction is code and :VALUES
;;;; and :MEMORIES are data. When the frame's hash is due (LIB:*PICTURE-HASH-DUE*) it is made of the pixels that the graphics
;;;; chip wrote (PRESENT-RASTER-HASH-RGB: the machines' own formula), not of the processor's.
;;;;
;;;; Refused: a memory of fewer words than its register file has (by the macro); a program that stores to a memory, or that
;;;; reads a register which nothing gives; a value or a memory's word of more bits than its register holds. Those three are
;;;; said, the first time, with the names or both numbers, and the picture is the processor's.
;;;;
;;;; The block of a run (binding 1): word 0 the first of the memories' words in the upload chunk (binding 3), words 3 and 4
;;;; the picture's size (PRESENT-RASTER-DISPATCH), the values from word 8 on. The memories follow each other, a word of 8 or
;;;; 16 bits packed, the lowest first.

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-pixel-picture)))

(defconstant +pixel-programs+ 32 "the programs of one picture that are kept compiled")
(defconstant +pixel-first-value+ 8)

(declaim (type u32 *pixel-raster*)
         (type (simple-array u32 (16)) *pixel-memory-at*))
(defparameter *pixel-raster* 0 "0 not asked yet, 1 the host has the calls, 2 it has not")
(defvar *pixel-memory-at* (make-array 16 :element-type 'u32 :initial-element 0) "where each memory of the program being made begins, in words")

(defun core:pixel-word (memory width place)
  (declare (type u32 memory width place))
  (let* ((k (if (<= width 8) 2 (if (<= width 16) 1 0)))
         (w (sxg-up (sxg-node "add" (sxg-node "add" (sxg-param (sxg-const 0)) (sxg-const (aref *pixel-memory-at* memory)))
                              (sxg-node "shr" place (sxg-const k))))))
    (declare (type u32 k w))
    (if (= k 0) w
        (sxg-node "and" (sxg-node "shr" w (sxg-node "shl" (sxg-node "and" place (sxg-const (- (ash 1 k) 1))) (sxg-const (- 5 k))))
                  (sxg-const (- (ash 1 width) 1))))))

(defun pixel-raster-open ()
  "has this host the compute rasterizer's calls? They want a memory of their own, a small one: no picture here reads it"
  (when (= *pixel-raster* 0)
    (setq *pixel-raster* (if (= (present-raster-memory 64 64 16) 0) 1 2))
    (when (= *pixel-raster* 2)
      (host-write-string "present: this host makes no picture from a machine's rules; the processor's is shown") (host-newline)))
  (= *pixel-raster* 1))

(defun pixel-picture-show (image w h)
  "IMAGE, W x H, as the frame; its hash before that when it is due"
  (declare (type u32 image w h))
  (when (= lib:*picture-hash-due* 1)
    (setq lib:*picture-hash-made* (present-raster-hash-rgb image w h))
    (when (= lib:*picture-hash-made* 0)
      (host-write-string "present: the graphics chip's picture could not be read back; the hash is the processor's") (host-newline)))
  (present-frame-end *present* image)
  nil)

(defun pixel-refuse-wide (said what most given)
  "say, unless it was SAID, that WHAT takes MOST at most and is GIVEN more"
  (declare (type u32 said most given) (type string what))
  (when (= said 0)
    (host-write-string "present: ") (host-write-string what) (host-write-string " holds ") (host-write-hex most 8)
    (host-write-string " at most and is given ") (host-write-hex given 8) (host-write-string ": the processor makes the picture") (host-newline))
  nil)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun pixel-memory-short (name key file count)
    "why COUNT words are too few for the memory FILE of KEY, or nil: a rule may read any word of the file"
    (let ((n (core::rf-count (core::regs-file key file))))
      (when (< count n) (format nil "define-pixel-picture ~A: the memory ~A has ~D words, ~D are given" name (symbol-name file) n count)))))

(defmacro define-pixel-picture (name &key nodes size x y program values memories colour)
  (destructuring-bind (isa registers storages) (cdr (or (assoc nodes core::*pixel-programs*)
                                                        (error "define-pixel-picture ~S: no nodes ~S are loaded (XSPE_MACHINE_PIXELS)" name nodes)))
    (let* ((key (isa-state (find-isa isa))) (n (length registers)) (words (first program))
           (names (loop for s in '("NODES" "WORDS" "KEYS" "PIPES" "MADE" "SAID") collect (intern (format nil "*~A-~A*" name s))))
           (at 0) (layout nil) (make (intern (format nil "~A-MAKE" name))))
      (destructuring-bind (*nodes* *words* *keys* *pipes* *made* *said*) names
        (flet ((most (r) (- (ash 1 (core::rf-width (core::regs-file key r))) 1))
               (place (r) (or (position (list r) registers :test (lambda (a b) (and (core::same-name-p (car a) (car b)) (eql (cdr a) (cdr b)))))
                              (error "define-pixel-picture ~S: ~S has no register ~S" name nodes r))))
          ;; each memory by its number, from the word that the ones before it leave
          (dolist (m memories)
            (destructuring-bind (file count var form) m
              (let ((number (or (position file storages :test #'core::same-name-p) (error "define-pixel-picture ~S: ~S reads no memory ~S" name nodes file)))
                    (per (let ((w (core::rf-width (core::regs-file key file)))) (if (<= w 8) 4 (if (<= w 16) 2 1)))))
                (let ((why (pixel-memory-short name key file count))) (when why (error "~A" why)))
                (push (list number at (ceiling count per) per var form (most file) (symbol-name file)) layout)
                (incf at (ceiling count per)))))
          (setq layout (nreverse layout))
          (dolist (s storages) (unless (find s memories :key #'first :test #'core::same-name-p) (error "define-pixel-picture ~S: nothing gives the memory ~S" name s)))
          `(progn
             (declaim (type (simple-array u32 (,n)) ,*nodes*) (type (simple-array u32 (,words)) ,*words*)
                      (type (simple-array u64 (,+pixel-programs+)) ,*keys* ,*pipes*) (type u32 ,*made* ,*said*))
             (defvar ,*nodes* (make-array ,n :element-type 'u32 :initial-element 0))
             (defvar ,*words* (make-array ,words :element-type 'u32 :initial-element 0))
             (defvar ,*keys* (make-array ,+pixel-programs+ :element-type 'u64 :initial-element 0))
             (defvar ,*pipes* (make-array ,+pixel-programs+ :element-type 'u64 :initial-element 0) "a program's pipeline, 0 when it could not be made")
             (defparameter ,*made* 0)
             (defparameter ,*said* 0 "1: a value was refused, and it was said")
             (defun ,make ()
               "the pipeline of the program in the words' array -> its handle, or 0 (said)"
               ,@(loop for (number from) in layout collect `(setf (aref *pixel-memory-at* ,number) ,from))
               (sx-begin)
               (pixel-begin)
               (let ((px (sx-gid 0)) (py (sx-gid 1)))
                 (declare (type u32 px py))
                 (dotimes (k ,n) (setf (aref ,*nodes* k) core:+pixel-unset+))
                 (setf (aref ,*nodes* ,(place x)) px (aref ,*nodes* ,(place y)) py)
                 ,@(loop for (r) in values for k from +pixel-first-value+
                         collect `(setf (aref ,*nodes* ,(place r)) (sxg-param (sxg-const ,k))))
                 (dotimes (k ,words) (,nodes (aref ,*words* k) ,*nodes*))
                 (when (> *pixel-store-n* 0)
                   (host-write-string ,(format nil "present: ~(~A~)'s program stores to a memory " name)) (host-write-udec *pixel-store-n*)
                   (host-write-string " times, a picture takes 0: the processor makes it") (host-newline)
                   (return-from ,make 0))
                 (core:pixel-given (aref ,*nodes* ,(place colour)) ,(place colour))
                 (when (= *pixel-why* 5)
                   (host-write-string ,(format nil "present: ~(~A~)'s program reads the register " name))
                   (host-write-string (case *pixel-unset* ,@(loop for (r) in registers for k from 0 collect `(,k ,(symbol-name r))) (t "?")))
                   (host-write-string ", which nothing gives: the processor makes the picture") (host-newline)
                   (return-from ,make 0))
                 (when (/= *pixel-why* 0)
                   (host-write-string ,(format nil "present: ~(~A~)'s program is no graph, reason " name)) (host-write-udec *pixel-why*) (host-newline)
                   (return-from ,make 0))
                 (let ((c (aref ,*nodes* ,(place colour)))
                       (merge (sx-when-begin (sx (and (< px (param 3)) (< py (param 4)))))))
                   (declare (type u32 c merge))
                   (sx-out-write px py (sx (logand (ash c -16) 255)) (sx (logand (ash c -8) 255)) (sx (logand c 255)))
                   (sx-when-end merge)))
               (sx-end)
               (let ((h (present-raster-module-pipeline)))
                 (declare (type u64 h))
                 (when (= h 0) (host-write-string ,(format nil "present: ~(~A~)'s program was not compiled" name)) (host-newline))
                 h))
             (defun ,name ()
               ,(format nil "the picture of ~(~A~) by the graphics chip, as the frame -> 1, or 0 when it was not made" isa)
               (when (or (= (pr-open *present*) 0) (not (pixel-raster-open))) (return-from ,name 0))
               (let ((key #xCBF29CE484222325) (slot ,+pixel-programs+))
                 (declare (type u64 key) (type u32 slot))
                 (dotimes (,(second program) ,words)
                   (let ((w ,(third program)))
                     (declare (type u32 w))
                     (setf (aref ,*words* ,(second program)) w)
                     (setq key (wrap 64 (* (logxor key w) #x100000001B3)))))
                 (dotimes (k ,*made*) (when (= (aref ,*keys* k) key) (setq slot k)))
                 (when (= slot ,+pixel-programs+)
                   (when (= ,*made* ,+pixel-programs+)
                     (when (= ,*said* 0)
                       (host-write-string ,(format nil "present: ~(~A~) has more than ~D programs: the processor makes the picture of the others"
                                                   name +pixel-programs+))
                       (host-newline)
                       (setq ,*said* 1))
                     (return-from ,name 0))
                   (setq slot ,*made*)
                   (setf (aref ,*keys* slot) key (aref ,*pipes* slot) (,make))
                   (setq ,*made* (+ ,*made* 1)))
                 (let ((pipe (aref ,*pipes* slot)))
                   (declare (type u64 pipe))
                   (when (= pipe 0) (return-from ,name 0))
                   (let* ((image (present-raster-output ,(first size) ,(second size)))
                          (at (if (= image 0) #xFFFFFFFF (present-raster-block-data ,(* 4 at)))))
                     (declare (type u32 image at))
                     (when (= at #xFFFFFFFF) (return-from ,name 0))
                     (present-raster-put32 at (present-raster-data-word at))
                     ;; the rules prove their places inside a memory from the registers' widths: a value keeps to its own
                     ,@(loop for (r form) in values for k from +pixel-first-value+
                             collect `(let ((v ,form))
                                        (declare (type u32 v))
                                        (when (> v ,(most r))
                                          (pixel-refuse-wide ,*said* ,(format nil "~(~A~)'s register ~A" name (symbol-name r)) ,(most r) v)
                                          (setq ,*said* 1)
                                          (return-from ,name 0))
                                        (present-raster-put32 (+ at ,(* 4 k)) v)))
                     ,@(loop for (nil from count per var form most file) in layout
                             collect `(let ((wide 0))
                                        (declare (type u32 wide))
                                        (dotimes (j ,count)
                                          (let ((w 0))
                                            (declare (type u32 w))
                                            (dotimes (b ,per)
                                              (let* ((,var (+ (* ,per j) b)) (v ,form))
                                                (declare (type u32 ,var v))
                                                (when (> v ,most) (setq wide v))
                                                (setq w (logior w (wrap 32 (ash v (* ,(floor 32 per) b)))))))
                                            (present-raster-put32 (+ at 1024 (* 4 (+ ,from j))) w)))
                                        (when (> wide 0)
                                          (pixel-refuse-wide ,*said* ,(format nil "~(~A~)'s memory ~A" name file) ,most wide)
                                          (setq ,*said* 1)
                                          (return-from ,name 0))))
                     (present-raster-dispatch pipe at ,(first size) ,(second size))
                     (pixel-picture-show image ,(first size) ,(second size))
                     1))))))))))
