;;;; rspspu.lisp - the RSP's instructions run by one of the PS3's SPUs, for a kit on LV2 (--rsp-spu): a test's way.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; RSP-RUN-CYCLES (sp.lisp) asks *RSP-RUNNER* who runs the RSP; here that is an SPU's thread, which takes jobs. Its programs
;;;; are in one file, FS-ROOT/n64/rsp/all.spu, made on another machine by src/rec/genspu.lisp (#4018), and the code that takes
;;;; the jobs is jobs.spu beside it. They hold a game's microcode, translated: none belongs into a tree. A program is for the
;;;; words of IMEM that it was made from, which its mask names: a game leaves other data behind its microcode each time. When
;;;; IMEM holds no program's words, the RSP runs as without this option, and IMEM is written as <HASH>.imem.
;;;;
;;;; A kit with the recompiler's writer for an SPU (-DXSPE_N64_RSP_SPU=ON, src/rec/rspspu.lisp) reads no all.spu: it writes a
;;;; straight block where the RSP is, keeps it by its pc and its words, and each run is of one block. What no block holds, a
;;;; branch and its slot among it, is a step of the PPU's.
;;;;
;;;; A job: the RSP's registers go to a page of guest memory, the SPU fetches it and DMEM, runs at most as many
;;;; instructions as the RSP may, stops before one that is the PPU's (BREAK, a COP0 access that does something) and writes
;;;; both back. All of COP0, DMA and IMEM stays sp.lisp's. COP0's other registers are words behind the state.
;;;;
;;;; Who sees what when: the PPU writes the pages, then SYNC, then the job's word, which the SPU watches; the SPU writes the
;;;; pages, waits until they have arrived, then its answer; the PPU reads the answer, then SYNC, then the pages.
;;;;
;;;; --rsp-spu-check: the PPU runs each job's instructions again from the same start and compares registers and DMEM; its
;;;; own result stands. The first that differs is said, with where it began.

(in-package :sys.n64)

(defconstant +spu-line+ #x04010000)    ; the PPU's 128 bytes: the job; the SPU's behind it: the answer
(defconstant +spu-args+ #x04010200)    ; what LV2 reads of the thread: image, segment, attributes, names
(defconstant +spu-state+ #x04011000)   ; the RSP's state as the programs have it, COP0's words, the job's line (genspu.lisp)
(defconstant +spu-ppu+ #x04012000)     ; --rsp-spu-check: the PPU's state after the same instructions
(defconstant +spu-start+ #x04013000)   ; DMEM before the job
(defconstant +spu-dmem+ #x04014000)    ; DMEM as the SPU left it
(defconstant +spu-imem+ #x04015000)    ; IMEM on its way to a file
(defconstant +spu-jobs+ #x04016000)    ; jobs.spu, up to 8 KiB
(defconstant +spu-code+ #x04020000)    ; all.spu, to the end of this MiB: RSPA, how many, 0, 0; then each program: RSPV, its
                                       ; bytes, its start, 0; 32 words, a bit for each word of IMEM; the hash of those; 0, 0
(defconstant +spu-head+ 160)           ; a program's bytes before its code
(defconstant +spu-code-end+ (if (find-package :rec-spu) #x04800000 #x04100000)) ; the kit's own blocks have more (machine.cmake)
(defconstant +spu-most+ 32)            ; programs, and contents without one that are remembered

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; the state's slots before and behind those that a program of the RSP's reads or writes, for their offsets
  (defparameter *spu-slots*
    '((gpr 8 32) (:skip 8 32) (:skip 8 4) (:skip 4) (pc 4) (npc 4) (nnpc 4) (bd 1) (jmp 1) (:skip 1) (:skip 8)
      (:skip 4 32) (:skip 4 32) (:skip 4) (:skip 4) (:skip 4 32) (:skip 4 32) (:skip 4 128) (:skip 1) (:skip 1) (:skip 8)
      (:skip 1) (:skip 1) (:skip 4 16) (:skip 4 192) (:skip 4 4) (rspvr 16 32) (rspacch 16) (rspaccm 16) (rspaccl 16)
      (rspvco 2) (rspvcc 2) (rspvce 1) (rspdivin 2) (rspdivout 2) (rspdph 1)))
  (defun spu-slots (emit)
    "EMIT called with (accessor offset bytes elements) of each slot that counts"
    (let ((at 0) (out nil))
      (dolist (s *spu-slots* (nreverse out))
        (destructuring-bind (name bytes &optional n) s
          (setq at (* bytes (ceiling at bytes)))
          (unless (eq name :skip) (push (funcall emit (intern (format nil "MIPS-~A" name) :isa.mips) at bytes n) out))
          (incf at (* bytes (or n 1))))))))

(defmacro spu-state-put (cpu page)
  "CPU's registers to the state at PAGE"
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
                          (put `(,f ,cpu) `(+ ,page ,at))))))
     nil))

(defmacro spu-state-take (cpu page)
  "the state at PAGE to CPU's registers"
  `(progn
     ,@(spu-slots (lambda (f at bytes n)
                    (flet ((get-it (off)
                             (if (= bytes 16)
                                 `(logior (ash (the (unsigned-byte 128) (mem-read 64 ,off)) 64) (mem-read 64 (+ ,off 8)))
                                 `(mem-read ,(* 8 bytes) ,off))))
                      (if n
                          `(dotimes (i ,n) (setf (aref (,f ,cpu) i) ,(get-it `(+ ,page ,at (* ,bytes i)))))
                          `(setf (,f ,cpu) ,(get-it `(+ ,page ,at)))))))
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
  "LV2's CALL, without which there is no SPU: its error is said, and RSP-SPU-OPEN ends"
  `(when (/= (multiple-value-bind (r) (os.lv2::lv2-call (,call "the RSP's SPU") ,@args) r) 0)
     (return-from rsp-spu-open -1)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun spu-writer-p () "has this kit the writer of blocks (its package is REC-SPU)?" (and (find-package :rec-spu) t)))
(defmacro spu-writer-case (with without) (if (spu-writer-p) with without))
(defmacro spu-write (pc to room)
  "the writer's: the block at PC to TO -> its bytes, 0 for none, and where it starts"
  (if (spu-writer-p) (list (intern "RSP-SPU-WRITE" :rec-spu) pc to room) `(progn ,pc ,to ,room (values 0 0))))
(defmacro spu-written () "the instructions of the block that was written last" (if (spu-writer-p) `(+ ,(intern "*REC-INSN-INDEX*" :rec-spu) 1) 0))

(defconstant +spu-blocks+ 4096)          ; blocks kept, number 0 is none
(defconstant +spu-block-head+ 256)       ; a block's words before its code
(defconstant +spu-block-room+ #x8000)    ; the most a block may take
(declaim (type (simple-array u32 (4096)) *blk-n* *blk-at* *blk-bytes* *blk-entry* *blk-next*)
         (type (simple-array u32 (1024)) *blk-head* *blk-now* *blk-gen*)
         (type u32 *blk-count* *blk-free* *blk-look*) (type u64 *blk-written* *blk-dropped* *blk-us* *blk-insns* *blk-size*))
(defparameter *blk-n* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) "each block's instructions")
(defparameter *blk-at* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) "its words, its code behind them")
(defparameter *blk-bytes* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *blk-entry* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *blk-next* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) "the next of the same pc")
(defparameter *blk-head* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0) "the first of each pc")
(defparameter *blk-now* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0) "what each pc has in this IMEM, 0: the PPU's step")
(defparameter *blk-gen* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0) "for which *BLK-LOOK* that holds")
(defparameter *blk-look* 1 "counts what was in IMEM")
(defparameter *blk-count* 1)
(defparameter *blk-free* +spu-code+)
(defparameter *blk-written* 0) (defparameter *blk-dropped* 0 "how often all were dropped for want of room")
(defparameter *blk-us* 0 "microseconds of the PPU's for writing them") (defparameter *blk-insns* 0) (defparameter *blk-size* 0)
(define-run-variables *blk-n* *blk-at* *blk-bytes* *blk-entry* *blk-next* *blk-head* *blk-now* *blk-gen* *blk-look* *blk-count* *blk-free*
  *blk-written* *blk-dropped* *blk-us* *blk-insns* *blk-size*)

(declaim (type u8 *spu-check* *spu-ready*) (type u32 *spu-seq* *spu-group* *spu-loaded* *spu-now* *spu-count* *spu-nmissed* *spu-path* *spu-bad* *spu-stop*)
         (type u64 *spu-runs* *spu-ran* *spu-loads* *spu-checked* *spu-none* *spu-finds*
               *spu-us-find* *spu-us-load* *spu-us-put* *spu-us-wait* *spu-us-take* *spu-no-run*)
         (type (simple-array u64 (32)) *spu-hash*) (type (simple-array u32 (32)) *spu-at*))
(defparameter *spu-check* 0 "1: --rsp-spu-check")
(defparameter *spu-ready* 0 "1: the thread takes jobs")
(defparameter *spu-seq* 0 "the last job's number")
(defparameter *spu-group* 0)
(defparameter *spu-loaded* 99 "the program that the SPU has")
(defparameter *spu-now* 99 "the program for what is in IMEM, 99: there is none")
(defparameter *spu-count* 0 "the programs")
(defparameter *spu-stop* #xFFFFFFFF "the RSP's pc before the PPU's instruction at which the last job stopped, FFFFFFFFh: none")
(defparameter *spu-nmissed* 0 "contents of IMEM without a program, at most +SPU-MOST+")
(defparameter *spu-finds* 0 "how often IMEM was looked at")
;; where a job's time goes, in microseconds of the PPU's
(defparameter *spu-us-find* 0 "looking for the program for a new IMEM")
(defparameter *spu-us-load* 0 "the SPU fetching another program")
(defparameter *spu-us-put* 0 "the registers and COP0's words to their page")
(defparameter *spu-us-wait* 0 "from the job's word to its answer: both pages in, the run, both back")
(defparameter *spu-us-take* 0 "the page back to the registers")
(defparameter *spu-no-run* 0 "jobs in which nothing ran")
(defparameter *spu-path* 0 "staging: a file's name")
(defparameter *spu-bad* 0 "jobs that ended otherwise than the PPU")
(defparameter *spu-runs* 0) (defparameter *spu-ran* 0) (defparameter *spu-loads* 0) (defparameter *spu-checked* 0)
(defparameter *spu-none* 0 "instructions of the RSP's asked for while IMEM had no program")
(defparameter *spu-hash* (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0) "of the contents without a program")
(defparameter *spu-at* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0) "where each program is, its header first")
(define-run-variables *spu-check* *spu-ready* *spu-seq* *spu-group* *spu-loaded* *spu-now* *spu-count* *spu-nmissed* *spu-finds* *spu-path*
  *spu-us-find* *spu-us-load* *spu-us-put* *spu-us-wait* *spu-us-take* *spu-no-run* *spu-stop*
  *spu-bad* *spu-runs* *spu-ran* *spu-loads* *spu-checked* *spu-none* *spu-hash* *spu-at*)

(defun spu-addr (ea n) (declare (type u32 ea n)) (wrap 32 (host-dev-guest-addr ea n)))

(defun spu-job (kind a b c)
  "a job of KIND (0 a program from A, B bytes, entry C; 1 a run; 3 both; 2 the end) -> 1 when it was answered within two seconds"
  (declare (type u32 kind a b c))
  (setq *spu-seq* (logand (+ *spu-seq* 1) #x3FFFFFFF))
  (let ((word (logior (wrap 32 (ash *spu-seq* 2)) kind)) (end (+ (run:host-real-usec) 2000000)))
    (declare (type u32 word) (type u64 end))
    (mem-write 32 (+ +spu-line+ 4) a) (mem-write 32 (+ +spu-line+ 8) b) (mem-write 32 (+ +spu-line+ 12) c)
    (os.lv2::host-lv2-sync)
    (mem-write 32 +spu-line+ word)
    (loop until (= (mem-read 32 (+ +spu-line+ 128)) word)
          do (when (> (run:host-real-usec) end)
               (say 0 "rsp: the SPU gave no answer to job " (udec *spu-seq*) " of kind " (udec kind) ": the RSP goes on without it")
               (setq *spu-ready* 0 *rsp-runner* 0)
               (return-from spu-job 0)))
    (os.lv2::host-lv2-sync)
    1))

(defun spu-file (name hash)
  "/n64/rsp/jobs.spu (NAME 0), all.spu (1) or <HASH>.imem (2) in staging -> its length"
  (declare (type u8 name) (type u64 hash))
  (when (= *spu-path* 0) (setq *spu-path* (stage-alloc 64)))
  (cond ((= name 0) (put-literal *spu-path* "/n64/rsp/jobs.spu") 17)
        ((= name 1) (put-literal *spu-path* "/n64/rsp/all.spu") 16)
        (t (put-literal *spu-path* "/n64/rsp/")
           (dotimes (i 16)
             (let ((d (logand (wrap 32 (ash hash (- (* 4 (- 15 i))))) #xF)))
               (declare (type u32 d))
               (mem-write 8 (+ *spu-path* 9 i) (if (< d 10) (+ 48 d) (+ 55 d)))))
           (put-literal (+ *spu-path* 25) ".imem")
           30)))

(defun spu-file-read (len ea n)
  "the file named in staging, LEN letters, to EA, N bytes at most -> its bytes, 0 for none"
  (declare (type u32 len ea n))
  (let ((h (save-file-open *spu-path* len)) (got 0))
    (declare (type s32 h) (type s64 got))
    (when (>= h 0)
      (setq got (save-file-read h *spu-path* len ea n))
      (save-file-close h))
    (if (> got 0) (wrap 32 got) 0)))

(defun rsp-spu-hash (mask)
  "FNV-1a over IMEM's words, all of them (MASK 0) or those whose bit is set in the 32 words at MASK"
  (declare (type u32 mask))
  (let ((h #xCBF29CE484222325) (m #xFFFFFFFF))
    (declare (type u64 h) (type u32 m))
    (dotimes (i 1024)
      (when (and (/= mask 0) (= (logand i 31) 0)) (setq m (mem-read 32 (+ mask (ash i -3)))))
      (when (logbitp (- 31 (logand i 31)) m)
        (setq h (wrap 64 (* (logxor h (mem-read 32 (+ +imem+ (* 4 i)))) #x100000001B3)))))
    h))

(defun spu-find ()
  "IMEM has changed: *SPU-NOW* is the program for it"
  (setq *rsp-imem-new* 0 *spu-finds* (+ *spu-finds* 1))
  ;; the one that the SPU has first
  (dotimes (j (+ *spu-count* 1))
    (let ((k (if (= j 0) *spu-loaded* (- j 1))))
      (declare (type u32 k))
      (when (and (< k *spu-count*) (= (rsp-spu-hash (+ (aref *spu-at* k) 16)) (mem-read 64 (+ (aref *spu-at* k) 144))))
        (setq *spu-now* k)
        (return-from spu-find nil))))
  (setq *spu-now* 99)
  (let ((h (rsp-spu-hash 0)))
    (declare (type u64 h))
    (dotimes (k *spu-nmissed*) (when (= (aref *spu-hash* k) h) (return-from spu-find nil)))
    (when (= *spu-nmissed* +spu-most+) (return-from spu-find nil))
    (setf (aref *spu-hash* *spu-nmissed*) h)
    (setq *spu-nmissed* (+ *spu-nmissed* 1))
    (say 0 "rsp: no program for IMEM " (hex h 16) ", written as .imem: it runs without the SPU")
    (when (= *spu-nmissed* +spu-most+) (say 0 "rsp: that was the last of " (udec +spu-most+) " that are said and written"))
    (dotimes (i 1024) (mem-write 32 (+ +spu-imem+ (* 4 i)) (mem-read 32 (+ +imem+ (* 4 i)))))
    (when (/= (file-write-whole *spu-path* (spu-file 2 h) +spu-imem+ 4096) 1)
      (say 0 "rsp: cannot write " (hex h 16) ".imem")))
  nil)

(defun spu-programs ()
  "all.spu's programs -> how many, or FFFFFFFFh for a file that is none (said). No file is no program"
  (let ((n (spu-file-read (spu-file 1 0) +spu-code+ (- +spu-code-end+ +spu-code+))) (at (+ +spu-code+ 16)) (count 0))
    (declare (type u32 n at count))
    (when (= n 0) (return-from spu-programs 0))
    (setq count (mem-read 32 (+ +spu-code+ 4)))
    (when (or (< n 16) (/= (mem-read 32 +spu-code+) #x52535041) (> count +spu-most+))
      (say 0 "rsp: n64/rsp/all.spu is no file of programs")
      (return-from spu-programs #xFFFFFFFF))
    (dotimes (k count)
      (let ((bytes (mem-read 32 (+ at 4))))
        (declare (type u32 bytes))
        (when (or (/= (mem-read 32 at) #x52535056) (/= (logand bytes 15) 0) (> bytes #x3B000) (> (+ (- at +spu-code+) +spu-head+ bytes) n))
          (say 0 "rsp: n64/rsp/all.spu ends within its program " (udec k))
          (return-from spu-programs #xFFFFFFFF))
        (setf (aref *spu-at* k) at)
        (setq at (+ at +spu-head+ bytes))))
    count))

(defmacro spu-timed (sum &body body)
  "BODY, its microseconds added to SUM"
  `(let ((from (run:host-real-usec)))
     (declare (type u64 from))
     ,@body
     (setq ,sum (+ ,sum (- (run:host-real-usec) from)))))

(defun spu-block (pc)
  "the block at PC of what is in IMEM -> its number, 0 when the instruction there is the PPU's"
  (declare (type u32 pc))
  (when (= *rsp-imem-new* 1) (setq *rsp-imem-new* 0 *blk-look* (wrap 32 (+ *blk-look* 1)) *spu-finds* (+ *spu-finds* 1)))
  (let* ((w (logand (ash pc -2) 1023)) (b (aref *blk-head* w)))
    (declare (type u32 w b))
    (when (= (aref *blk-gen* w) *blk-look*) (return-from spu-block (aref *blk-now* w)))
    (loop while (/= b 0)
          do (let ((n (aref *blk-n* b)) (at (aref *blk-at* b)) (same 1))
               (declare (type u32 n at) (type u8 same))
               (dotimes (i n) (when (/= (mem-read 32 (+ at (* 4 i))) (mem-read 32 (+ +imem+ (* 4 (+ w i))))) (setq same 0) (return)))
               (when (= same 1) (return))
               (setq b (aref *blk-next* b))))
    (when (= b 0)
      (when (or (= *blk-count* +spu-blocks+) (> (+ *blk-free* +spu-block-head+ +spu-block-room+) +spu-code-end+))
        (dotimes (i 1024) (setf (aref *blk-head* i) 0 (aref *blk-gen* i) 0))
        (setq *blk-count* 1 *blk-free* +spu-code+ *spu-loaded* 0 *blk-dropped* (+ *blk-dropped* 1)))
      (let ((at *blk-free*) (bytes 0) (entry 0))
        (declare (type u32 at bytes entry))
        (spu-timed *blk-us* (multiple-value-setq (bytes entry) (spu-write (* 4 w) (+ at +spu-block-head+) +spu-block-room+)))
        (when (/= bytes 0)
          (let ((n (spu-written)))
            (declare (type u32 n))
            (setq b *blk-count* *blk-count* (+ b 1))
            (dotimes (i n) (mem-write 32 (+ at (* 4 i)) (mem-read 32 (+ +imem+ (* 4 (+ w i))))))
            (setf (aref *blk-n* b) n (aref *blk-at* b) at (aref *blk-bytes* b) (logand (+ bytes 15) #xFFFFFFF0) (aref *blk-entry* b) entry
                  (aref *blk-next* b) (aref *blk-head* w) (aref *blk-head* w) b)
            (setq *blk-free* (logand (+ at +spu-block-head+ bytes 127) #xFFFFFF80) *blk-written* (+ *blk-written* 1) *blk-insns* (+ *blk-insns* n)
                  *blk-size* (+ *blk-size* bytes))))))
    (setf (aref *blk-now* w) b (aref *blk-gen* w) *blk-look*)
    b))

(defun rsp-spu-open (check)
  "--rsp-spu: the thread that takes the RSP's jobs, CHECK 1 with the PPU beside it -> 0, or -1 (said)"
  (declare (type u32 check))
  (when (= *spu-path* 0) (setq *spu-path* (stage-alloc 64)))
  (put-literal *spu-path* "/n64") (save-file-mkdir *spu-path* 4)
  (put-literal *spu-path* "/n64/rsp") (save-file-mkdir *spu-path* 8)
  (let ((n (spu-file-read (spu-file 0 0) +spu-jobs+ 8192)) (a +spu-args+))
    (declare (type u32 n a))
    (when (or (< n 16) (/= (logand n 15) 0))
      (say 0 "rsp: --rsp-spu needs n64/rsp/jobs.spu, a multiple of 16 bytes: " (udec n) " read")
      (return-from rsp-spu-open -1))
    (spu-writer-case
     (setq *spu-loaded* 0)
     (progn
       (setq *spu-count* (spu-programs))
       (when (= *spu-count* #xFFFFFFFF) (setq *spu-count* 0) (return-from rsp-spu-open -1))))
    (dotimes (i 128) (mem-write 32 (+ +spu-line+ (* 4 i)) 0))
    (dotimes (i 64) (mem-write 32 (+ a (* 4 i)) 0))
    (put-literal (+ a 160) "rsp")
    ;; the image: its entry, one segment, which is copied to 3F000h
    (mem-write 32 (+ a 4) #x3F000) (mem-write 32 (+ a 8) (spu-addr (+ a 16) 24)) (mem-write 32 (+ a 12) 1)
    (mem-write 32 (+ a 16) 1) (mem-write 32 (+ a 20) #x3F000) (mem-write 32 (+ a 24) n) (mem-write 32 (+ a 32) (spu-addr +spu-jobs+ n))
    ;; the group's and the thread's attributes: a name of 4 bytes
    (mem-write 32 (+ a 48) 4) (mem-write 32 (+ a 52) (spu-addr (+ a 160) 4))
    (mem-write 32 (+ a 64) (spu-addr (+ a 160) 4)) (mem-write 32 (+ a 68) 4)
    ;; its arguments: DMEM, the state, the line
    (mem-write 64 (+ a 80) (spu-addr +dmem+ 4096)) (mem-write 64 (+ a 88) (spu-addr +spu-state+ 4096))
    (mem-write 64 (+ a 96) (spu-addr +spu-line+ 256))
    (os.lv2::host-lv2-sync)
    (spu-must "sys_spu_initialize" 1 0)
    (spu-must "sys_spu_thread_group_create" (spu-addr (+ a 128) 4) 1 100 (spu-addr (+ a 48) 16))
    (setq *spu-group* (mem-read 32 (+ a 128)))
    (spu-must "sys_spu_thread_initialize" (spu-addr (+ a 132) 4) *spu-group* 0 (spu-addr a 16) (spu-addr (+ a 64) 12) (spu-addr (+ a 80) 32))
    (spu-must "sys_spu_thread_group_start" *spu-group*)
    (setq *spu-check* (if (= check 1) 1 0) *spu-ready* 1 *rsp-runner* 1 *rsp-imem-new* 1)
    (spu-writer-case (say 1 "rsp: an SPU runs it, in blocks that this kit writes")
                     (say 1 "rsp: an SPU runs it, with " (udec *spu-count*) " programs from n64/rsp/all.spu"))
    (when (= *spu-check* 1) (say 1 "rsp: the PPU runs each job again, and its result stands"))
    0))

(defun rsp-spu-run (cpu max kind code bytes entry)
  "one job: at most MAX instructions of the program that the SPU has, or (KIND 3) of the BYTES at CODE, from ENTRY -> how many ran"
  (declare (type mips cpu) (type u32 max kind code bytes entry))
  (let ((pc (mips-pc cpu)) (k 0) (why 0))
    (declare (type u32 pc k why))
    (spu-timed *spu-us-put*
      (spu-state-put cpu +spu-state+)
      ;; COP0's registers that a program reads as words: all but the semaphore, whose read takes it
      (dotimes (r 8) (when (/= r 7) (mem-write 32 (+ +spu-state+ #xF00 (* 4 r)) (sp-reg-read (* 4 r)))))
      (dotimes (r 8) (mem-write 32 (+ +spu-state+ #xF20 (* 4 r)) (dp-reg-read (* 4 r))))
      (mem-write 32 (+ +spu-state+ #xF80) max))
    (when (= *spu-check* 1) (dotimes (i 512) (mem-write 64 (+ +spu-start+ (* 8 i)) (mem-read 64 (+ +dmem+ (* 8 i))))))
    (spu-timed *spu-us-wait* (setq k (spu-job kind code bytes entry)))
    (when (= k 0) (return-from rsp-spu-run 0))
    (setq why (mem-read 32 (+ +spu-state+ #xF84)) k (mem-read 32 (+ +spu-state+ #xF88)))
    (setq *spu-runs* (+ *spu-runs* 1) *spu-ran* (+ *spu-ran* k))
    (when (= k 0) (setq *spu-no-run* (+ *spu-no-run* 1)))
    (if (= *spu-check* 0)
        (spu-timed *spu-us-take*
          (spu-state-take cpu +spu-state+)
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
            (setq *spu-bad* (+ *spu-bad* 1)))))
    (spu-writer-case nil (when (and (= why 2) (> k 0)) (setq *spu-stop* (mips-pc cpu))))
    ;; no code for this address: the PPU's blocks take it on
    (spu-writer-case k (if (and (= k 0) (/= why 2)) (rsp-block-steps cpu max) k))))

(defun rsp-spu-steps (cpu max)
  "at most MAX instructions of the RSP's on the SPU -> how many ran; 0: the next is the PPU's"
  (declare (type mips cpu) (type u32 max))
  (let ((kind 1) (code 0) (bytes 0) (entry 0))
    (declare (type u32 kind code bytes entry))
    (spu-writer-case
     ;; a block that the RSP may run to its end; it goes along with the job when the SPU has another
     (let ((b (if (/= (mips-bd cpu) 0) 0 (spu-block (mips-pc cpu)))))
       (declare (type u32 b))
       (when (or (= b 0) (> (aref *blk-n* b) max)) (return-from rsp-spu-steps 0))
       (when (/= *spu-loaded* b)
         (setq kind 3 code (spu-addr (+ (aref *blk-at* b) +spu-block-head+) (aref *blk-bytes* b)) bytes (aref *blk-bytes* b) entry (aref *blk-entry* b)
               *spu-loaded* b *spu-loads* (+ *spu-loads* 1))))
     (progn
       ;; the last job stopped before this one: it is the PPU's, and need not be asked for
       (when (= *spu-stop* (mips-pc cpu)) (setq *spu-stop* #xFFFFFFFF) (return-from rsp-spu-steps 0))
       (setq *spu-stop* #xFFFFFFFF)
       (when (= *rsp-imem-new* 1) (spu-timed *spu-us-find* (spu-find)))
       (when (or (= *spu-now* 99) (/= (mips-bd cpu) 0))
         (setq *spu-none* (+ *spu-none* max))
         (return-from rsp-spu-steps (rsp-block-steps cpu max)))
       (when (/= *spu-loaded* *spu-now*)
         (let* ((at (aref *spu-at* *spu-now*)) (bytes (mem-read 32 (+ at 4))))
           (declare (type u32 at bytes))
           (spu-timed *spu-us-load* (setq bytes (spu-job 0 (spu-addr (+ at +spu-head+) bytes) bytes (mem-read 32 (+ at 8)))))
           (when (= bytes 0) (return-from rsp-spu-steps 0)))
         (setq *spu-loaded* *spu-now* *spu-loads* (+ *spu-loads* 1)))
       ))
    (rsp-spu-run cpu max kind code bytes entry)))

(defun rsp-spu-close ()
  "the end of the run: the thread ends, and what it did is said"
  (when (= *spu-ready* 1)
    (spu-job 2 0 0 0)
    (setq *spu-ready* 0 *rsp-runner* 0))
  (say 1 "rsp: an SPU ran " (udec *spu-ran*) " of " (udec *rsp-insns*) " instructions in " (udec *spu-runs*) " jobs, " (udec *spu-loads*)
       " times another program, IMEM looked at " (udec *spu-finds*) " times; compared " (udec *spu-checked*) ", jobs that differ " (udec *spu-bad*))
  (say 1 "rsp: the PPU's time for it, us: find " (udec *spu-us-find*) ", load " (udec *spu-us-load*) ", put " (udec *spu-us-put*) ", wait " (udec *spu-us-wait*)
       ", take " (udec *spu-us-take*) "; jobs in which nothing ran " (udec *spu-no-run*))
  (spu-writer-case
   (say 1 "rsp: blocks written " (udec *blk-written*) " of " (udec *blk-insns*) " instructions and " (udec *blk-size*) " bytes in " (udec *blk-us*)
        " us, all dropped for room " (udec *blk-dropped*) " times")
   nil)
  nil)
