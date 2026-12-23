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
;;;; In the graph, (JUDGE-X) and (JUDGE-Y) are the place, (JUDGE-INPUT K) an input, (JUDGE-TABLE I) a dword of the
;;;; machine's tables (*JUDGE-BANKS* from +GF-BANK+), and (JUDGE-LOAD AT) and (JUDGE-BYTE AT) a dword and a byte of its
;;;; memory: the flat one, or what the machine's own JUDGE-MEMORY gives. Each is the node that the back end takes there.
;;;;
;;;; Each state's graph runs on GRVRUN's eight lanes as it was made, and again as grv's optimizer leaves it, which is
;;;; what a back end gets. Where a line read an undefined value (a shift by 32 or more, a division by 0) it runs once
;;;; more with other bits in its place: a pixel that changes needs such a value, and a GPU may draw anything there.
;;;; Two runs are a sample, not a proof. Then each back end that was loaded before the machine's file compiles the graph
;;;; and draws the same lines (DEFINE-JUDGE-HOST; onrdna.lisp, onspv.lisp, onir3.lisp). A graph that one of them refuses is said, not
;;;; compared. The two last are given the machine's memory whole, in one buffer: a machine that uses JUDGE-LOAD or
;;;; JUDGE-BYTE says in :STATE where it lies, (setq *JUDGE-MEMORY-AT* A *JUDGE-MEMORY-BYTES* N).
;;;;
;;;; No difference says little where no state reaches a rule: plant.py plants a fault at each choice of the code named, and
;;;; prints those that the machine's judges do not find.
;;;;
;;;; The seed said with a pixel makes its state again: *JUDGE-SEED* set to it, and :STATES 1.

(in-package :isel)

