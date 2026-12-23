;;;; faults.lisp - the judge judged: a small machine with a fault planted in each place where the judge looks, and each fault found and named.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine's pixel is its input times 3, its line and its register added, a byte; its second word the input. A judge
;;;; that finds nothing where a fault is, or a fault where none is, changes this test's output. FAULTS counts what the
;;;; judges give against what each fault must give.

(in-package :isel)

(declaim (type u32 *toy-register*))
(defparameter *toy-register* 0)

(defun toy-state () (setq *toy-register* (judge-below 256)) nil)
(defun toy-inputs () (dotimes (x 16) (setf (judge-in 0 x) (judge-below 1024))) nil)
(defun toy-say () (host-write-string "  the register ") (host-write-hex *toy-register* 2) (host-newline) nil)

(defun toy-pixel (x y)
  (declare (type u32 x y))
  (judge-give 1 (judge-in 0 x))
  (logand (+ (* 3 (judge-in 0 x)) y *toy-register*) 255))
(defun toy-program (x y)
  "the pixel by three instructions: the product, the line, the register"
  (declare (type u32 x y))
  (let ((v (judge-in 0 x)))
    (declare (type u32 v))
    (judge-give 1 v)
    (unless (judge-left-out-p 0) (setq v (wrap 32 (* 3 v))))
    (unless (judge-left-out-p 1) (setq v (wrap 32 (+ v y))))
    (unless (judge-left-out-p 2) (setq v (wrap 32 (+ v *toy-register*))))
    (logand v 255)))
(defun toy-graph ()
  (judge-give-node 1 (judge-input 0))
  (grv "and" (grv "add" (grv "add" (grv "mul" (judge-input 0) (grv "const" :imm 3)) (judge-y)) (grv "const" :imm *toy-register*))
       (grv "const" :imm 255)))
(defun toy-later (node)
  "NODE, and 1 more from pixel 13 of a line on"
  (declare (type u32 node))
  (grv "add" node (grv "select" (grv "ult" (grv "const" :imm 12) (judge-x)) (grv "const" :imm 1) (grv "const" :imm 0))))

