;;;; grvpixel.lisp - a pixel's instructions as nodes (src/core/bodycut.lisp, grvpixel.lisp): the graph against the executor, both made from one text.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine of this test alone, with what a pixel's rules have: a read through a read, one under a condition, one memory
;;;; under two names, a choice of what is stored, two stores of one pixel, an encoding inside another's.
;;;;
;;;; 1. How a body is cut: its steps, in their order.
;;;; 2. Random programs on random registers and memories, 8 pixels each: every register and every word stored, the
;;;;    graph's (GRVRUN-WAVE) against the executor's. An instruction left out of the graph is seen, so a difference can be.
;;;; 3. The bodies that are refused, each with its reason.

(in-package :isel)

;; what the search does for core's pass
(setq *body-range* (lambda (x facts) (let ((*range-facts* facts)) (const-range x)))
      *body-cover* (lambda (steps kinds) (grv-op-plan steps :u32 kinds))
      *body-nodes* (lambda (plan leafmap) (grv-op-form plan :u32 leafmap))
      *body-prover* #'op-prove-plan-eq)

(defstruct (tpx (:conc-name tpx-))
  (mem (make-array 64 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (64)))
  (lut (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (16)))
  (part (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (spare (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (16)))
  (at 0 :type u32) (c 0 :type u32) (keep 0 :type u32))
(defregs tpx
  (mem :count 64 :width 16 :slot tpx-mem) (target :count 64 :width 16 :alias (mem 0)) (second :count 64 :width 16 :alias (mem 0))
  (lut :count 16 :width 8 :slot tpx-lut)
  (part :count 4 :width 9 :slot tpx-part)
  (at :width 32 :slot tpx-at) (c :width 16 :slot tpx-c) (keep :width 1 :slot tpx-keep) (alive :width 1 :alias (keep 0))
  ;; what the refusals need
  (spare :count 16 :width 8 :slot tpx-spare) (twin :count 16 :width 8 :slot tpx-spare) (low :count 64 :width 8 :alias (mem 0)))

(defisa tpix :width 8 :word 16 :endian :little :state tpx :doc "a pixel of the test's machine")
(defmacro here () `(logand (reg at) 63))
(definsn tpix look "0001 s:2 ----------" (:doc "a texel of 4 bits, through the table")
  (let* ((v (reg lut (logand (ash (reg mem (here)) (- (ash s 2))) 15)))) (set-reg c v)))
(definsn tpix look-first "0001 00 1---------" (:doc "an encoding inside LOOK's: the more exact one is taken")
  (set-reg c (reg mem (here))))
(definsn tpix split "0010 ------------" (:doc "the channels, one of them with a sign on the way")
  (let* ((r (logand (reg c) 31)) (g (logand (ash (reg c) -5) 63)) (d (- r g)))
    (set-reg part 0 r) (set-reg part 1 g) (set-reg part 2 (if (< d 0) (- d) d))))
(definsn tpix mix "0011 a:4 --------" (:doc "with what is there, by A sixteenths, saturated")
  (let* ((old (reg target (here))) (r (min 511 (ash (+ (* (reg part 0) a) (* (logand old 255) (- 16 a))) -3))))
    (set-reg part 0 r)))
(definsn tpix join "0100 ------------" (:doc "the channels in one word")
  (set-reg c (logior (logand (reg part 0) 255) (ash (logand (reg part 1) 255) 8))))
(definsn tpix test "0101 ------------" (:doc "a word with its top bit set is kept")
  (when (logbitp 15 (reg target (here))) (set-reg keep 0)))
(definsn tpix put "0110 ------------" (:doc "the word into the target, where the pixel is alive")
  (let* ((w (reg c)) (p (here))) (when (= (reg alive) 1) (set-reg target p w))))
(definsn tpix put-low "0111 n:3 ---------" (:doc "its low byte at another place, with what is there")
  (let* ((p (logand (+ (reg at) n) 63)) (w (logior (logand (reg second p) #xFF00) (logand (reg c) 255)))) (set-reg second p w)))
(definsn tpix again "1000 n:3 ---------" (:doc "what the memory has now, by its first name")
  (let* ((v (reg mem (logand (+ (reg at) n) 63)))) (set-reg part 3 (logand v 511))))
(definsn tpix beside "1101 ------------" (:doc "the word before the pixel's, where there is one: the test is of the pixel, not of the place")
  (let* ((x (logand (reg at) 7)) (y (logand (ash (reg at) -3) 7)) (v (if (> x 0) (reg mem (+ (* y 8) (- x 1))) 3))) (set-reg c v)))
(defconstant +tpix-mark+ #x4000)
(definsn tpix far "1001 ------------" (:doc "a word that is there, or 7: the place is good under the test alone")
  (let* ((i (logand (ash (reg at) -3) 255)) (v (if (< i 64) (reg mem i) 7))) (set-reg c v)))
(definsn tpix mark "1010 ------------" (:doc "a constant by its name, and a test by one")
  (let* ((marked (/= (logand (reg c) +tpix-mark+) 0)) (dim (and marked (< (reg part 1) 20)))
         (w (if dim (logand (reg c) (lognot +tpix-mark+)) (logior (reg c) +tpix-mark+))) (k (if marked 0 (reg keep))))
    (set-reg c (wrap 16 w)) (set-reg keep k)))
(definsn tpix step "1011 ------------" (:doc "the pixel's place is another: no pixel does that, a program that does is no graph")
  (set-reg at (logand (+ (reg at) 1) 63)))
(definsn tpix own "1100 ------------" (:doc "the word that the pixel has drawn, by the name that it draws by")
  (let* ((v (reg target (here)))) (set-reg c v)))
(define-executor tpix-step tpix)
(define-decoder tpix-number tpix)

(flet ((show (name)
         (multiple-value-bind (steps operands) (body-cut (insn-body (find-insn 'tpix name)) 'tpx)
           (format t "~A, of ~{~A~^ ~}~%~{   ~A~%~}" name (mapcar #'cdr operands) steps))))
  (mapc #'show '(look mix put put-low far)))

;;; ---- the graph and the executor -------------------------------------------------------------------

(defmacro tpix-word (memory place)
  (if (eq memory 'lut) `(pixel-buffer-word 1 8 ,place) `(pixel-buffer-word 0 16 ,place)))
(define-pixel-nodes tpix-nodes tpix :read tpix-word)

(defvar *px* (make-tpx))
(defvar *pseed* 20261222)
(declaim (type u64 *pseed*))
(defun pany (n)
  (setq *pseed* (ldb (byte 64 0) (+ (* *pseed* 6364136223846793005) 1442695040888963407)))
  (mod (ash *pseed* -24) n))
(defun grvrun-load (binding addr)
  (declare (type u32 binding addr))
  (if (= binding 1)
      (let ((v 0)) (dotimes (i 4) (setq v (logior v (ash (aref (tpx-lut *px*) (+ addr i)) (* 8 i))))) v)
      (logior (aref (tpx-mem *px*) (ash addr -1)) (ash (aref (tpx-mem *px*) (+ (ash addr -1) 1)) 16))))

(defparameter *pregs* '((at 32) (c 16) (keep 1) (part 9 0) (part 9 1) (part 9 2) (part 9 3)))
(defmacro pnode (k) `(aref *pnodes* (case ,k ,@(loop for (f nil n) in *pregs* for k from 0 collect `(,k (pixel-register tpix-nodes ,f ,n))))))
(defvar *pnodes* (make-array (pixel-registers tpix-nodes) :element-type 'u32 :initial-element 0))
(defun pget (k) (case k (0 (tpx-at *px*)) (1 (tpx-c *px*)) (2 (tpx-keep *px*)) (t (aref (tpx-part *px*) (- k 3)))))
(defun pset (k v) (case k (0 (setf (tpx-at *px*) v)) (1 (setf (tpx-c *px*) v)) (2 (setf (tpx-keep *px*) v)) (t (setf (aref (tpx-part *px*) (- k 3)) v))))
(defvar *pframe* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *pbanks* (make-array 4096 :element-type 'u32 :initial-element 0))
(defun pout (k l) (aref *pframe* (+ +gf-out+ (* 8 k) l)))

(defvar *pfields* nil "true: a word's fields come from a node, and the graph is made from other words of the same instructions")
(defun pother (w)
  "a word of W's instruction with other fields"
  (loop (let ((o (logxor w (logand (pany 65536) (lognot (insn-mask (nth (tpix-number w) (isa-insn-list 'tpix))))))))
          (when (= (tpix-number o) (tpix-number w)) (return o)))))
(defun ppixels (program &optional without)
  "PROGRAM on 8 random pixels, a memory each -> are the graph's registers and memory the executor's? :NONE when the
   program is no graph, for a second place of a memory that it stores to"
  (dotimes (i 64) (setf (aref (tpx-mem *px*) i) (pany 65536)))
  (dotimes (i 16) (setf (aref (tpx-lut *px*) i) (pany 256)))
  (let ((values (loop for (nil w) in *pregs* collect (loop repeat 8 collect (pany (ash 1 w))))) (same t) (before (copy-seq (tpx-mem *px*))))
    (grv-reset)
    (pixel-begin)
    (dotimes (k 7) (setf (pnode k) (grv-node (grv-kind "input") +grv-u32+ k 0 0 0 0)))
    (loop for w in program for i from 0
          do (when *pfields*
               (unless (= (tpix-nodes-kind w) (tpix-number w)) (error "~X is the instruction ~D" w (tpix-nodes-kind w)))
               (setf (aref *pbanks* (+ +gf-bank+ i)) w (aref *pixel-word-nodes* 0) (grv "cbank" (pixel-const i) :imm 1) *pixel-word-n* 1))
             (unless (eql i without) (tpix-nodes (if *pfields* (pother w) w) *pnodes*)))
    (setq *pixel-word-n* 0)
    (when (= *pixel-why* 3) (return-from ppixels :none))
    (unless (= *pixel-why* 0) (error "no graph: ~D" *pixel-why*))
    (let ((s (grv "state0" :imm 0)) (slot 0))
      (flet ((out (v) (setq s (grv-node (grv-kind "output") +grv-state+ slot s v 0 2)) (incf slot)))
        (dotimes (k 7) (out (pnode k)))
        (dotimes (i *pixel-store-n*)
          (out (aref *pixel-store-place* i)) (out (aref *pixel-store-value* i)) (out (aref *pixel-store-when* i))))
      (grv-root s))
    (setf (aref *pframe* +gf-ctl+) 255 (aref *pframe* (+ +gf-ctl+ 1)) 255)
    (loop for vs in values for k from 0
          do (loop for v in vs for l from 0 do (setf (aref *pframe* (+ +gf-in+ (* 8 k) l)) v)))
    (grvrun-prepare)
    (unless (= (grvrun-wave *pframe* *pbanks* 0 0 0 0) 0) (error "the graph was not run"))
    (dotimes (l 8)
      (loop for vs in values for k from 0 do (pset k (nth l vs)))
      (let ((after (copy-seq before)))
        ;; the graph's stores, in their order
        (dotimes (i *pixel-store-n*)
          (when (/= (pout (+ 9 (* 3 i)) l) 0) (setf (aref after (pout (+ 7 (* 3 i)) l)) (pout (+ 8 (* 3 i)) l))))
        (dolist (w program) (tpix-step *px* w))
        (dotimes (k 7) (unless (= (pget k) (pout k l)) (setq same nil)))
        (unless (equalp after (tpx-mem *px*)) (setq same nil))
        (replace (tpx-mem *px*) before)))
    same))

(defun pword (i)
  (loop (let ((w (logior (insn-match i) (logand (pany 65536) (lognot (insn-mask i))))))
          (when (= (tpix-number w) (insn-index i)) (return w)))))
(let ((insns (isa-insn-list 'tpix)))
  (dolist (i insns)
    (format t "~A: ~D of 40 words as the executor~%" (insn-name i) (loop repeat 40 count (ppixels (list (pword i))))))
  (flet ((program () (loop repeat (+ 2 (pany 6)) collect (pword (nth (pany (length insns)) insns)))))
    (let ((r (loop repeat 300 collect (ppixels (program)))))
      (format t "random programs: ~D of 300 as the executor, ~D that are no graph, ~D wrong~%" (count t r) (count :none r) (count nil r)))
    (setq *pfields* t)
    (let ((r (loop repeat 300 collect (ppixels (program)))))
      (format t "with the fields from a node: ~D of 300 as the executor, ~D that are no graph, ~D wrong~%" (count t r) (count :none r) (count nil r)))
    (setq *pfields* nil)
    (format t "a store read back by the other name, and by its own: ~A~%"
            (loop repeat 40 always (ppixels (list (pword (find-insn 'tpix 'put)) (logior #x8000 (logand (pany 65536) 511)) (pword (find-insn 'tpix 'test))))))
    (format t "with an instruction left out of the graph: ~A~%"
            (if (> (loop repeat 100 count (not (let ((p (program))) (ppixels p (pany (length p)))))) 50) "seen" "NOT SEEN"))))

;;; ---- a field's bits, from a word of several nodes ----------------------------------------------------

(let ((wrong 0) (word (logior (pany (ash 1 40)) (ash (pany (ash 1 40)) 40) (ash (pany (ash 1 40)) 80))))
  (dotimes (k 4) (setf (aref *pbanks* (+ +gf-bank+ k)) (ldb (byte 32 (* 32 k)) word)))
  (dotimes (at 96)
    (let ((widths '(1 5 16 24 31 32)))
      (grv-reset)
      (dotimes (k 4) (setf (aref *pixel-word-nodes* k) (grv "cbank" (pixel-const k) :imm 1)))
      (setq *pixel-word-n* 4)
      (let ((s (grv "state0" :imm 0)))
        (loop for w in widths for slot from 0 do (setq s (grv-node (grv-kind "output") +grv-state+ slot s (pixel-field 0 at w) 0 2)))
        (grv-root s))
      (setq *pixel-word-n* 0)
      (setf (aref *pframe* +gf-ctl+) 255 (aref *pframe* (+ +gf-ctl+ 1)) 255)
      (grvrun-prepare)
      (unless (= (grvrun-wave *pframe* *pbanks* 0 0 0 0) 0) (error "the graph was not run"))
      (loop for w in widths for slot from 0 do (unless (= (pout slot 0) (ldb (byte w at) word)) (incf wrong)))))
  (format t "fields of 6 widths at 96 places of a word of 128 bits: ~D wrong~%" wrong))

;;; ---- the refusals ---------------------------------------------------------------------------------

(defun prefused (name body)
  (multiple-value-bind (steps operands) (body-cut (list body) 'tpx)
    (let ((form (and steps (core::pixel-insn-form (list (find-insn 'tpix 'look) steps operands) 'tpix (mapcar #'car operands) '(mem lut) 'tpix-word))))
      (format t "~A: ~A~%" name (if form "NOT REFUSED" *body-cut-why*)))))
(prefused "a read after a write, by the other name" '(let* ((v (reg c))) (set-reg target (here) v) (set-reg part 3 (logand (reg mem (here)) 511))))
(prefused "the same by one name" '(let* ((v (reg c))) (set-reg mem (here) v) (set-reg c (reg mem (here)))))
(prefused "two files of one slot" '(set-reg c (reg twin (logand (reg at) 15))))
(prefused "a view of a part of a word" '(set-reg c (reg low (here))))
(prefused "a place outside" '(set-reg c (reg mem (logand (reg at) 127))))
(prefused "a place outside, held by a test of another" '(set-reg c (if (< (reg part 0) 64) (reg mem (logand (reg at) 127)) 0)))
(prefused "a write wider than its register" '(set-reg part 0 (reg c)))
(prefused "a call that writes nobody knows what" '(progn (set-reg c 1) (go-on)))
(prefused "a value that has no plan" '(set-reg c (integer-length (reg c))))

(prefused "a write inside a value" '(set-reg c (let ((v (reg at))) (set-reg keep 1) (logand v 255))))
(prefused "one inside a WHEN that is a value" '(set-reg c (when (= (reg keep) 1) (set-reg keep 0) 5)))
(prefused "one inside a CASE" '(set-reg c (case (reg keep) (0 (set-reg keep 1) 5) (t 6))))

;;; ---- a memory that a program stores to, under the same name at a second place ---------------------

(defun pplaces (name &rest words)
  "is the program of WORDS, (instruction field), a graph?"
  (grv-reset)
  (pixel-begin)
  (dotimes (k 7) (setf (pnode k) (grv-node (grv-kind "input") +grv-u32+ k 0 0 0 0)))
  (loop for (i n) in words do (tpix-nodes (logior (insn-match (find-insn 'tpix i)) (ash (or n 0) 9)) *pnodes*))
  (format t "~A: ~A~%" name (case *pixel-why* (0 "a graph") (3 "no graph, a second place") (t *pixel-why*))))
(pplaces "drawn, and read back" '(put) '(own))
(pplaces "read, and drawn" '(own) '(put))
(pplaces "the place stepped between the two" '(put) '(step) '(own))
(pplaces "the neighbour's word first" '(own) '(step) '(put))
(pplaces "two places of a memory that this program does not store to" '(own) '(step) '(own))
(pplaces "one place by the same field" '(put-low 1) '(put-low 1))
(pplaces "two places by one name" '(put-low 1) '(put-low 2))
(pplaces "a neighbour's word by a view's name" '(put) '(again 1))

;;; ---- what an instruction can reach (src/core/pixelreach.lisp) --------------------------------------

;; MEM as 8 rows of 8 words: the instruction reads two rows of it, from row 2 B on
(defisa treach :width 8 :word 16 :endian :little :state tpx :doc "a reader")
(definsn treach fetch "0001 b:2 ----------" (:doc "a word of two rows")
  (let* ((v (reg mem (logior (ash b 4) (logand (reg part 0) 15))))) (set-reg c v)))
(definsn treach idle "0010 ------------" (:doc "reads nothing") (set-reg c 0))
(defun preach (name &rest insns)
  (eval `(define-pixel-reach treach-meets treach (mem 8 8) ,@insns))
  (format t "~A: ~A~%" name (or (some (lambda (c) (core::pixel-reach-wrong 'treach 'tpx c)) (core::pixel-cuts 'treach)) "proved")))
(preach "two rows" '(fetch 0 (ash b 1) 8 2))
(preach "one row" '(fetch 0 (ash b 1) 8 1))
(preach "seven words of them" '(fetch 0 (ash b 1) 7 2))
(preach "not declared")
(preach "two rows again" '(fetch 0 (ash b 1) 8 2))
(let ((wrong 0) (met 0))
  ;; every box of the memory, also around its edges, against the words themselves
  (dotimes (b 4)
    (dotimes (x 8) (dotimes (y 8) (loop for w from 1 to 8 by 3 do (loop for h from 1 to 8 by 3 do
      (let ((want 0) (got (treach-meets (logior #x1000 (ash b 10)) x y (+ x w) (+ y h))))
        (dotimes (i w) (dotimes (j h) (when (= (floor (mod (+ y j) 8) 2) b) (setq want 1))))
        (incf met got)
        (unless (= got want) (incf wrong))))))))
  (format t "boxes of the memory that meet the two rows: ~D of 2304, ~D wrong; an instruction that reads nothing: ~D~%" met wrong (treach-meets #x2000 0 0 8 8)))
