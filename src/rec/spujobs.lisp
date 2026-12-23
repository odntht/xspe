;;;; spujobs.lisp - the program of an SPU that takes jobs from another processor, written from a description of the jobs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; DEFINE-SPU-JOBS has the jobs' form as data: where an entry is, what each kind of job does, and where the mark goes
;;;; that says it is done. It names no guest, no instruction, no channel and no order.
;;;;
;;;; An entry is four words. The first has the job's kind in its low bits and above them its number, which is another one
;;;; for each job and never 0. The SPU watches the entry's line; the mark is that word again, in the line of the marks.
;;;; A kind is a list of steps:
;;;;
;;;;   (:get LOCAL MAIN BYTES)   main memory to the local store
;;;;   (:put LOCAL MAIN BYTES)   the other way
;;;;   (:begin MAIN)             the entry's first quadword to MAIN, in main memory before anything that the job puts after it:
;;;;                             where the thread ended with no mark, whether the job had begun to write
;;;;   (:enter LOCAL)            a program in the local store: every register but r1 is its own, the way back in r0; it
;;;;                             touches no channel and none of the 512 bytes at :OWN
;;;;   (:leave CODE)             the thread's end, after the mark: its status in the mailbox, a stop with this code
;;;;
;;;; With (:ranges (FROM . TO) ...) in place of BYTES a step moves these pieces of LOCAL and MAIN alone, both alike; those
;;;; that are cheaper as one transfer are one (SPU-DMA-TIME-NS).
;;;; LOCAL, MAIN and BYTES are each a number, (:word N) of the entry, or for MAIN one of the addresses that the thread was
;;;; given, or (NAME OFFSET). They are in r3 and up, 64 bits each, the upper half 0. BYTES is a multiple of 16, and so are
;;;; both addresses (*SPU-COMMANDS*).
;;;;
;;;; The order comes from the facts (src/isa/spu: *SPU-CHANNELS*, *SPU-COMMANDS*, *SPU-ENDS*). A transfer is waited for only
;;;; where the SPU itself uses what it moves: before a program is entered, and before the mark's own place is written
;;;; again. What another processor sees in order is a fence's: the mark after all that the job put. Where the queue of
;;;; commands is full its channel waits by itself, so no count is kept. New code is entered after the instruction that
;;;; ends what was fetched before.
;;;;
;;;; Still by hand: that a line is watched (:LINE) and no mailbox read, which wait.lisp's times could decide.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *spu-jobs* nil "the description being written, DEFINE-SPU-JOBS's plist")
  (defvar *spu-jobs-out* nil "the ways, :get or :put, of the transfers that nothing has waited for yet")
  (defvar *spu-jobs-begun* nil "T: a :begin went out and no transfer after it yet, which the MFC then keeps behind it")
  (defvar *spu-jobs-entry* nil "T: the register ENTRY has the entry's first quadword; a program that ran may have changed it")

  (defun spu-jobs-own (k) "the address of the K-th quadword of the program's own" (+ (getf *spu-jobs* :own) (* 16 k)))
  (defun spu-jobs-given (name) (or (position name (getf *spu-jobs* :given)) (error "a job names ~S; the thread is given ~S" name (getf *spu-jobs* :given))))
  (defun spu-jobs-given-in (name) "the register that has it when the thread starts" (intern (format nil "GIVEN-~A" name) :rec))
  (defun spu-jobs-last () "where the last entry's first quadword stands" (spu-jobs-own (length (getf *spu-jobs* :given))))
  (defun spu-jobs-kind-bits (jobs) (integer-length (1- (length (getf jobs :kinds)))))


  (defun spu-jobs-value (to x)
    "TO: the operand X of a step, in its first word"
    (cond ((integerp x) (spu-let-word to x))
          ((symbolp x) (spu-do :load-abs to (ash (spu-jobs-own (spu-jobs-given x)) -2)))
          ((eq (car x) :word)
           (unless *spu-jobs-entry* (spu-do :load-abs 'entry (ash (spu-jobs-last) -2)) (setq *spu-jobs-entry* t))
           (if (= (second x) 0) (spu-move to 'entry) (spu-turn to 'entry (* 32 (second x)))))
          (t (spu-jobs-value to (first x))
             (unless (eql (second x) 0) (spu-let to `(vmap 32 (lambda (a) (wrap 32 (+ a ,(second x)))) (:reg ,to)))))))

  (defun spu-jobs-tell (what value)
    "VALUE, a number or a register's name, to the channel that carries WHAT; nothing where the channel has it anyway"
    (let ((row (isa.spu::spu-channel-for what)))
      (unless (and (integerp value) (eql value (getf (cddddr row) :else)))
        (when (integerp value) (spu-let-word 'told value) (setq value 'told))
        (spu-do :channel-write (second row) value))))

  (defun spu-jobs-ended (how)
    "wait until the SPU knows that what ends by HOW (*SPU-ENDS*) is over"
    (let ((end (cdr (assoc how isa.spu::*spu-ends*))))
      (when (getf end :ask) (apply #'spu-jobs-tell (getf end :ask)))
      (spu-do :channel-read 'ended (second (isa.spu::spu-channel (getf end :read))))))

  (defun spu-jobs-arrived ()
    "what is on its way has come, or is read"
    (when *spu-jobs-out* (spu-jobs-ended :tag) (setq *spu-jobs-out* nil)))

  (defun spu-jobs-command (name bit &rest values)
    "issue the command NAME, with BIT, :fence, :barrier or nil; VALUES (what value ...) are what it takes"
    (let ((facts (cdddr (isa.spu::spu-command name))))
      (dolist (what (getf facts :takes))
        (spu-jobs-tell what (let ((v (getf values what :none))) (if (eq v :none) (error "the command ~A takes ~S" name what) v))))
      (spu-jobs-tell :command (isa.spu::spu-command-word name bit))
      (if (eq (getf facts :ends) :tag)
          (pushnew (if (eq (first (getf facts :moves)) :main) :get :put) *spu-jobs-out*)
          (spu-jobs-ended (getf facts :ends)))))

  (defun spu-jobs-move (way local main bytes &optional fence)
    "a transfer, WAY :get or :put, in as many commands as it takes. It is fenced where one the other way is under way:
     the two may name the same bytes"
    (dolist (x (list local bytes (and (consp main) (not (eq (first main) :word)) (second main))))
      (when (and (integerp x) (/= (logand x 15) 0)) (error "a job's ~(~A~) of ~S bytes between ~S and ~S: ~D is no multiple of 16" way bytes local main x)))
    (let* ((name (if (eq way :get) 'isa.spu::mfc-get 'isa.spu::mfc-put)) (most (getf (cdddr (isa.spu::spu-command name)) :most))
           ;; behind a :begin this transfer and all after it, so one barrier does; it is a fence too
           (bit (if (and *spu-jobs-begun* (eq way :put)) :barrier (and (or fence (set-difference *spu-jobs-out* (list way))) :fence))))
      (when (eq bit :barrier) (setq *spu-jobs-begun* nil))
      (spu-jobs-value 'local local)
      (spu-jobs-value 'main main)
      (cond ((and (integerp bytes) (<= bytes most)) (spu-jobs-command name bit :local 'local :main-high 0 :main 'main :bytes bytes :tag 0))
            (t (let ((again (spu-label)))
                 (spu-jobs-value 'left bytes)
                 (push (list again) *spu-code*)
                 (spu-let 'bytes `(vmap 32 (lambda (a) (if (> a ,most) ,most a)) (:reg left)))
                 (spu-jobs-command name bit :local 'local :main-high 0 :main 'main :bytes 'bytes :tag 0)
                 (dolist (r '(local main)) (spu-let r `(vmap 32 (lambda (a b) (wrap 32 (+ a b))) (:reg ,r) (:reg bytes))))
                 (spu-let 'left '(vmap 32 (lambda (a b) (wrap 32 (- a b))) (:reg left) (:reg bytes)))
                 (spu-do :branch-if-nonzero 'left again))))))

  (defun spu-jobs-ranges (ranges)
    "RANGES ((from . to) ...) in whole quadwords and in order, two of them as one where that is cheaper than both"
    (let ((out nil))
      (dolist (r (sort (mapcar (lambda (r) (cons (logandc2 (car r) 15) (logandc2 (+ (cdr r) 15) 15))) ranges) #'< :key #'car) (reverse out))
        (flet ((price (from to) (isa.spu::spu-dma-time-ns (- to from) :wait-p nil)))
          (let ((last (first out)))
            (if (and last (<= (price (car last) (max (cdr last) (cdr r))) (+ (price (car last) (cdr last)) (price (car r) (cdr r)))))
                (setf (first out) (cons (car last) (max (cdr last) (cdr r))))
                (push r out)))))))

  (defun spu-jobs-step (step)
    (ecase (first step)
      ((:get :put)
       (if (and (consp (fourth step)) (eq (first (fourth step)) :ranges))
           (loop for (from . to) in (spu-jobs-ranges (rest (fourth step)))
                 do (spu-jobs-move (first step) (+ (second step) from) (list (third step) from) (- to from)))
           (apply #'spu-jobs-move step)))
      (:begin (spu-jobs-move :put (spu-jobs-last) (second step) 16) (setq *spu-jobs-begun* t))
      (:enter (spu-jobs-arrived)
              (spu-let-word 'program (second step))
              (spu-do :fetch-again)
              (spu-do :call 'program 'link)
              (setq *spu-jobs-entry* nil))))

  (defun spu-jobs-words (jobs)
    "-> the words of the program for JOBS, for its place, where it is entered"
    (setq *spu-jobs* jobs *spu-jobs-out* nil *spu-code* nil *spu-cold* nil *spu-resident* (make-hash-table :test 'equal)
          *spu-registers* (list* '(caller-stack . 1) '(link . 0) (loop for g in (getf jobs :given) for r from 3 collect (cons (spu-jobs-given-in g) r))))
    (let ((seen (+ (getf jobs :own) 256)) (last (ash (spu-jobs-last) -2)) (bits (spu-jobs-kind-bits jobs)) (kinds (getf jobs :kinds)))
      (unless (eq (getf jobs :wait) :line) (error "jobs that wait by ~S: only :line is written yet" (getf jobs :wait)))
      ;; the addresses to the program's own, as a job's program may use every register; no job was seen
      (dolist (g (getf jobs :given))
        (spu-turn 'main (spu-jobs-given-in g) 32)
        (spu-do :store-abs 'main (ash (spu-jobs-own (spu-jobs-given g)) -2)))
      (spu-let-word 'entry 0)
      (spu-do :store-abs 'entry last)
      ;; every command has the tag 0, and the wait asks for it alone
      (spu-jobs-tell (getf (cdr (assoc :tag isa.spu::*spu-ends*)) :select) 1)
      (push '(:next) *spu-code*)
      (spu-let-word 'local seen)
      (spu-jobs-value 'main (getf jobs :queue))
      (spu-do :load-abs 'done last)
      (push '(:look) *spu-code*)
      (spu-jobs-command 'isa.spu::mfc-getllar nil :local 'local :main-high 0 :main 'main)
      (spu-do :load-abs 'entry (ash seen -2))
      (spu-let 'new '(vmap 32 (lambda (a b) (wrap 32 (- a b))) (:reg entry) (:reg done)))
      (spu-do :branch-if-zero 'new :look)
      ;; the mark of the job before goes out from there
      (setq *spu-jobs-out* '(:put))
      (spu-jobs-arrived)
      (spu-do :store-abs 'entry last)
      (loop for (kind) in (rest kinds) for k from 1
            do (spu-let 'other `(vmap 32 (lambda (a) (logxor (logand a ,(1- (ash 1 bits))) ,k)) (:reg entry)))
               (spu-do :branch-if-zero 'other (list :kind kind)))
      (when (/= (length kinds) (ash 1 bits))
        ;; a kind that is none leaves no mark, so its caller can tell
        (spu-let 'other `(vmap 32 (lambda (a) (logand a ,(1- (ash 1 bits)))) (:reg entry)))
        (spu-do :branch-if-nonzero 'other :next))
      (loop for (kind . steps) in kinds
            do (push (list (list :kind kind)) *spu-code*)
               (setq *spu-jobs-out* nil *spu-jobs-begun* nil *spu-jobs-entry* t)
               (let ((leave (second (assoc :leave steps))))
                 (dolist (s steps) (unless (eq (first s) :leave) (spu-jobs-step s)))
                 (spu-jobs-move :put (spu-jobs-last) (getf jobs :mark) 16 t)
                 (cond (leave
                        (spu-jobs-arrived)
                        (spu-do :load-abs 'entry last)
                        (spu-do :channel-write (second (isa.spu::spu-channel 'isa.spu::spu-wroutmbox)) 'entry)
                        (spu-do :stop leave))
                       (t (spu-do :branch :next)))))
      (setq *spu-code* (spu-with-pool *spu-code*))
      (spu-append-pool (spu-pool-names *spu-code*))
      (spu-number-registers)
      (let* ((words (spu-program-words (getf jobs :at))) (end (+ (getf jobs :at) (* 4 (length words)))))
        (when (and (> end (getf jobs :own)) (< (getf jobs :at) (getf jobs :own)))
          (error "the program of the jobs ends at ~X and runs into its own data at ~X" end (getf jobs :own)))
        words))))

(defmacro define-spu-jobs (name &rest jobs)
  "NAME's jobs, a plist as the head of this file says. For the thread's side:
     (NAME-code to)            the program to guest memory at TO -> its bytes, a multiple of 16
     +NAME-at+                 where in the local store it belongs and is entered
   for who gives the jobs:
     (NAME-word number kind)   an entry's first word, KIND by its name
     +NAME-mark+               from the entry to its mark, in bytes"
  (let* ((words (spu-jobs-words jobs)) (n (length words)) (table (intern (format nil "*~A-WORDS*" name))))
    (flet ((named (form) (intern (format nil form name))))
      `(progn
         (defconstant ,(named "+~A-AT+") ,(getf jobs :at))
         (defconstant ,(named "+~A-MARK+") ,(second (getf jobs :mark)))
         (defmacro ,(named "~A-WORD") (number kind)
           (list 'logior (list 'wrap 32 (list 'ash number ,(spu-jobs-kind-bits jobs)))
                 (or (position kind ',(mapcar #'first (getf jobs :kinds)) :test #'string=) (error "no kind ~S of ~A" kind ',name))))
         (declaim (type (simple-array u32 (,n)) ,table))
         (defparameter ,table (make-array ,n :element-type '(unsigned-byte 32) :initial-contents ',words))
         (defun ,(named "~A-CODE") (to)
           (declare (type u32 to))
           (dotimes (i ,n) (mem-write 32 (+ to (* 4 i)) (aref ,table i)))
           ,(* 4 n))))))
