;;;; ca.lisp - the 3705's channel adapter in NCP mode: the host's commands, attention, the controllers' time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A Type 2 or Type 3 channel adapter, the one an NCP uses ([C3705POO]
;;;; chapter 10). Under an NCP it accepts Test I/O and six commands (10-8 to
;;;; 10-9); each other command is nonstandard: unit check, command reject in
;;;; the sense byte, unless the NCP enabled nonstandard commands.
;;;;
;;;;   Write (01), Write Break (09)  a PIU for the NCP (ncp.lisp). Write Break
;;;;                                 is a Write that the NCP can tell apart.
;;;;                                 Channel end and device end.
;;;;   Write IPL (05)                load text for the controller's storage
;;;;                                 (10-8). The controller runs no 3705 code:
;;;;                                 the text is left, counted, and the command
;;;;                                 ends as a Write. VTAM sends none, for the
;;;;                                 NCP's ACTPU response names the module as
;;;;                                 running already (ncp.lisp).
;;;;   Read (02)                     the next PIU the NCP has for the host, at
;;;;                                 X'1C' of the data (byte 0 X'1C', bytes 1 to
;;;;                                 27 zero), as Hercules gives it; with none,
;;;;                                 no data. Each Read ends with channel end,
;;;;                                 device end and unit exception, as
;;;;                                 Hercules' does (the manual gives unit
;;;;                                 exception for a Read with no control word,
;;;;                                 10-10: the NCP has no buffer for it). A PIU
;;;;                                 longer than the count is cut, with more data
;;;;                                 (incorrect length unless SLI; Hercules
;;;;                                 writes past the count).
;;;;   Sense (04)                    the sense byte (10-9), one byte, as the
;;;;                                 manual has it (Hercules gives two). Bit 0 is
;;;;                                 command reject. It is reset when any command
;;;;                                 but Sense or No-Op is accepted.
;;;;   No-Op (03)                    channel end and device end at initiation:
;;;;                                 an immediate command.
;;;;
;;;; The NCP accepts the nonstandard commands VTAM gives it, as Hercules does:
;;;; Write Start 0 (31), Write Start 1 (51), Read Start 0 (32), Read Start 1
;;;; (52) and Restart Reset (93) end with channel end and device end, their
;;;; count not used (Hercules' names; what an NCP does with them is not
;;;; described). Sense ID (E4) is not one of the six: command reject, as the
;;;; manual and Hercules have it.
;;;;
;;;; Attention: the NCP asks the host to read with attention status
;;;; (asynchronous status, 10-10). Each controller is polled on its own time:
;;;; at each poll its client is served (tn.lisp) and, when PIUs wait and none is
;;;; owed a Read already, it presents attention (when idle). The host reads once
;;;; for each attention, and to VTAM a Read that finds nothing is an error of the
;;;; line: MVS 3.8j took an NCP out of service at the seventh (IEA000I UEX). So an
;;;; attention is given again only when it was not answered for 50000 + n x 100000
;;;; microseconds, n the unanswered ones, 10 at most. A Read answers them all; a
;;;; Write or a Sense shows that the host is there, and leaves one, for its Read
;;;; is still to come. The next poll is ACKSPEED x (n x n + 1) microseconds later,
;;;; or with ACKSPEED 0 50000 + n x 100000; at most 999999 ([HYPERION] comm3705.c,
;;;; commadpt_thread, which gives attention again at each poll: its host answers
;;;; sooner than a CPU of 4 MIPS). Hercules serves the client every 50 ms on a
;;;; thread of its own; here the client is served at each poll.

(in-package :dev.net.c3705)

