;;;; ur.lisp - the System/370's unit-record devices: the 3215 console, the printers, the card reader and punch.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each is a unit of the table below, at a channel address (css-attach), with the
;;;; commands Hercules gives MVS ([HYPERION] con1052c.c, printer.c, cardrdr.c,
;;;; cardpch.c; facts only). The data are EBCDIC (code page 037, src/lib/ebcdic.lisp)
;;;; and host files hold Latin-1 lines.
;;;;
;;;;   * The 3215 console: Write (01, 09 with a carrier return), NOP (03), Read
;;;;     Inquiry (0A), Audible Alarm (0B), Sense (04), Sense ID (E4: FF, the type
;;;;     twice, 00). Its lines go to the host's output. A read takes the next typed
;;;;     line; with none it waits in the channel (+css-wait+) until one is typed. A
;;;;     line typed while no read waits makes the console present attention, as the
;;;;     REQUEST key does. The machine types lines from its rules: when a line the
;;;;     console writes holds a rule's text, the rule's reply is typed (as Hercules'
;;;;     hao: TK4-'s IPL script replies to IEA101A this way).
;;;;   * The 1403 and 3211 printers: the writes (low bits 01) print a line and then
;;;;     move the carriage (bits 3-4 the lines to space, 0 none; bit 7 a skip, to
;;;;     channel 1 a new page); the controls (low bits 11) only move it; Sense. The
;;;;     loads of the FCB and UCS buffers and the diagnostic commands take their data
;;;;     and end normally (their contents are not described).
;;;;   * The 3505 reader: a read (low bits 10) gives the next card, a line of its deck
;;;;     file (Latin-1, as Hercules' "ascii") as 80 EBCDIC columns, padded with blanks
;;;;     and cut at 80 ("trunc"). After the last card: unit exception with "eof", else
;;;;     intervention required. With no deck (a socket device) every read is
;;;;     intervention required.
;;;;   * The 3525 punch: a write punches a card, written as a line with its trailing
;;;;     blanks cut.
;;;;   * The cards of a reader and a punch are in code page 037, or in 1047 when the
;;;;     device's line of the configuration says so (conf.lisp): C source has its
;;;;     brackets and its circumflex elsewhere in the two.
;;;; Every other command ends with unit check and command reject (sense byte 0 80h),
;;;; counted.

(in-package :sys.s390)

(defconstant +ur-units+ 32)
(defconstant +kind-console+ 1)
(defconstant +kind-printer+ 2)
(defconstant +kind-reader+ 3)
(defconstant +kind-punch+ 4)
(defconstant +kind-dasd+ 5)
(defconstant +kind-3705+ 6)               ; a 3705 (src/dev/net/c3705), attached by conf.lisp
(defconstant +ok+ #x0C)                 ; channel end and device end
(defconstant +uc+ #x0E)                 ; with unit check
(defconstant +ue+ #x0D)                 ; with unit exception
(defconstant +not-ready+ (logior #x0E +css-immed+))     ; unit check at the command's start ([S370POP] 13-29, 6)
(defconstant +imm+ (logior #x0C +css-immed+))   ; an immediate command: no data ([S370POP] 13-55)
(defconstant +sense-cr+ #x80)           ; command reject
(defconstant +sense-ir+ #x40)           ; intervention required
(defconstant +ur-flag-eof+ 1)
(defconstant +ur-flag-crlf+ 2)
(defconstant +ur-flag-deck+ 4)
(defconstant +ur-flag-1047+ 8)          ; the cards are in code page 1047, not 037
(defconstant +con-rules+ 16)
(defconstant +con-pool+ 4096)
(defconstant +con-queue+ 32)

(declaim (type (simple-array u16 (32)) *ur-addr* *ur-type*)
         (type (simple-array u8 (32)) *ur-sense* *ur-flags*)
         (type (simple-array s32 (32)) *ur-file*)
         (type (simple-array u64 (32)) *ur-off* *ur-size*)
         (type u32 *ur-count* *ur-rejects* *ur-buf* *con-lines* *con-rule-n* *con-pool-n* *q-head* *q-tail*
               *q-pool-n* *con-col*)
         (type (simple-array u8 (4096)) *con-pool* *q-pool*)
         (type (simple-array u16 (16)) *rule-at* *rule-len* *reply-at* *reply-len*)
         (type (simple-array u16 (32)) *q-at* *q-len*)
         (type (simple-array u8 (256)) *con-line*))
(defvar *ur-addr* (make-array 32 :element-type 'u16 :initial-element 0))
(defvar *ur-type* (make-array 32 :element-type 'u16 :initial-element 0) "3215, 1403, 3211, 3505, 3525")
(defvar *ur-sense* (make-array 32 :element-type 'u8 :initial-element 0))
(defvar *ur-flags* (make-array 32 :element-type 'u8 :initial-element 0))
(defvar *ur-file* (make-array 32 :element-type 's32 :initial-element -1))
(defvar *ur-off* (make-array 32 :element-type 'u64 :initial-element 0) "the file's next byte")
(defvar *ur-size* (make-array 32 :element-type 'u64 :initial-element 0) "a deck's bytes")
(defparameter *ur-count* 0)
(defparameter *ur-rejects* 0 "commands rejected")
(defparameter *ur-buf* 0 "a 512-byte buffer in flat memory for the files")
(defparameter *con-lines* 0 "lines the consoles wrote")
(defvar *con-line* (make-array 256 :element-type 'u8 :initial-element 0) "the line the console writes, Latin-1")
(defparameter *con-col* 0)
;; the rules: text to find and the reply, in *con-pool*
(defvar *con-pool* (make-array 4096 :element-type 'u8 :initial-element 0))
(defparameter *con-pool-n* 0)
(defparameter *con-rule-n* 0)
(defvar *rule-at* (make-array 16 :element-type 'u16 :initial-element 0))
(defvar *rule-len* (make-array 16 :element-type 'u16 :initial-element 0))
(defvar *reply-at* (make-array 16 :element-type 'u16 :initial-element 0))
(defvar *reply-len* (make-array 16 :element-type 'u16 :initial-element 0))
;; the typed lines not yet read, Latin-1, in *q-pool*
(defvar *q-pool* (make-array 4096 :element-type 'u8 :initial-element 0))
(defparameter *q-pool-n* 0)
(defvar *q-at* (make-array 32 :element-type 'u16 :initial-element 0))
(defvar *q-len* (make-array 32 :element-type 'u16 :initial-element 0))
(defparameter *q-head* 0)
(defparameter *q-tail* 0)

(defun ur-attach (addr type file flags)
  "the unit-record device TYPE at ADDR over host file handle FILE (-1 none) -> its unit, or +css-none+"
  (declare (type u16 addr type) (type s32 file) (type u8 flags))
  (if (>= *ur-count* +ur-units+)
      +css-none+
      (let* ((u *ur-count*)
             (kind (cond ((= type #x3215) +kind-console+) ((= type #x3505) +kind-reader+)
                         ((= type #x3525) +kind-punch+) (t +kind-printer+))))
        (declare (type u32 u) (type u8 kind))
        (if (= (css-attach addr kind u) +css-none+)
            +css-none+
            (progn
              (when (= *ur-buf* 0) (setq *ur-buf* (stage-alloc 512)))
              (setf (aref *ur-addr* u) addr (aref *ur-type* u) type (aref *ur-file* u) file
                    (aref *ur-flags* u) flags (aref *ur-sense* u) 0 (aref *ur-off* u) 0
                    (aref *ur-size* u) (if (>= file 0) (max 0 (host-file-size (wrap 32 file))) 0))
              (setq *ur-count* (+ u 1))
              u)))))

(defun ur-reject (u)
  (declare (type u32 u))
  (setf (aref *ur-sense* u) +sense-cr+)
  (setq *ur-rejects* (+ *ur-rejects* 1))
  (logior +uc+ +css-immed+))               ; at the command's start, as an immediate one ends ([S370POP] 13-29)

(defun ur-give (n count)
  "the answer of a command that gives N bytes of *css-buf* for COUNT"
  (declare (type u32 n count))
  (logior +ok+ (ash (if (> count n) (- count n) 0) 8) (if (> n count) #x1000000 0)))

(defun ur-sense (u count)
  (declare (type u32 u count))
  (setf (aref *css-buf* 0) (aref *ur-sense* u))
  (setf (aref *ur-sense* u) 0)
  (ur-give 1 count))

(defun ur-sense-id (u count)
  "FF, the type, 00, the type, 00 ([HYPERION] con1052c.c)"
  (declare (type u32 u count))
  (let ((ty (aref *ur-type* u)))
    (setf (aref *css-buf* 0) #xFF (aref *css-buf* 1) (ash ty -8) (aref *css-buf* 2) (logand ty #xFF)
          (aref *css-buf* 3) 0 (aref *css-buf* 4) (ash ty -8) (aref *css-buf* 5) (logand ty #xFF)
          (aref *css-buf* 6) 0)
    (ur-give 7 count)))

(defun ur-out (u n)
  "N bytes at *ur-buf* to unit U's file"
  (declare (type u32 u n))
  (let ((h (aref *ur-file* u)))
    (when (and (>= h 0) (> n 0))
      (host-file-write (wrap 32 h) (aref *ur-off* u) *ur-buf* n)
      (setf (aref *ur-off* u) (+ (aref *ur-off* u) n))))
  nil)

(defun ur-newline (u)
  (declare (type u32 u))
  (if (/= (logand (aref *ur-flags* u) +ur-flag-crlf+) 0)
      (progn (mem-write 8 *ur-buf* 13) (mem-write 8 (+ *ur-buf* 1) 10) (ur-out u 2))
      (progn (mem-write 8 *ur-buf* 10) (ur-out u 1)))
  nil)

;;; ---- the console -----------------------------------------------------------------------------

(defun con-add-reply (p n)
  "a rule from the N bytes at flat P: TEXT=REPLY -> 1, 0 when the tables are full or it has no ="
  (declare (type u32 p n))
  (let ((eq n))
    (declare (type u32 eq))
    (dotimes (i n) (when (and (= eq n) (= (mem-read 8 (+ p i)) 61)) (setq eq i)))
    (if (or (= eq n) (= eq 0) (>= *con-rule-n* +con-rules+) (> (+ *con-pool-n* n) +con-pool+))
        0
        (let ((r *con-rule-n*) (at *con-pool-n*))
          (declare (type u32 r at))
          (dotimes (i n) (setf (aref *con-pool* (+ at i)) (mem-read 8 (+ p i))))
          (setf (aref *rule-at* r) at (aref *rule-len* r) eq
                (aref *reply-at* r) (+ at eq 1) (aref *reply-len* r) (- n eq 1))
          (setq *con-rule-n* (+ r 1) *con-pool-n* (+ at n))
          1))))

(defun con-console-addr ()
  "the first console's address, or +css-none+"
  (dotimes (u *ur-count*)
    (when (= (aref *ur-type* u) #x3215) (return-from con-console-addr (aref *ur-addr* u))))
  +css-none+)

(defun con-type (pool at n)
  "type the line of N bytes at AT of the u8 array POOL on the console"
  (declare (type (simple-array u8 (4096)) pool) (type u32 at n))
  (when (and (< (- *q-tail* *q-head*) +con-queue+) (<= (+ *q-pool-n* n) +con-pool+))
    (let ((k (logand *q-tail* (- +con-queue+ 1))))
      (declare (type u32 k))
      (dotimes (i n) (setf (aref *q-pool* (+ *q-pool-n* i)) (aref pool (+ at i))))
      (setf (aref *q-at* k) *q-pool-n* (aref *q-len* k) n)
      (setq *q-pool-n* (+ *q-pool-n* n) *q-tail* (+ *q-tail* 1))))
  (let ((a (con-console-addr)))
    (declare (type u16 a))
    (unless (= a +css-none+)
      ;; a read waits: it goes on; else the console asks for one
      (css-resume a)
      (css-attention a)))
  nil)

(defun con-type-line (p n)
  "type the N bytes at flat P on the console (the machine's own input)"
  (declare (type u32 p n))
  (let ((at *con-pool-n*))
    (declare (type u32 at))
    (when (<= (+ at n) +con-pool+)
      (dotimes (i n) (setf (aref *con-pool* (+ at i)) (mem-read 8 (+ p i))))
      (con-type *con-pool* at n)))
  nil)

(defun con-match ()
  "the rules whose text the console's last line holds type their replies"
  (dotimes (r *con-rule-n*)
    (let ((at (aref *rule-at* r)) (len (aref *rule-len* r)) (hit 0))
      (declare (type u32 at len) (type u8 hit))
      (when (<= len *con-col*)
        (dotimes (s (+ (- *con-col* len) 1))
          (when (= hit 0)
            (let ((same 1))
              (declare (type u8 same))
              (dotimes (i len)
                (unless (= (aref *con-line* (+ s i)) (aref *con-pool* (+ at i))) (setq same 0)))
              (setq hit same)))))
      (when (= hit 1)
        (say 1 "s390: reply " (udec r) " typed")
        (con-type *con-pool* (aref *reply-at* r) (aref *reply-len* r)))))
  nil)

(defun con-write (count cr)
  "the console prints COUNT bytes of *css-buf*; CR 1 ends the line"
  (declare (type u32 count) (type u8 cr))
  (dotimes (i count)
    (let ((c (ebcdic-latin1 (aref *css-buf* i))))
      (declare (type u8 c))
      (when (or (< c 32) (and (>= c 127) (< c 160))) (setq c 32))
      (host-write-char c)
      (when (< *con-col* 256)
        (setf (aref *con-line* *con-col*) c)
        (setq *con-col* (+ *con-col* 1)))))
  (when (= cr 1)
    (host-newline)
    (setq *con-lines* (+ *con-lines* 1))
    (con-match)
    (setq *con-col* 0))
  nil)

(defun con-read (count)
  "the next typed line to *css-buf*, or +css-wait+"
  (declare (type u32 count))
  (if (= *q-head* *q-tail*)
      +css-wait+
      (let* ((k (logand *q-head* (- +con-queue+ 1))) (at (aref *q-at* k)) (n (aref *q-len* k)))
        (declare (type u32 k at n))
        ;; the typed line, as Hercules echoes it
        (dotimes (i n) (host-write-char (aref *q-pool* (+ at i))))
        (host-newline)
        (dotimes (i (min n count)) (setf (aref *css-buf* i) (latin1-ebcdic (aref *q-pool* (+ at i)))))
        (setq *q-head* (+ *q-head* 1))
        (when (= *q-head* *q-tail*) (setq *q-pool-n* 0))
        (ur-give n count))))

(defun con-ccw (u cmd count)
  (declare (type u32 u count) (type u8 cmd))
  (cond ((= cmd #x01) (con-write count 0) +ok+)
        ((= cmd #x09) (con-write count 1) +ok+)
        ((or (= cmd #x03) (= cmd #x0B)) +imm+)          ; immediate ([HYPERION] con1052c.c)
        ((= cmd #x0A) (con-read count))
        ((= cmd #x04) (ur-sense u count))
        ((= cmd #xE4) (ur-sense-id u count))
        (t (ur-reject u))))

(defun con-poll ()
  "typed lines wait and no read takes them: the console asks again, when it is idle"
  (unless (= *q-head* *q-tail*)
    (let ((a (con-console-addr)))
      (declare (type u16 a))
      (unless (= a +css-none+)
        (css-resume a)
        (css-attention a))))
  nil)

;;; ---- the printers -----------------------------------------------------------------------------

(defun prt-move (u cmd)
  "the carriage moves as command CMD says"
  (declare (type u32 u) (type u8 cmd))
  (cond ((/= (logand cmd #x80) 0)
         (if (= (bit-field cmd 3 4) 1)
             (progn (mem-write 8 *ur-buf* 12) (ur-out u 1))
             (ur-newline u)))
        ((= (bit-field cmd 3 2) 0)
         (mem-write 8 *ur-buf* 13) (ur-out u 1))
        (t (dotimes (i (bit-field cmd 3 2)) (ur-newline u))))
  nil)

(defun prt-ccw (u cmd count)
  (declare (type u32 u count) (type u8 cmd))
  (cond ((= (logand cmd 3) 1)
         (let ((n (min count 256)) (end 0))
           (declare (type u32 n end))
           ;; the line without its trailing blanks
           (dotimes (i n)
             (let ((c (ebcdic-latin1 (aref *css-buf* i))))
               (declare (type u8 c))
               (when (or (< c 32) (and (>= c 127) (< c 160))) (setq c 32))
               (mem-write 8 (+ *ur-buf* i) c)
               (unless (= c 32) (setq end (+ i 1)))))
           (ur-out u end)
           (prt-move u cmd)
           +ok+))
        ((= cmd #x04) (ur-sense u count))
        ;; the control commands are immediate ([HYPERION] printer.c, its table of immediate commands)
        ((= cmd #x03) +imm+)
        ((or (= cmd #x23) (= cmd #x43) (= cmd #x63) (= cmd #x6B) (= cmd #x73) (= cmd #x7B) (= cmd #x83)
             (= cmd #xEB) (= cmd #xF3) (= cmd #xFB))
         +imm+)
        ((= (logand cmd 3) 3) (prt-move u cmd) +imm+)
        (t (ur-reject u))))

;;; ---- the card reader and punch ----------------------------------------------------------------

(defun card-in (u c)
  "the column that Latin-1 character C is on a card of unit U, in its code page"
  (declare (type u32 u) (type u8 c))
  (if (/= (logand (aref *ur-flags* u) +ur-flag-1047+) 0) (latin1-ebcdic1047 c) (latin1-ebcdic c)))

(defun card-out (u b)
  "the Latin-1 character of column B of a card of unit U, in its code page"
  (declare (type u32 u) (type u8 b))
  (if (/= (logand (aref *ur-flags* u) +ur-flag-1047+) 0) (ebcdic1047-latin1 b) (ebcdic-latin1 b)))

(defun rdr-ccw (u cmd count)
  (declare (type u32 u count) (type u8 cmd))
  (cond ((= (logand cmd 3) 2)
         (let ((off (aref *ur-off* u)) (size (aref *ur-size* u)))
           (declare (type u64 off size))
           (cond ((= (logand (aref *ur-flags* u) +ur-flag-deck+) 0)
                  (setf (aref *ur-sense* u) +sense-ir+) +not-ready+)
                 ((>= off size)
                  (if (/= (logand (aref *ur-flags* u) +ur-flag-eof+) 0)
                      (logior +ue+ (ash count 8))     ; no card: nothing of the count is given
                      (progn (setf (aref *ur-sense* u) +sense-ir+) +not-ready+)))
                 (t
                  ;; the next line of the deck
                  (let* ((h (wrap 32 (aref *ur-file* u)))
                         (n (wrap 32 (max 0 (host-file-read h off *ur-buf* (wrap 32 (min 256 (- size off)))))))
                         (len n) (col 0))
                    (declare (type u32 n len col))
                    (dotimes (i n) (when (and (= len n) (= (mem-read 8 (+ *ur-buf* i)) 10)) (setq len i)))
                    (setf (aref *ur-off* u) (+ off (min n (+ len 1))))
                    (dotimes (i 80) (setf (aref *css-buf* i) #x40))
                    (dotimes (i len)
                      (let ((c (mem-read 8 (+ *ur-buf* i))))
                        (declare (type u8 c))
                        (when (and (/= c 13) (< col 80))
                          (setf (aref *css-buf* col) (card-in u c))
                          (setq col (+ col 1)))))
                    (ur-give 80 count))))))
        ((= cmd #x04) (ur-sense u count))
        ;; with no deck every other command ends as a read would ([HYPERION] cardrdr.c)
        ((= (logand (aref *ur-flags* u) +ur-flag-deck+) 0)
         (logior (if (/= (logand (aref *ur-flags* u) +ur-flag-eof+) 0)
                     +ue+
                     (progn (setf (aref *ur-sense* u) +sense-ir+) +not-ready+))
                 (if (= cmd #x03) +css-immed+ 0)))
        ((= cmd #x03) +imm+)
        ((= (logand cmd 3) 3) +ok+)
        (t (ur-reject u))))

(defun pch-ccw (u cmd count)
  (declare (type u32 u count) (type u8 cmd))
  (cond ((= (logand cmd 3) 1)
         (let ((n (min count 80)) (end 0))
           (declare (type u32 n end))
           (dotimes (i n)
             (let ((c (card-out u (aref *css-buf* i))))
               (declare (type u8 c))
               (mem-write 8 (+ *ur-buf* i) c)
               (unless (= c 32) (setq end (+ i 1)))))
           (ur-out u end)
           (ur-newline u)
           +ok+))
        ((= cmd #x04) (ur-sense u count))
        ((= cmd #x03) +imm+)
        ((= (logand cmd 3) 3) +ok+)
        (t (ur-reject u))))

(defun ur-ccw (kind u cmd count)
  "command CMD of COUNT bytes on unit-record unit U of KIND"
  (declare (type u8 kind cmd) (type u32 u count))
  (cond ((= kind +kind-console+) (con-ccw u cmd count))
        ((= kind +kind-printer+) (prt-ccw u cmd count))
        ((= kind +kind-reader+) (rdr-ccw u cmd count))
        (t (pch-ccw u cmd count))))
