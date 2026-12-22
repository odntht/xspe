;;;; judge.lisp - a machine's picture judged on random states: today's pixel, the instructions run on the processor, and their graph; the first pixel that differs named.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after grv (XSPE_ISEL_GRV) and src/isel/grvrun.lisp. A machine fills in a few lines:
;;;;
;;;;   (define-judge NAME
;;;;     :size (256 192)          ; pixels a line (a multiple of 8, 1024 at most) and lines
;;;;     :states 16 :lines 4      ; random states, and how many lines of each: all, or fewer at random places
;;;;     :words 1                 ; the words a pixel gives, 1 to 4 (a colour; a colour and a depth)
;;;;     :state (FORM ...)        ; makes a random state: registers, memory, tables, with JUDGE-RANDOM and JUDGE-BELOW
;;;;     :line ((Y) FORM ...)     ; before line Y: a machine that draws by the line draws it; a pixel's random inputs
;;;;                              ; are made, (setf (judge-in K X) V), K below 16
;;;;     :today ((X Y) FORM ...)  ; the pixel by the hand-written code: its value is word 0, (judge-give K V) word K
;;;;     :made ((X Y) FORM ...)   ; the same by the code made from the instructions
;;;;     :graph (FORM ...)        ; makes the state's graph -> the node of word 0; (judge-give-node K NODE) word K
;;;;     :say (FORM ...)          ; says the state, after the first pixel that differs
;;;;     :without 10)             ; the instruction set has 10 instructions: each is left out in turn (JUDGE-LEFT-OUT-P
;;;;                              ; is true of its number, by which the program that runs skips it), and :MADE must then
;;;;                              ; differ somewhere: an instruction that no state reaches is named
;;;;
;;;; :STATES, :LINES and :WITHOUT are read when the test is built: a variable, or (length (isa-insn-list 'ISA)). Number
;;;; the instructions as the set has them, not the places of one program: a place would hide those that never take it.
;;;;
;;;; and (NAME) gives how many pixels differ, 0 when all is well. One of :MADE and :GRAPH is enough; what was not
;;;; compared is said. The size need not be a screen: a pixel's number and its inputs do for rules that draw anywhere.
;;;; Code that draws into memory gives the words it wrote and puts the old ones back, so that no pixel sees another's;
;;;; where it draws nothing, it gives the old ones, and (JUDGE-DRAWN) called in :TODAY for a pixel that is drawn has
;;;; their number said: a judge of a triangle compares mostly pixels that nothing covers.
;;;;
;;;; In the graph, (JUDGE-X) and (JUDGE-Y) are the place, (JUDGE-INPUT K) an input, (JUDGE-BYTE AT) a byte of the
;;;; machine's memory, which is binding 0 (GRVRUN-LOAD below: the flat memory; a machine that keeps its memory
;;;; elsewhere defines it again), and constant bank 1 the machine's tables (*JUDGE-BANKS* from +GF-BANK+).
;;;;
;;;; Each state's graph runs on GRVRUN's eight lanes as it was made, and again as grv's optimizer leaves it, which is
;;;; what a back end gets. Where a line read an undefined value (a shift by 32 or more, a division by 0) it runs once
;;;; more with other bits in its place: a pixel that changes needs such a value, and a GPU may draw anything there.
;;;; Two runs are a sample, not a proof. A graph that GRVRUN refuses is said and not compared.
;;;;
;;;; The seed said with a pixel makes its state again: *JUDGE-SEED* set to it, and :STATES 1.

(in-package :isel)

(defconstant +judge-width+ 1024 "a word or an input of the line's pixels takes as many places")
(defconstant +judge-none+ #xFFFFFFFF)

(declaim (type (simple-array u32 (8192)) *judge-frame*) (type (simple-array u32 (4096)) *judge-banks* *judge-line* *judge-again*)
         (type (simple-array u32 (16384)) *judge-inputs*) (type (simple-array u32 (8)) *judge-words*)
         (type (simple-array u32 (4)) *judge-nodes*) (type u64 *judge-seed* *judge-pixels*)
         (type u32 *judge-into* *judge-drawn* *judge-left-out* *judge-undefined* *judge-undefined-kind* *judge-refused*))
(defvar *judge-frame* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *judge-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(defvar *judge-line* (make-array 4096 :element-type 'u32 :initial-element 0) "the line by the graph: word K of pixel X at K * 1024 + X")
(defvar *judge-again* (make-array 4096 :element-type 'u32 :initial-element 0) "the same, kept beside a second run")
(defvar *judge-inputs* (make-array 16384 :element-type 'u32 :initial-element 0) "input K of pixel X at K * 1024 + X")
(defvar *judge-words* (make-array 8 :element-type 'u32 :initial-element 0) "a pixel's words: today's, then the instructions'")
(defvar *judge-nodes* (make-array 4 :element-type 'u32 :initial-element 0) "the nodes of a pixel's words")
(defparameter *judge-into* 0 "where in *JUDGE-WORDS* JUDGE-GIVE writes: 0, or 4 for the instructions")
(defparameter *judge-left-out* +judge-none+ "the instruction that the program leaves out")
(defparameter *judge-seed* #x9E3779B97F4A7C15)
(defparameter *judge-pixels* 0 "the pixels compared")
(defparameter *judge-drawn* 0 "1 when today's code says that it drew the pixel")
(defparameter *judge-undefined* 0 "the undefined values read")
(defparameter *judge-undefined-kind* 0 "the kind of the first of them")
(defparameter *judge-refused* 0 "why GRVRUN did not run a graph, or 0")

(defun judge-random ()
  "64 random bits (xorshift64)"
  (let ((x *judge-seed*))
    (declare (type u64 x))
    (setq x (logxor x (wrap 64 (ash x 13))))
    (setq x (logxor x (ash x -7)))
    (setq x (logxor x (wrap 64 (ash x 17))))
    (setq *judge-seed* x)
    x))
(defun judge-below (n) (declare (type u32 n)) (wrap 32 (mod (ash (judge-random) -16) n)))

(defmacro judge-in (k x) `(aref *judge-inputs* (+ (* +judge-width+ ,k) ,x)))
(defun judge-give (k v) (declare (type u32 k v)) (setf (aref *judge-words* (+ *judge-into* (logand k 3))) v) nil)
(defun judge-give-node (k node) (declare (type u32 k node)) (setf (aref *judge-nodes* (logand k 3)) node) nil)
(defun judge-drawn () (setq *judge-drawn* 1) nil)
(defun judge-left-out-p (k) (declare (type u32 k)) (= k *judge-left-out*))

;;; ---- the graph, and a line of it on GRVRUN ---------------------------------------------------------------------

(defun grvrun-load (binding addr)
  "the dword of the machine's memory that holds the byte ADDR"
  (declare (type u32 binding addr) (ignorable binding))
  (mem-read 32 (logand addr #xFFFFFFFC) :le))
(defun grvrun-store (binding addr val)
  "a word of the line, at ADDR / 4"
  (declare (type u32 binding addr val) (ignorable binding))
  (setf (aref *judge-line* (logand (ash addr -2) 4095)) val)
  nil)

(defmacro judge-x ()
  '(grv "add" (grv "shl" (grv "group-id" :imm 0) (grv "const" :imm 3)) (grv "local-id" :imm 0)))
(defmacro judge-y () '(grv "group-id" :imm 1))
(defmacro judge-input (k) `(grv "input" :imm ,k))

(defun judge-byte (at)
  "the node of the byte at the node AT of the machine's memory: a load is a dword"
  (declare (type u32 at))
  (grv "and" (grv "shr" (grv "load" (grv "state0" :imm 0) (grv "and" at (grv "const" :imm #xFFFFFFFC)) :imm 0)
              (grv "shl" (grv "and" at (grv "const" :imm 3)) (grv "const" :imm 3)))
       (grv "const" :imm 255)))

(defun judge-root (words)
  "the graph's root: the nodes of a pixel's WORDS words stored at their places in the line"
  (declare (type u32 words))
  (let ((s (grv "state0" :imm 1)))
    (declare (type u32 s))
    (dotimes (k words)
      (setq s (grv "store" s (grv "shl" (grv "add" (judge-x) (grv "const" :imm (* +judge-width+ k))) (grv "const" :imm 2))
                   (aref *judge-nodes* k) :imm 1)))
    (grv-root s))
  nil)

(defun judge-run-line (y w)
  "line Y by the graph, its W pixels into *JUDGE-LINE*"
  (declare (type u32 y w))
  (setf (aref *judge-frame* +gf-ctl+) 255)
  (dotimes (gx (ash w -3))
    (dotimes (k 16)
      (dotimes (l 8) (setf (aref *judge-frame* (+ +gf-in+ (* 8 k) l)) (judge-in k (+ (* 8 gx) l)))))
    (let ((why (grvrun-wave *judge-frame* *judge-banks* gx y 0 0)))
      (declare (type u32 why))
      (unless (= why 0) (setq *judge-refused* why))))
  nil)

(defun judge-needs-undefined (y w words)
  "line Y once more, its undefined values read as ones -> the first pixel that changes, or W; *JUDGE-LINE* as it was"
  (declare (type u32 y w words))
  (let ((first w))
    (declare (type u32 first))
    (dotimes (i 4096) (setf (aref *judge-again* i) (aref *judge-line* i)))
    (setq *grvrun-undefined-as* #xFFFFFFFFFFFFFFFF)
    (judge-run-line y w)
    (setq *grvrun-undefined-as* 0)
    (dotimes (k words)
      (dotimes (x w)
        (let ((i (+ (* +judge-width+ k) x)))
          (declare (type u32 i))
          (when (and (< x first) (/= (aref *judge-again* i) (aref *judge-line* i))) (setq first x)))))
    (dotimes (i 4096) (setf (aref *judge-line* i) (aref *judge-again* i)))
    first))

;;; ---- what is said ----------------------------------------------------------------------------------------------

(defmacro judge-say-kind (k)
  `(case ,k
     ,@(loop for e in (grv-kind-list) for i from 1 collect `(,i (host-write-string ,(first e))))
     (t (host-write-string "-"))))

(defun judge-say-place (state seed x y)
  (declare (type u32 state x y) (type u64 seed))
  (host-write-string ": state ") (host-write-udec state) (host-write-string " (seed ") (host-write-hex seed 16)
  (host-write-string "), pixel ") (host-write-udec x) (host-write-string ",") (host-write-udec y)
  nil)

(defun judge-say-values (k want got)
  (declare (type u32 k want got))
  (host-write-string ", word ") (host-write-udec k)
  (host-write-string ": today ") (host-write-hex want 8) (host-write-string ", there ") (host-write-hex got 8)
  (host-newline)
  nil)

;;; ---- the macro -------------------------------------------------------------------------------------------------

(defmacro define-judge (name &key size (states 16) (lines 4) (words 1) state line today made graph say without)
  (setq states (eval states) lines (eval lines) without (eval without))
  (destructuring-bind (w h) size
    (unless (and (= (mod w 8) 0) (<= 8 w 1024))
      (error "define-judge ~S: a line of ~D pixels is given; a multiple of 8 up to 1024 is taken" name w))
    (unless (<= 1 lines h) (error "define-judge ~S: ~D lines are asked of ~D" name lines h))
    (unless (<= 1 words 4) (error "define-judge ~S: ~D words a pixel are given; 1 to 4 are taken" name words))
    (unless (and today (or made graph)) (error "define-judge ~S: :TODAY is needed, and :MADE or :GRAPH" name))
    (when (and without (not made)) (error "define-judge ~S: :WITHOUT needs :MADE" name))
    (let ((text (string-downcase (symbol-name name))))
      (labels ((at (entry &rest places)
                 `(let ,(mapcar #'list (first entry) places)
                    (declare (type u32 ,@(first entry)) (ignorable ,@(first entry)))
                    ,@(rest entry)))
               (pixel (entry into)
                 `(progn (setq *judge-into* ,into)
                         (setf (aref *judge-words* ,into) ,(at entry 'x 'y))))
               (today-word (i) `(aref *judge-words* ,i))
               (graph-word (i) `(aref *judge-line* (+ ,(* 1024 i) x)))
               (made-word (i) `(aref *judge-words* ,(+ 4 i)))
               (differs (count what got)
                 ;; the pixel counted once, by its first word that differs
                 `(let ((k (cond ,@(loop for i below words collect `((/= ,(today-word i) ,(funcall got i)) ,i)) (t 4))))
                    (declare (type u32 k))
                    (when (< k 4)
                      (setq ,count (+ ,count 1))
                      (when (= ,count 1)
                        (host-write-string ,(format nil "~A: ~A" text what))
                        (judge-say-place n seed x y)
                        (judge-say-values k (aref *judge-words* k)
                                          (case k ,@(loop for i below words collect `(,i ,(funcall got i))) (t 0)))
                        ,@say))))
               (each-line (&rest body)
                 `(dotimes (j ,lines)
                    (let ((y ,(if (= lines h) 'j `(judge-below ,h))))
                      (declare (type u32 y))
                      ,@(when line (list (at line 'y)))
                      ,@body)))
               (graph-line ()
                 `((setq *grvrun-undefined* 0)
                   (judge-run-line y ,w)
                   (unless (= *grvrun-undefined* 0)
                     (when (= *judge-undefined* 0) (setq *judge-undefined-kind* *grvrun-undefined-kind*))
                     (setq *judge-undefined* (wrap 32 (+ *judge-undefined* *grvrun-undefined*)))
                     (let ((x (judge-needs-undefined y ,w ,words)))
                       (declare (type u32 x))
                       (when (< x ,w)
                         (setq bad-undefined (+ bad-undefined 1))
                         (when (= bad-undefined 1)
                           (host-write-string ,(format nil "~A: an undefined value decides" text))
                           (judge-say-place n seed x y) (host-newline)
                           ,@say)))))))
        `(defun ,name ()
           ,(format nil "~D x ~D pixels on ~D random states -> how many differ" w h states)
           (let ((bad-graph 0) (bad-optimized 0) (bad-made 0) (bad-undefined 0) (idle 0) (drawn 0) (first-seed *judge-seed*))
             (declare (type u32 bad-graph bad-optimized bad-made bad-undefined idle) (type u64 drawn first-seed) (ignorable first-seed))
             (setq *judge-pixels* 0 *judge-undefined* 0 *judge-undefined-kind* 0 *judge-refused* 0 *judge-left-out* +judge-none+)
             (dotimes (n ,states)
               (let ((seed *judge-seed*) (places 0))
                 (declare (type u64 seed places) (ignorable seed))
                 ,@state
                 (setq places *judge-seed*)
                 (dotimes (optimized ,(if graph 2 1))
                   ,@(when graph
                       `((if (= optimized 0)
                             (progn (grv-reset) (judge-give-node 0 (progn ,@graph)) (judge-root ,words) (grv-dead))
                             (grv-p-optimize))
                         (grvrun-prepare)))
                   (setq *judge-seed* places)       ; the same lines both times
                   ,(apply #'each-line
                           (append (when graph (graph-line))
                                   `((dotimes (x ,w)
                                       (setq *judge-drawn* 0)
                                       ,(pixel today 0)
                                       (if (= optimized 0)
                                           (progn (setq *judge-pixels* (+ *judge-pixels* 1) drawn (+ drawn *judge-drawn*))
                                                  ,@(when graph (list `(when (= *judge-refused* 0) ,(differs 'bad-graph "the graph" #'graph-word))))
                                                  ,@(when made (list (pixel made 4) (differs 'bad-made "the instructions" #'made-word))))
                                           ,(if graph `(when (= *judge-refused* 0) ,(differs 'bad-optimized "the optimized graph" #'graph-word)) nil)))))))))
             ,@(when without
                 `((dotimes (left-out ,without)
                     (setq *judge-seed* first-seed *judge-left-out* left-out)
                     (let ((seen 0))
                       (declare (type u32 seen))
                       (dotimes (n ,states)
                         (when (= seen 0)
                           ,@state
                           ,(each-line
                             `(dotimes (x ,w)
                                (when (= seen 0)
                                  ,(pixel today 0)
                                  ,(pixel made 4)
                                  (unless (and ,@(loop for i below words collect `(= ,(today-word i) ,(made-word i))))
                                    (setq seen 1)))))))
                       (when (= seen 0)
                         (setq idle (+ idle 1))
                         (host-write-string ,(format nil "~A: no pixel differs without instruction " text))
                         (host-write-udec left-out) (host-newline))))
                   (setq *judge-left-out* +judge-none+)))
             (host-write-string ,(format nil "~A: ~D states, " text states)) (host-write-udec *judge-pixels*)
             (host-write-string " pixels")
             (unless (= drawn 0) (host-write-string ", ") (host-write-udec drawn) (host-write-string " of them drawn"))
             (host-write-string "; differ: ")
             ,@(when made '((host-write-string "the instructions ") (host-write-udec bad-made)))
             ,@(when graph `((host-write-string ,(if made ", the graph " "the graph ")) (host-write-udec bad-graph)
                             (host-write-string ", the optimized graph ") (host-write-udec bad-optimized)))
             ,@(unless graph '((host-write-string "; no graph was compared")))
             ,@(unless made '((host-write-string "; no instructions were run")))
             (host-newline)
             ,@(when without
                 `((host-write-string ,(format nil "~A: ~D instructions left out one by one, not missed: " text without))
                   (host-write-udec idle) (host-newline)))
             (unless (= *judge-undefined* 0)
               (host-write-string ,(format nil "~A: undefined values read: " text)) (host-write-udec *judge-undefined*)
               (host-write-string ", the first by ") (judge-say-kind *judge-undefined-kind*)
               (host-write-string "; lines that need one: ") (host-write-udec bad-undefined) (host-newline))
             (unless (= *judge-refused* 0)
               (host-write-string ,(format nil "~A: a graph was not run, GRVRUN's reason " text))
               (host-write-udec *judge-refused*) (host-newline))
             (+ bad-graph bad-optimized bad-made bad-undefined idle *judge-refused*)))))))
