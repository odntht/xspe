;;;; picrows.lisp - a picture as its machine's beam saw it: a row of registers for each line, and what each line read of a memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine's program may change the picture's registers, its mode or its memory while the beam goes down. Who makes the
;;;; picture afterwards, the processor or a graphics chip, needs each line as it was. This keeps it, and makes the
;;;; processor's picture from it; PRESENT:DEFINE-PIXEL-PICTURE (:rows NAME) makes a graphics chip's from the same.
;;;;
;;;;   (define-picture-rows NAME
;;;;     :isa isa.mc6847:vdg :step isa.mc6847:vdg-step :state (isa.mc6847:make-vdg)     ; a pixel as instructions
;;;;     :size (256 192)                            ; pixels a line and lines; the most there are, when :NOW (W H) are forms
;;;;                                                ; of the picture's size, read as its line 0 begins
;;;;     :x isa.mc6847::x :y isa.mc6847::y :colour isa.mc6847::rgb
;;;;     :program (4 k WORD)                       ; a line's program: so many instructions, number K the form WORD
;;;;     :values ((isa.mc6847::base FORM) ...)     ; a line's registers; one of a file of several is (file number)
;;;;     :memories ((isa.mc6847::memory 65536 i FORM :page 512 :marks ARRAY :seen (p FORM))
;;;;                (isa.mc6847::palette 16 i FORM)))
;;;;
;;;;   (NAME-line y)      line Y begins: its program, its row, and what it can see of the memories that have pages. Line 0
;;;;                      begins a picture; the lines come in their order
;;;;   (NAME-pixel x y)   the processor's picture, #xRRGGBB: the first one that is asked for makes all lines so far
;;;;   (NAME-finish)      the same without a pixel
;;;;
;;;; In the words of the DS's src/sys/nds/bands.lisp:
;;;;
;;;;   a row     the registers of a line. They are values: a line with others is no other draw
;;;;   a band    lines that see the same words of a memory. A page that was written since a line above saw it is copied once
;;;;             more, and the line's band has the new copy in its table. So a pixel reads through its line's table, and a
;;;;             memory that changes is no other draw either. Each memory has bands and marks of its own
;;;;   a draw    lines one after the other that have the same program: what one pipeline draws at once
;;;;
;;;; MARKS is an array of a byte a page. The machine's writer sets it (MARK-PICTURE-PAGE); a line that sees the page takes the
;;;; mark away. A mark on a page that no line sees waits. SEEN says of page P whether the line that begins can read it, every
;;;; one when it is left out; too many cost a copy, one too few is a wrong picture. A memory with :PAGE and no :MARKS is kept
;;;; as the first line that sees a page finds it, and once more when the room was full. One without :PAGE is never changed
;;;; while a picture is on its way: it is read when the picture is made; :WORDS is how many of its words the picture has then,
;;;; when they are fewer, and no pixel may read past them.
;;;;
;;;; There is room for twice the pages of a memory (:copies). When it is full, the processor makes the lines so far, and the
;;;; room is free again: such a picture is right, but no graphics chip makes it (*NAME-PARTLY*).