(defconstant +c3705-never+ #xFFFFFFFFFFFFFFFF)
(defconstant +ok+ #x0C)                 ; channel end, device end
(defconstant +ux+ #x0D)                 ; with unit exception
(defconstant +uc+ #x0E)                 ; with unit check
(defconstant +sense-cr+ #x80)           ; command reject

(defun c3705-reset ()
  (dotimes (u +c3705-units+) (tn-drop u))
  (setq *ca-count* 0 *ca-said* 0 *c3705-reads* 0 *c3705-writes* 0 *c3705-rejects* 0 *c3705-lost* 0
        *c3705-load-writes* 0)
  nil)

(defun c3705-count () *ca-count*)

(defun c3705-addr (u)
  (declare (type u32 u))
  (aref *ca-addr* u))

(defun c3705-attach (addr kind)
  "a controller at ADDR, the channels' KIND -> its unit, or +c3705-none+. Hercules' defaults: subareas 7 and
   8, the names MHP3705 and MHPRMT1, IDBLK and IDNUM X'017', UNITSZ 256, ACKSPEED 0, no port"
  (declare (type u16 addr) (type u8 kind))
  (if (>= *ca-count* +c3705-units+)
      +c3705-none+
      (let ((u *ca-count*))
        (declare (type u32 u))
        (if (= (css-attach addr kind (wrap 16 u)) +css-none+)
            +c3705-none+
            (progn
              (when (= *tn-flat* 0) (setq *tn-flat* (stage-alloc (* +c3705-units+ (+ +tn-out+ +tn-inb+)))))
              (setf (aref *ca-addr* u) addr (aref *ca-locsuba* u) (ash 7 11) (aref *ca-rmtsuba* u) (ash 8 11)
                    (aref *ca-idblk* u) #x17 (aref *ca-idnum* u) #x17 (aref *ca-unitsz* u) 256
                    (aref *ca-ackspeed* u) 0 (aref *ca-sense* u) 0 (aref *ca-unack* u) 0 (aref *ca-sig* u) 0
                    (aref *ca-bound* u) 0 (aref *ca-3270* u) 0 (aref *ca-due* u) 0 (aref *ca-asked* u) 0
                    (aref *ca-line* u) +line-off+
                    (aref *ca-qhead* u) 0 (aref *ca-qtail* u) 0 (aref *ca-rlen* u) 0
                    (aref *ca-sscp* u) 0 (aref *ca-ncp* u) 0 (aref *ca-pu* u) 0 (aref *ca-lu* u) 0
                    (aref *ca-plu* u) 0 (aref *ca-seq-a* u) 0 (aref *ca-seq-b* u) 0 (aref *ca-seq-lu* u) 0
                    (aref *tn-lport* u) 0 (aref *tn-lhost* u) +tn-here+ (aref *tn-lsock* u) +net-fail+
                    (aref *tn-sock* u) +net-fail+ (aref *tn-state* u) +tn-closed+ (aref *tn-outn* u) 0)
              ;; "MHP3705 " and "MHPRMT1 ", EBCDIC
              (dotimes (i 16) (setf (aref *ca-names* (+ (* u 16) i)) #x40))
              (setf (aref *ca-names* (+ (* u 16) 0)) #xD4 (aref *ca-names* (+ (* u 16) 1)) #xC8
                    (aref *ca-names* (+ (* u 16) 2)) #xD7 (aref *ca-names* (+ (* u 16) 3)) #xF3
                    (aref *ca-names* (+ (* u 16) 4)) #xF7 (aref *ca-names* (+ (* u 16) 5)) #xF0
                    (aref *ca-names* (+ (* u 16) 6)) #xF5
                    (aref *ca-names* (+ (* u 16) 8)) #xD4 (aref *ca-names* (+ (* u 16) 9)) #xC8
                    (aref *ca-names* (+ (* u 16) 10)) #xD7 (aref *ca-names* (+ (* u 16) 11)) #xD9
                    (aref *ca-names* (+ (* u 16) 12)) #xD4 (aref *ca-names* (+ (* u 16) 13)) #xE3
                    (aref *ca-names* (+ (* u 16) 14)) #xF1)
              (setq *ca-count* (+ u 1))
              u)))))

(defun c3705-set-subareas (u loc rmt)
  "LOCSUBA and RMTSUBA, subareas 1 to 31"
  (declare (type u32 u loc rmt))
  (setf (aref *ca-locsuba* u) (ash (logand loc 31) 11) (aref *ca-rmtsuba* u) (ash (logand rmt 31) 11))
  nil)

(defun c3705-set-name (u rmt p n)
  "the local (RMT 0) or remote NCP's load module name, the N bytes (at most 8, Latin-1) at flat P, blank-padded"
  (declare (type u32 u rmt p n))
  (dotimes (i 8)
    (setf (aref *ca-names* (+ (* u 16) (* rmt 8) i))
          (if (< i n) (latin1-ebcdic (mem-read 8 (+ p i))) #x40)))
  nil)

(defun c3705-set-station (u idblk idnum)
  "the switched PU's IDBLK (12 bits) and IDNUM (20 bits)"
  (declare (type u32 u idblk idnum))
  (setf (aref *ca-idblk* u) (logand idblk #xFFF) (aref *ca-idnum* u) (logand idnum #xFFFFF))
  nil)

(defun c3705-set-unitsz (u n)
  "a Read's block, 42 to 512 bytes -> 1, else 0"
  (declare (type u32 u n))
  (if (or (< n (+ +bufpd+ +piu-hdr+ 1)) (> n +q-slot+))
      0
      (progn (setf (aref *ca-unitsz* u) n) 1)))

(defun c3705-set-ackspeed (u n)
  (declare (type u32 u n))
  (setf (aref *ca-ackspeed* u) n)
  nil)

(defun c3705-set-listen (u host port)
  "the clients' address and port (0: none); the port opens at the first poll"
  (declare (type u32 u host port))
  (setf (aref *tn-lhost* u) host (aref *tn-lport* u) (logand port #xFFFF)
        (aref *tn-state* u) (if (= port 0) +tn-closed+ +tn-idle+))
  nil)

;;; ---- the commands -----------------------------------------------------------------------------

(defun ca-read (u count)
  "Read: the next PIU at X'1C'"
  (declare (type u32 u count))
  (setq *c3705-reads* (+ *c3705-reads* 1))
  (setf (aref *ca-unack* u) 0)
  (piu-sig u)
  (if (= (q-count u) 0)
      (progn
        (say 2 "3705 " (hex (aref *ca-addr* u) 4) " to the host: nothing")
        (logior +ux+ (ash count 8)))
      (let* ((k (q-head-slot u)) (o (* k +q-slot+)) (len (aref *ca-qlen* k)) (n (+ +bufpd+ len)))
        (declare (type u32 k o len n))
        (setf (aref *css-buf* 0) +bufpd+)
        (dotimes (i (- +bufpd+ 1)) (setf (aref *css-buf* (+ i 1)) 0))
        (dotimes (i len) (setf (aref *css-buf* (+ +bufpd+ i)) (aref *ca-q* (+ o i))))
        (setf (aref *ca-qhead* u) (+ (aref *ca-qhead* u) 1))
        (when (>= *fmt-verbose* 2) (piu-say u +bufpd+ len 1))
        (logior +ux+ (ash (if (> count n) (- count n) 0) 8) (if (> n count) +css-more+ 0)))))

(defun ca-host-is-there (u)
  "a Write or a Sense: of the attentions not answered one is left, its Read to come"
  (declare (type u32 u))
  (setf (aref *ca-unack* u) (min (aref *ca-unack* u) 1))
  nil)

(defun c3705-ccw (u cmd count)
  "command CMD of COUNT bytes of *css-buf* on controller U -> the channels' answer (src/dev/bus/css)"
  (declare (type u32 u count) (type u8 cmd))
  ;; the sense byte is reset when a command but Sense or No-Op is accepted
  (unless (or (= cmd #x04) (= cmd #x03)) (setf (aref *ca-sense* u) 0))
  (cond
    ((or (= cmd #x01) (= cmd #x09))
     (setq *c3705-writes* (+ *c3705-writes* 1))
     (ca-host-is-there u)
     (ncp-write u count)
     +ok+)
    ((= cmd #x02) (ca-read u count))
    ((= cmd #x05)
     (setq *c3705-load-writes* (+ *c3705-load-writes* 1))
     (when (ca-say-once 3)
       (say 1 "3705 " (hex (aref *ca-addr* u) 4) ": Write IPL: the load text is left (the controller runs no NCP code)"))
     +ok+)
    ((= cmd #x04)
     (ca-host-is-there u)
     (setf (aref *css-buf* 0) (aref *ca-sense* u))
     (logior +ok+ (ash (- count 1) 8)))
    ((= cmd #x03) (logior +ok+ +css-immed+))
    ((or (= cmd #x31) (= cmd #x51) (= cmd #x32) (= cmd #x52) (= cmd #x93))
     (logior +ok+ (ash count 8)))
    (t
     (setf (aref *ca-sense* u) +sense-cr+)
     (setq *c3705-rejects* (+ *c3705-rejects* 1))
     (logior +uc+ (ash count 8)))))

;;; ---- the controllers' time --------------------------------------------------------------------

(defun ca-delay (u)
  "microseconds to the next poll"
  (declare (type u32 u))
  (let ((n (aref *ca-unack* u)) (a (aref *ca-ackspeed* u)))
    (declare (type u32 n a))
    (min 999999 (if (= a 0) (+ 50000 (* n 100000)) (* (+ (* n n) 1) a)))))

(defun c3705-poll (now)
  "each controller whose time has come at NOW (microseconds) is polled -> the next time one is due, or
   +c3705-never+ when there is none"
  (declare (type u64 now))
  (let ((next +c3705-never+))
    (declare (type u64 next))
    (dotimes (u *ca-count*)
      (when (>= now (aref *ca-due* u))
        (when (and (= (aref *tn-state* u) +tn-idle+) (= (aref *tn-lsock* u) +net-fail+)) (tn-open u))
        (tn-poll u)
        (piu-sig u)
        (let ((n (aref *ca-unack* u)))
          (declare (type u8 n))
          (when (and (> (q-count u) 0) (< n 10)
                     (or (= n 0) (>= now (+ (aref *ca-asked* u) 50000 (* n 100000))))
                     (= (css-attention (aref *ca-addr* u)) 1))
            (setf (aref *ca-unack* u) (+ n 1) (aref *ca-asked* u) now)))
        (setf (aref *ca-due* u) (+ now (ca-delay u))))
      (setq next (min next (aref *ca-due* u))))
    next))
