;;;; piu.lisp - the 3705's NCP: its state, its queue of PIUs for the host, and the PIUs it sends unasked.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The controller runs no 3705 code: it answers VTAM as an NCP would, as
;;;; Hercules' 3705 does ([HYPERION] comm3705.c; facts only, no code). What
;;;; flows on the channel is a PIU (path information unit, [SNARS] chapters 2
;;;; to 4): a transmission header, a request/response header and a
;;;; request/response unit.
;;;;
;;;;   * The TH is FID1, ten bytes ([SNARS] chapter 2): byte 0 bits 0-3 the FID
;;;;     (0001), bits 4-5 the mapping field (11, the whole BIU), bit 7 the
;;;;     expedited flow; byte 1 reserved; then the destination address (DAF),
;;;;     the origin address (OAF), the sequence number (SNF) and the data
;;;;     count (DCF, the RH and RU bytes), two bytes each. FID1 is the only TH
;;;;     the controller reads or writes, as Hercules: it says nothing to a PIU
;;;;     of another FID.
;;;;   * The RH is three bytes ([SNARS] chapter 3): byte 0 bit 0 a response (RRI),
;;;;     bits 1-2 the RU category (00 FMD, 01 NC, 10 DFC, 11 SC), bit 4 a
;;;;     formatted RU (FI), bit 5 sense data (SDI), bits 6-7 the chain (BCI,
;;;;     ECI); byte 1 bit 0 definite response 1 (DR1I), bit 2 DR2I, bit 3
;;;;     exception response (ERI); byte 2 bit 2 change direction (CDI).
;;;;   * An address is a subarea in its five high bits and an element in its
;;;;     eleven low bits (Hercules' "maxsuba=31"): LOCSUBA is the subarea of
;;;;     the local NCP (7 by default) and RMTSUBA the subarea of a remote NCP
;;;;     (8 by default), each held shifted left 11.
;;;;
;;;; The NCP's PIUs wait in a queue of 64 for the host's Read commands, as
;;;; Hercules' 64 buffers; a PIU that finds the queue full is lost, counted in
;;;; *c3705-lost* and said once. The client's input leaves 8 of them to the NCP's
;;;; answers, and a record that finds no room is lost whole. The PIUs the NCP sends unasked ([HYPERION]
;;;; comm3705.c, make_sna_requests2 to 5):
;;;;
;;;;   * REQCONT ([SNARS] 4-137, X'010284') to the SSCP when a client connects:
;;;;     the link's network address (RMTSUBA's high byte, then 01) and an XID
;;;;     image, the PU type (02 for a 3270 client, 01 for a line-mode one), 00
;;;;     and the 12-bit IDBLK with the 20-bit IDNUM. The switched PU of the
;;;;     remote NCP dials in.
;;;;   * INOP ([SNARS] 4-92, X'010281') to the SSCP when the client ends its
;;;;     connection: the PU's address and format 0 reason 1 (adjacent link
;;;;     station, loss of contact).
;;;;   * The client's input, one record at a time: unbound, to the SSCP as a
;;;;     character-coded RU (a logon), up to two ending CR (X'0D') or NL
;;;;     (X'25') left out, definite response asked (RH byte 1 X'80', DR1 alone);
;;;;     bound, to the BIND's sender, exception response asked (X'90', DR1 and
;;;;     ERI), change direction on the last RU. The sequence number is the LU
;;;;     session's, in both. Each RU holds at most UNITSZ - 41 bytes: a
;;;;     3270 record is chained over as many PIUs as it needs; a line-mode
;;;;     record is one PIU, its bytes past that cut (as Hercules).
;;;;   * SIG ([SNARS] 4-149, X'C9') on the expedited flow when the client sends
;;;;     Telnet's Interrupt Process: X'C9' then X'0001' (request to send), three
;;;;     bytes as Hercules sends them (the summary gives the signal two more
;;;;     bytes, the extension).
;;;;
;;;; The NCP's sequence numbers: one for the local NCP's and one for the remote
;;;; NCP's SSCP session, each from 0 at its ACTPU, chosen by the high byte of
;;;; the PIU's origin (Hercules' make_seq; a PIU from another origin has SNF 0,
;;;; where Hercules leaves the buffer's old bytes); one for the LU's session.

