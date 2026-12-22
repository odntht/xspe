;;;; recolour.lisp - a function's guest registers numbered again by live range, so that one host register serves many.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A frame (src/rec/aot.lisp, "a function's frame") gives a guest register one home for the whole function: a host
;;;; register, or its slot of the context. The compiler of the bitcode has 256 registers and no reason to share them,
;;;; so a function's few homes went to a few registers, each empty most of the time, and every other value to the
;;;; context. This pass runs on the words of a function before its frame is planned: it finds the live ranges (webs)
;;;; of each register and gives them numbers again, the ones used most a word of their range first, each the first
;;;; number free over its whole range. The plan then sees a few registers that hold a value nearly everywhere.
;;;;
;;;; It is a change of the bitcode, word for word, and all after it (the plan, the fusions, the tiles) reads the new
;;;; words. What a word reads and writes, where it goes on, and which fields name registers come from the liveness's
;;;; reading of the instructions' descriptions (DEFINE-AOT-LV); no instruction is named here.
;;;;
;;;; A web keeps its register wherever something outside the function's own words may read or write it by number:
;;;;   - live-in at a block entered from outside (+aot-mark+ bits 1, 2, 4 and 7: the function's entry, the word after
;;;;     a call or a host call, an address the code or data holds, a dispatch target), so the runtime, a thunk, a
;;;;     longjmp and the interpreter find each register in its own slot of the context;
;;;;   - live-in at a word that leaves the function (a call, a return, a host call, a jump through a register): the
;;;;     arguments, the results, what the callee keeps, and, where the liveness knows nothing, every register;
;;;;   - a register from the thread pointer up (the reserved ones, the link and the stack pointer).
;;;; Between those a value is in no place that anything but these words names: a step the runtime interprets for a
;;;; block (rec-step) is given the new word, and the debug lines name words, not registers.
;;;;
;;;; The data is flat arrays in the object's room (+aot-out+), free until it is written, past what the calls know of
;;;; each function (+aot-fn+) for the most code words an image holds; for functions of up to +rcl-words+
;;;; words; a node is a register's value in one block (live-in at its head, or a write), a web a set of nodes
;;;; (union-find), a colour's use a bit a word. A function past a bound, or with a word of no instruction, keeps its
;;;; registers.

(in-package :rec)

