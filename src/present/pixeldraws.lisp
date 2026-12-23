;;;; pixeldraws.lisp - a machine's primitives drawn by the graphics chip from the machine's own rules, into a memory that they also read.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For the machines that draw primitives one after the other into a memory which stays on the card (the PS1). A machine
;;;; whose picture is a program a pixel, out of memory that the processor sends each frame, takes DEFINE-PIXEL-PICTURE.
;;;;
;;;; The machine describes a primitive in programs of instructions, one for each rate (src/isa/psxgpu/prim.lisp is the
;;;; example): once for it and once for each of its rows, which run on the processor, and once for each pixel
;;;; (src/core/grvpixel.lisp), which runs here over the box of the pixels that the rows cover:
;;;;
;;;;   (define-pixel-draws (NAME (s prim) command) ; the forms below know the machine's state, of this type, and what the caller
;;;;                                               ; gives by these names
;;;;     :nodes core::psxgpu-px-nodes              ; the nodes' function that the kit's build wrote
;;;;     :words (13 k WORD) :steps STEPS           ; a primitive's program: at most so many instructions, number K, how many
;;;;     :primitive (x0 (at 0) ...)                ; registers with one value for all its pixels
;;;;     :rows (first past) :row (y FORM ...)      ; registers with a value for each row. FORM ... makes row Y's; the first two
;;;;                                               ; are the first covered pixel and the one past the last
;;;;     :reach px-reach                           ; what its instructions can read of the memory that it draws into (DEFINE-PIXEL-REACH)
;;;;     :start ((keep 1))                         ; what a pixel begins with
;;;;     :x x :y y                                 ; its place
;;;;     :memories ((vram :card 1024)              ; in the card's memory, rows of 1024 words (PRESENT-RASTER-MEMORY)
;;;;                (clut :table 256 i FORM)))     ; words that the processor gives with each primitive
;;;;
;;;; (NAME s command from to) draws the primitive
;;;; that S holds, its rows FROM to before TO -> 1, or 0 where it covers no pixel, or 2 where this host does not draw it: the
;;;; caller then sends what the processor drew. It is 2 as well where the box meets what the primitive can read (:REACH): there
;;;; a pixel may read what another one has just stored, and only one after the other they come out as the machine's.
;;;; *NAME-MET* counts those.
;;;;
;;;; A program is known by its instructions, not by their fields: those are parameters, as the registers are. So a colour or a
;;;; texture's page is no new pipeline. For the one who writes the rules: what changes from primitive to primitive is a field
;;;; and never an instruction that comes or stays away, since a host keeps 64 programs, and an Intel one 16. The PS1's rules
;;;; asked for 187 while a switch was an instruction, and for 33 since it is a field.
;;;;
;;;; A primitive's block: words 3 and 4 the box's size (PRESENT-RASTER-DISPATCH), 5 and 6 its place, from 8 the registers, then
;;;; two words an instruction. The data behind it: the tables, then the rows.

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-pixel-draws)))

(defconstant +pixel-kinds+ 256 "the programs of one machine's primitives that are kept compiled")

