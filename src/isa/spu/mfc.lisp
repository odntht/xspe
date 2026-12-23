;;;; mfc.lisp - the SPU's Memory Flow Controller: DMA and tag groups.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SPU enqueues a command by writing MFC_LSA, MFC_EAH, MFC_EAL,
;;;; MFC_Size and MFC_TagID, then the opcode to MFC_Cmd (chan.lisp). The
;;;; command enters the 16-entry queue and its tag group (0..31) becomes busy;
;;;; when it completes the group is free again, which MFC_RdTagStat reports.
;;;; The queue is drained as soon as a command is enqueued (DMA is
;;;; synchronous and in order). Main memory is reached only through
;;;; mem-read / mem-write (src/core/mem.lisp); the effective address is EAL
;;;; (the PS3's 32-bit space; EAH is kept).
;;;;
;;;; List stall-and-notify: a list stops after an element with the flag
;;;; that is not its last. Its tag group's bit is set in
;;;; MFC_RdListStallStat, the event SPU_EVENT_SN becomes pending, and the
;;;; rest of the list stays in the queue, its tag group busy, until
;;;; MFC_WrListStallAck names the group. Behind a stalled list wait the
;;;; later commands of its tag group, all of them (the order a fence or a
;;;; barrier bit asks for), and an MFC barrier command with every command
;;;; behind it; the commands of other groups are performed. RPCS3's
;;;; SPUThread.cpp [RPCS3] (facts only).
;;;;
;;;; What the other threads see of it ([CBEHB] 20.1.4, core's order.lisp). A
;;;; transfer is plain loads or stores of main memory, in no order for another
;;;; processor, as on the console. BARRIER, MFCSYNC and MFCEIEIO keep every
;;;; access before them and after them in order: the architecture gives the
;;;; last two less, the Cell treats the three alike (20.1.4.1, 20.1.4.2). A
;;;; fence bit keeps the accesses before in front of this command's, and so does
;;;; PUTQLLUC; a barrier bit keeps those after it behind it too. A GETLLAR, and
;;;; a tag group's status, come before the accesses after them: the data is
;;;; there. The status orders no PUT for another processor: it says that the
;;;; local store may be used again, not that the data is in main memory
;;;; (20.1.6.2).
;;;;
;;;; A malformed command (bad size or alignment) records itself in mfc-error,
;;;; with its LSA, EA, size and the rule it breaks for the report
;;;; (MFC-ERROR-SAY), and halts the SPU (the hardware raises a DMA error
;;;; interrupt instead).
;;;; TODO: asynchronous completion; PPU proxy queue.


(in-package :isa.spu)

;;; ---- the commands, as facts --------------------------------------------------------------------------
;;;
;;; [CBEARCH] 1.02: Tables 7-2, 7-4 and 7-5 (p. 58 to 60) and each command's own page, the row's last number. A row is
;;; (NAME OPCODE PAGE . facts); +NAME+ is its opcode. What a command takes is written to the channels that carry it
;;; (chan.lisp, DEFINE-SPU-CHANNELS). The facts:
;;;   :moves     (from to), each :main or :local
;;;   :takes     what it wants to be told
;;;   :most      the bytes of one command at most; :bytes how many it always moves. A number of bytes is a multiple of 16,
;;;              and then both addresses are too; or 1, 2, 4 or 8, the local address a multiple of it and both addresses
;;;              alike in their last four bits (Table 7-6, p. 61; MFC-SIZE-WHY)
;;;   :may       the bits that may be added to its opcode, *SPU-COMMAND-BITS*
;;;   :ends      how the SPU learns that it is done, *SPU-ENDS*

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *spu-commands* nil "DEFINE-SPU-COMMANDS's rows")
  (defparameter *spu-command-bits*
    '((:barrier 1 "it, and every later command of its tag, after every earlier one of its tag")
      (:fence 2 "it after every earlier command of its tag"))
    "(name bit order): among the commands of one queue. It holds in the local store, and for who else reads main memory
     where both commands reach memory of the same attributes, there at least as strong as lwsync between two stores; between
     two kinds of memory it takes a command of its own, mfc-sync or mfc-eieio (7.9, p. 73, 74)")
  (defparameter *spu-ends*
    '((:tag :select :tags :ask (:tags-when 2) :read mfc-rdtagstat :says (:local))
      (:atomic :read mfc-rdatomicstat :says (:local)))
    "(name . how): :select takes a bit for each tag asked for, :ask a value once all of them were issued (2: when all are
     done), :read waits. :says: what is over then: :local, the local store may be read or written again. For main memory it
     says nothing of a PUT to another processor (9.3, p. 126): that is a :fence's or a :barrier's. A load after the read
     sees what came (10.3, p. 179), and a store before the command is in it: no DSYNC on this chip ([CBEHB] 20.1.3.2)")
  (defun spu-command (name)
    "the row of the command NAME"
    (or (find (symbol-name name) *spu-commands* :key (lambda (r) (symbol-name (first r))) :test #'string=)
        (error "the MFC has no command ~A" name)))
  (defun spu-command-word (name &optional bit)
    "the opcode of NAME with BIT, :fence or :barrier"
    (let ((row (spu-command name)))
      (when (and bit (not (member bit (getf (cdddr row) :may)))) (error "the MFC's ~A takes no ~(~A~)" name bit))
      (logior (second row) (if bit (second (assoc bit *spu-command-bits*)) 0)))))