(in-package :lib)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(define-picture-rows mark-picture-page next-picture-row))

  (defvar *picture-rows* nil "((name . DEFINE-PICTURE-ROWS's arguments and names) ...), for PRESENT:DEFINE-PIXEL-PICTURE")

  (defun rows-memory-wrong (name key m)
    "what is wrong with M of :MEMORIES, or nil"
    (destructuring-bind (file count var form &key page marks seen copies words) m
      (declare (ignore var form marks seen))
      (let* ((all (core::rf-count (core::regs-file key file))) (width (core::rf-width (core::regs-file key file))))
        (flet ((say (fmt &rest args) (format nil "define-picture-rows ~A: the memory ~A ~?" name (symbol-name file) fmt args)))
          (cond ((/= count all) (say "has ~D words, ~D are given" all count))
                ((and page words) (say "has pages, and what the picture has of it is their matter: no :WORDS"))
                ((null page) nil)
                ((not (and (= (logcount page) 1) (= (mod count page) 0) (<= (if (<= width 8) 4 (if (<= width 16) 2 1)) page) (<= (/ count page) 4096)))
                 (say "has pages of ~D words; a power of two is taken, at least a packed word's and at most 4096 pages of ~D words" page count))
                ((and copies (< copies (/ count page))) (say "has room for ~D copies, and a line may see its ~D pages" copies (/ count page))))))))

  (defun rows-words (name m said)
    "the form of how many words of M, a memory without pages, the picture NAME has"
    (if (getf m :words)
        `(rows-given ,(format nil "~(~A~)'s memory ~A" name (symbol-name (getf m :file))) ,(getf m :count) ,(getf m :words) ,said)
        (getf m :count)))

  (defun rows-memory (name key m)
    "M of :MEMORIES -> a plist: its file, words, form, and for one that has pages their size, the elements of a packed word,
     how many there are, and the room"
    (let ((wrong (rows-memory-wrong name key m))) (when wrong (error "~A" wrong)))
    (destructuring-bind (file count var form &key page marks seen copies words) m
      (let ((width (core::rf-width (core::regs-file key file))))
        (append (list :file file :count count :var var :form form :width width :per (if (<= width 8) 4 (if (<= width 16) 2 1)))
                (when words (list :words words))
                (when page
                  (list :page page :pages (/ count page) :marks marks :seen (or seen '(p t)) :copies (or copies (* 2 (/ count page))))))))))

(defun rows-more (what most given)
  (declare (type string what) (type u32 most given))
  (host-write-string "picture rows: ") (host-write-string what) (host-write-string " has room for ") (host-write-udec most)
  (host-write-string " and is given ") (host-write-udec given) (host-write-string ": the rest is not seen") (host-newline)
  nil)

(defmacro rows-given (what most given said)
  "GIVEN, or MOST when it is more: said once"
  `(let ((n ,given))
     (declare (type u32 n))
     (when (> n ,most)
       (when (= ,said 0) (setq ,said 1) (rows-more ,what ,most n))
       (setq n ,most))
     n))

(defun rows-wide (what most given)
  (declare (type string what) (type u32 most given))
  (host-write-string "picture rows: ") (host-write-string what) (host-write-string " holds ") (host-write-hex most 8)
  (host-write-string " at most and is given ") (host-write-hex given 8) (host-write-string ": its low bits are taken") (host-newline)
  nil)

(defun rows-late (what y next)
  (declare (type string what) (type u32 y next))
  (host-write-string "picture rows: ") (host-write-string what) (host-write-string " is given line ") (host-write-udec y)
  (host-write-string " where line ") (host-write-udec next) (host-write-string " comes next: the picture stays as it is from there on") (host-newline)
  nil)

(defmacro mark-picture-page (marks page place)
  "the word at PLACE of a memory of pages of PAGE words is written"
  `(setf (aref ,marks (ash (the u32 ,place) ,(- (1- (integer-length page))))) 1))

(defmacro next-picture-row (address count lines bytes)
  "a line more was drawn: where the next one's bytes begin, the same ADDRESS for LINES lines, then BYTES on; COUNT the lines so far"
  `(progn (setq ,count (+ ,count 1))
          (when (>= ,count ,lines) (setq ,count 0 ,address (wrap 16 (+ ,address ,bytes))))
          nil))

(defmacro define-picture-rows (name &key isa step state size now x y colour program values memories)
  (let* ((key (isa-state (find-isa isa))) (w (eval (first size))) (h (eval (second size))) (nw (first program))
         (mems (loop for m in memories for i from 0 collect (append (rows-memory name key m) (list :number i))))
         (paged (remove-if-not (lambda (m) (getf m :page)) mems)) (np (length paged)) (stride (+ np (length values))))
    (labels ((sym (fmt &rest args) (intern (string-upcase (apply #'format nil fmt name args))))
             (global (fmt &rest args) (intern (string-upcase (apply #'format nil (concatenate 'string "*~A-" fmt "*") name args))))
             (slot (r) (core::rf-slot (core::regs-file key r)))
             (put (r v) (if (consp r) `(setf (aref (,(slot (first r)) s) ,(second r)) ,v) `(setf (,(slot r) s) ,v)))
             (most (m) (- (ash 1 (getf m :width)) 1))
             (of (m what) (global "~A~D" what (getf m :number))))
      (let ((*state* (global "state")) (*rows* (global "rows")) (*draw* (global "draw")) (*first* (global "first")) (*draws* (global "draws"))
            (*words* (global "words")) (*next* (global "next")) (*from* (global "from")) (*partly* (global "partly")) (*picture* (global "picture")) (*said* (global "said")) (*late* (global "late"))
            (*more* (global "more")) (*wide* (if now (global "wide") w)) (*high* (if now (global "high") h))
            (make-lines (sym "~A-make-lines")) (line (sym "~A-line")) (keep (sym "~A-keep")) (restart (sym "~A-restart")))
        `(progn
           (eval-when (:compile-toplevel :load-toplevel :execute)
             (setq *picture-rows*
                   (cons '(,name :isa ,isa :size (,w ,h) :now (,*wide* ,*high*) :more ,*more* :x ,x :y ,y :colour ,colour :words ,nw :values ,(mapcar #'first values)
                                 :memories ,(loop for m in mems
                                                  collect (append (when (getf m :page) (list :table (of m "table") :used (of m "used") :pool (of m "pool")
                                                                                             :bands (of m "bands")))
                                                                  m))
                                 :stride ,stride :rows ,*rows* :draw ,*draw* :first ,*first* :draws ,*draws* :program ,*words* :next ,*next* :partly ,*partly*)
                         (remove ',name *picture-rows* :key #'first))))
           (declaim (type (simple-array u32 (,(* h (max stride 1)))) ,*rows*) (type (simple-array u32 (,h)) ,*draw*)
                    (type (simple-array u32 (,(+ h 1))) ,*first*) (type (simple-array u32 (,(* h nw))) ,*words*)
                    (type (simple-array u32 (,(* w h))) ,*picture*) (type u32 ,*draws* ,*next* ,*from* ,*partly* ,*said* ,*late* ,*more* ,@(when now (list *wide* *high*)))
                    (type ,key ,*state*)
                    ,@(loop for m in paged
                            append `((type (simple-array (unsigned-byte 16) (,(* h (getf m :pages)))) ,(of m "table"))
                                     (type (simple-array u32 (,(* (getf m :copies) (/ (getf m :page) (getf m :per))))) ,(of m "pool"))
                                     (type u32 ,(of m "bands") ,(of m "used")))))
           (defvar ,*state* ,state)
           (defvar ,*rows* (make-array ,(* h (max stride 1)) :element-type 'u32 :initial-element 0))     ; line: its bands, its registers
           (defvar ,*draw* (make-array ,h :element-type 'u32 :initial-element 0))            ; line: its draw
           (defvar ,*first* (make-array ,(+ h 1) :element-type 'u32 :initial-element 0))     ; draw: its first line
           (defvar ,*words* (make-array ,(* h nw) :element-type 'u32 :initial-element 0))    ; draw: its program
           (defvar ,*picture* (make-array ,(* w h) :element-type 'u32 :initial-element 0))
           (defparameter ,*draws* 0) (defparameter ,*next* 0)
           (defparameter ,*from* 0 "the first line that the processor has not made")
           (defparameter ,*partly* 0 "1: it has made some, and what they saw is gone")
           (defparameter ,*said* 0 "1: something was too wide, and it was said")
           (defparameter ,*late* 0 "1: a line came out of its order, and it was said")
           (defparameter ,*more* 0 "1: more was given than there is room for, and it was said")
           ,@(when now `((defparameter ,*wide* 0 "the picture's pixels a line") (defparameter ,*high* 0 "and its lines")))
           ,@(loop for m in paged
                   append `((defvar ,(of m "table") (make-array ,(* h (getf m :pages)) :element-type '(unsigned-byte 16) :initial-element 0)) ; band, page: 0 or its copy and 1
                            (defvar ,(of m "pool") (make-array ,(* (getf m :copies) (/ (getf m :page) (getf m :per))) :element-type 'u32 :initial-element 0))
                            (defparameter ,(of m "bands") 0) (defparameter ,(of m "used") 0)))
           ;; made anew with each picture: no part of a state
           (define-run-variables ,*state* ,*rows* ,*draw* ,*first* ,*words* ,*picture* ,*draws* ,*next* ,*from* ,*partly* ,*said* ,*late* ,*more* ,@(when now (list *wide* *high*))
             ,@(loop for m in paged append (list (of m "table") (of m "pool") (of m "bands") (of m "used"))))

           (defun ,make-lines (a b)
             "the processor makes the lines from A to before B"
             (declare (type u32 a b))
             (let ((s ,*state*))
               ,@(loop for m in mems unless (getf m :page)
                       collect `(dotimes (,(getf m :var) ,(rows-words name m *more*)) (setf (aref (,(slot (getf m :file)) s) ,(getf m :var)) ,(getf m :form))))
               (loop for y from a below b do
                 (let ((r (* y ,stride)) (d (* (aref ,*draw* y) ,nw)))
                   (declare (type u32 r d) (ignorable r))
                   ,@(loop for m in paged for i from 0
                           collect
                           `(let ((t1 (* (aref ,*rows* (+ r ,i)) ,(getf m :pages))) (t0 (if (= y a) #xFFFFFFFF (* (aref ,*rows* (+ (- r ,stride) ,i)) ,(getf m :pages)))))
                              (declare (type u32 t0 t1))
                              (unless (= t0 t1)
                                (dotimes (p ,(getf m :pages))
                                  (let ((c (aref ,(of m "table") (+ t1 p))))
                                    (declare (type u32 c))
                                    (unless (or (= c 0) (and (/= t0 #xFFFFFFFF) (= c (aref ,(of m "table") (+ t0 p)))))
                                      (dotimes (j ,(/ (getf m :page) (getf m :per)))
                                        (let ((v (aref ,(of m "pool") (+ (* (- c 1) ,(/ (getf m :page) (getf m :per))) j))) (at (+ (* p ,(getf m :page)) (* j ,(getf m :per)))))
                                          (declare (type u32 v at))
                                          ,@(loop for e below (getf m :per)
                                                  collect `(setf (aref (,(slot (getf m :file)) s) (+ at ,e))
                                                                 (logand (ash v ,(- (* e (floor 32 (getf m :per))))) ,(- (ash 1 (getf m :width)) 1))))))))))))
                   ,@(loop for (r) in values for i from np collect (put r `(aref ,*rows* (+ r ,i))))
                   ,(put y 'y)
                   (dotimes (x ,*wide*)
                     ,(put x 'x)
                     (dotimes (k ,nw) (,step s (aref ,*words* (+ d k))))
                     (setf (aref ,*picture* (+ (* y ,*wide*) x)) (,(slot colour) s))))))
             nil)

           (defun ,restart ()
             "the room for the memories' copies is free, and no line has seen a page"
             ,@(loop for m in paged
                     append `((setq ,(of m "bands") 0 ,(of m "used") 0)
                              (dotimes (p ,(getf m :pages)) (setf (aref ,(of m "table") p) 0))))
             nil)

           (defun ,keep (y)
             "line Y's bands into its row -> 1, or 0 when there is no room for what it sees"
             (declare (type u32 y) (ignorable y))
             ,@(loop for m in paged for i from 0
                     collect
                     `(let ((table (* ,(of m "bands") ,(getf m :pages))) (fresh 0))
                        (declare (type u32 table fresh))
                        (dotimes (,(first (getf m :seen)) ,(getf m :pages))
                          (let ((p ,(first (getf m :seen))))
                            (declare (type u32 p))
                            (when (and (or (= (aref ,(of m "table") (+ table p)) 0) ,@(when (getf m :marks) `((/= (aref ,(getf m :marks) p) 0)))) ,(second (getf m :seen)))
                              (when (= ,(of m "used") ,(getf m :copies)) (return-from ,keep 0))
                              ;; a line above has seen this page as it was: the band ends there
                              (when (and (= fresh 0) (/= (aref ,(of m "table") (+ table p)) 0))
                                (dotimes (q ,(getf m :pages))
                                  (setf (aref ,(of m "table") (+ table ,(getf m :pages) q)) (aref ,(of m "table") (+ table q))))
                                (setq ,(of m "bands") (+ ,(of m "bands") 1) table (+ table ,(getf m :pages)) fresh 1))
                              (let ((c ,(of m "used")))
                                (declare (type u32 c))
                                (let ((all 0))
                                  (declare (type u32 all))
                                  (dotimes (j ,(/ (getf m :page) (getf m :per)))
                                    (let ((v 0) (at (+ (* p ,(getf m :page)) (* j ,(getf m :per)))))
                                      (declare (type u32 v at))
                                      ,@(loop for e below (getf m :per)
                                              collect `(let* ((,(getf m :var) (+ at ,e)) (word ,(getf m :form)))
                                                         (declare (type u32 ,(getf m :var) word))
                                                         (setq all (max all word)
                                                               v (logior v (wrap 32 (ash (logand word ,(most m)) ,(* e (floor 32 (getf m :per)))))))))
                                      (setf (aref ,(of m "pool") (+ (* c ,(/ (getf m :page) (getf m :per))) j)) v)))
                                  (when (and (> all ,(most m)) (= ,*said* 0))
                                    (setq ,*said* 1)
                                    (rows-wide ,(format nil "~(~A~)'s memory ~A" name (symbol-name (getf m :file))) ,(most m) all)))
                                (setf (aref ,(of m "table") (+ table p)) (+ c 1) ,@(when (getf m :marks) `((aref ,(getf m :marks) p) 0)))
                                (setq ,(of m "used") (+ c 1))))))
                        (setf (aref ,*rows* (+ (* y ,stride) ,i)) ,(of m "bands"))))
             1)

           (defun ,line (y)
             ,(format nil "line Y of ~(~A~)'s picture begins" name)
             (declare (type u32 y))
             (when (= y 0)
               (setq ,*draws* 0 ,*next* 0 ,*from* 0 ,*partly* 0)
               ,@(when now
                   `((setq ,*wide* (rows-given ,(format nil "~(~A~)'s line" name) ,w ,(first now) ,*more*)
                           ,*high* (rows-given ,(format nil "~(~A~)'s picture, in lines," name) ,h ,(second now) ,*more*))))
               (,restart))
             ,@(when now `((when (>= y ,*high*) (return-from ,line nil))))
             (unless (= y ,*next*)
               ;; none before the first line 0 is a picture's: a machine may begin, or go on from a state, in the middle of one
               (when (and (> ,*next* 0) (= ,*late* 0))
                 (setq ,*late* 1)
                 (rows-late ,(string-downcase (symbol-name name)) y ,*next*))
               (return-from ,line nil))
             (when (= (,keep y) 0)
               (,make-lines ,*from* y)
               (setq ,*from* y ,*partly* 1)
               (,restart)
               (,keep y))
             ,@(loop for (r form) in values for i from np
                     collect (let ((most (- (ash 1 (core::rf-width (core::regs-file key (if (consp r) (first r) r)))) 1)))
                               `(let ((v ,form))
                                  (declare (type u32 v))
                                  (when (and (> v ,most) (= ,*said* 0))
                                    (setq ,*said* 1)
                                    (rows-wide ,(format nil "~(~A~)'s register ~A" name (symbol-name (if (consp r) (first r) r))) ,most v))
                                  (setf (aref ,*rows* (+ (* y ,stride) ,i)) (logand v ,most)))))
             (let ((same (> ,*draws* 0)) (at (* ,*draws* ,nw)))
               (declare (type u32 at))
               (dotimes (,(second program) ,nw)
                 (let ((v ,(third program)))
                   (declare (type u32 v))
                   (when (and same (/= v (aref ,*words* (+ (- at ,nw) ,(second program))))) (setq same nil))
                   (setf (aref ,*words* (+ at ,(second program))) v)))
               (unless same
                 (setf (aref ,*first* ,*draws*) y)
                 (setq ,*draws* (+ ,*draws* 1)))
               (setf (aref ,*draw* y) (- ,*draws* 1)))
             (setq ,*next* (+ y 1))
             (setf (aref ,*first* ,*draws*) (+ y 1))
             nil)

           (defun ,(sym "~A-finish") ()
             (when (< ,*from* ,*next*)
               (,make-lines ,*from* ,*next*)
               (setq ,*from* ,*next*))
             nil)

           (defun ,(sym "~A-pixel") (x y)
             (declare (type u32 x y))
             (when (< ,*from* ,*next*) (,(sym "~A-finish")))
             (aref ,*picture* (+ (* y ,*wide*) x))))))))
