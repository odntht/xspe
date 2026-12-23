;;;; rspspu.lisp - the RSP's instructions run by one of the PS3's SPUs, for a kit on LV2.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; RSP-RUN-CYCLES (sp.lisp) asks *RSP-RUNNER* who runs the RSP; here that is an SPU's thread, which takes jobs. Its programs
;;;; are the recompiler's (the switch rec-spu, src/rec/rspspu.lisp, "a program"): one for each content of IMEM, which
;;;; grows where the RSP goes. The program that takes the jobs is written from their description there (RSP-SPU-JOBS).
;;;;
;;;; It is so by itself in such a kit; --no-rsp-spu leaves the RSP to the PPU. Where LV2 gives no SPU, its answer is said and
;;;; the PPU runs the RSP.
;;;;
;;;; A job: the RSP's registers go to a page of guest memory, the SPU fetches it and DMEM, runs at most as many
;;;; instructions as the RSP may, stops before one that is the PPU's (BREAK, a COP0 access that does something) and writes
;;;; both back. All of COP0, DMA and IMEM stays sp.lisp's. COP0's other registers are words behind the state.
;;;;
;;;; Who sees what when: the PPU writes the pages, then SYNC, then the job's word, which the SPU watches; the SPU writes the
;;;; pages, then its answer, which a fence keeps behind them; the PPU reads the answer, then SYNC, then the pages.
;;;;
;;;; A job costs the PPU what 28 instructions of the RSP's cost it (+SPU-JOB-COSTS+), so where the RSP only waits, in a small loop
;;;; or in turns of a few instructions, the PPU is the better one. No job goes out when not one block of it fits into the turn.
;;;; And there is an account: a job pays in what it ran beyond its cost, a step of the PPU's takes one. When it is empty the PPU
;;;; runs the RSP by its own blocks for a while, twice as long each time until jobs pay again (SPU-ACCOUNT). It counts
;;;; instructions and asks no clock, so a run is the same each time.
;;;;
;;;; --rsp-spu-check: the PPU runs each job's instructions again from the same start and compares registers and DMEM; its
;;;; own result stands. The first that differs is said, with where it began.
;;;;
;;;; The pages are in guest memory, which a save state has whole; a kit on LV2 has no save states. One that gets them ends the
;;;; thread before a load, as the job's line would come back with an old job.

(in-package :sys.n64)

