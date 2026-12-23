;;;; pixelpicture.lisp - a machine's picture made by the graphics chip from the machine's own rules, its memory in a buffer.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For the machines whose picture is a program of instructions a pixel, over lines that have registers of their own, out of
;;;; memory that the processor sends each frame: a bitmap, cells of text, a frame buffer. A machine that draws many
;;;; primitives into a picture that it reads again, from memory that stays on the card (the PS2, the N64, the DS's 3D
;;;; engine), takes over the nodes' function, PIXEL-WORD and the pipelines kept by a program's words, and not
;;;; DEFINE-PIXEL-PICTURE.
;;;;
;;;; The machine describes a pixel (src/core/grvpixel.lisp; src/isa/mc6847/pixel.lisp is the smallest) and keeps what each
;;;; line saw (LIB:DEFINE-PICTURE-ROWS, src/lib/picrows.lisp). This makes the graph of a line's program, lets the host's back
;;;; end compile it, and runs it over the lines, on every host that has the compute rasterizer's calls (PRESENT-RASTER-*:
;;;; raster.lisp on Vulkan, amraster.lisp, swgrvraster.lisp, i9raster.lisp):
;;;;
;;;;   (define-pixel-picture NAME
;;;;     :nodes core::mc6847-vdg-nodes             ; the nodes' function that the kit's build wrote
;;;;     :rows sys.coco::coco-rows)                ; the lines, DEFINE-PICTURE-ROWS's
;;;;
;;;; (NAME) shows the picture as the frame -> 1, or 0 when this host does not make it: the caller shows the processor's.
;;;; Lines one after the other with the same program are one draw, whatever their registers and memory: those are read
;;;; through the line's row. A program is compiled when it is first met; its words are its key. A picture of more than
;;;; +PIXEL-DRAWS+ draws is the processor's, and so is one whose memory changed more often than there was room for; each is
;;;; said once. When the frame's hash is due (LIB:*PICTURE-HASH-DUE*) it is made of the pixels that the graphics chip wrote
;;;; (PRESENT-RASTER-HASH-RGB: the machines' own formula), not of the processor's.
;;;;
;;;; Refused, and said the first time with the name: a program that stores to a memory, or that reads a register which
;;;; nothing gives.
;;;;
;;;; A draw's block (binding 1): word 0 the first of the data's words in the upload chunk (binding 3), words 3 and 4 the
;;;; draw's size (PRESENT-RASTER-DISPATCH), word 5 its first line. The data, one for all draws: the rows; then for each memory
;;;; that has pages the bands' tables (which copy a page is, from 0) and the copies, which begin at the block's words 8 + 2 I
;;;; and 9 + 2 I; the other memories before those. A word of 8 or 16 bits is packed, the lowest first.

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-pixel-picture)))

(defconstant +pixel-programs+ 32 "the programs of one picture that are kept compiled")
(defconstant +pixel-draws+ 16 "the draws of a picture; past that the processor makes it")
(defconstant +pixel-block-bytes+ 1024 "from one draw's block to the next one's")

(declaim (type u32 *pixel-raster*)
         (type (simple-array u32 (16)) *pixel-memory-at* *pixel-band* *pixel-page*))