(defmacro define-spu-commands (&rest rows)
  `(progn (eval-when (:compile-toplevel :load-toplevel :execute) (setq *spu-commands* ',rows))
          ,@(loop for (name code) in rows collect `(defconstant ,(intern (format nil "+~A+" name)) ,code))))

(define-spu-commands
  (mfc-put      #x20 65 :moves (:local :main) :takes (:local :main-high :main :bytes :tag) :most 16384 :may (:fence :barrier) :ends :tag)
  (mfc-putl     #x24 66)
  (mfc-putr     #x30 66 :moves (:local :main) :takes (:local :main-high :main :bytes :tag) :most 16384 :may (:fence :barrier) :ends :tag)
  (mfc-putrl    #x34 66)
  (mfc-get      #x40 64 :moves (:main :local) :takes (:local :main-high :main :bytes :tag) :most 16384 :may (:fence :barrier) :ends :tag)
  (mfc-getl     #x44 64)
  (mfc-sndsig   #xA0 60)
  (mfc-putlluc  #xB0 72)
  (mfc-putllc   #xB4 71)
  (mfc-putqlluc #xB8 72)
  (mfc-barrier  #xC0 60)
  (mfc-eieio    #xC8 60)
  (mfc-sync     #xCC 60)
  (mfc-getllar  #xD0 70 :moves (:main :local) :takes (:local :main-high :main) :bytes 128 :ends :atomic))

;; MFC_RdAtomicStat values
(defconstant +mfc-putllc-success+ 0)
(defconstant +mfc-putllc-failure+ 1)
(defconstant +mfc-putlluc-success+ 2)
(defconstant +mfc-getllar-success+ 4)

;; SPU_RdEventStat bits
(defconstant +spu-event-tg+ #x1)     ; tag group status update
(defconstant +spu-event-sn+ #x2)     ; list stall-and-notify
(defconstant +spu-event-mb+ #x10)    ; inbound mailbox written
(defconstant +spu-event-le+ #x80)    ; outbound mailbox available
(defconstant +spu-event-s2+ #x100)   ; signal notification 2
(defconstant +spu-event-s1+ #x200)   ; signal notification 1
(defconstant +spu-event-lr+ #x400)   ; lock-line reservation lost

(defun mfc-size-why (lsa ea size)
  "why a transfer is refused (MFC-REFUSED's codes 1 to 4), 0 when it is not: valid are 1, 2, 4 or 8
   bytes naturally aligned with the same offset in both quadwords, or a multiple of 16 up to 16 KiB,
   both aligned"
  (declare (type (unsigned-byte 32) lsa ea size))
  (cond ((= size 0) 0)
        ((or (= size 1) (= size 2) (= size 4) (= size 8))
         (cond ((/= (logand lsa (1- size)) 0) 2)
               ((/= (logand lsa 15) (logand ea 15)) 3)
               (t 0)))
        ((or (/= (logand size 15) 0) (> size 16384)) 1)
        ((or (/= (logand lsa 15) 0) (/= (logand ea 15) 0)) 4)
        (t 0)))

(defun mfc-size-ok (lsa ea size)
  (declare (type (unsigned-byte 32) lsa ea size))
  (= (mfc-size-why lsa ea size) 0))

;; what became of a reservation line, for a machine that keeps a log of it (the PS3's, sys/ps3/lv2/linelog.lisp)
(declaim (notinline mfc-line-note))
(defun mfc-line-note (cpu ea size op)
  "a command of CPU's on the lines of SIZE bytes at EA is done: OP 0 a getllar, 1 a putllc that stored, 2 one that
   failed, 3 a putlluc, each under its line's lock; 4 a put, with no lock"
  (declare (type spu cpu) (type (unsigned-byte 32) ea size) (type (unsigned-byte 8) op) (ignorable cpu ea size op))
  nil)

;; Addresses from here up are no memory: a system maps the SPUs there, their local stores and registers
;; (the PS3's SPU thread groups, src/sys/ps3/lv2/sputhr.lisp, which defines MFC-SPU-SPACE again).
(defconstant +mfc-spu-space+ #xF0000000)

(declaim (notinline mfc-spu-space))
(defun mfc-spu-space (cpu get lsa ea size)
  "a transfer at EA of the SPUs' space, made by the system -> why it is refused (MFC-REFUSED's codes), 0 when it
   is done; here, with no system, nothing is mapped there"
  (declare (type spu cpu) (type (unsigned-byte 32) lsa ea size) (ignorable cpu get lsa ea size))
  6)

(defmacro mfc-arr-u32 (arr off)
  "Read 4 big-endian bytes at 4-aligned OFF in byte array ARR."
  (let ((a (gensym "A")) (o (gensym "O")))
    `(let ((,a ,arr) (,o ,off))
       (declare (type (unsigned-byte 32) ,o))
       (logior (ash (aref ,a ,o) 24)
               (ash (aref ,a (+ ,o 1)) 16)
               (ash (aref ,a (+ ,o 2)) 8)
               (aref ,a (+ ,o 3))))))

(declaim (notinline mfc-later-p))
(defun mfc-later-p (cpu cmd)
  "is CMD, about to be queued with the channels' parameters, one that the system wants made again later (another SPU it
   reaches is not ready for it)? With no system, never"
  (declare (type spu cpu) (type (unsigned-byte 32) cmd) (ignorable cpu cmd))
  nil)

(defun mfc-transfer (cpu get lsa ea size)
  "copy SIZE bytes between LS address LSA and main memory at EA, or another SPU -> why it is refused, 0 when done"
  (declare (type spu cpu) (type (unsigned-byte 32) lsa ea size))
  (let ((why (if (>= ea +mfc-spu-space+) (mfc-spu-space cpu get lsa ea size) 0)))
    (declare (type (unsigned-byte 8) why))
    (when (< ea +mfc-spu-space+)
      (if get
          (dotimes (i size) (setf (ls-byte (+ lsa i)) (mem-read 8 (+ ea i))))
          (dotimes (i size) (mem-write 8 (+ ea i) (ls-byte (+ lsa i))))))
    (when (and get (= why 0)) (spu-mem-wrote cpu lsa size))
    why))

(defun mfc-fail (cpu cmd lsa ea size why)
  "a refused command: its opcode in mfc-error, its LSA, EA, size and WHY (MFC-REFUSED) for the
   report; the SPU halts"
  (declare (type spu cpu) (type (unsigned-byte 8) cmd why) (type (unsigned-byte 32) lsa ea size))
  (setf (spu-mfc-error cpu) (logior #x100 cmd)  ; nonzero even for opcode 0
        (spu-mfc-fail-lsa cpu) lsa (spu-mfc-fail-ea cpu) ea (spu-mfc-fail-size cpu) size
        (spu-mfc-fail-why cpu) why)
  (spu-halt cpu))

(defun mfc-error-say (cpu)
  "the refused command's LSA, EA and size and the rule they break, as text of the line being written"
  (declare (type spu cpu))
  (host-write-string "command ") (host-write-hex (logand (spu-mfc-error cpu) #xFF) 2)
  (host-write-string " refused, LSA ") (host-write-hex (spu-mfc-fail-lsa cpu) 5)
  (host-write-string " EA ") (host-write-hex (spu-mfc-fail-ea cpu) 8)
  (host-write-string " size ") (host-write-hex (spu-mfc-fail-size cpu) 1)
  (host-write-string ": ")
  (case (spu-mfc-fail-why cpu)
    (1 (host-write-string "a size other than 1, 2, 4, 8 or a multiple of 16 up to 16384"))
    (2 (host-write-string "a transfer of 1 to 8 bytes not aligned to its size"))
    (3 (host-write-string "a transfer of 1 to 8 bytes whose LSA and EA differ in their low 4 bits"))
    (4 (host-write-string "a multiple of 16 bytes whose LSA or EA is not aligned to 16"))
    (5 (host-write-string "a list whose size is not a multiple of 8 up to 16384"))
    (6 (host-write-string "an address where no SPU's local store or signal register is"))
    (otherwise (host-write-string "an opcode the MFC does not have")))
  nil)

;; in a queue entry's tag: a list that stalled, the entry what is left of it
(defconstant +mfc-stalled+ #x80)

(defun mfc-list (cpu get tag lsa list size q)
  "a list command, queue entry Q: SIZE/8 elements at LS address LIST, each a
   word with the stall-and-notify flag (bit 31) and the transfer size (bits
   0..14) and a word with the EA; element n goes to LSA (advanced by each
   size rounded up to 16) with the low four bits of its EA. After an
   element with the flag that is not the last, the list stalls: entry Q
   becomes the rest of it"
  (let ((base (logand lsa +spu-qmask+)) (count (floor size 8)) (ls (spu-ls cpu)))
    (dotimes (n count)
      (let* ((at (logand (+ list (* 8 n)) +spu-lslr+))
             (w0 (mfc-arr-u32 ls at))
             (ea (mfc-arr-u32 ls (+ at 4)))
             (esize (bit-field w0 0 15))
             (elsa (logior base (logand ea 15))))
        (unless (mfc-size-ok elsa ea esize)
          (mfc-fail cpu (if get +mfc-getl+ +mfc-putl+) elsa ea esize (mfc-size-why elsa ea esize))
          (return-from mfc-list nil))
        (let ((why (mfc-transfer cpu get elsa ea esize)))
          (declare (type (unsigned-byte 8) why))
          (unless (= why 0)
            (mfc-fail cpu (if get +mfc-getl+ +mfc-putl+) elsa ea esize why)
            (return-from mfc-list nil)))
        (unless get (mfc-line-note cpu ea esize 4))
        (setq base (logand (+ base (logand (+ esize 15) (lognot 15))) +spu-lslr+))
        (when (and (logbitp 31 w0) (< (+ n 1) count))
          ;; the event is of a status that had no bit yet
          (when (= (spu-mfc-stall-stat cpu) 0)
            (setf (spu-event-stat cpu) (logior (spu-event-stat cpu) +spu-event-sn+)))
          (setf (spu-mfc-stall-stat cpu) (logior (spu-mfc-stall-stat cpu) (ash 1 tag))
                (aref (spu-mfc-qtag cpu) q) (logior tag +mfc-stalled+)
                (aref (spu-mfc-qlsa cpu) q) base
                (aref (spu-mfc-qea cpu) q) (logand (+ at 8) +spu-lslr+)
                (aref (spu-mfc-qsize cpu) q) (- size (* 8 (+ n 1))))
          (return-from mfc-list nil))))
    nil))

(defun mfc-line-same (cpu ea)
  "the 128-byte line at EA still holds the reservation snapshot"
  (declare (type spu cpu) (type (unsigned-byte 32) ea))
  (let ((llr (spu-llr-data cpu)))
    (dotimes (i 128 t)
      (unless (= (aref llr i) (mem-read 8 (+ ea i)))
        (return nil)))))

(defun mfc-put-own (cpu lsa line)
  "a putllc's copy: each byte of the line the SPU changed since its getllar (it differs from the snapshot) goes
   to LINE. A byte the SPU left as it read it is not stored: the compare found it in memory, and a plain store
   another thread makes there before the copy ends is not undone"
  (declare (type spu cpu) (type (unsigned-byte 32) lsa line))
  (let ((ls (spu-ls cpu)) (llr (spu-llr-data cpu)))
    (dotimes (i 128)
      (let ((b (aref ls (+ lsa i))))
        (declare (type (unsigned-byte 8) b))
        (unless (= b (aref llr i))
          (mem-write 8 (+ line i) b)))))
  nil)

;; (in-line-lock line body...): BODY, in the build with the spu-cas switch
;; (XSPE_THREADS_HOST: guest threads on host threads, src/core/sched) with the
;; stripe of the 128-byte LINE taken (core's line-locked). The PPU's and the
;; A64's store-exclusives take the same stripe, so a getllar reads, and a
;; putllc compares and copies, with no other reservation store of the line
;; between. The limit: a plain store of another thread takes no stripe, and
;; can still fall between a putllc's compare and its copy. The copy stores
;; only the bytes the SPU changed (MFC-PUT-OWN), so that store is lost only
;; in a byte the putllc changes too; on a console it would fail the putllc.
(defmacro in-line-lock (line &body body)
  (if (build-has :spu-cas) `(line-locked ,line ,@body) `(progn ,@body)))

;; a putllc that succeeded, or a putlluc, has changed LINE: told to whoever
;; sleeps until the line changes (core's line-stored), the stripe let go
(defmacro line-put (line)
  (if (build-has :spu-cas) `(line-stored ,line) nil))

;; The machine can track a reservation across stores of equal data.
;; The load and conditional store call these hooks under the line lock.
(declaim (notinline mfc-reserve mfc-reserved-p))
(defun mfc-reserve (cpu line)
  (declare (type spu cpu) (type (unsigned-byte 32) line) (ignorable cpu line))
  nil)
(defun mfc-reserved-p (cpu)
  (declare (type spu cpu) (ignorable cpu))
  t)

;; What the bits of command CMD, BASE without them, ask of the other threads' view: its own accesses are loads of main
;; memory for a get, stores for every other, a list's alike. Nothing where the guest's threads never run at once
(defmacro mfc-order-before ()
  (when (build-has :threads-host)
    '(cond ((and (logtest cmd 3) (or (= base +mfc-get+) (= base +mfc-getl+))) (order-accesses :ll :sl))
           ((or (= cmd +mfc-putqlluc+) (and (logtest cmd 3) (< base +mfc-putlluc+))) (order-accesses :ls :ss)))))
(defmacro mfc-order-after ()
  (when (build-has :threads-host)
    '(when (and (logbitp 0 cmd) (< base +mfc-putlluc+))
      (if (or (= base +mfc-get+) (= base +mfc-getl+)) (order-accesses :ll :ls) (order-accesses :ss :sl)))))

(defun mfc-execute (cpu cmd tag size lsa ea q)
  "perform one MFC command, queue entry Q"
  (declare (type spu cpu) (type (unsigned-byte 8) cmd) (type (unsigned-byte 5) tag q)
           (type (unsigned-byte 32) size lsa ea))
  (let ((base (logand cmd #xF4)))       ; without the b, f and s bits
    (mfc-order-before)
    (cond
      ((or (= cmd +mfc-barrier+) (= cmd +mfc-eieio+) (= cmd +mfc-sync+)) (order-accesses :ll :ls :ss :sl))
      ;; no line of the SPUs' space can be reserved: it is no memory
      ((and (>= ea +mfc-spu-space+)
            (or (= cmd +mfc-getllar+) (= cmd +mfc-putllc+) (= cmd +mfc-putlluc+) (= cmd +mfc-putqlluc+)))
       (mfc-fail cpu cmd lsa ea 128 6))
      ((= cmd +mfc-getllar+)
       (let ((line (logand ea (lognot 127))) (to (logand lsa #x3FF80))
             (ls (spu-ls cpu)) (llr (spu-llr-data cpu)))
         (in-line-lock line
           ;; Separate the 128-byte memory read so ctil lowers it to mem_copy_from,
           ;; then copy llr to ls so both hold the same snapshot under concurrent stores.
           (dotimes (i 128) (setf (aref llr i) (mem-read 8 (+ line i))))
           (dotimes (i 128) (setf (aref ls (+ to i)) (aref llr i)))
           (mfc-reserve cpu line)
           (mfc-line-note cpu line 128 0))
         (order-accesses :ll :ls)
         (spu-mem-wrote cpu to 128)
         (setf (spu-llr-ea cpu) line (spu-llr-valid cpu) 1
               (spu-mfc-atomic-stat cpu) +mfc-getllar-success+ (spu-mfc-atomic-count cpu) 1)))
      ((= cmd +mfc-putllc+)
       (let ((line (logand ea (lognot 127))))
         (in-line-lock line
           (if (and (= (spu-llr-valid cpu) 1) (= (spu-llr-ea cpu) line) (mfc-reserved-p cpu)
                    (mfc-line-same cpu line))
               (progn (mfc-put-own cpu (logand lsa #x3FF80) line)
                      (core::line-committed line)
                      (mfc-line-note cpu line 128 1)
                      (setf (spu-mfc-atomic-stat cpu) +mfc-putllc-success+))
               (progn (mfc-line-note cpu line 128 2)
                      (setf (spu-mfc-atomic-stat cpu) +mfc-putllc-failure+))))
         (when (= (spu-mfc-atomic-stat cpu) +mfc-putllc-success+) (line-put line))
         (setf (spu-llr-valid cpu) 0 (spu-mfc-atomic-count cpu) 1)))
      ((or (= cmd +mfc-putlluc+) (= cmd +mfc-putqlluc+))
       (let ((line (logand ea (lognot 127))))
         (in-line-lock line
           (mfc-transfer cpu nil (logand lsa #x3FF80) line 128)
           (core::line-committed line)
           (mfc-line-note cpu line 128 3))
         (line-put line)
         (when (= (spu-llr-ea cpu) line) (setf (spu-llr-valid cpu) 0))
         (when (= cmd +mfc-putlluc+)
           (setf (spu-mfc-atomic-stat cpu) +mfc-putlluc-success+ (spu-mfc-atomic-count cpu) 1))))
      ((or (= base +mfc-get+) (= base +mfc-put+) (= base +mfc-putr+))
       (let ((why (mfc-size-why lsa ea size)))
         (declare (type (unsigned-byte 8) why))
         (when (= why 0) (setq why (mfc-transfer cpu (= base +mfc-get+) (logand lsa +spu-lslr+) ea size)))
         (cond ((/= why 0) (mfc-fail cpu cmd lsa ea size why))
               ((/= base +mfc-get+) (mfc-line-note cpu ea size 4)))))
      ((or (= base +mfc-getl+) (= base +mfc-putl+) (= base +mfc-putrl+))
       (if (and (= (logand size 7) 0) (<= size 16384))
           (mfc-list cpu (= base +mfc-getl+) tag lsa (logand ea #x3FFF8) size q)
           (mfc-fail cpu cmd lsa ea size 5)))
      ((= base +mfc-sndsig+)
       ;; a word to a signal register, another SPU's or a device's
       (let ((why (mfc-transfer cpu nil (logand lsa +spu-lslr+) ea 4)))
         (declare (type (unsigned-byte 8) why))
         (unless (= why 0) (mfc-fail cpu cmd lsa ea 4 why))))
      (t (mfc-fail cpu cmd lsa ea size 7)))
    (mfc-order-after)
    nil))

(defun mfc-enqueue (cpu cmd)
  "queue CMD with the current parameters and mark its tag group busy"
  (declare (type spu cpu) (type (unsigned-byte 32) cmd))
  (let ((n (spu-mfc-qcount cpu)) (tag (bit-field (spu-mfc-tag cpu) 0 5)))
    (setf (aref (spu-mfc-qcmd cpu) n) (bit-field cmd 0 8)
          (aref (spu-mfc-qtag cpu) n) tag
          (aref (spu-mfc-qsize cpu) n) (spu-mfc-size cpu)
          (aref (spu-mfc-qlsa cpu) n) (spu-mfc-lsa cpu)
          (aref (spu-mfc-qea cpu) n) (logior (ash (spu-mfc-eah cpu) 32) (spu-mfc-eal cpu))
          (spu-mfc-qcount cpu) (1+ n)
          (spu-mfc-tag-busy cpu) (logior (spu-mfc-tag-busy cpu) (ash 1 tag))))
  nil)

(defun mfc-drain (cpu)
  "perform the queued commands in order; their tag groups complete. What
   stays queued, its tag group busy: a list that stalled, the later commands
   of its tag group, and an MFC barrier command behind a stalled list with
   all that follows it"
  (declare (type spu cpu))
  (let ((kept 0) (held 0) (all 0))
    (declare (type (unsigned-byte 5) kept) (type (unsigned-byte 32) held) (type (unsigned-byte 1) all))
    (dotimes (n (spu-mfc-qcount cpu))
      (let* ((cmd (aref (spu-mfc-qcmd cpu) n)) (tag (logand (aref (spu-mfc-qtag cpu) n) 31))
             (bit (ash 1 tag)))
        (cond ((or (= all 1) (logtest held bit) (logtest (aref (spu-mfc-qtag cpu) n) +mfc-stalled+)) nil)
              ((and (= cmd +mfc-barrier+) (/= held 0)) (setq all 1))
              (t (mfc-execute cpu cmd tag (aref (spu-mfc-qsize cpu) n) (aref (spu-mfc-qlsa cpu) n)
                              (wrap 32 (aref (spu-mfc-qea cpu) n)) n)))
        (when (or (= all 1) (logtest held bit) (logtest (aref (spu-mfc-qtag cpu) n) +mfc-stalled+))
          (setf (aref (spu-mfc-qcmd cpu) kept) (aref (spu-mfc-qcmd cpu) n)
                (aref (spu-mfc-qtag cpu) kept) (aref (spu-mfc-qtag cpu) n)
                (aref (spu-mfc-qsize cpu) kept) (aref (spu-mfc-qsize cpu) n)
                (aref (spu-mfc-qlsa cpu) kept) (aref (spu-mfc-qlsa cpu) n)
                (aref (spu-mfc-qea cpu) kept) (aref (spu-mfc-qea cpu) n))
          (setq kept (+ kept 1) held (logior held bit)))))
    (setf (spu-mfc-qcount cpu) kept
          (spu-mfc-tag-busy cpu) held)
    (when (/= (logand (spu-mfc-tag-mask cpu) (lognot held)) 0)
      (setf (spu-event-stat cpu) (logior (spu-event-stat cpu) +spu-event-tg+))))
  nil)

(defun mfc-stall-ack (cpu tag)
  "MFC_WrListStallAck: the stalled lists of tag group TAG go on from their
   next element, and what waited behind them follows"
  (declare (type spu cpu) (type (unsigned-byte 5) tag))
  (dotimes (n (spu-mfc-qcount cpu))
    (when (= (aref (spu-mfc-qtag cpu) n) (logior tag +mfc-stalled+))
      (setf (aref (spu-mfc-qtag cpu) n) tag)))
  (mfc-drain cpu)
  nil)