(defconstant +spu-line+ #x04010000)    ; the PPU's 128 bytes: the job; the SPU's behind it: the answer
(defconstant +spu-begun+ #x04010100)   ; the SPU's: the last job that began to write its pages back
(defconstant +spu-args+ #x04010200)    ; what LV2 reads of the thread: image, segment, attributes, names
(defconstant +spu-state+ #x04011000)   ; the RSP's state as the programs have it, COP0's words, the job's line (genspu.lisp)
(defconstant +spu-ppu+ #x04012000)     ; --rsp-spu-check: the PPU's state after the same instructions
(defconstant +spu-start+ #x04013000)   ; DMEM before the job
(defconstant +spu-dmem+ #x04014000)    ; DMEM as the SPU left it
(defconstant +spu-jobs+ #x04016000)    ; the program that takes the jobs, up to 2 KiB
(defconstant +spu-tables+ #x04020000)  ; the shuffle tables, 72 KiB, on their way to the local store
(defconstant +spu-programs+ #x04040000) ; the programs, each +SPU-PROGRAM-ROOM+ bytes, number 0 is none
(defconstant +spu-program-room+ #x2B000)
(defconstant +spu-program-most+ 46)

;; measured on the console: a job without what it runs takes 4.2 microseconds of the PPU's, one of the RSP's instructions there
;; 0.15 on the average of a game's pictures
(defconstant +spu-job-costs+ 28)
(defconstant +spu-account-most+ 4096)  ; what the account holds: some hundred jobs in a row that do not pay
(defconstant +spu-account-again+ 128)  ; what it begins with after a while of the PPU's: to a block's end, and some jobs
(defconstant +spu-while-least+ 1024)   ; that while, in instructions, the first time
(defconstant +spu-while-most+ 16384)   ; and at most: a program that begins to work waits as long for the SPU, 2.5 ms

(defmacro spu-rec (name &rest args) "NAME of the recompiler for the SPU, a second one in this kit" `(,(intern name :rec-spu) ,@args))
(defmacro spu-rec-n (name) "its constant NAME" (intern name :rec-spu))
(defmacro spu-head (program name) "what PROGRAM's head has at NAME" `(mem-read 32 (+ ,program (spu-rec-n ,name))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; the state's slots before and behind those that a program of the RSP's reads or writes, for their offsets
  (defparameter *spu-slots*
    '((gpr 8 32) (:skip 8 32) (:skip 8 4) (:skip 4) (pc 4) (npc 4) (nnpc 4) (bd 1) (jmp 1) (:skip 1) (:skip 8)
      (:skip 4 32) (:skip 4 32) (:skip 4) (:skip 4) (:skip 4 32) (:skip 4 32) (:skip 4 128) (:skip 1) (:skip 1) (:skip 8)
      (:skip 1) (:skip 1) (:skip 4 16) (:skip 4 192) (:skip 4 4) (rspvr 16 32) (rspacch 16) (rspaccm 16) (rspaccl 16)
      (rspvco 2) (rspvcc 2) (rspvce 1) (rspdivin 2) (rspdivout 2) (rspdph 1)))
  (defun spu-slots (emit &optional (which :all))
    "EMIT called with (accessor offset bytes elements) of each slot that counts; WHICH :SCALARS or :VECTORS, those alone"
    (let ((at 0) (out nil))
      (dolist (s *spu-slots* (nreverse out))
        (destructuring-bind (name bytes &optional n) s
          (setq at (* bytes (ceiling at bytes)))
          (unless (or (eq name :skip)
                      (not (eq which (cond ((eq which :all) :all) ((string= (subseq (format nil "~A   " name) 0 3) "RSP") :vectors) (t :scalars)))))
            (push (funcall emit (intern (format nil "MIPS-~A" name) :isa.mips) at bytes n) out))
          (incf at (* bytes (or n 1))))))))

(defmacro spu-state-put (cpu page &optional (which :all))
  "CPU's registers, or WHICH of them (SPU-SLOTS), to the state at PAGE"
  `(progn
     ,@(spu-slots (lambda (f at bytes n)
                    (flet ((put (value off)
                             (if (= bytes 16)
                                 `(let ((v ,value))
                                    (declare (type (unsigned-byte 128) v))
                                    (mem-write 64 ,off (ldb (byte 64 64) v)) (mem-write 64 (+ ,off 8) (ldb (byte 64 0) v)))
                                 `(mem-write ,(* 8 bytes) ,off ,value))))
                      (if n
                          `(dotimes (i ,n) ,(put `(aref (,f ,cpu) i) `(+ ,page ,at (* ,bytes i))))
                          (put `(,f ,cpu) `(+ ,page ,at))))) which)
     nil))

(defmacro spu-state-take (cpu page &optional (which :all))
  "the state at PAGE, or WHICH of it, to CPU's registers"
  `(progn
     ,@(spu-slots (lambda (f at bytes n)
                    (flet ((get-it (off)
                             (if (= bytes 16)
                                 `(logior (ash (the (unsigned-byte 128) (mem-read 64 ,off)) 64) (mem-read 64 (+ ,off 8)))
                                 `(mem-read ,(* 8 bytes) ,off))))
                      (if n
                          `(dotimes (i ,n) (setf (aref (,f ,cpu) i) ,(get-it `(+ ,page ,at (* ,bytes i)))))
                          `(setf (,f ,cpu) ,(get-it `(+ ,page ,at)))))) which)
     nil))

(defmacro spu-state-differs-body ()
  `(progn
     ,@(spu-slots (lambda (f at bytes n)
                    (let ((w (min 64 (* 8 bytes))) (k (* (or n 1) (if (= bytes 16) 2 1))))
                      (if (string= (symbol-name f) "MIPS-NNPC")
                          nil
                          `(dotimes (i ,k)
                             (let ((off (+ ,at (* ,(floor w 8) i))))
                               (declare (type u32 off))
                               (when (/= (mem-read ,w (+ a off)) (mem-read ,w (+ b off))) (return-from spu-state-differs off))))))))
     #xFFFFFFFF))

(defun spu-state-differs (a b)
  "the offset of the first slot in which the states at A and B differ, or FFFFFFFFh; nnpc is nobody's between two steps"
  (declare (type u32 a b))
  (spu-state-differs-body))

(defmacro spu-must (call &rest args)
  "LV2's CALL, without which there is no SPU: its error is said, and SPU-THREAD-START ends"
  `(when (/= (multiple-value-bind (r) (os.lv2::lv2-call (,call "the RSP's SPU") ,@args) r) 0)
     (return-from spu-thread-start -1)))

(declaim (type s32 *spu-account*) (type u32 *spu-while* *spu-next-while*) (type u64 *spu-whiles* *spu-while-ran*)
         (type u8 *spu-check* *spu-ready* *spu-away* *spu-jumped*) (type u64 *spu-until*)
         (type u32 *spu-seq* *spu-group* *spu-loaded* *spu-now* *spu-count* *spu-bad* *spu-stop*)
         (type u64 *spu-inside* *spu-ppu-vectors* *spu-ppu-others* *spu-runs* *spu-ran* *spu-loads* *spu-checked* *spu-finds* *spu-short* *spu-no-code* *spu-dropped* *spu-pieces* *spu-no-run*
               *spu-us-find* *spu-us-write* *spu-us-load* *spu-us-put* *spu-us-wait* *spu-us-take*))
(defparameter *spu-check* 0 "--rsp-spu-check: 1 while the PPU runs each job again")
(defparameter *spu-until* 0 "the field up to which it does")
(defparameter *spu-ready* 0 "1: the thread takes jobs")
(defparameter *spu-seq* 0 "the last job's number")
(defparameter *spu-group* 0)
(defparameter *spu-ppu-vectors* 0 "instructions that are the PPU's, or run there as too few are left, and that name a vector")
(defparameter *spu-ppu-others* 0 "and the others")
(defparameter *spu-away* 0 "1: the RSP's vector registers are on the state's page alone, as the last job left them")
(defparameter *spu-jumped* 0 "1: the last job ended where there is no code yet")
(defparameter *spu-inside* 0 "instructions that the PPU ran as a turn had ended in the middle of a block")
(defparameter *spu-account* +spu-account-most+ "instructions that the jobs have saved the PPU")
(defparameter *spu-while* 0 "instructions for which the PPU still runs the RSP by itself")
(defparameter *spu-next-while* +spu-while-least+ "and for how many the next time")
(defparameter *spu-whiles* 0 "how often") (defparameter *spu-while-ran* 0 "and its instructions in them")
(defparameter *spu-count* 0 "the programs")
(defparameter *spu-now* 0 "the program for what is in IMEM")
(defparameter *spu-loaded* 0 "the program that the SPU has")
(defparameter *spu-bad* 0 "jobs that ended otherwise than the PPU")
(defparameter *spu-stop* #xFFFFFFFF "the RSP's pc before the PPU's instruction at which the last job stopped, FFFFFFFFh: none")
(defparameter *spu-runs* 0) (defparameter *spu-ran* 0) (defparameter *spu-loads* 0) (defparameter *spu-checked* 0)
(defparameter *spu-finds* 0 "how often IMEM was looked at") (defparameter *spu-pieces* 0 "pieces written")
(defparameter *spu-dropped* 0 "how often all programs were dropped for want of room")
(defparameter *spu-short* 0 "runs that ended with too few left for a block") (defparameter *spu-no-code* 0 "and with nothing written there yet")
(defparameter *spu-no-run* 0 "jobs in which nothing ran")
;; where the time goes, in microseconds of the PPU's
(defparameter *spu-us-find* 0 "looking for the program for a new IMEM")
(defparameter *spu-us-write* 0 "writing programs")
(defparameter *spu-us-load* 0 "the SPU fetching them")
(defparameter *spu-us-put* 0 "the registers and COP0's words to their page")
(defparameter *spu-us-wait* 0 "from the job's word to its answer: both pages in, the run, both back")
(defparameter *spu-us-take* 0 "the page back to the registers")
(declaim (type (simple-array u64 (1024)) *spu-own*))
(defparameter *spu-own* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
  "for each word of IMEM, it and the next (a branch's slot) when nothing could be written for them: the PPU's as long as they stand there")
(defmacro spu-two-words (pc) `(logior (ash (the u64 (mem-read 32 (+ +imem+ (logand ,pc #xFFC)))) 32) (mem-read 32 (+ +imem+ (logand (+ ,pc 4) #xFFC)))))
(define-run-variables *spu-account* *spu-while* *spu-next-while* *spu-whiles* *spu-while-ran* *spu-jumped* *spu-inside* *spu-ppu-vectors* *spu-ppu-others* *spu-away* *spu-own* *spu-check* *spu-ready* *spu-seq* *spu-group* *spu-loaded* *spu-now* *spu-count* *spu-bad* *spu-stop* *spu-runs*
  *spu-ran* *spu-loads* *spu-checked* *spu-finds* *spu-short* *spu-no-code* *spu-dropped* *spu-pieces* *spu-no-run* *spu-us-find* *spu-us-write*
  *spu-us-load* *spu-us-put* *spu-us-wait* *spu-us-take*)

(defun spu-addr (ea n) (declare (type u32 ea n)) (wrap 32 (host-dev-guest-addr ea n)))

(defun spu-end ()
  "the thread's end, whatever it does -> 1 when LV2 says that it is gone, so that it writes nothing any more; else 0 (said)"
  (let ((a (+ +spu-args+ 136)) (r 0))
    (declare (type u32 a) (type s64 r))
    (setq r (os.lv2::lv2-call ("sys_spu_thread_group_terminate" "the RSP's SPU" os.lv2::+lv2-estat+) *spu-group* 0))
    ;; the join waits until the thread is gone, so only for one that is ended here or had ended by itself (CELL_ESTAT)
    (when (or (= r 0) (= (wrap 32 r) os.lv2::+lv2-estat+))
      (setq r (os.lv2::lv2-call ("sys_spu_thread_group_join" "the RSP's SPU") *spu-group* (spu-addr a 4) (spu-addr (+ a 4) 4))))
    (os.lv2::host-lv2-sync)
    (setq *spu-ready* 0 *rsp-runner* 0)
    (if (= r 0)
        (progn (os.lv2::lv2-call ("sys_spu_thread_group_destroy" "the RSP's SPU") *spu-group*) (setq *spu-group* 0) 1)
        0)))

(defun spu-lost (word)
  "no answer to the job WORD in time. The PPU runs the RSP from here on, but only once the SPU's thread is gone: one that
   LV2 had only held back would write its job's end over what the PPU has done by then -> 1: the job was done after all;
   0: it had written nothing, and the RSP is where the last job left it. Where neither is sure the run ends"
  (declare (type u32 word))
  (let ((gone (spu-end)))
    (declare (type u8 gone))
    (say 0 "rsp: the SPU gave no answer to job " (udec *spu-seq*) ", " (hex word 8) ", in two seconds")
    (when (= gone 0) (say 0 "rsp: and LV2 did not end its thread"))
    (cond ((and (= gone 1) (= (mem-read 32 (+ +spu-line+ (spu-rec-n "+RSP-SPU-JOBS-MARK+"))) word))
           (say 0 "rsp: the job was done all the same: the PPU runs the RSP from its end on")
           1)
          ((and (= gone 1) (/= (mem-read 32 +spu-begun+) word))
           (say 0 "rsp: the job had written nothing: the PPU runs the RSP from its start on")
           0)
          (t (say 0 "rsp: the job may have written a part of the RSP's memory: the run ends")
             (setq *n64-stop* 4)
             0))))

(defun spu-job (word a b c)
  "the job WORD (SPU-GIVE) with its three words -> 1 when it was done, 0 when the SPU is lost (SPU-LOST)"
  (declare (type u32 word a b c))
  (when (= *spu-ready* 0) (return-from spu-job 0))         ; lost with the job before this one
  (let ((end (+ (run:host-real-usec) 2000000)))
    (declare (type u64 end))
    (mem-write 32 (+ +spu-line+ 4) a) (mem-write 32 (+ +spu-line+ 8) b) (mem-write 32 (+ +spu-line+ 12) c)
    (os.lv2::host-lv2-sync)
    (mem-write 32 +spu-line+ word)
    (loop until (= (mem-read 32 (+ +spu-line+ (spu-rec-n "+RSP-SPU-JOBS-MARK+"))) word)
          do (when (> (run:host-real-usec) end) (return-from spu-job (spu-lost word))))
    (os.lv2::host-lv2-sync)
    1))

(defun spu-next () "the next job's number, never 0" (setq *spu-seq* (+ (logand *spu-seq* #x1FFFFFFF) 1)))
(defmacro spu-give (kind &optional (a 0) (b 0) (c 0))
  "a job of KIND: COPY, B bytes from A to the SPU's local store at C; RUN; END -> 1, or 0 when there was no answer"
  `(spu-job (spu-rec "RSP-SPU-JOBS-WORD" (spu-next) ,kind) ,a ,b ,c))

(defmacro spu-timed (sum &body body)
  "BODY, its microseconds added to SUM"
  `(let ((us-before (run:host-real-usec)))
     (declare (type u64 us-before))
     ,@body
     (setq ,sum (+ ,sum (- (run:host-real-usec) us-before)))))

(defun spu-thread-start (n)
  "an SPU's thread that runs the N bytes at +SPU-JOBS+ -> 0, or -1 when LV2 gives none (its answer is said)"
  (declare (type u32 n))
  (let ((a +spu-args+) (at (spu-rec-n "+RSP-SPU-JOBS-AT+")))
    (declare (type u32 a at))
    (dotimes (i 64) (mem-write 32 (+ a (* 4 i)) 0))
    (put-literal (+ a 160) "rsp")
    ;; the image: its entry, one segment, which is copied to there
    (mem-write 32 (+ a 4) at) (mem-write 32 (+ a 8) (spu-addr (+ a 16) 24)) (mem-write 32 (+ a 12) 1)
    (mem-write 32 (+ a 16) 1) (mem-write 32 (+ a 20) at) (mem-write 32 (+ a 24) n) (mem-write 32 (+ a 32) (spu-addr +spu-jobs+ n))
    ;; the group's and the thread's attributes: a name of 4 bytes
    (mem-write 32 (+ a 48) 4) (mem-write 32 (+ a 52) (spu-addr (+ a 160) 4))
    (mem-write 32 (+ a 64) (spu-addr (+ a 160) 4)) (mem-write 32 (+ a 68) 4)
    ;; its arguments: DMEM, the state, the line
    (mem-write 64 (+ a 80) (spu-addr +dmem+ 4096)) (mem-write 64 (+ a 88) (spu-addr +spu-state+ 4096))
    (mem-write 64 (+ a 96) (spu-addr +spu-line+ 384))
    (os.lv2::host-lv2-sync)
    (spu-must "sys_spu_initialize" 1 0)
    (spu-must "sys_spu_thread_group_create" (spu-addr (+ a 128) 4) 1 100 (spu-addr (+ a 48) 16))
    (setq *spu-group* (mem-read 32 (+ a 128)))
    (spu-must "sys_spu_thread_initialize" (spu-addr (+ a 132) 4) *spu-group* 0 (spu-addr a 16) (spu-addr (+ a 64) 12) (spu-addr (+ a 80) 32))
    (spu-must "sys_spu_thread_group_start" *spu-group*)
    0))

(defun rsp-spu-open (check)
  "the thread that takes the RSP's jobs, up to field CHECK with the PPU beside it -> 0; where LV2 gives none, that is said and
   the PPU runs the RSP, or with a CHECK, which then compares nothing, -1"
  (declare (type u32 check))
  (setq *spu-until* check *spu-check* (if (> check 0) 1 0) *spu-count* 0 *spu-now* 0 *spu-loaded* 0 *spu-away* 0
        *spu-account* +spu-account-most+ *spu-while* 0 *spu-next-while* +spu-while-least+)
  (dotimes (i 128) (mem-write 32 (+ +spu-line+ (* 4 i)) 0))
  (when (/= (spu-thread-start (spu-rec "RSP-SPU-JOBS-CODE" +spu-jobs+)) 0)
    (when (/= *spu-group* 0) (os.lv2::lv2-call ("sys_spu_thread_group_destroy" :quiet) *spu-group*) (setq *spu-group* 0))
    (say 0 "rsp: LV2 gives it no SPU: the PPU runs it")
    (return-from rsp-spu-open (if (= *spu-check* 1) -1 0)))
  (setq *spu-ready* 1 *rsp-runner* 1 *rsp-imem-new* 1)
  ;; the shuffle tables of every program, once
  (let ((bytes (spu-rec "RSP-SPU-TABLES" +spu-tables+)))
    (declare (type u32 bytes))
    (spu-give copy (spu-addr +spu-tables+ bytes) (logand (+ bytes 15) #xFFFFFFF0) (spu-rec-n "+RSP-SPU-TABLES+"))
    (when (= *spu-ready* 0)
      (return-from rsp-spu-open (if (= *spu-check* 1) -1 0))))
  (say 1 "rsp: an SPU runs it, by programs that this kit writes (--no-rsp-spu: the PPU)")
  (when (= *spu-check* 1) (say 1 "rsp: up to field " (udec *spu-until*) " the PPU runs each job again, and its result stands"))
  0)

(defmacro spu-program-at (k) `(+ +spu-programs+ (* +spu-program-room+ (- ,k 1))))

(defun spu-account (n)
  "N to the account; when it is empty the PPU runs the RSP for a while"
  (declare (type s32 n))
  (let ((v (+ *spu-account* n)))
    (declare (type s32 v))
    (if (< v 0)
        (setq *spu-while* *spu-next-while* *spu-next-while* (min +spu-while-most+ (* 2 *spu-next-while*)) *spu-account* +spu-account-again+
              *spu-whiles* (+ *spu-whiles* 1) *spu-stop* #xFFFFFFFF *spu-jumped* 0)
        (progn (setq *spu-account* (min v +spu-account-most+))
               (when (>= v (ash +spu-account-most+ -1)) (setq *spu-next-while* +spu-while-least+)))))
  nil)

(defun spu-too-long-p (pc max)
  "has the block at PC, where there is code, more than MAX instructions? Its other words are inside it; one of the PPU's behind
   it counts too"
  (declare (type u32 pc max))
  (and (< max 48)
       (dotimes (k max t)
         (unless (spu-rec "RSP-SPU-INSIDE-P" (spu-program-at *spu-now*) (+ pc (* 4 k) 4)) (return nil)))))

(defun rsp-spu-run (cpu max)
  "one run of at most MAX instructions of the program that the SPU has -> how many ran"
  (declare (type mips cpu) (type u32 max))
  (let ((pc (mips-pc cpu)) (k 0) (why 0))
    (declare (type u32 pc k why))
    (spu-timed *spu-us-put*
      ;; the scalars may have changed since the last job: the PPU ran the instruction at which it stopped. The vectors have not,
      ;; unless they were brought home for one that names them
      (spu-state-put cpu +spu-state+ :scalars)
      (when (= *spu-away* 0) (spu-state-put cpu +spu-state+ :vectors))
      ;; COP0's registers that a program reads as words: all but the semaphore, whose read takes it
      (dotimes (r 8) (when (/= r 7) (mem-write 32 (+ +spu-state+ #xF00 (* 4 r)) (sp-reg-read (* 4 r)))))
      (dotimes (r 8) (mem-write 32 (+ +spu-state+ #xF20 (* 4 r)) (dp-reg-read (* 4 r))))
      (mem-write 32 (+ +spu-state+ #xF80) max))
    (when (= *spu-check* 1) (dotimes (i 512) (mem-write 64 (+ +spu-start+ (* 8 i)) (mem-read 64 (+ +dmem+ (* 8 i))))))
    (spu-timed *spu-us-wait* (setq k (spu-give run)))
    (when (= k 0) (return-from rsp-spu-run 0))
    (setq why (mem-read 32 (+ +spu-state+ #xF84)) k (mem-read 32 (+ +spu-state+ #xF88)))
    (setq *spu-runs* (+ *spu-runs* 1) *spu-ran* (+ *spu-ran* k))
    (when (= k 0) (setq *spu-no-run* (+ *spu-no-run* 1)))
    (if (= *spu-check* 0)
        (spu-timed *spu-us-take*
          (spu-state-take cpu +spu-state+ :scalars)
          (setq *spu-away* 1)
          (sp-reg-write 0 (mem-read 32 (+ +spu-state+ #xF00)))
          (sp-reg-write 4 (mem-read 32 (+ +spu-state+ #xF04))))
        (let ((at #xFFFFFFFF) (dm #xFFFFFFFF))
          (declare (type u32 at dm))
          (dotimes (i 512)
            (mem-write 64 (+ +spu-dmem+ (* 8 i)) (mem-read 64 (+ +dmem+ (* 8 i))))
            (mem-write 64 (+ +dmem+ (* 8 i)) (mem-read 64 (+ +spu-start+ (* 8 i)))))
          (dotimes (i k) (rsp-step cpu))
          (spu-state-put cpu +spu-ppu+)
          (setq at (spu-state-differs +spu-state+ +spu-ppu+))
          (dotimes (i 512)
            (when (and (= dm #xFFFFFFFF) (/= (mem-read 64 (+ +spu-dmem+ (* 8 i))) (mem-read 64 (+ +dmem+ (* 8 i))))) (setq dm (* 8 i))))
          (setq *spu-checked* (+ *spu-checked* k))
          (when (or (/= at #xFFFFFFFF) (/= dm #xFFFFFFFF)
                    (/= (logand (mem-read 32 (+ +spu-state+ #xF00)) #x1FF8) (sp-reg-read 0)) (/= (logand (mem-read 32 (+ +spu-state+ #xF04)) #xFFFFF8) (sp-reg-read 4)))
            (when (< *spu-bad* 4)
              (say 0 "rsp: job " (udec *spu-runs*) " DIFFERS: from pc " (hex pc 3) " after " (udec k) " instructions, state at " (hex at 8)
                   ", DMEM at " (hex dm 8) " (FFFFFFFF: the same)"))
            (setq *spu-bad* (+ *spu-bad* 1)))
          ;; the page has what the PPU has: the vectors stay there as without the comparison, so that it judges that too
          (setq *spu-away* (if (and (= at #xFFFFFFFF) (= dm #xFFFFFFFF)) 1 0))))
    ;; the next instruction is the PPU's: by what it is, or as its block has more than the RSP may run. Where there is no code
    ;; the RSP has jumped there
    (when (> k 0) (if (= why 3) (setq *spu-jumped* 1) (setq *spu-stop* (mips-pc cpu))))
    (case why
      (1 (setq *spu-short* (+ *spu-short* 1)))
      (3 (setq *spu-no-code* (+ *spu-no-code* 1)))
      (t nil))
    ;; last, as a while of the PPU's begins with neither of the two set
    (spu-account (- (wrap 31 k) +spu-job-costs+))
    k))

(defun spu-say-nearest ()
  "for a content that no program holds for: the one that differs in the fewest of its words, and where"
  (let ((best 0) (least 1025) (made 0) (a #xFFFFFFFF) (z 0))
    (declare (type u32 best least made a z))
    (dotimes (k *spu-count*)
      (let ((p (spu-program-at (+ k 1))) (n 0) (m 0) (lo #xFFFFFFFF) (hi 0))
        (declare (type u32 p n m lo hi))
        (dotimes (i 1024)
          (when (logbitp (logand i 31) (mem-read 32 (+ p (spu-rec-n "+RSP-SPU-MADE-OF+") (* 4 (ash i -5)))))
            (setq m (+ m 1))
            (when (/= (mem-read 32 (+ p (spu-rec-n "+RSP-SPU-WORDS+") (* 4 i))) (mem-read 32 (+ +imem+ (* 4 i))))
              (setq n (+ n 1) hi (* 4 i))
              (when (= lo #xFFFFFFFF) (setq lo (* 4 i))))))
        (when (< n least) (setq best (+ k 1) least n made m a lo z hi))))
    (when (/= best 0)
      (say 1 "rsp: a new program " (udec (+ *spu-count* 1)) ": number " (udec best) " differs least, in " (udec least) " of its " (udec made) " words, from "
           (hex a 3) " to " (hex z 3))))
  nil)

(defun spu-find ()
  "IMEM has changed: *SPU-NOW* is the program for it, a new one when none of its words' programs holds"
  (setq *rsp-imem-new* 0 *spu-finds* (+ *spu-finds* 1))
  ;; of those that hold the one with the most instructions: one with few holds for nearly every content, and would grow by the
  ;; words of another than it was made for
  (let ((best 0) (most 0))
    (declare (type u32 best most))
    (dotimes (i *spu-count*)
      (let ((n (+ (spu-head (spu-program-at (+ i 1)) "+RSP-SPU-INSNS+") 1)))
        (declare (type u32 n))
        (when (and (> n most) (spu-rec "RSP-SPU-HOLDS-P" (spu-program-at (+ i 1)))) (setq best (+ i 1) most n))))
    (when (/= best 0)
      (setq *spu-now* best)
      ;; the writer's functions are for the one asked last
      (when (spu-rec "RSP-SPU-HOLDS-P" (spu-program-at best)) (return-from spu-find nil))))
  (spu-say-nearest)
  (when (= *spu-count* +spu-program-most+) (setq *spu-count* 0 *spu-loaded* 0 *spu-dropped* (+ *spu-dropped* 1)))
  (setq *spu-count* (+ *spu-count* 1) *spu-now* *spu-count*)
  (when (= *spu-loaded* *spu-now*) (setq *spu-loaded* 0))
  (when (= (spu-rec "RSP-SPU-PROGRAM" (spu-program-at *spu-now*) +spu-program-room+) 0)
    (say 0 "rsp: no room for a program of the SPU's in " (udec +spu-program-room+) " bytes"))
  nil)

(defun spu-load (from to)
  "the program's image from local store FROM up to TO to the SPU -> 1 when it has it"
  (declare (type u32 from to))
  (let* ((a (logand from #x3FFF0)) (n (- (logand (+ to 15) #xFFFFFFF0) a)))
    (declare (type u32 a n))
    (spu-give copy (spu-addr (+ (spu-program-at *spu-now*) (spu-rec-n "+RSP-SPU-HEAD+") (- a (spu-rec-n "+SPU-PROGRAM+"))) n) n a)))

(defun rsp-spu-home (cpu)
  "the RSP's vector registers from the page of the last job to CPU, where anything but an SPU looks for them"
  (declare (type mips cpu))
  (when (= *spu-away* 1)
    (setq *spu-away* 0)
    (spu-timed *spu-us-take* (spu-state-take cpu +spu-state+ :vectors)))
  nil)

(defun rsp-spu-steps (cpu max)
  "at most MAX instructions of the RSP's, on the SPU where that is worth a job -> how many ran; 0: the next is RSP-STEP's"
  (declare (type mips cpu) (type u32 max))
  (if (= *spu-while* 0)
      (spu-or-step cpu max)
      (let ((n (progn (rsp-spu-home cpu) (rsp-block-steps cpu max))))
        (declare (type u32 n))
        (setq *spu-while* (- *spu-while* (min *spu-while* (max n 1))) *spu-while-ran* (+ *spu-while-ran* (max n 1)))
        n)))

(defun spu-or-step (cpu max)
  "at most MAX instructions on the SPU -> how many ran; 0: the next is the PPU's"
  (declare (type mips cpu) (type u32 max))
  (let* ((inside *spu-inside*) (n (spu-steps cpu max)) (own (if (= inside *spu-inside*) 1 0)))
    (declare (type u32 n own) (type u64 inside))
    ;; COP2, LWC2 and SWC2 alone name a vector
    (when (= n 0)
      (spu-account -1)
      (case (ash (mem-read 32 (+ +imem+ (logand (mips-pc cpu) #xFFC))) -26)
        ((18 50 58) (setq *spu-ppu-vectors* (+ *spu-ppu-vectors* own)) (rsp-spu-home cpu))
        (t (setq *spu-ppu-others* (+ *spu-ppu-others* own)))))
    ;; the SPU answers no longer: from here on nobody asks for them
    (when (= *spu-ready* 0) (rsp-spu-home cpu))
    n))

(defun spu-steps (cpu max)
  "RSP-SPU-STEPS, wherever the vectors are"
  (declare (type mips cpu) (type u32 max))
  (let ((pc (mips-pc cpu)) (ok 1))
    (declare (type u32 pc) (type u8 ok))
    (when (and (= *spu-check* 1) (>= *frames* *spu-until*))
      (setq *spu-check* 0)
      (say 1 "rsp: field " (udec *frames*) ", compared " (udec *spu-checked*) " instructions in " (udec *spu-runs*) " jobs, jobs that differ " (udec *spu-bad*)
           ": from here on the PPU does not run them again"))
    ;; a branch's slot is a step, and so is the instruction before which the last job stopped as the PPU's
    (when (or (/= (mips-bd cpu) 0) (= *spu-stop* pc)) (setq *spu-stop* #xFFFFFFFF) (return-from spu-steps 0))
    (setq *spu-stop* #xFFFFFFFF)
    (when (= *rsp-imem-new* 1) (spu-timed *spu-us-find* (spu-find)))
    ;; a block runs whole or not at all. Where a turn ended in one the PPU goes on to its end: a piece from there would be the
    ;; rest of the block once more, for each place where a turn ends
    (when (and (= *spu-jumped* 0) (spu-rec "RSP-SPU-INSIDE-P" (spu-program-at *spu-now*) pc))
      (setq *spu-inside* (+ *spu-inside* 1))
      (return-from spu-steps 0))
    (setq *spu-jumped* 0)
    (when (= (spu-rec "RSP-SPU-CODE" pc) 0)
      (when (= (aref *spu-own* (logand (ash pc -2) 1023)) (spu-two-words pc)) (return-from spu-steps 0))
      (let ((from 0) (to 0))
        (declare (type u32 from to))
        (spu-timed *spu-us-write* (multiple-value-setq (from to) (spu-rec "RSP-SPU-PIECE" (spu-program-at *spu-now*) pc)))
        ;; no room, or the instruction is the PPU's
        (when (= to 0) (setf (aref *spu-own* (logand (ash pc -2) 1023)) (spu-two-words pc)) (return-from spu-steps 0))
        (setq *spu-pieces* (+ *spu-pieces* 1))
        (when (= *spu-loaded* *spu-now*)
          (spu-timed *spu-us-load* (when (or (= (spu-load from to) 0) (= (spu-load (spu-rec-n "+SPU-PROGRAM+") (spu-rec-n "+RSP-SPU-ENTRY+")) 0)) (setq ok 0))))))
    (when (spu-too-long-p pc max) (return-from spu-steps 0))
    (when (and (= ok 1) (/= *spu-loaded* *spu-now*))
      (spu-timed *spu-us-load* (setq ok (wrap 8 (spu-load (spu-rec-n "+SPU-PROGRAM+") (spu-head (spu-program-at *spu-now*) "+RSP-SPU-USED+")))))
      (setq *spu-loaded* *spu-now* *spu-loads* (+ *spu-loads* 1)))
    (if (or (= ok 0) (= *spu-ready* 0)) 0 (rsp-spu-run cpu max))))

(defun rsp-spu-close ()
  "the end of the run: the thread ends, and what it did is said"
  (when (= *spu-seq* 0) (return-from rsp-spu-close nil))   ; there was none
  (let ((pieces 0) (blocks 0) (insns 0) (loads 0) (stores 0) (full 0) (bytes 0))
    (declare (type u32 pieces blocks insns loads stores full bytes))
    (dotimes (i *spu-count*)
      (let* ((p (spu-program-at (+ i 1))) (used (spu-head p "+RSP-SPU-USED+")) (pc (spu-head p "+RSP-SPU-PIECES+")) (in (spu-head p "+RSP-SPU-INSNS+")) (out (spu-head p "+RSP-SPU-FULL+")))
        (declare (type u32 p used pc in out))
        (say 1 "rsp: program " (udec (+ i 1)) ": used to " (hex used 5) ", may use to " (hex (spu-head p "+RSP-SPU-ROOM+") 5) ", pieces " (udec pc)
             ", instructions " (udec in) ", left out " (udec out))
        (setq bytes (+ bytes (- used (spu-rec-n "+SPU-PROGRAM+"))) pieces (+ pieces pc) blocks (+ blocks (spu-head p "+RSP-SPU-BLOCKS+"))
              insns (+ insns in) loads (+ loads (spu-head p "+RSP-SPU-LOADS+")) stores (+ stores (spu-head p "+RSP-SPU-STORES+")) full (+ full out))))
    (when (= *spu-ready* 1)
      (spu-give end)
      (setq *spu-ready* 0 *spu-group* 0 *rsp-runner* 0))
    (say 1 "rsp: an SPU ran " (udec *spu-ran*) " of " (udec *rsp-insns*) " instructions in " (udec *spu-runs*) " jobs; compared " (udec *spu-checked*)
         ", jobs that differ " (udec *spu-bad*))
    (say 1 "rsp: jobs in which nothing ran " (udec *spu-no-run*) ", ended with too few left " (udec *spu-short*) ", with no code there " (udec *spu-no-code*)
         "; the PPU's instructions: with vectors " (udec *spu-ppu-vectors*) ", others " (udec *spu-ppu-others*)
         ", and in the middle of a block " (udec *spu-inside*))
    (say 1 "rsp: where jobs did not pay the PPU ran it by itself " (udec *spu-whiles*) " times, " (udec *spu-while-ran*) " instructions")
    (say 1 "rsp: " (udec *spu-count*) " programs, " (udec bytes) " bytes: pieces " (udec pieces) ", blocks " (udec blocks) ", instructions " (udec insns)
         ", state quadwords loaded " (udec loads) " and stored " (udec stores) ", blocks left out " (udec full) "; written in all " (udec *spu-pieces*)
         " pieces, all dropped " (udec *spu-dropped*) " times")
    (say 1 "rsp: the PPU's time for it, us: find " (udec *spu-us-find*) " in " (udec *spu-finds*) ", write " (udec *spu-us-write*) ", load " (udec *spu-us-load*)
         " in " (udec *spu-loads*) ", put " (udec *spu-us-put*) ", wait " (udec *spu-us-wait*) ", take " (udec *spu-us-take*)))
  nil)