(in-package :dev.net.c3705)

(defconstant +c3705-units+ 4)
(defconstant +c3705-none+ #xFFFF)
(defconstant +q-slots+ 64)              ; the PIUs that wait for the host
(defconstant +q-slot+ 512)              ; the bytes of one; UNITSZ is at most 512
(defconstant +q-full+ #xFFFFFFFF)
(defconstant +tn-here+ #x7F000001)      ; 127.0.0.1: LHOST when none is given
(defconstant +in-max+ 8192)             ; the bytes of one record from the client: a 27 x 132 screen, all modified
(defconstant +q-own+ 8)                 ; the slots of the queue that the client's input leaves to the NCP's answers
(defconstant +bufpd+ #x1C)              ; where a Read's PIU starts ([HYPERION] comm3705.c BUFPD)
(defconstant +piu-hdr+ 13)              ; the TH and the RH
(defconstant +line-off+ 0)              ; the switched line answers no call: VTAM has not enabled it
(defconstant +line-free+ 1)             ; it answers the next one
(defconstant +line-call+ 2)             ; a call, until VTAM has ended it (ABCONN), the client gone or not

(declaim (type (simple-array u16 (4)) *ca-addr* *ca-locsuba* *ca-rmtsuba* *ca-idblk* *ca-unitsz*
               *ca-sscp* *ca-ncp* *ca-pu* *ca-lu* *ca-plu* *ca-seq-a* *ca-seq-b* *ca-seq-lu* *ca-rlen*)
         (type (simple-array u32 (4)) *ca-idnum* *ca-ackspeed* *ca-qhead* *ca-qtail*)
         (type (simple-array u64 (4)) *ca-due* *ca-asked*)
         (type (simple-array u8 (4)) *ca-line* *ca-sense* *ca-bound* *ca-unack* *ca-sig* *ca-3270*)
         (type (simple-array u8 (64)) *ca-names*)
         (type (simple-array u8 (131072)) *ca-q*)
         (type (simple-array u16 (256)) *ca-qlen*)
         (type (simple-array u8 (32768)) *ca-in*)
         (type u32 *ca-count* *c3705-reads* *c3705-writes* *c3705-rejects* *c3705-lost* *c3705-load-writes*
               *ca-said*))

(defvar *ca-addr* (make-array 4 :element-type 'u16 :initial-element 0) "the channel address")
(defvar *ca-locsuba* (make-array 4 :element-type 'u16 :initial-element 0) "the local NCP's subarea, shifted 11")
(defvar *ca-rmtsuba* (make-array 4 :element-type 'u16 :initial-element 0) "the remote NCP's subarea, shifted 11")
(defvar *ca-idblk* (make-array 4 :element-type 'u16 :initial-element 0) "the switched PU's IDBLK (12 bits)")
(defvar *ca-idnum* (make-array 4 :element-type 'u32 :initial-element 0) "its IDNUM (20 bits)")
(defvar *ca-unitsz* (make-array 4 :element-type 'u16 :initial-element 0) "a Read's block")
(defvar *ca-ackspeed* (make-array 4 :element-type 'u32 :initial-element 0) "the attention pace, microseconds")
(defvar *ca-names* (make-array 64 :element-type 'u8 :initial-element #x40)
  "the load module names, EBCDIC: the local NCP's at 16 x unit, the remote NCP's 8 bytes after")
;; the addresses the NCP learns from VTAM's requests
(defvar *ca-sscp* (make-array 4 :element-type 'u16 :initial-element 0) "the SSCP (ACTLU's origin)")
(defvar *ca-ncp* (make-array 4 :element-type 'u16 :initial-element 0) "the NCP (ACTPU of an NCP)")
(defvar *ca-pu* (make-array 4 :element-type 'u16 :initial-element 0) "the switched PU (its ACTPU)")
(defvar *ca-lu* (make-array 4 :element-type 'u16 :initial-element 0) "the client's LU (ACTLU)")
(defvar *ca-plu* (make-array 4 :element-type 'u16 :initial-element 0) "the LU's partner (BIND's origin)")
(defvar *ca-seq-a* (make-array 4 :element-type 'u16 :initial-element 0))
(defvar *ca-seq-b* (make-array 4 :element-type 'u16 :initial-element 0))
(defvar *ca-seq-lu* (make-array 4 :element-type 'u16 :initial-element 0))
(defvar *ca-bound* (make-array 4 :element-type 'u8 :initial-element 0) "1: the LU is bound")
(defvar *ca-sense* (make-array 4 :element-type 'u8 :initial-element 0) "the channel adapter's sense byte")
(defvar *ca-unack* (make-array 4 :element-type 'u8 :initial-element 0) "attentions not yet answered")
(defvar *ca-asked* (make-array 4 :element-type 'u64 :initial-element 0) "the last attention, microseconds")
(defvar *ca-line* (make-array 4 :element-type 'u8 :initial-element 0) "the remote NCP's switched line")
(defvar *ca-sig* (make-array 4 :element-type 'u8 :initial-element 0) "1: the client interrupted")
(defvar *ca-3270* (make-array 4 :element-type 'u8 :initial-element 0) "1: the client is a 3270")
(defvar *ca-due* (make-array 4 :element-type 'u64 :initial-element 0) "the next poll, microseconds")
;; the queue: unit U's slot K at (U x 64 + K) x 512, its length in *ca-qlen*
(defvar *ca-q* (make-array 131072 :element-type 'u8 :initial-element 0))
(defvar *ca-qlen* (make-array 256 :element-type 'u16 :initial-element 0))
(defvar *ca-qhead* (make-array 4 :element-type 'u32 :initial-element 0))
(defvar *ca-qtail* (make-array 4 :element-type 'u32 :initial-element 0))
;; the client's record being received, unit U's at U x 8192
(defvar *ca-in* (make-array 32768 :element-type 'u8 :initial-element 0))
(defvar *ca-rlen* (make-array 4 :element-type 'u16 :initial-element 0))
(defparameter *ca-count* 0 "the controllers attached")
(defparameter *ca-said* 0 "the things said once, a bit each")
(defparameter *c3705-reads* 0 "Read commands")
(defparameter *c3705-writes* 0 "Write and Write Break commands")
(defparameter *c3705-rejects* 0 "commands rejected")
(defparameter *c3705-lost* 0 "PIUs and client bytes lost: a full queue, a record too long")
(defparameter *c3705-load-writes* 0 "Write IPL commands, their load text left")

(defun ca-say-once (bit)
  "-> T the first time BIT is given"
  (declare (type u32 bit))
  (if (/= (logand *ca-said* (ash 1 bit)) 0)
      nil
      (progn (setq *ca-said* (logior *ca-said* (ash 1 bit))) t)))

;;; ---- the queue ------------------------------------------------------------------------------

(defun q-count (u)
  (declare (type u32 u))
  (- (aref *ca-qtail* u) (aref *ca-qhead* u)))

(defun q-new (u)
  "the offset in *ca-q* of a new PIU at unit U's tail, or +q-full+ (counted, said once)"
  (declare (type u32 u))
  (if (>= (q-count u) +q-slots+)
      (progn
        (setq *c3705-lost* (+ *c3705-lost* 1))
        (when (ca-say-once 0)
          (say 1 "3705 " (hex (aref *ca-addr* u) 4) ": 64 PIUs wait for the host: a PIU is lost"))
        +q-full+)
      (* (+ (* u +q-slots+) (logand (aref *ca-qtail* u) (- +q-slots+ 1))) +q-slot+)))

(defun q-head-slot (u)
  (declare (type u32 u))
  (+ (* u +q-slots+) (logand (aref *ca-qhead* u) (- +q-slots+ 1))))

(defun qb (o i v)
  (declare (type u32 o i v))
  (setf (aref *ca-q* (+ o i)) (logand v #xFF))
  nil)

(defun q16 (o i v)
  (declare (type u32 o i v))
  (qb o i (ash v -8))
  (qb o (+ i 1) v)
  nil)

(defun th1 (o efi daf oaf snf)
  "a FID1 TH at O: the whole BIU (mapping field 11), EFI, the addresses and the sequence number"
  (declare (type u32 o efi daf oaf snf))
  (qb o 0 (logior #x1C efi))
  (qb o 1 0)
  (q16 o 2 daf)
  (q16 o 4 oaf)
  (q16 o 6 snf)
  nil)

(defun rh (o b0 b1 b2)
  (declare (type u32 o b0 b1 b2))
  (qb o 10 b0) (qb o 11 b1) (qb o 12 b2)
  nil)

(defun q-put (u o ru)
  "the PIU at O, its RU RU bytes, queued: its DCF set"
  (declare (type u32 u o ru))
  (q16 o 8 (+ ru 3))
  (setf (aref *ca-qlen* (ash o -9)) (+ +piu-hdr+ ru))     ; a slot is 512 bytes
  (setf (aref *ca-qtail* u) (+ (aref *ca-qtail* u) 1))
  nil)

(defun ncp-seq (u hi)
  "the next sequence number of the SSCP session of the NCP whose address's high byte is HI, or 0"
  (declare (type u32 u hi))
  (cond ((= hi (ash (aref *ca-locsuba* u) -8))
         (setf (aref *ca-seq-a* u) (wrap 16 (+ (aref *ca-seq-a* u) 1))) (aref *ca-seq-a* u))
        ((= hi (ash (aref *ca-rmtsuba* u) -8))
         (setf (aref *ca-seq-b* u) (wrap 16 (+ (aref *ca-seq-b* u) 1))) (aref *ca-seq-b* u))
        (t 0)))

;;; ---- the trace (log level 2) ----------------------------------------------------------------

(defun piu-say (u at n out)
  "a PIU of N bytes of *css-buf* at AT, written by the host (OUT 0) or read by it (1): 48 bytes at most"
  (declare (type u32 u at n out))
  (say-on 2 "3705 " (hex (aref *ca-addr* u) 4))
  (if (= out 1) (say-on 2 " to the host:") (say-on 2 " to the NCP: "))
  (dotimes (i (min n 48))
    (when (or (= i 0) (= i 10) (= i 13)) (say-on 2 " "))
    (say-on 2 (hex (aref *css-buf* (+ at i)) 2)))
  (say 2 " (" (udec n) ")")
  nil)

;;; ---- the PIUs the NCP sends unasked ---------------------------------------------------------

(defun piu-reqcont (u pu-type)
  "REQCONT: a client of PU-TYPE (1 or 2) has connected to the remote NCP's switched line"
  (declare (type u32 u pu-type))
  (setf (aref *ca-line* u) +line-call+)
  (let ((o (q-new u)) (ncp (aref *ca-ncp* u)) (id (logior (ash (logand (aref *ca-idblk* u) #xFFF) 20)
                                                          (logand (aref *ca-idnum* u) #xFFFFF))))
    (declare (type u32 o ncp id))
    (unless (= o +q-full+)
      (th1 o 0 (aref *ca-sscp* u) ncp (ncp-seq u (ash ncp -8)))
      (rh o #x0B 0 0)
      (qb o 13 #x01) (qb o 14 #x02) (qb o 15 #x84)
      (qb o 16 (ash (aref *ca-rmtsuba* u) -8)) (qb o 17 #x01)
      (qb o 18 pu-type) (qb o 19 0)
      (qb o 20 (ash id -24)) (qb o 21 (ash id -16)) (qb o 22 (ash id -8)) (qb o 23 id)
      (q-put u o 11))
    (setf (aref *ca-sig* u) 0))
  nil)

(defun piu-inop (u)
  "INOP: the client's connection ended"
  (declare (type u32 u))
  (let ((o (q-new u)) (ncp (aref *ca-ncp* u)))
    (declare (type u32 o ncp))
    (unless (= o +q-full+)
      (th1 o 0 (aref *ca-sscp* u) ncp (ncp-seq u (ash ncp -8)))
      (rh o #x0B 0 0)
      (qb o 13 #x01) (qb o 14 #x02) (qb o 15 #x81)
      (q16 o 16 (aref *ca-pu* u))
      (qb o 18 #x01)
      (q-put u o 6)))
  nil)

(defun piu-sig (u)
  "SIG on the expedited flow, when the client interrupted"
  (declare (type u32 u))
  (unless (= (aref *ca-sig* u) 0)
    (let ((o (q-new u)))
      (declare (type u32 o))
      (unless (= o +q-full+)
        (th1 o 1 (aref *ca-plu* u) (aref *ca-lu* u) #x1111)
        (rh o #x4B #x80 0)
        (qb o 13 #xC9) (qb o 14 0) (qb o 15 #x01)
        (q-put u o 3)
        (setf (aref *ca-sig* u) 0))))
  nil)

(defun piu-input (u n)
  "the client's record, the N bytes of *ca-in* at unit U's, as PIUs for the host"
  (declare (type u32 u n))
  (let* ((base (* u +in-max+)) (bound (aref *ca-bound* u)) (len n) (at 0) (head 1)
         (room (- (aref *ca-unitsz* u) (+ +bufpd+ +piu-hdr+))))
    (declare (type u32 base len at room) (type u8 bound head))
    ;; unbound: the logon's ending CR and NL left out
    (when (= bound 0)
      (dotimes (k 2)
        (when (> len 0)
          (let ((c (aref *ca-in* (+ base len -1))))
            (declare (type u8 c))
            (when (or (= c #x0D) (= c #x25)) (setq len (- len 1)))))))
    ;; whole or not at all: half a chain would leave VTAM waiting for its end; and never the slots that the NCP's
    ;; answers to VTAM need
    (let ((need (if (or (= (aref *ca-3270* u) 0) (= len 0)) 1 (floor (+ len room -1) room))))
      (declare (type u32 need))
      (when (> (+ (q-count u) need) (- +q-slots+ +q-own+))
        (setq *c3705-lost* (+ *c3705-lost* 1))
        (when (ca-say-once 4)
          (say 1 "3705 " (hex (aref *ca-addr* u) 4) ": the host does not take the client's input: a record of "
               (udec len) " bytes is lost"))
        (return-from piu-input nil)))
    (loop
      (let ((o (q-new u)) (k (min room (- len at))))
        (declare (type u32 o k))
        (when (= o +q-full+) (return))
        (setf (aref *ca-seq-lu* u) (wrap 16 (+ (aref *ca-seq-lu* u) 1)))
        (th1 o 0 (if (= bound 1) (aref *ca-plu* u) (aref *ca-sscp* u)) (aref *ca-lu* u) (aref *ca-seq-lu* u))
        (dotimes (i k) (qb o (+ +piu-hdr+ i) (aref *ca-in* (+ base at i))))
        (setq at (+ at k))
        ;; a line-mode record is one PIU
        (when (= (aref *ca-3270* u) 0)
          (unless (= at len) (setq *c3705-lost* (+ *c3705-lost* 1)))
          (setq at len))
        (let ((fin (= at len)))
          (rh o (logior (if (= head 1) #x02 0) (if fin #x01 0))
              (if (= bound 1) #x90 #x80)
              (if (and fin (= bound 1)) #x20 0))
          (q-put u o k)
          (setq head 0)
          (when fin (return))))))
  nil)