(defparameter *pixel-raster* 0 "0 not asked yet, 1 the host has the calls, 2 it has not")
;; of each memory of the program being made
(defvar *pixel-memory-at* (make-array 16 :element-type 'u32 :initial-element 0) "where it begins in the data, in words; of one that has pages the block's word that tells it")
(defvar *pixel-page* (make-array 16 :element-type 'u32 :initial-element 0) "a page's words, or 0: it has no pages")
(defvar *pixel-band* (make-array 16 :element-type 'u32 :initial-element 0) "the node of the first word of the line's table, when it has")

(defun pixel-data (at)
  "the node of the data's word at the node AT"
  (declare (type u32 at))
  (sxg-up (sxg-node "add" (sxg-param (sxg-const 0)) at)))

(defconstant +pixel-card+ #xFFFFFFFF "*PIXEL-PAGE* of a memory that stays on the card: *PIXEL-MEMORY-AT* is its rows' words, as a power of two")

(defun core:pixel-word (memory width place)
  (declare (type u32 memory width place))
  (when (= (aref *pixel-page* memory) +pixel-card+)
    (let ((k (aref *pixel-memory-at* memory)))
      (declare (type u32 k))
      (return-from core:pixel-word
        (sx-mem-read (sxg-node "and" place (sxg-const (- (ash 1 k) 1))) (sxg-node "shr" place (sxg-const k))))))
  (let* ((k (if (<= width 8) 2 (if (<= width 16) 1 0))) (page (aref *pixel-page* memory)) (at (aref *pixel-memory-at* memory))
         (w (if (= page 0)
                (pixel-data (sxg-node "add" (sxg-const at) (sxg-node "shr" place (sxg-const k))))
                (let ((copy (pixel-data (sxg-node "add" (aref *pixel-band* memory) (sxg-node "shr" place (sxg-const (- (integer-length page) 1)))))))
                  (declare (type u32 copy))
                  (pixel-data (sxg-node "add" (sxg-param (sxg-const (+ at 1)))
                                        (sxg-node "add" (sxg-node "mul" copy (sxg-const (ash page (- k))))
                                                  (sxg-node "shr" (sxg-node "and" place (sxg-const (- page 1))) (sxg-const k)))))))))
    (declare (type u32 k page at w))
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

(defun pixel-say (name what)
  (declare (type string name what))
  (host-write-string "present: ") (host-write-string name) (host-write-string what) (host-write-string ": the processor makes the picture") (host-newline)
  nil)

(defmacro define-pixel-picture (name &key nodes rows)
  (let* ((entry (cdr (or (assoc nodes core::*pixel-programs*) (error "define-pixel-picture ~S: no nodes ~S are loaded (XSPE_MACHINE_PIXELS)" name nodes))))
         (r (cdr (or (assoc rows lib::*picture-rows*) (error "define-pixel-picture ~S: no DEFINE-PICTURE-ROWS ~S is loaded" name rows))))
         (isa (first entry)) (registers (second entry)) (storages (third entry)) (n (length registers)) (words (getf r :words))
         (h (second (getf r :size))) (now-w (first (getf r :now))) (now-h (second (getf r :now))) (stride (getf r :stride)) (memories (getf r :memories))
         (paged (remove-if-not (lambda (m) (getf m :page)) memories)) (np (length paged)) (text (string-downcase (symbol-name name)))
         (make (intern (format nil "~A-MAKE" name))) (find-pipe (intern (format nil "~A-PIPE" name)))
         (fixed (* h stride)))          ; the data's words before the tables: the rows, then the memories without pages
    (unless (eq isa (getf r :isa)) (error "define-pixel-picture ~S: ~S are nodes of ~S, ~S has lines of ~S" name nodes isa rows (getf r :isa)))
    (destructuring-bind (*nodes* *words* *keys* *pipes* *made* *said* *of*)
        (loop for s in '("NODES" "WORDS" "KEYS" "PIPES" "MADE" "SAID" "OF") collect (intern (format nil "*~A-~A*" name s)))
      (labels ((place (v) (let ((v (if (consp v) (cons (first v) (second v)) (list v))))
                            (or (position v registers :test (lambda (a b) (and (core::same-name-p (car a) (car b)) (eql (cdr a) (cdr b)))))
                                (error "define-pixel-picture ~S: ~S reads no register ~S" name nodes v))))
               (number (m) (position (getf m :file) storages :test #'core::same-name-p))
               (page-words (m) (/ (getf m :page) (getf m :per)))
               (once (what) `(when (= ,*said* 0) (setq ,*said* 1) (pixel-say ,text ,what))))
        (when (> (count-if (lambda (m) (getf m :words)) memories) 1)
          (error "define-pixel-picture ~S: more than one memory has :WORDS" name))
        (dolist (s storages)
          (unless (find s memories :key (lambda (m) (getf m :file)) :test #'core::same-name-p)
            (error "define-pixel-picture ~S: nothing gives the memory ~S" name s)))
        ;; a memory that no instruction reads by a computed place is no memory here
        (setq memories (remove-if-not #'number memories))
        (let* ((plain (loop for m in (stable-sort (remove-if (lambda (m) (getf m :page)) memories) #'< :key (lambda (m) (if (getf m :words) 1 0)))
                            collect (prog1 (cons fixed m) (unless (getf m :words) (incf fixed (ceiling (getf m :count) (getf m :per)))))))
               (part (rest (find-if (lambda (m) (getf (cdr m) :words)) plain))))      ; the memory that the picture has a part of: the last one, as long as the part
          `(progn
             (declaim (type (simple-array u32 (,n)) ,*nodes*) (type (simple-array u32 (,words)) ,*words*)
                      (type (simple-array u64 (,+pixel-programs+)) ,*keys* ,*pipes*) (type (simple-array u64 (,+pixel-draws+)) ,*of*)
                      (type u32 ,*made* ,*said*))
             (defvar ,*nodes* (make-array ,n :element-type 'u32 :initial-element 0))
             (defvar ,*words* (make-array ,words :element-type 'u32 :initial-element 0))
             (defvar ,*keys* (make-array ,+pixel-programs+ :element-type 'u64 :initial-element 0))
             (defvar ,*pipes* (make-array ,+pixel-programs+ :element-type 'u64 :initial-element 0) "a program's pipeline, 0 when it could not be made")
             (defvar ,*of* (make-array ,+pixel-draws+ :element-type 'u64 :initial-element 0) "a draw's pipeline")
             (defparameter ,*made* 0)
             (defparameter ,*said* 0 "1: why the processor makes a picture was said")
             (defun ,make ()
               "the pipeline of the program in the words' array -> its handle, or 0 (said)"
               (sx-begin)
               (pixel-begin)
               (let* ((px (sx-gid 0)) (py (sxg-node "add" (sx-gid 1) (sxg-param (sxg-const 5)))) (row (sxg-node "mul" py (sxg-const ,stride))))
                 (declare (type u32 px py row) (ignorable row))
                 ,@(loop for (at . m) in plain collect `(setf (aref *pixel-memory-at* ,(number m)) ,at (aref *pixel-page* ,(number m)) 0))
                 ,@(loop for m in paged for i from 0 when (number m)
                         collect `(setf (aref *pixel-memory-at* ,(number m)) ,(+ 8 (* 2 i)) (aref *pixel-page* ,(number m)) ,(getf m :page)
                                        (aref *pixel-band* ,(number m))
                                        (sxg-node "add" (sxg-param (sxg-const ,(+ 8 (* 2 i))))
                                                  (sxg-node "mul" (pixel-data (sxg-node "add" row (sxg-const ,i))) (sxg-const ,(getf m :pages))))))
                 (dotimes (k ,n) (setf (aref ,*nodes* k) core:+pixel-unset+))
                 ;; the rules may do without the line's number: what depends on it may all be in the row
                 ,@(loop for (v node) in `((,(getf r :x) px) (,(getf r :y) py))
                         when (find v registers :key #'car :test #'core::same-name-p) collect `(setf (aref ,*nodes* ,(place v)) ,node))
                 ,@(loop for v in (getf r :values) for i from np
                         collect `(setf (aref ,*nodes* ,(place v)) (pixel-data (sxg-node "add" row (sxg-const ,i)))))
                 (dotimes (k ,words) (,nodes (aref ,*words* k) ,*nodes*))
                 (when (> *pixel-store-n* 0)
                   (host-write-string ,(format nil "present: ~A's program stores to a memory " text)) (host-write-udec *pixel-store-n*)
                   (host-write-string " times, a picture takes 0: the processor makes it") (host-newline)
                   (return-from ,make 0))
                 (core:pixel-given (aref ,*nodes* ,(place (getf r :colour))) ,(place (getf r :colour)))
                 (when (= *pixel-why* 5)
                   (host-write-string ,(format nil "present: ~A's program reads the register " text))
                   (host-write-string (case *pixel-unset* ,@(loop for (r) in registers for k from 0 collect `(,k ,(symbol-name r))) (t "?")))
                   (host-write-string ", which nothing gives: the processor makes the picture") (host-newline)
                   (return-from ,make 0))
                 (when (/= *pixel-why* 0)
                   (host-write-string ,(format nil "present: ~A's program is no graph, reason " text)) (host-write-udec *pixel-why*) (host-newline)
                   (return-from ,make 0))
                 (let ((c (aref ,*nodes* ,(place (getf r :colour))))
                       (merge (sx-when-begin (sx (and (< px (param 3)) (< (sx-gid 1) (param 4)))))))
                   (declare (type u32 c merge))
                   (sx-out-write px py (sx (logand (ash c -16) 255)) (sx (logand (ash c -8) 255)) (sx (logand c 255)))
                   (sx-when-end merge)))
               (sx-end)
               (let ((h (present-raster-module-pipeline)))
                 (declare (type u64 h))
                 (when (= h 0) (host-write-string ,(format nil "present: ~A's program was not compiled" text)) (host-newline))
                 h))
             (defun ,find-pipe (d)
               "draw D's pipeline -> its handle, or 0"
               (declare (type u32 d))
               (let ((key #xCBF29CE484222325) (slot ,+pixel-programs+))
                 (declare (type u64 key) (type u32 slot))
                 (dotimes (k ,words)
                   (let ((v (aref ,(getf r :program) (+ (* d ,words) k))))
                     (declare (type u32 v))
                     (setf (aref ,*words* k) v)
                     (setq key (wrap 64 (* (logxor key v) #x100000001B3)))))
                 (dotimes (k ,*made*) (when (= (aref ,*keys* k) key) (setq slot k)))
                 (when (= slot ,+pixel-programs+)
                   (when (= ,*made* ,+pixel-programs+)
                     ,(once (format nil " has more than ~D programs" +pixel-programs+))
                     (return-from ,find-pipe 0))
                   (setq slot ,*made*)
                   (setf (aref ,*keys* slot) key (aref ,*pipes* slot) (,make))
                   (setq ,*made* (+ ,*made* 1)))
                 (aref ,*pipes* slot)))
             (defun ,name ()
               ,(format nil "the picture of ~(~A~) by the graphics chip, as the frame -> 1, or 0 when it was not made" isa)
               (when (or (= (pr-open *present*) 0) (not (pixel-raster-open)) (= ,(getf r :draws) 0) (/= ,(getf r :next) ,now-h)) (return-from ,name 0))
               (let ((draws ,(getf r :draws)) (words ,fixed) (at 0) (data 0) (base 0) (image 0)
                     (given ,(if part (lib::rows-words rows part (getf r :more)) 0)) (part 0))
                 (declare (type u32 draws words at data base image given part) (ignorable given))
                 (setq part ,(if part `(ceiling given ,(getf part :per)) 0))
                 (setq words (+ words part))
                 (when (> draws ,+pixel-draws+)
                   ,(once (format nil " asks for more than ~D draws of one picture" +pixel-draws+))
                   (return-from ,name 0))
                 (when (/= ,(getf r :partly) 0)
                   ,(once " changed its memory more often than there is room for")
                   (return-from ,name 0))
                 (dotimes (d draws)
                   (setf (aref ,*of* d) (,find-pipe d))
                   (when (= (aref ,*of* d) 0) (return-from ,name 0)))
                 ,@(loop for m in paged
                         collect `(setq words (+ words (* (+ ,(getf m :bands) 1) ,(getf m :pages)) (* ,(getf m :used) ,(page-words m)))))
                 (setq image (present-raster-output ,now-w ,now-h)
                       at (if (= image 0) #xFFFFFFFF (present-raster-block-data (+ (* (- draws 1) ,+pixel-block-bytes+) (* 4 words)))))
                 (when (= at #xFFFFFFFF) (return-from ,name 0))
                 ;; the first draw's block is before the data's own place, the others at its start
                 (setq base (+ at (* draws ,+pixel-block-bytes+)) data (+ (present-raster-data-word at) (* (- draws 1) ,(floor +pixel-block-bytes+ 4))))
                 (dotimes (i (* ,now-h ,stride)) (present-raster-put32 (+ base (* 4 i)) (aref ,(getf r :rows) i)))
                 ,@(loop for (from . m) in plain
                         collect `(dotimes (j ,(if (getf m :words) 'part (ceiling (getf m :count) (getf m :per))))
                                    (let ((v 0))
                                      (declare (type u32 v))
                                      (dotimes (b ,(getf m :per))
                                        (let ((,(getf m :var) (+ (* ,(getf m :per) j) b)))
                                          (declare (type u32 ,(getf m :var)))
                                          (setq v (logior v (wrap 32 (ash (logand ,(if (and (getf m :words) (> (getf m :per) 1)) `(if (< ,(getf m :var) given) ,(getf m :form) 0) (getf m :form)) ,(- (ash 1 (getf m :width)) 1)) (* ,(floor 32 (getf m :per)) b)))))))
                                      (present-raster-put32 (+ base (* 4 (+ ,from j))) v))))
                 (setq words (+ ,fixed part))
                 ,@(loop for m in paged for i from 0
                         collect `(let ((table words) (n (* (+ ,(getf m :bands) 1) ,(getf m :pages))) (copies 0))
                                    (declare (type u32 table n copies))
                                    (dotimes (j n)
                                      (let ((c (aref ,(getf m :table) j)))
                                        (declare (type u32 c))
                                        (present-raster-put32 (+ base (* 4 (+ table j))) (if (= c 0) 0 (- c 1)))))
                                    (setq copies (+ table n))
                                    (dotimes (j (* ,(getf m :used) ,(page-words m)))
                                      (present-raster-put32 (+ base (* 4 (+ copies j))) (aref ,(getf m :pool) j)))
                                    (setq words (+ copies (* ,(getf m :used) ,(page-words m))))
                                    (dotimes (d draws)
                                      (present-raster-put32 (+ at (* d ,+pixel-block-bytes+) ,(* 4 (+ 8 (* 2 i)))) table)
                                      (present-raster-put32 (+ at (* d ,+pixel-block-bytes+) ,(* 4 (+ 9 (* 2 i)))) copies))))
                 (dotimes (d draws)
                   (let* ((block (+ at (* d ,+pixel-block-bytes+))) (first (aref ,(getf r :first) d)))
                     (declare (type u32 block first))
                     (present-raster-put32 block data)
                     (present-raster-put32 (+ block 20) first)
                     (present-raster-dispatch (aref ,*of* d) block ,now-w (- (aref ,(getf r :first) (+ d 1)) first))))
                 (pixel-picture-show image ,now-w ,now-h)
                 1))))))))