(defconstant +judge-width+ 1024 "a word or an input of the line's pixels takes as many places")
(defconstant +judge-none+ #xFFFFFFFF)

(declaim (type (simple-array u32 (8192)) *judge-frame*) (type (simple-array u32 (4096)) *judge-banks* *judge-line* *judge-again*)
         (type (simple-array u32 (16384)) *judge-inputs*) (type (simple-array u32 (8)) *judge-words*)
         (type (simple-array u32 (4)) *judge-nodes*) (type u64 *judge-seed* *judge-pixels*)
         (type u32 *judge-stage* *judge-block* *judge-memory-at* *judge-memory-bytes* *judge-short* *judge-into* *judge-drawn* *judge-left-out* *judge-undefined* *judge-undefined-kind* *judge-refused*))
(defvar *judge-frame* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *judge-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(defvar *judge-line* (make-array 4096 :element-type 'u32 :initial-element 0) "the line by the graph: word K of pixel X at K * 1024 + X")
(defvar *judge-again* (make-array 4096 :element-type 'u32 :initial-element 0) "the same, kept beside a second run")
(defvar *judge-inputs* (make-array 16384 :element-type 'u32 :initial-element 0) "input K of pixel X at K * 1024 + X")
(defvar *judge-words* (make-array 8 :element-type 'u32 :initial-element 0) "a pixel's words: today's, then the instructions'")
(defvar *judge-nodes* (make-array 4 :element-type 'u32 :initial-element 0) "the nodes of a pixel's words")
(defparameter *judge-stage* 0 "what the graph is made for: 0 a fragment program (inputs, constant banks), 1 a compute kernel, 2 a kernel of one buffer")
(defparameter *judge-block* 0 "stage 2: the dwords of the line's invocations, 256 each, before the tables and the memory")
(defparameter *judge-memory-at* 0 "the machine's memory: its first byte, a multiple of 4")
(defparameter *judge-memory-bytes* 0 "and its size, 0 when the machine does not say it")
(defparameter *judge-short* 0 "1: a judge ends with the first state that differs, 2: one has (plant.py)")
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
(defun judge-left-out-p (k)
  "does the program skip the instruction K? A word that is no instruction has the number -1 (DEFINE-DECODER), which is
   +JUDGE-NONE+: it is run, so that the machine refuses it"
  (declare (type u32 k))
  (and (/= k +judge-none+) (= k *judge-left-out*)))

(defun judge-short ()
  "the program's first argument, a planted fault's number (plant.py), 0 without one; with one, only whether a pixel
   differs is asked: the judges end there, and leave out no instruction"
  (let ((v 0) (k 0))
    (declare (type u32 v k))
    (loop
      (let ((b (host-arg-byte 0 k)))
        (declare (type s32 b))
        (when (< b 0) (return v))
        (setq v (wrap 32 (+ (* 10 v) (- (logand b 255) 48))) k (+ k 1) *judge-short* 1)))))

;;; ---- the graph, and a line of it on GRVRUN ---------------------------------------------------------------------

(declaim (notinline judge-memory))
(defun judge-memory (addr)
  "the dword of the machine's memory that holds the byte ADDR; a machine that keeps its memory elsewhere defines it again"
  (declare (type u32 addr))
  (mem-read 32 (logand addr #xFFFFFFFC) :le))

(defun judge-fetch (binding addr)
  "the dword at the byte ADDR of a kernel's BINDING: 0 the machine's memory, 2 the inputs, 3 the tables"
  (declare (type u32 binding addr))
  (case binding
    (0 (judge-memory addr))
    (2 (aref *judge-inputs* (logand (ash addr -2) 16383)))
    (3 (aref *judge-banks* (+ +gf-bank+ (logand (ash addr -2) (- +gf-bank+ 1)))))
    (t 0)))
(defun judge-put (binding addr val)
  "binding 1, the line: the word at ADDR / 4"
  (declare (type u32 binding addr val))
  (when (= binding 1) (setf (aref *judge-line* (logand (ash addr -2) 4095)) val))
  nil)
(defun grvrun-load (binding addr) (declare (type u32 binding addr)) (judge-fetch binding addr))
(defun grvrun-store (binding addr val) (declare (type u32 binding addr val)) (judge-put binding addr val) nil)

(defun judge-x ()
  (grv "add" (grv "shl" (grv "group-id" :imm 0) (grv "const" :imm *grv-group-log2*)) (grv "local-id" :imm 0)))
(defun judge-y () (grv "param" :imm 0))
(defun judge-dword (binding i)
  "the node of the dword I (a node) of BINDING; on stage 2 all are one buffer, binding 0: the line's invocations, 256
   dwords each (inputs from 0, words from 128: tests/isel/gpurun.c), the tables, the memory"
  (declare (type u32 binding i))
  (when (= *judge-stage* 2)
    (setq i (grv "add" i (grv "const" :imm (case binding (0 (+ *judge-block* +gf-bank+)) (3 *judge-block*) (t 0)))) binding 0))
  (grv "load" (grv "state0" :imm binding) (grv "shl" i (grv "const" :imm 2)) :imm binding))
(defun judge-place (first k)
  "the node of the dword of pixel X's value K in the line's arrays; on stage 2 its invocation's dword FIRST + K"
  (declare (type u32 first k))
  (if (= *judge-stage* 2)
      (grv "add" (grv "shl" (judge-x) (grv "const" :imm 8)) (grv "const" :imm (+ first k)))
      (grv "add" (judge-x) (grv "const" :imm (* +judge-width+ k)))))
(defun judge-input (k)
  (declare (type u32 k))
  (if (= *judge-stage* 0)
      (grv "input" :imm k)
      (judge-dword 2 (judge-place 0 k))))
(defun judge-table (i)
  "the node of the dword I (a node) of the machine's tables"
  (declare (type u32 i))
  (if (= *judge-stage* 0) (grv "cbank" i :imm 1) (judge-dword 3 i)))
(defun judge-load (at)
  "the node of the dword of the machine's memory that holds the byte at the node AT"
  (declare (type u32 at))
  (if (= *judge-stage* 2)
      (judge-dword 0 (grv "shr" (grv "sub" at (grv "const" :imm *judge-memory-at*)) (grv "const" :imm 2)))
      (grv "load" (grv "state0" :imm 0) (grv "and" at (grv "const" :imm #xFFFFFFFC)) :imm 0)))
(defun judge-byte (at)
  "the node of the byte at the node AT of the machine's memory: a load is a dword"
  (declare (type u32 at))
  (grv "and" (grv "shr" (judge-load at) (grv "shl" (grv "and" at (grv "const" :imm 3)) (grv "const" :imm 3)))
       (grv "const" :imm 255)))

(defun judge-root (words)
  "the graph's root: the nodes of a pixel's WORDS words stored at their places in the line"
  (declare (type u32 words))
  (let* ((line (if (= *judge-stage* 2) 0 1)) (s (grv "state0" :imm line)))
    (declare (type u32 line s))
    (dotimes (k words)
      (setq s (grv "store" s (grv "shl" (judge-place 128 k) (grv "const" :imm 2)) (aref *judge-nodes* k) :imm line)))
    (grv-root s))
  nil)

(defun judge-buffer-dwords () (wrap 32 (+ *judge-block* +gf-bank+ (ash *judge-memory-bytes* -2))))
(defun judge-buffer-dword (i)
  "the dword I of stage 2's one buffer before a line is drawn (JUDGE-DWORD)"
  (declare (type u32 i))
  (cond ((< i *judge-block*)
         (if (< (logand i 255) 16) (judge-in (logand i 255) (ash i -8)) 0))
        ((< i (+ *judge-block* +gf-bank+)) (aref *judge-banks* (wrap 32 (+ +gf-bank+ (- i *judge-block*)))))
        (t (judge-memory (wrap 32 (+ *judge-memory-at* (* 4 (- i (+ *judge-block* +gf-bank+)))))))))

(defun judge-run-line (y w)
  "line Y by the graph, its W pixels into *JUDGE-LINE*"
  (declare (type u32 y w))
  (setf (aref *judge-frame* +gf-ctl+) 255 (aref *judge-frame* +gf-param+) y)
  (dotimes (gx (ash w -3))
    (dotimes (k 16)
      (dotimes (l 8) (setf (aref *judge-frame* (+ +gf-in+ (* 8 k) l)) (judge-in k (+ (* 8 gx) l)))))
    (let ((why (grvrun-wave *judge-frame* *judge-banks* gx 0 0 0)))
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

;;; ---- the back ends --------------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *judge-hosts* nil "((name :stage S :group G :prepare FUNCTION :line FUNCTION [:later T]) ...), the last first"))

(defmacro define-judge-host (name &rest facts &key stage group prepare line later)
  "a back end that every judge loaded after it asks: NAME as it is said, STAGE what it takes (*JUDGE-STAGE*), GROUP the
   log2 of its work group, (PREPARE) compiles the graph -> 1, or 0 when it is refused, the reason said by it, and
   (LINE y w) draws a line into *JUDGE-LINE* -> 1, or 0 when the program did not run to its end. With LATER T the
   program runs after the judge: LINE has today's words in *JUDGE-LINE*, and (LINE judge state y w words) keeps the
   case for it; the judge says how many lines it kept, and compares none"
  (unless (and (member stage '(0 1 2)) (integerp group) prepare line)
    (error "define-judge-host ~S: :STAGE 0 to 2, :GROUP, :PREPARE and :LINE are needed, given ~S (later ~S)" name facts later))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *judge-hosts* (cons '(,name ,@facts) (remove ,name *judge-hosts* :key #'first :test #'string=)))
     ',name))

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
    (let* ((text (string-downcase (symbol-name name))) (hosts (and graph (reverse *judge-hosts*)))
           (bad-hosts (loop for h in hosts for i from 2 collect (intern (format nil "BAD-HOST-~D" i) :isel))))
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
               (made-for (stage group)
                 ;; the state's graph, for a program of STAGE in groups of 2^GROUP
                 `(progn (setq *judge-stage* ,stage *grv-group-log2* ,group *judge-block* ,(* 256 (logandc2 (+ w 63) 63)))
                         (grv-reset) (judge-give-node 0 (progn ,@graph)) (judge-root ,words) (grv-dead)))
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
           (let ((bad-graph 0) (bad-optimized 0) (bad-made 0) (bad-undefined 0) (idle 0) (unrun 0) (drawn 0)
                 ,@(loop for b in bad-hosts collect (list b 0)) (first-seed *judge-seed*))
             (declare (type u32 bad-graph bad-optimized bad-made bad-undefined idle unrun ,@bad-hosts) (type u64 drawn first-seed)
                      (ignorable first-seed))
             (setq *judge-pixels* 0 *judge-undefined* 0 *judge-undefined-kind* 0 *judge-refused* 0 *judge-left-out* +judge-none+)
             (dotimes (n ,states)
               (when (= *judge-short* 2) (return nil))
               (let ((seed *judge-seed*) (places 0))
                 (declare (type u64 seed places) (ignorable seed))
                 ,@state
                 (setq places *judge-seed*)
                 ;; pass 0 today's code, the instructions and the graph; 1 the optimized graph; from 2 on the back ends
                 (dotimes (pass ,(if graph (+ 2 (length hosts)) 1))
                   (let ((ready 1))
                     (declare (type u32 ready))
                     ,@(when graph
                         `((case pass
                             (0 ,(made-for 0 3) (grvrun-prepare))
                             (1 (grv-p-optimize) (grvrun-prepare))
                             ,@(loop for (nil . facts) in hosts for i from 2
                                     collect `(,i ,(made-for (getf facts :stage) (getf facts :group)) (grv-p-optimize)
                                                  (setq ready (,(getf facts :prepare))))))))
                     (setq *judge-seed* places)       ; the same lines each time
                     ,(apply #'each-line
                             (append (when graph
                                       `((if (< pass 2)
                                             (progn ,@(graph-line))
                                             (when (= ready 1)
                                               (setq ready (case pass
                                                             ,@(loop for (nil . facts) in hosts for i from 2
                                                                     unless (getf facts :later) collect `(,i (,(getf facts :line) y ,w)))
                                                             (t 1)))))))
                                     `((dotimes (x ,w)
                                         (setq *judge-drawn* 0)
                                         ,(pixel today 0)
                                         (case pass
                                           (0 (setq *judge-pixels* (+ *judge-pixels* 1) drawn (+ drawn *judge-drawn*))
                                              ,@(when graph (list `(when (= *judge-refused* 0) ,(differs 'bad-graph "the graph" #'graph-word))))
                                              ,@(when made (list (pixel made 4) (differs 'bad-made "the instructions" #'made-word))))
                                           ,@(when graph
                                               `((1 (when (= *judge-refused* 0) ,(differs 'bad-optimized "the optimized graph" #'graph-word)))))
                                           ,@(loop for (host . facts) in hosts for bad in bad-hosts for i from 2
                                                   collect (if (getf facts :later)
                                                               `(,i ,@(loop for k below words collect `(setf ,(graph-word k) ,(today-word k))))
                                                               `(,i (when (= ready 1) ,(differs bad host #'graph-word)))))))
                                       ,@(loop for (nil . facts) in hosts for kept in bad-hosts for i from 2
                                               when (getf facts :later)
                                                 collect `(when (and (= pass ,i) (= ready 1))
                                                            (setq ready (,(getf facts :line) ,text n y ,w ,words) ,kept (+ ,kept 1)))))))
                     (when (= ready 0) (setq unrun (+ unrun 1)))))
                 (when (and (= *judge-short* 1) (/= (+ bad-graph bad-optimized bad-made unrun ,@bad-hosts) 0))
                   (setq *judge-short* 2))))
             ,@(when without
                 `((dotimes (left-out (if (= *judge-short* 0) ,without 0))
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
                             (host-write-string ", the optimized graph ") (host-write-udec bad-optimized)
                             ,@(loop for (host . facts) in hosts for bad in bad-hosts
                                     append (if (getf facts :later)
                                                `((host-write-string ,(format nil "; lines kept for ~A: " host)) (host-write-udec ,bad))
                                                `((host-write-string ,(format nil ", ~A " host)) (host-write-udec ,bad))))))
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
             (unless (= unrun 0)
               (host-write-string ,(format nil "~A: graphs that a back end refused or did not finish: " text))
               (host-write-udec unrun) (host-newline))
             (+ bad-graph bad-optimized bad-made bad-undefined idle unrun *judge-refused*
                ,@(loop for (nil . facts) in hosts for bad in bad-hosts unless (getf facts :later) collect bad))))))))