(defconstant +rcl-words+ #x10000 "the most words of a function this pass takes")
(defconstant +rcl-nodes+ #x400000 "the most nodes")
(defconstant +rcl-depth+ #xF2000000 "u32 a word: the loops' starts and ends, a difference array")
(defconstant +rcl-head+ #xF2100000 "u32 a word: where it starts a block, its live-in registers' first node + 1")
(defconstant +rcl-def+ #xF2200000 "u32 a word: the first node of the registers it writes")
(defconstant +rcl-count+ #xF2300000 "u32 a priority: the webs of it, then where they go")
(defconstant +rcl-used+ #xF3000000 "a bit a word and one past the last, +rcl-row+ bytes a colour: it holds a value")
(defconstant +rcl-row+ #x2008 "bytes of a colour's row: +rcl-words+ + 1 bits, in 64-bit words")
;; the nodes' arrays, #x1000000 bytes each (+rcl-nodes+ of 32 bits)
(defconstant +rcl-parent+ #xF4000000 "u32 a node: union-find, a web's root its lowest node")
(defconstant +rcl-start+ #xF5000000 "u32 a node: the first word it is live at")
(defconstant +rcl-end+ #xF6000000 "u32 a node: the last one")
(defconstant +rcl-next+ #xF7000000 "u32 a node: the next of its web, 0 none")
(defconstant +rcl-info+ #xF8000000 "u32 a node: its register (8 bits), a root's colour (8 bits), then its flags")
(defconstant +rcl-int+ #xF9000000 "u32 a node, then a web: its weight as an integer")
(defconstant +rcl-fp+ #xFA000000 "u32 a node, then a web: its weight as a float")
(defconstant +rcl-order+ #xFB000000 "u32: the webs to number, by priority")
(defconstant +rcl-mem+ #xFC000000 "u32 a node, then a web: its weight in words of either kind (loads, copies)")
(defconstant +rcl-pinned+ #x10000 "a node's flag: its web keeps its register")

(declaim (type (simple-array u32 (256)) *rcl-cur*) (type u32 *rcl-n*))
(defparameter *rcl-cur* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
  "the node each register holds at the word being read")
(defparameter *rcl-n* 0 "the nodes, from 1 on")

(defmacro rcl-u32 (base i) `(mem-read 32 (+ ,base (* 4 ,i))))
(defmacro rcl-put (base i v) `(mem-write 32 (+ ,base (* 4 ,i)) ,v))

(defmacro rcl-do-bits ((r word) &body body)
  "BODY for each register R of a set whose K-th 64 registers WORD (a form that reads K) gives, in their order"
  `(dotimes (k 4)
     (let ((bits ,word))
       (declare (type u64 bits))
       (loop while (/= bits 0)
             do (let ((,r (+ (* 64 k) (logcount (- (logandc2 bits (logand bits (- bits 1))) 1)))))
                  (declare (type u32 ,r))
                  ,@body
                  (setq bits (logand bits (- bits 1))))))))

(defun rcl-find (x)
  "the root of node X's web"
  (declare (type u32 x))
  (let ((p (rcl-u32 +rcl-parent+ x)))
    (declare (type u32 p))
    (loop while (/= p x)
          do (let ((g (rcl-u32 +rcl-parent+ p)))
               (declare (type u32 g))
               (rcl-put +rcl-parent+ x g)
               (setq x g p (rcl-u32 +rcl-parent+ x))))
    x))

(defun rcl-union (x y)
  (declare (type u32 x y))
  (let ((a (rcl-find x)) (b (rcl-find y)))
    (declare (type u32 a b))
    (cond ((< a b) (rcl-put +rcl-parent+ b a))
          ((< b a) (rcl-put +rcl-parent+ a b))))
  nil)

(defun rcl-node (r start pinned)
  "a new node of register R, live from word START"
  (declare (type u32 r start pinned))
  (let ((n *rcl-n*))
    (declare (type u32 n))
    (when (< n +rcl-nodes+)
      (rcl-put +rcl-parent+ n n) (rcl-put +rcl-start+ n start) (rcl-put +rcl-end+ n start) (rcl-put +rcl-next+ n 0)
      (rcl-put +rcl-info+ n (logior r (if (or (/= pinned 0) (>= r (aot-lv-reserved))) +rcl-pinned+ 0)))
      (rcl-put +rcl-int+ n 0) (rcl-put +rcl-fp+ n 0) (rcl-put +rcl-mem+ n 0)
      (setq *rcl-n* (+ n 1))))
  nil)

(defun rcl-reaches (n q)
  "node N is live at word Q"
  (declare (type u32 n q))
  (when (< (rcl-u32 +rcl-end+ n) q) (rcl-put +rcl-end+ n q))
  nil)

(defun rcl-pin (n)
  (declare (type u32 n))
  (rcl-put +rcl-info+ n (logior (rcl-u32 +rcl-info+ n) +rcl-pinned+))
  nil)

(defun rcl-emptied-p (idx)
  (declare (type u64 idx))
  (/= (logand (mem-read 8 (+ +aot-mark+ idx)) 8) 0))

(defun rcl-leaves-p (k w)
  "true if word W goes where registers are read by number: out of the function, and not only by a raise, which reads the
   word's own operands (aot-lv-exit)"
  (declare (type u32 k) (type u64 w))
  (and (>= (aot-lv-flow k) 3) (/= (aot-lv-exit k w) 3)))

(defun rcl-number (i len)
  "the nodes of the LEN words from code word I, block by block -> 1, or 0 past a bound or at a word of no instruction"
  (declare (type u64 i) (type u32 len))
  (setq *rcl-n* 1)
  (let ((starts 1))                                   ; the word starts a block: marked, or after one that jumps
    (declare (type u32 starts))
    (dotimes (q len)
      (let* ((idx (+ i q)) (m (mem-read 8 (+ +aot-mark+ idx))))
        (declare (type u64 idx) (type u8 m))
        (rcl-put +rcl-head+ q 0)
        (when (or (= starts 1) (/= (logand m 1) 0))
          (rcl-put +rcl-head+ q (+ *rcl-n* 1))
          (rcl-do-bits (r (aot-live-in idx k))
            (rcl-node r q (if (= q 0) 1 (logand m #b10010110)))))
        (setq starts 0)
        (rcl-put +rcl-def+ q *rcl-n*)
        (unless (rcl-emptied-p idx)
          (let* ((w (aot-word (+ +aot-load+ (* 8 idx)))) (k (aot-lv-insn w)))
            (declare (type u64 w) (type u32 k))
            (when (= k 0) (return-from rcl-number 0))
            (when (/= (aot-lv-flow k) 0) (setq starts 1))
            (let ((fixed (if (or (rcl-leaves-p k w) (= (aot-lv-fixed k) 1)) 1 0)))
              (declare (type u32 fixed))
              (aot-lv-defs k w)
              (rcl-do-bits (r (aref *aot-lv-bits* k)) (rcl-node r (+ q 1) fixed)))))
        (when (>= *rcl-n* +rcl-nodes+) (return-from rcl-number 0)))))
  1)

(defun rcl-edge (i len q idx)
  "the block that ends at word Q goes on at code word IDX: each register live there holds one value on both sides ->
   1, or 0 where no block starts there"
  (declare (type u64 i idx) (type u32 len q))
  (if (or (< idx i) (>= idx (+ i len)))
      ;; out of the function: every register is live there (aot-live-or)
      (dotimes (r 256)
        (let ((n (aref *rcl-cur* r)))
          (declare (type u32 n))
          (when (/= n 0) (rcl-reaches n q) (rcl-pin n))))
      (let ((h (rcl-u32 +rcl-head+ (- idx i))))
        (declare (type u32 h))
        (when (= h 0) (return-from rcl-edge 0))
        (rcl-do-bits (r (aot-live-in idx k))
          (let ((n (aref *rcl-cur* r)))
            (declare (type u32 n))
            (when (= n 0) (return-from rcl-edge 0))
            (rcl-reaches n q)
            (rcl-union n (- h 1))
            (setq h (+ h 1))))))
  1)

(defun rcl-apart (kw w skip-b)
  "word W with each register it writes in *aot-lv-to*: its own, or, where W reads another value in it, one that W does
   not name (nor SKIP-B, aot-weigh-word's) -> W with those: what aot-weigh-word gives each value it gives apart, a
   float read and the integer made of it"
  (declare (type u32 kw skip-b) (type u64 w))
  (aot-lv-tied kw w)
  (dotimes (j 4) (setf (aref *aot-lv-out* j) (aref *aot-lv-bits* j)))
  (aot-lv-uses kw w)
  (let ((named (aref *aot-lv-bits* 0)) (spare 0))
    (declare (type u64 named) (type u32 spare))
    (dotimes (j 4) (setf (aref *aot-lv-out* j) (logandc2 (aref *aot-lv-bits* j) (aref *aot-lv-out* j))))
    (rcl-do-bits (r (aref *aot-lv-bits* k)) (setf (aref *aot-lv-from* r) (wrap 8 r)))
    (aot-lv-defs kw w)
    (setq named (logior named (aref *aot-lv-bits* 0)))
    ;; a word names a few registers: one of the first is free
    (loop while (or (= spare skip-b) (logbitp spare named)) do (setq spare (+ spare 1)))
    (rcl-do-bits (r (aref *aot-lv-bits* k))
      (setf (aref *aot-lv-to* r)
            (wrap 8 (if (logbitp (logand r 63) (aref *aot-lv-out* (ash r -6))) spare r)))))
  (aot-lv-rename kw w))

(defun rcl-weigh (r n)
  "the weight aot-weigh-word gave register R onto node N, and out of its table"
  (declare (type u32 r n))
  (rcl-put +rcl-int+ n (core:loopres-add-sat (rcl-u32 +rcl-int+ n) (aref *aot-int-wts* r)))
  (rcl-put +rcl-mem+ n (core:loopres-add-sat (rcl-u32 +rcl-mem+ n) (aref *aot-mem-wts* r)))
  (rcl-put +rcl-fp+ n (core:loopres-add-sat (rcl-u32 +rcl-fp+ n) (aref *aot-fp-wts* r)))
  (setf (aref *aot-int-wts* r) 0 (aref *aot-mem-wts* r) 0 (aref *aot-fp-wts* r) 0)
  nil)

(defun rcl-loops (i len)
  "the loops of the LEN words from code word I into +rcl-depth+"
  (declare (type u64 i) (type u32 len))
  (dotimes (q (+ len 1)) (rcl-put +rcl-depth+ q 0))
  (dotimes (q len)
    (unless (rcl-emptied-p (+ i q))
      (let* ((w (aot-word (+ +aot-load+ (* 8 (+ i q))))) (k (aot-lv-insn w)) (pc (+ *aot-base* (* 8 (+ i q)))))
        (declare (type u64 w pc) (type u32 k))
        (when (or (= (aot-lv-flow k) 1) (= (aot-lv-flow k) 2))
          (let ((to (aot-lv-target k pc w)))
            (declare (type u64 to))
            (when (and (<= to pc) (>= to (+ *aot-base* (* 8 i))))
              (let ((tq (- (floor (- to *aot-base*) 8) i)))
                (declare (type u64 tq))
                (rcl-put +rcl-depth+ tq (wrap 32 (+ (rcl-u32 +rcl-depth+ tq) 1)))
                (rcl-put +rcl-depth+ (+ q 1) (wrap 32 (- (rcl-u32 +rcl-depth+ (+ q 1)) 1))))))))))
  nil)

(defun rcl-build (i len)
  "the nodes' ranges, webs, pins and weights -> 1, or 0 where the liveness and the words do not agree"
  (declare (type u64 i) (type u32 len))
  (dotimes (r 256)
    (setf (aref *rcl-cur* r) 0 (aref *aot-int-wts* r) 0 (aref *aot-mem-wts* r) 0 (aref *aot-fp-wts* r) 0))
  (rcl-loops i len)
  (let ((depth 0) (skip-b 256))
    (declare (type s32 depth) (type u32 skip-b))
    (dotimes (q len)
      (let* ((idx (+ i q)) (h (rcl-u32 +rcl-head+ q)) (flow 0) (exit 0) (to 0))
        (declare (type u64 idx to) (type u32 h flow exit))
        (setq depth (+ depth (sext 32 (rcl-u32 +rcl-depth+ q))))
        (when (/= h 0)
          (dotimes (r 256) (setf (aref *rcl-cur* r) 0))
          (rcl-do-bits (r (aot-live-in idx k))
            (setf (aref *rcl-cur* r) (- h 1))
            (setq h (+ h 1))))
        (if (rcl-emptied-p idx)
            (setq skip-b 256)
            (let* ((w (aot-word (+ +aot-load+ (* 8 idx)))) (kw (aot-lv-insn w)) (d (rcl-u32 +rcl-def+ q)))
              (declare (type u64 w) (type u32 kw d))
              (setq flow (aot-lv-flow kw) exit (aot-lv-exit kw w))
              (when (or (= flow 1) (= flow 2))
                (setq to (floor (wrap 64 (- (aot-lv-target kw (+ *aot-base* (* 8 idx)) w) *aot-base*)) 8)))
              ;; what leaves the function reads registers by number
              (when (or (rcl-leaves-p kw w) (= (aot-lv-fixed kw) 1))
                (rcl-do-bits (r (aot-live-in idx k))
                  (let ((n (aref *rcl-cur* r)))
                    (declare (type u32 n))
                    (when (= n 0) (return-from rcl-build 0))
                    (rcl-reaches n q) (rcl-pin n))))
              (setq skip-b (aot-weigh-word (rcl-apart kw w skip-b) idx (core:loopres-depth-weight depth) (+ i len)
                                           skip-b))
              (aot-lv-uses kw w)
              (rcl-do-bits (r (aref *aot-lv-bits* k))
                (let ((n (aref *rcl-cur* r)))
                  (declare (type u32 n))
                  (when (= n 0) (return-from rcl-build 0))
                  (rcl-reaches n q)
                  (rcl-weigh r n)))
              ;; a field a word both reads and writes names one register: one web
              (aot-lv-tied kw w)
              (let ((nd d))
                (declare (type u32 nd))
                (dotimes (j 4) (setf (aref *aot-lv-out* j) (aref *aot-lv-bits* j)))
                (aot-lv-defs kw w)
                (rcl-do-bits (r (aref *aot-lv-bits* k))
                  (when (logbitp (logand r 63) (aref *aot-lv-out* (ash r -6)))
                    (rcl-union (aref *rcl-cur* r) nd))
                  (setf (aref *rcl-cur* r) nd)
                  (rcl-weigh (aref *aot-lv-to* r) nd)
                  (setq nd (+ nd 1))))))
        ;; where it goes on
        (when (or (= flow 1) (= flow 2))
          (when (= (rcl-edge i len q to) 0) (return-from rcl-build 0)))
        ;; past a call or a return a block entered from outside; any other exit may go on to the next word (a division
        ;; that does not raise, a host call), whose registers the exit has pinned
        (when (or (= flow 2) (and (= flow 3) (or (= exit 0) (= exit 3)))
                  (and (= flow 0) (or (= (+ q 1) len) (/= (rcl-u32 +rcl-head+ (+ q 1)) 0))))
          (when (= (rcl-edge i len q (+ idx 1)) 0) (return-from rcl-build 0))))))
  1)

;;; ---- the numbers

(defun rcl-free-p (c s e)
  "colour C holds nothing from word S to word E"
  (declare (type u32 c s e))
  (let ((row (+ +rcl-used+ (* c +rcl-row+))) (a (ash s -6)) (b (ash e -6)))
    (declare (type u64 row) (type u32 a b))
    (loop for j from a to b
          do (let ((m (ldb (byte 64 0) -1)))
               (declare (type u64 m))
               (when (= j a) (setq m (logand m (wrap 64 (ash m (logand s 63))))))
               (when (= j b) (setq m (logand m (ash (ldb (byte 64 0) -1) (- (- 63 (logand e 63)))))))
               (when (/= (logand m (aot-word (+ row (* 8 j)))) 0) (return-from rcl-free-p nil))))
    t))

(defun rcl-take (c s e)
  "colour C holds a value from word S to word E"
  (declare (type u32 c s e))
  (let ((row (+ +rcl-used+ (* c +rcl-row+))) (a (ash s -6)) (b (ash e -6)))
    (declare (type u64 row) (type u32 a b))
    (loop for j from a to b
          do (let ((m (ldb (byte 64 0) -1)) (at (+ row (* 8 j))))
               (declare (type u64 m at))
               (when (= j a) (setq m (logand m (wrap 64 (ash m (logand s 63))))))
               (when (= j b) (setq m (logand m (ash (ldb (byte 64 0) -1) (- (- 63 (logand e 63)))))))
               (aot-put-word at (logior m (aot-word at))))))
  nil)

(defun rcl-web-free-p (root c)
  (declare (type u32 root c))
  (let ((n root))
    (declare (type u32 n))
    (loop while (/= n 0)
          do (unless (rcl-free-p c (rcl-u32 +rcl-start+ n) (rcl-u32 +rcl-end+ n)) (return-from rcl-web-free-p nil))
             (setq n (rcl-u32 +rcl-next+ n)))
    t))

(defun rcl-web-take (root c)
  "web ROOT gets colour C"
  (declare (type u32 root c))
  (let ((n root))
    (declare (type u32 n))
    (loop while (/= n 0)
          do (rcl-take c (rcl-u32 +rcl-start+ n) (rcl-u32 +rcl-end+ n))
             (setq n (rcl-u32 +rcl-next+ n))))
  (rcl-put +rcl-info+ root (dpb c (byte 8 8) (rcl-u32 +rcl-info+ root)))
  nil)

(defconstant +rcl-prios+ 512 "the priorities: a web's weight a word of its range, 8 steps an octave")

(defun rcl-priority (weight words)
  "0 the first: the logarithm of WEIGHT / WORDS, from 2^30 down to 2^-24"
  (declare (type u32 weight words))
  (let* ((x (floor (ash (the u64 weight) 24) words)) (lg (integer-length (the u64 x))))
    (declare (type u64 x) (type u32 lg))
    (if (< lg 4)
        (- +rcl-prios+ 1)
        (- +rcl-prios+ 1 (+ (* 8 (- lg 3)) (logand (ash x (- 4 lg)) 7))))))

(defun rcl-gather ()
  "the nodes of each web in a list from its root, the root with the web's weights and pin; a pinned web takes its
   register, the others go into +rcl-order+ by priority -> how many"
  (dotimes (p +rcl-prios+) (rcl-put +rcl-count+ p 0))
  (let ((n (- *rcl-n* 1)))
    (declare (type u32 n))
    ;; from the last node down, each before its web's root, the web's lowest
    (loop while (/= n 0)
          do (let ((r (rcl-find n)))
               (declare (type u32 r))
               (when (/= r n)
                 (rcl-put +rcl-next+ n (rcl-u32 +rcl-next+ r))
                 (rcl-put +rcl-next+ r n)
                 (rcl-put +rcl-int+ r (core:loopres-add-sat (rcl-u32 +rcl-int+ r) (rcl-u32 +rcl-int+ n)))
                 (rcl-put +rcl-mem+ r (core:loopres-add-sat (rcl-u32 +rcl-mem+ r) (rcl-u32 +rcl-mem+ n)))
                 (rcl-put +rcl-fp+ r (core:loopres-add-sat (rcl-u32 +rcl-fp+ r) (rcl-u32 +rcl-fp+ n)))
                 (when (/= (logand (rcl-u32 +rcl-info+ n) +rcl-pinned+) 0) (rcl-pin r))))
             (setq n (- n 1))))
  (let ((total 0))
    (declare (type u32 total))
    ;; twice: the webs of each priority counted, then put in their places
    (dotimes (pass 2)
      (loop for n from 1 below *rcl-n*
            do (when (= (rcl-u32 +rcl-parent+ n) n)
                 (if (/= (logand (rcl-u32 +rcl-info+ n) +rcl-pinned+) 0)
                     (when (= pass 0) (rcl-web-take n (logand (rcl-u32 +rcl-info+ n) 255)))
                     (let ((words 0) (x n) (p 0))
                       (declare (type u32 words x p))
                       (loop while (/= x 0)
                             do (setq words (+ words (- (rcl-u32 +rcl-end+ x) (rcl-u32 +rcl-start+ x)) 1)
                                      x (rcl-u32 +rcl-next+ x)))
                       (setq p (rcl-priority (core:loopres-add-sat (rcl-u32 +rcl-int+ n)
                                                                   (core:loopres-add-sat (rcl-u32 +rcl-mem+ n)
                                                                                         (rcl-u32 +rcl-fp+ n)))
                                             words))
                       (let ((c (rcl-u32 +rcl-count+ p)))
                         (declare (type u32 c))
                         (when (= pass 1) (rcl-put +rcl-order+ c n))
                         (rcl-put +rcl-count+ p (+ c 1)))))))
      (when (= pass 0)
        (dotimes (p +rcl-prios+)
          (let ((c (rcl-u32 +rcl-count+ p)))
            (declare (type u32 c))
            (rcl-put +rcl-count+ p total)
            (setq total (+ total c))))))
    total))

;; The registers a web may get, in the order it tries them: those no convention passes, integers from the first of the
;; bitcode's object registers up, floats from the last down, so that the plan finds each register of one kind.
(defconstant +rcl-lo+ 80)
(defconstant +rcl-hi+ 243)
(defconstant +rcl-temps+ 16 "then the temporaries', from this one up")

(defun rcl-colour (root)
  "a register free over web ROOT's range, 256 none"
  (declare (type u32 root))
  (let ((fp (rcl-u32 +rcl-fp+ root)) (int (rcl-u32 +rcl-int+ root)))
    (declare (type u32 fp int))
    ;; a float where the plan takes it for one (aot-frame-begin)
    (if (and (> fp 0) (or (= int 0) (>= fp (* 4 (the u64 int)))))
        (loop for c from +rcl-hi+ downto +rcl-temps+
              do (when (rcl-web-free-p root c) (return-from rcl-colour c)))
        (progn
          ;; those that have a host register of their own (aot-kept-p) are free here in a function that saves them
          (loop for c from 244 below (+ 244 *rec-aot-nkept*)
                do (when (rcl-web-free-p root c) (return-from rcl-colour c)))
          (loop for c from +rcl-lo+ to +rcl-hi+
                do (when (rcl-web-free-p root c) (return-from rcl-colour c)))
          (loop for c from +rcl-temps+ below +rcl-lo+
                do (when (rcl-web-free-p root c) (return-from rcl-colour c)))))
    256))

(defun rcl-rewrite (i len)
  "each word's register fields set to its webs' colours; a copy of a register into itself is emptied"
  (declare (type u64 i) (type u32 len))
  (dotimes (q len)
    (let* ((idx (+ i q)) (h (rcl-u32 +rcl-head+ q)))
      (declare (type u64 idx) (type u32 h))
      (when (/= h 0)
        (rcl-do-bits (r (aot-live-in idx k))
          (setf (aref *rcl-cur* r) (- h 1))
          (setq h (+ h 1))))
      (unless (rcl-emptied-p idx)
        (let* ((at (+ +aot-load+ (* 8 idx))) (w (aot-word at)) (kw (aot-lv-insn w)) (nd (rcl-u32 +rcl-def+ q)) (nw 0))
          (declare (type u64 at w nw) (type u32 kw nd))
          (aot-lv-uses kw w)
          (rcl-do-bits (r (aref *aot-lv-bits* k))
            (setf (aref *aot-lv-from* r) (ldb (byte 8 8) (rcl-u32 +rcl-info+ (rcl-find (aref *rcl-cur* r))))))
          (aot-lv-defs kw w)
          (rcl-do-bits (r (aref *aot-lv-bits* k))
            (setf (aref *aot-lv-to* r) (ldb (byte 8 8) (rcl-u32 +rcl-info+ (rcl-find nd)))
                  (aref *rcl-cur* r) nd)
            (setq nd (+ nd 1)))
          (setq nw (aot-lv-rename kw w))
          (when (/= nw w) (aot-put-word at nw))
          (let ((kv (aot-vn-insn nw)))
            (declare (type u32 kv))
            (when (and (= (aot-vn-kind kv) 1) (= (aot-vn-copy kv) 1)
                       (= (aot-vn-src kv (aot-vn-copy-src kv) nw) (aot-vn-dst kv nw)))
              (mem-write 8 (+ +aot-mark+ idx) (logior (mem-read 8 (+ +aot-mark+ idx)) 8))))))))
  nil)

(defun rec-aot-recolour (i j)
  "the function from code word I to J, its liveness in +aot-live+, its registers numbered again (the header) -> 1 its
   words changed (the liveness is to be worked out again), 0 they are as they were"
  (declare (type u64 i j))
  (let ((len (wrap 32 (- j i))))
    (declare (type u32 len))
    (when (or (> (- j i) +rcl-words+) (< *aot-live-hi* j) (/= *aot-live-lo* i))
      (return-from rec-aot-recolour 0))
    (when (or (= (rcl-number i len) 0) (= (rcl-build i len) 0))
      (return-from rec-aot-recolour 0))
    (let ((rows (+ (ash len -6) 1)))
      (declare (type u32 rows))
      (dotimes (c 256)
        (dotimes (b rows) (aot-put-word (+ +rcl-used+ (* c +rcl-row+) (* 8 b)) 0))))
    (let ((n (rcl-gather)))
      (declare (type u32 n))
      (dotimes (x n)
        (let* ((root (rcl-u32 +rcl-order+ x)) (c (rcl-colour root)))
          (declare (type u32 root c))
          (when (= c 256) (return-from rec-aot-recolour 0))
          (rcl-web-take root c))))
    (rcl-rewrite i len))
  1)