(defmacro toy-judge (name &rest more)
  `(define-judge ,name :size (16 8) :states 4 :lines 2 :words 2
     :state ((toy-state)) :line ((y) (toy-inputs)) :say ((toy-say)) :today ((x y) (toy-pixel x y)) ,@more))

(toy-judge no-fault :made ((x y) (toy-program x y)) :graph ((toy-graph)) :without 3)
(toy-judge no-graph :made ((x y) (toy-program x y)) :without 3)
(toy-judge no-program :graph ((toy-graph)))
;; a pixel out of the machine's memory and its tables: a byte at any place, a table's dword
(defconstant +toy-memory+ 4096)
(define-judge no-fault-memory :size (16 8) :states 4 :lines 2
  :state ((setq *judge-memory-at* +toy-memory+ *judge-memory-bytes* 256)
          (dotimes (i 64) (mem-write 32 (+ +toy-memory+ (* 4 i)) (wrap 32 (judge-random)) :le))
          (dotimes (i 16) (setf (aref *judge-banks* (+ +gf-bank+ i)) (wrap 32 (judge-random)))))
  :line ((y) (toy-inputs))
  :today ((x y) (wrap 32 (+ (mem-read 8 (+ +toy-memory+ (logand (judge-in 0 x) 255)))
                            (aref *judge-banks* (+ +gf-bank+ (ash (judge-in 0 x) -6))))))
  :graph ((grv "add" (judge-byte (grv "add" (grv "const" :imm +toy-memory+) (grv "and" (judge-input 0) (grv "const" :imm 255))))
               (judge-table (grv "shr" (judge-input 0) (grv "const" :imm 6))))))
;; three pixels of each line
(toy-judge wrong-graph :graph ((toy-later (toy-graph))))
;; the second word alone
(toy-judge wrong-word :graph ((let ((n (toy-graph))) (declare (type u32 n)) (judge-give-node 1 (toy-later (judge-input 0))) n)))
(toy-judge wrong-program :made ((x y) (logxor (toy-program x y) (if (= x 15) 128 0))))
;; a pixel in four drawn, and said
(define-judge some-drawn :size (16 8) :states 1 :lines 8 :today ((x y) (when (= (mod x 4) 0) (judge-drawn)) y) :made ((x y) y))
;; an instruction that no state reaches
(toy-judge idle-instruction :made ((x y) (toy-program x y)) :without 4)
;; a word that is no instruction, whose number is a decoder's -1: the program runs it, for the machine to refuse
(declaim (type u32 *toy-refused*))
(defparameter *toy-refused* 0 "how often the machine refused it")
(toy-judge refused-word :made ((x y) (progn (unless (judge-left-out-p (wrap 32 -1)) (setq *toy-refused* (+ *toy-refused* 1)))
                                            (toy-program x y))))
;; a graph that GRVRUN does not run
(toy-judge refused-graph :graph ((grv "image-load" (grv "state0" :imm 0) (judge-x) (judge-y))))
;; today's code gives 0 for a shift by 32 or more, and so does the evaluator: only the second run sees it
(define-judge undefined-decides :size (16 8) :states 1 :lines 2
  :state ((toy-state)) :today ((x y) (if (>= (+ x 20) 32) 0 (wrap 32 (ash 1 (+ x 20)))))
  :graph ((grv "shl" (grv "const" :imm 1) (grv "add" (judge-x) (grv "const" :imm 20)))))
;; the same shift where nobody needs it
(define-judge undefined-idle :size (16 8) :states 1 :lines 2
  :state ((toy-state)) :today ((x y) (if (>= (+ x 20) 32) 7 (wrap 32 (ash 1 (+ x 20)))))
  :graph ((let ((n (grv "add" (judge-x) (grv "const" :imm 20))))
            (declare (type u32 n))
            (grv "select" (grv "ult" n (grv "const" :imm 32)) (grv "shl" (grv "const" :imm 1) n) (grv "const" :imm 7)))))

(define-entry main "main" ()
  (let ((faults 0))
    (declare (type u32 faults))
    ;; (gives JUDGE N M R): N, M more for each back end that compares (one that runs later does not), R more for each;
    ;; :more, at least N
    (macrolet ((gives (judge n &optional (m 0) (r 0))
                 (let ((want (if (eq m :more)
                                 n
                                 (+ n (* m (count-if-not (lambda (h) (getf (rest h) :later)) *judge-hosts*)) (* r (length *judge-hosts*))))))
                   `(let ((got (,judge)))
                      (declare (type u32 got))
                      (unless (,(if (eq m :more) '>= '=) got ,want)
                        (setq faults (+ faults 1))
                        (host-write-string ,(format nil "FAULT: ~(~A~) must give ~D, gives " judge want))
                        (host-write-udec got) (host-newline))))))
      (gives no-fault 0)
      (gives no-graph 0)
      (gives no-program 0)
      ;; 4 states of 2 lines, 3 pixels a line: the graph, the optimized graph
      (gives wrong-graph 48 24)
      (gives wrong-word 48 24)
      (gives wrong-program 8)
      (gives idle-instruction 1)
      (gives some-drawn 0)
      (gives undefined-idle 0)
      ;; 2 lines need one, in both graphs; what a back end draws there is its own affair
      (gives undefined-decides 4 :more)
      (gives refused-graph 1 0 4)
      (gives no-fault-memory 0)
      (gives refused-word 0)
      (host-write-string "refused-word: refused ") (host-write-udec *toy-refused*) (host-write-string " times") (host-newline)
      (unless (= *toy-refused* 128)
        (setq faults (+ faults 1))
        (host-write-string "FAULT: a word that is no instruction must be refused in each of the 128 pixels") (host-newline)))
    (when (= faults 0) (host-write-string "every fault found") (host-newline))
    (if (= faults 0) 0 1)))

#-ctil (main)