(defmacro define-pixel-draws ((name (state type) command) &key nodes words steps primitive rows row reach start x y memories)
  (let* ((entry (cdr (or (assoc nodes core::*pixel-programs*) (error "define-pixel-draws ~S: no nodes ~S are loaded (XSPE_MACHINE_PIXELS)" name nodes))))
         (isa (first entry)) (registers (second entry)) (storages (third entry)) (n (length registers)) (key (isa-state (find-isa isa)))
         (bits (isa-word-bits (find-isa isa))) (parts (ceiling bits 32)) (most (first words)) (text (string-downcase (symbol-name name)))
         (at-words (+ 8 (length primitive))) (nr (length rows)) (make (intern (format nil "~A-MAKE" name))) (find-pipe (intern (format nil "~A-PIPE" name)))
         (kind (intern (format nil "~A-KIND" nodes) (symbol-package nodes)))
         (tables (loop with from = 0 for m in memories when (eq (second m) :table)
                       collect (let ((per (floor 32 (max 8 (core::rf-width (core::regs-file key (first m)))))))
                                 (prog1 (list from per m) (incf from (ceiling (third m) per))))))
         (table-words (loop for (nil per m) in tables sum (ceiling (third m) per))))
    (when (> (+ at-words (* parts most)) 256) (error "define-pixel-draws ~S: ~D words of registers and program, a block has 256" name (+ at-words (* parts most))))
    (destructuring-bind (*nodes* *words* *kinds* *keys* *pipes* *made* *said* *rows* *met*)
        (loop for s in '("NODES" "WORDS" "KINDS" "KEYS" "PIPES" "MADE" "SAID" "ROWS" "MET") collect (intern (format nil "*~A-~A*" name s)))
      (labels ((place (v) (let ((v (if (consp v) (cons (first v) (second v)) (list v))))
                            (position v registers :test (lambda (a b) (and (core::same-name-p (car a) (car b)) (eql (cdr a) (cdr b)))))))
               ;; a register that no pixel's instruction reads is not given
               (give (v node) (when (place v) `((setf (aref ,*nodes* ,(place v)) ,node))))
               (value (v) (let ((slot (core::rf-slot (core::regs-file key (if (consp v) (first v) v))))) (if (consp v) `(aref (,slot ,state) ,(second v)) `(,slot ,state))))
               (number (m) (or (position m storages :test #'core::same-name-p)
                               (error "define-pixel-draws ~S: no instruction reads a memory ~S (a view has its storage's name here): ~S" name m storages)))
               (once (what) `(when (= ,*said* 0) (setq ,*said* 1) (pixel-say ,text ,what))))
        `(progn
           (declaim (type (simple-array u32 (,n)) ,*nodes*) (type (simple-array u64 (,most)) ,*words*) (type (simple-array u32 (,most)) ,*kinds*)
                    (type (simple-array u64 (,+pixel-kinds+)) ,*keys* ,*pipes*) (type u32 ,*made* ,*said*) (type (simple-array u32 (,(* 1024 nr))) ,*rows*))
           (defvar ,*nodes* (make-array ,n :element-type 'u32 :initial-element 0))
           (defvar ,*words* (make-array ,most :element-type 'u64 :initial-element 0))
           (defvar ,*kinds* (make-array ,most :element-type 'u32 :initial-element 0))
           (defvar ,*keys* (make-array ,+pixel-kinds+ :element-type 'u64 :initial-element 0))
           (defvar ,*pipes* (make-array ,+pixel-kinds+ :element-type 'u64 :initial-element 0) "a program's pipeline, 0 when it could not be made")
           (defvar ,*rows* (make-array ,(* 1024 nr) :element-type 'u32 :initial-element 0))
           (defparameter ,*made* 0)
           (declaim (type u64 ,*met*))
           (defparameter ,*met* 0 "the primitives left to the processor because they meet what they read")
           (defparameter ,*said* 0 "1: why a primitive was left to the processor was said")
           (defun ,make (steps)
             "the pipeline of the STEPS instructions in the words' array -> its handle, or 0 (said)"
             (declare (type u32 steps))
             (sx-begin)
             (pixel-begin)
             (let* ((gx (sx-gid 0)) (gy (sx-gid 1)) (row (sxg-node "add" (sxg-const ,table-words) (sxg-node "mul" gy (sxg-const ,nr)))))
               (declare (type u32 gx gy row) (ignorable row))
               ,@(loop for (m kind . more) in memories
                       collect (if (eq kind :card)
                                   `(setf (aref *pixel-page* ,(number m)) +pixel-card+ (aref *pixel-memory-at* ,(number m)) ,(1- (integer-length (first more))))
                                   `(setf (aref *pixel-page* ,(number m)) 0 (aref *pixel-memory-at* ,(number m)) ,(first (find m tables :key (lambda (x) (first (third x))))))))
               (dotimes (k ,n) (setf (aref ,*nodes* k) core:+pixel-unset+))
               ,@(give x '(sxg-node "add" gx (sxg-param (sxg-const 5))))
               ,@(give y '(sxg-node "add" gy (sxg-param (sxg-const 6))))
               ,@(loop for v in primitive for i from 8 append (give v `(sxg-param (sxg-const ,i))))
               ,@(loop for v in rows for i from 0 append (give v `(pixel-data (sxg-node "add" row (sxg-const ,i)))))
               ,@(loop for (v form) in start append (give v `(sxg-const ,form)))
               (setq core:*pixel-word-n* ,parts)
               (dotimes (k steps)
                 ,@(loop for p below parts collect `(setf (aref core:*pixel-word-nodes* ,p) (sxg-param (sxg-const (+ ,(+ at-words p) (* ,parts k))))))
                 (,nodes (ldb (byte ,bits 0) (aref ,*words* k)) ,*nodes*))
               (setq core:*pixel-word-n* 0)
               (when (/= *pixel-why* 0)
                 (host-write-string ,(format nil "present: ~A's program is no graph, reason " text)) (host-write-udec *pixel-why*) (host-newline)
                 (return-from ,make 0))
               (let ((inside (sx (and (< gx (param 3)) (< gy (param 4))))))
                 (declare (type u32 inside))
                 (dotimes (i *pixel-store-n*)
                   ,@(let ((cards (loop for (m kind . more) in memories when (eq kind :card) collect (list (number m) (1- (integer-length (first more)))))))
                       `((let ((shift (case (aref *pixel-store-storage* i) ,@cards (t 0))))
                           (declare (type u32 shift))
                           (when (= shift 0)
                             (host-write-string ,(format nil "present: ~A's program stores to a memory that is not the card's" text)) (host-newline)
                             (return-from ,make 0))
                           (let* ((at (aref *pixel-store-place* i))
                                  (merge (sx-when-begin (sxg-node "band" inside (sxg-node "ne" (aref *pixel-store-when* i) (sxg-const 0))))))
                             (declare (type u32 at merge))
                             (sx-mem-write (sxg-node "and" at (sxg-const (- (ash 1 shift) 1))) (sxg-node "shr" at (sxg-const shift)) (aref *pixel-store-value* i))
                             (sx-when-end merge))))))))
             (sx-end)
             (let ((h (present-raster-module-pipeline)))
               (declare (type u64 h))
               (when (= h 0) (host-write-string ,(format nil "present: ~A's program was not compiled" text)) (host-newline))
               h))
           (defun ,find-pipe (steps)
             "the pipeline of the STEPS instructions in the words' array -> its handle, or 0"
             (declare (type u32 steps))
             (let ((key (logxor #xCBF29CE484222325 steps)) (slot ,+pixel-kinds+))
               (declare (type u64 key) (type u32 slot))
               (dotimes (k steps)
                 (setq key (wrap 64 (* (logxor key (wrap 32 (,kind (ldb (byte ,bits 0) (aref ,*words* k))))) #x100000001B3))))
               (dotimes (k ,*made*) (when (= (aref ,*keys* k) key) (setq slot k) (return)))
               (when (= slot ,+pixel-kinds+)
                 (when (= ,*made* ,+pixel-kinds+)
                   ,(once (format nil " has more than ~D programs" +pixel-kinds+))
                   (return-from ,find-pipe 0))
                 (setq slot ,*made*)
                 (setf (aref ,*keys* slot) key (aref ,*pipes* slot) (,make steps))
                 (setq ,*made* (+ ,*made* 1)))
               (aref ,*pipes* slot)))
           (defun ,name (,state ,command from to)
             ,(format nil "the primitive of ~(~A~) that S holds, its rows FROM to before TO, by the graphics chip" isa)
             (declare (type ,type ,state) (type u32 ,command) (type s32 from to) (ignorable ,command))
             (let ((x0 2147483647) (x1 -2147483648) (y0 to) (y1 from) (steps ,steps) (pipe 0) (at 0) (base 0))
               (declare (type s32 x0 x1 y0 y1) (type u32 steps at base) (type u64 pipe))
               (when (> (- to from) 1024) (return-from ,name 2))
               ;; the box is that of the covered pixels
               (loop for ,(first row) from from below to do
                 ,@(rest row)
                 (let ((a (sext 32 ,(value (first rows)))) (b (sext 32 ,(value (second rows)))) (i (* ,nr (- ,(first row) from))))
                   (declare (type s32 a b) (type u32 i))
                   (when (< a b) (setq x0 (min x0 a) x1 (max x1 b) y0 (min y0 ,(first row)) y1 (max y1 (+ ,(first row) 1))))
                   (setf ,@(loop for v in rows for j from 0 append `((aref ,*rows* (+ i ,j)) ,(value v))))))
               (when (>= x0 x1) (return-from ,name 0))
               (dotimes (,(second words) steps) (setf (aref ,*words* ,(second words)) ,(third words)))
               ,@(when reach
                   `((dotimes (k steps)
                       (when (= (,reach (ldb (byte ,bits 0) (aref ,*words* k)) x0 y0 x1 y1) 1)
                         (setq ,*met* (wrap 64 (+ ,*met* 1)))
                         (return-from ,name 2)))))
               (setq pipe (,find-pipe steps))
               (when (= pipe 0) (return-from ,name 2))
               (setq at (present-raster-block-data (* 4 (+ ,table-words (* ,nr (- y1 y0))))))
               (when (= at #xFFFFFFFF) (return-from ,name 2))
               (setq base (+ at 1024))
               (present-raster-put32 at (present-raster-data-word at))
               (present-raster-put32 (+ at 20) (wrap 32 x0)) (present-raster-put32 (+ at 24) (wrap 32 y0))
               ,@(loop for v in primitive for i from 8 when (place v) collect `(present-raster-put32 (+ at ,(* 4 i)) ,(value v)))
               (dotimes (k steps)
                 ,@(loop for p below parts collect `(present-raster-put32 (+ at (* 4 (+ ,(+ at-words p) (* ,parts k)))) (ldb (byte 32 ,(* 32 p)) (aref ,*words* k)))))
               ,@(loop for (start per m) in tables
                       collect (let ((count (third m)) (var (fourth m)) (form (fifth m)))
                                 `(dotimes (j ,(ceiling count per))
                                    (present-raster-put32 (+ base (* 4 (+ ,start j)))
                                                          (logior ,@(loop for b below per collect `(let ((,var (+ (* ,per j) ,b))) (declare (type u32 ,var)) (wrap 32 (ash (the u32 ,form) ,(* b (floor 32 per)))))))))))
               (dotimes (j (* ,nr (- y1 y0)))
                 (present-raster-put32 (+ base (* 4 (+ ,table-words j))) (aref ,*rows* (+ (* ,nr (- y0 from)) j))))
               (present-raster-dispatch pipe at (- x1 x0) (- y1 y0))
               1)))))))
