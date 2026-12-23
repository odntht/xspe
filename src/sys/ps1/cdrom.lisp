;;;; cdrom.lisp - the CD-ROM controller at 1F801800h: commands, responses, interrupts, sectors.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "CDROM Drive": four 8-bit registers in four banks ("CDROM
;;;; Controller I/O Ports"): HSTS/ADDRESS, COMMAND/RESULT, PARAMETER/RDDATA/
;;;; HINTMSK, HCHPCTL/HCLRCTL/HINTSTS. A command (with its parameters in the
;;;; 16-byte FIFO) is acknowledged after a delay with INT3 and its response
;;;; bytes ("CDROM Controller Command Summary"), some later with INT2; the
;;;; reads deliver a sector a period (75 a second, 150 at double speed) with
;;;; INT1; INT5 reports errors. The interrupts are queued: the next one is
;;;; delivered once the last is acknowledged (HCLRCTL), no sooner than
;;;; CD-INT-GAP cycles after that ("a small delay between the acknowledge and
;;;; the next interrupt", "Data Request"; mednafen's cdc.c waits 2000). IRQ2
;;;; is (HINTMSK AND HINTSTS) non-zero. Init aborts every command ("Init"):
;;;; the second responses still to come go; a command after Stop drops Stop's
;;;; ("BUSYSTS flag"), while Pause's still comes.
;;;;
;;;; A Setloc is unprocessed until a read, a seek or a play takes it ("Seek
;;;; Commands"); a read without one goes on if the drive is reading, or, paused,
;;;; starts again at the sector it delivered last.
;;;;
;;;; Delays, in CPU cycles: the first response 50401 (0C4E1h, GetStat's
;;;; average in "Command Summary"; Init 81102), a seek one sector period,
;;;; Pause and Stop's second response the averages a console gave in
;;;; "Response Timings"; a read's first sector one period after its seek.
;;;; The stat byte: bit 1 the motor, 5 reading, 6 seeking, 7 playing (one
;;;; of these at a time).
;;;;
;;;; Sectors come from the disc image (disc.lisp) into a sector buffer; a write
;;;; of HCHPCTL with bit 7 (BFRD) makes the last delivered one readable through
;;;; RDDATA (or DMA3): 800h bytes of user data, or 924h (the whole sector but its sync)
;;;; with Setmode bit 5. XA-ADPCM sectors (Mode 2, submode audio + real-time)
;;;; go to the XA decoder with Setmode bit 6 instead of the CPU ("Data/ADPCM
;;;; Sector Filtering/Delivery"); with the filter (Setmode bit 3) those of
;;;; another file or channel go nowhere, while a data sector of any reaches
;;;; the CPU unless an interrupt is pending. CD-DA plays from Play's position
;;;; (spu.lisp mixes both).

(in-package :sys.ps1)

(defconstant cd-period-1x 451584)       ; 33868800 / 75
(defconstant cd-ack-delay 50401)
(defconstant cd-init-delay 81102)
(defconstant cd-int-gap 2000)

(declaim (type u8 *cd-bank* *cd-ie* *cd-if* *cd-pcount* *cd-rcount* *cd-rpos* *cd-busy* *cd-cmd*
               *cd-mode* *cd-state* *cd-motor* *cd-bfrd* *cd-filter-file* *cd-filter-chan* *cd-mute*
               *cd-shell* *cd-npend* *cd-report-n* *cd-setloc-new* *cd-exec*)
         (type u32 *cd-lba* *cd-setloc* *cd-data-pos* *cd-data-size* *cd-sector* *cd-data*
                   *cd-ready* *cd-ready-n* *cd-data-n*)
         (type u64 *cd-ack-at* *cd-next-sector* *cd-ready-at* *cd-int-free-at*)
         (type (simple-array (unsigned-byte 8) (16)) *cd-param* *cd-resp*)
         (type (simple-array (unsigned-byte 8) (4)) *cd-pend-type* *cd-pend-len* *cd-pend-cmd*)
         (type (simple-array (unsigned-byte 64) (4)) *cd-pend-at*)
         (type (simple-array (unsigned-byte 8) (64)) *cd-pend-bytes*))
(defparameter *cd-bank* 0)
(defparameter *cd-ie* 0)               ; HINTMSK
(defparameter *cd-if* 0)               ; HINTSTS bits 0-4
(defparameter *cd-param* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *cd-pcount* 0)
(defparameter *cd-resp* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *cd-rcount* 0)
(defparameter *cd-rpos* 0)
(defparameter *cd-busy* 0)
(defparameter *cd-cmd* 0)
(defparameter *cd-ack-at* #xFFFFFFFFFFFFFFFF)
(defparameter *cd-int-free-at* 0)       ; the next interrupt no sooner (CD-INT-GAP after an acknowledge)
(defparameter *cd-mode* 0)
(defparameter *cd-state* 0)            ; 0 idle, 1 seeking for a read, 2 reading, 3 playing, 4 seeking for play
(defparameter *cd-motor* 1)
(defparameter *cd-shell* 0)
(defparameter *cd-lba* 150)            ; the head
(defparameter *cd-setloc* 150)
(defparameter *cd-setloc-new* 0)        ; 1: a Setloc no read or play has taken yet (a seek leaves the head on it)
(defparameter *cd-next-sector* #xFFFFFFFFFFFFFFFF)
(defparameter *cd-bfrd* 0)
(defparameter *cd-sector* 0)           ; the last sector delivered (raw, staging memory)
(defparameter *cd-data* 0)             ; the sector buffer the CPU reads (a copy of it)
(defparameter *cd-data-pos* 0)
(defparameter *cd-data-size* 0)        ; 0: empty
(defparameter *cd-filter-file* 0)
(defparameter *cd-filter-chan* 0)
(defparameter *cd-mute* 0)
(defparameter *cd-ready* 0)            ; the last data sector delivered with INT1 (raw)
(defparameter *cd-ready-n* 0)          ; how many sectors were delivered so
(defparameter *cd-data-n* 0)           ; and which of them the sector buffer holds
(defparameter *cd-report-n* 0)
(defparameter *cd-ready-at* 0)
;; queued interrupts: type, the command they answer, the time they are due, their response bytes (16 each)
(defparameter *cd-npend* 0)
(defparameter *cd-pend-type* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *cd-pend-cmd* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *cd-pend-len* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *cd-pend-at* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *cd-pend-bytes* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *cd-exec* 0)              ; the command executing, the one its interrupts answer (0: the drive's own)

;; the CD audio volume matrix ([PSXSPX] "ATV0 (L->L volume)" ...), 80h = normal
(declaim (type u32 *cd-atv0* *cd-atv1* *cd-atv2* *cd-atv3* *cd-atvn0* *cd-atvn1* *cd-atvn2* *cd-atvn3*))
(defparameter *cd-atv0* #x80)
(defparameter *cd-atv1* 0)
(defparameter *cd-atv2* #x80)
(defparameter *cd-atv3* 0)
(defparameter *cd-atvn0* #x80)          ; written, applied by ADPCTL bit 5
(defparameter *cd-atvn1* 0)
(defparameter *cd-atvn2* #x80)
(defparameter *cd-atvn3* 0)

(declaim (notinline xa-sector cdda-sector))
(defun xa-sector (ea) (declare (type u32 ea) (ignore ea)) nil)       ; spu.lisp
(defun cdda-sector (ea) (declare (type u32 ea) (ignore ea)) nil)

(defun cdrom-init ()
  (setq *cd-sector* (stage-alloc 2352) *cd-data* (stage-alloc 2352) *cd-ready* (stage-alloc 2352)
        *cd-lba* 150 *cd-setloc* 150 *cd-setloc-new* 0 *cd-state* 0 *cd-npend* 0 *cd-if* 0 *cd-ie* 0
        *cd-int-free-at* 0 *cd-exec* 0 *cd-last-rt* 0 *cd-ready-n* 0 *cd-data-n* 0 *cd-motor* (if (= *disc-open* 1) 1 0))
  nil)

;;; ---- status and interrupts ------------------------------------------------------------------

(defun cd-stat ()
  (logior (if (= *cd-motor* 1) 2 0) (ash *cd-shell* 4)
          (case *cd-state* ((1 4) #x40) (2 #x20) (3 #x80) (t 0))))

(defun cd-irq-check ()
  (when (/= (logand *cd-if* *cd-ie* #x1F) 0)
    (irq-raise +irq-cdrom+))
  nil)

(defun cd-pend-move (from to)
  "pending interrupt FROM's slot copied to slot TO"
  (declare (type u8 from to))
  (setf (aref *cd-pend-type* to) (aref *cd-pend-type* from)
        (aref *cd-pend-cmd* to) (aref *cd-pend-cmd* from)
        (aref *cd-pend-len* to) (aref *cd-pend-len* from)
        (aref *cd-pend-at* to) (aref *cd-pend-at* from))
  (dotimes (k 16) (setf (aref *cd-pend-bytes* (+ (* 16 to) k)) (aref *cd-pend-bytes* (+ (* 16 from) k))))
  nil)

(defun cd-queue (type delay)
  "queue interrupt TYPE DELAY cycles from now, among the pending ones in the order they fall due (a command's INT3
   comes before a second response an older command still has to give, as Init's or Pause's INT2); its response
   bytes follow with CD-PUSH -> its slot"
  (declare (type u8 type) (type u64 delay))
  (let ((n *cd-npend*) (at (+ *now* delay)))
    (declare (type u64 at))
    (when (>= n 4)
      ;; full: the oldest pending goes
      (dotimes (i 3) (cd-pend-move (+ i 1) i))
      (setq n 3))
    (let ((slot n))
      (declare (type u8 slot))
      (loop while (and (> slot 0) (> (aref *cd-pend-at* (- slot 1)) at)) do
        (cd-pend-move (- slot 1) slot)
        (setq slot (- slot 1)))
      (setf (aref *cd-pend-type* slot) type (aref *cd-pend-cmd* slot) *cd-exec* (aref *cd-pend-len* slot) 0
            (aref *cd-pend-at* slot) at)
      (setq *cd-npend* (+ n 1))
      slot)))

(defun cd-push (slot b)
  (declare (type u8 slot) (type u32 b))
  (let ((l (aref *cd-pend-len* slot)))
    (when (< l 16)
      (setf (aref *cd-pend-bytes* (+ (* 16 slot) l)) (wrap 8 b) (aref *cd-pend-len* slot) (+ l 1))))
  nil)

(defun cd-int-stat (type delay)
  "interrupt TYPE with the stat byte"
  (declare (type u8 type) (type u64 delay))
  (cd-push (cd-queue type delay) (cd-stat)))

(defun cd-error (err)
  "INT5(stat+1, ERR)"
  (declare (type u8 err))
  (let ((s (cd-queue 5 0)))
    (cd-push s (logior (cd-stat) 1))
    (cd-push s err)))

(defun cd-drop (type cmd)
  "the queued interrupts of TYPE that command CMD gave (0: the drive's own, as a sector's INT1) go -> how many"
  (declare (type u8 type cmd))
  (let ((j 0) (n *cd-npend*))
    (declare (type u8 j n))
    (dotimes (i n)
      (unless (and (= (aref *cd-pend-type* i) type) (= (aref *cd-pend-cmd* i) cmd))
        (unless (= i j) (cd-pend-move i j))
        (setq j (+ j 1))))
    (setq *cd-npend* j)
    (- n j)))

(defun cd-deliver ()
  "the first queued interrupt, when it is due and the last one is acknowledged"
  (when (and (> *cd-npend* 0) (= (logand *cd-if* 7) 0) (<= (aref *cd-pend-at* 0) *now*)
             (<= *cd-int-free-at* *now*))
    (setq *cd-if* (logior (logand *cd-if* #x18) (aref *cd-pend-type* 0))
          *cd-rcount* (aref *cd-pend-len* 0) *cd-rpos* 0)
    (dotimes (k 16) (setf (aref *cd-resp* k) (if (< k *cd-rcount*) (aref *cd-pend-bytes* k) 0)))
    (dotimes (i (- *cd-npend* 1)) (cd-pend-move (+ i 1) i))
    (setq *cd-npend* (- *cd-npend* 1))
    (say 3 "cdrom: INT" (udec (logand *cd-if* 7)) " " (hex (aref *cd-resp* 0) 2) " " (hex (aref *cd-resp* 1) 2)
         " ie " (hex *cd-ie* 2) " at " (udec *now*))
    (cd-irq-check))
  nil)

(defun cd-schedule ()
  (let ((m (min *cd-ack-at* *cd-next-sector*)))
    (declare (type u64 m))
    (when (and (> *cd-npend* 0) (= (logand *cd-if* 7) 0))
      (setq m (min m (max *now* (aref *cd-pend-at* 0) *cd-int-free-at*))))
    (sched-at ev-cdrom m))
  nil)

;;; ---- positions ------------------------------------------------------------------------------

(defun from-bcd (b) (declare (type u32 b)) (+ (* 10 (ash b -4)) (logand b 15)))

(defun cd-period ()
  (if (logbitp 7 *cd-mode*) (floor cd-period-1x 2) cd-period-1x))

;; --cd-read-speed (main.lisp), not the console's: 0 its pace, 1 to 3 a double-speed data read's sectors and seeks
;; 2, 4 or 8 times as fast, 4 (max) as fast as 8 and each next sector CD-MAX-GAP cycles after the program read the
;; last one's data; a sector due while a command of the program waits to execute comes after it (CDROM-EVENT). A
;; program that times its reads by the drive's fixed rate breaks above 0 (docs/run.md).
(declaim (type u8 *cd-read-speed* *cd-last-rt*))
(defparameter *cd-read-speed* 0)
(defparameter *cd-last-rt* 0)           ; 1: the last sector read was a real-time one (its subheader's submode bit 6)
(defconstant cd-max-gap 2000)

(defun cd-fast-p (state)
  "a read (STATE 1 or 2) the drive may run ahead of the console in: double speed, no XA-ADPCM nor CD-DA mode, the
   last sector not a real-time one, a speed above the console's"
  (declare (type u8 state))
  (and (> *cd-read-speed* 0) (or (= state 1) (= state 2)) (logbitp 7 *cd-mode*) (not (logbitp 6 *cd-mode*))
       (not (logbitp 0 *cd-mode*)) (= *cd-last-rt* 0)))

(defun cd-read-period (state)
  "the cycles a sector, or a seek's step, takes in STATE: the console's period, divided by the speed's factor when
   the drive may run ahead"
  (declare (type u8 state))
  (if (cd-fast-p state) (floor (cd-period) (ash 1 (min *cd-read-speed* 3))) (cd-period)))

(defun cd-track-at (lba)
  "the track of LBA (1 when before the first)"
  (declare (type u32 lba))
  (let ((n 1))
    (declare (type u32 n))
    (loop for i from 1 to *disc-tracks* do
      (when (>= lba (disc-track-start i)) (setq n i)))
    n))

;;; ---- commands -------------------------------------------------------------------------------

(defun cd-bios-read (first count)
  "the drive as the BIOS's CdReadSector leaves it ([PSXSPX] A(A5h): mode 80h): COUNT sectors read from absolute
   sector FIRST, paused after the last, its Setloc taken"
  (declare (type u32 first count))
  (setq *cd-mode* #x80 *cd-setloc* first *cd-setloc-new* 0 *cd-lba* (+ first count) *cd-state* 0
        *cd-next-sector* ev-never *cd-motor* 1)
  (cd-schedule)
  nil)

(defun cd-start-read (state)
  "seek to the Setloc position, then read (STATE 1) or play (4)"
  (declare (type u8 state))
  (setq *cd-setloc-new* 0)
  (let ((far (> (if (> *cd-setloc* *cd-lba*) (- *cd-setloc* *cd-lba*) (- *cd-lba* *cd-setloc*)) 16)))
    (setq *cd-lba* *cd-setloc* *cd-state* state *cd-report-n* 0
          *cd-next-sector* (+ *now* cd-ack-delay (cd-read-period state) (if far (cd-read-period state) 0)))))

(defun cd-command (c)
  "command C's first response (its acknowledgement time has come)"
  (declare (type u8 c))
  (say 3 "cdrom: command " (hex c 2) " params " (udec *cd-pcount*) " " (hex (aref *cd-param* 0) 2) " "
       (hex (aref *cd-param* 1) 2) " " (hex (aref *cd-param* 2) 2) " at " (udec *now*))
  (let ((np *cd-pcount*))
    (setq *cd-pcount* 0)
    (when (and (= *disc-open* 0) (case c ((1 #xA #xE #xF #x19 #x1C) nil) (t t)))
      (cd-error #x80)
      (return-from cd-command nil))
    ;; [PSXSPX] "Init": it aborts every command, so the responses they still owe go (a Pause's INT2 1.1 M cycles
    ;; on would come among the next commands' answers); "BUSYSTS flag": a command after Stop's first response drops
    ;; Stop's second, while Pause's still comes
    (if (= c #x0A)
        (when (> *cd-npend* 0)
          (say 3 "cdrom: Init aborts " (udec *cd-npend*) " pending interrupts, the first INT"
               (udec (aref *cd-pend-type* 0)) " of command " (hex (aref *cd-pend-cmd* 0) 2))
          (setq *cd-npend* 0))
        (when (> (cd-drop 2 #x08) 0)
          (say 3 "cdrom: command " (hex c 2) " drops Stop's INT2")))
    (case c
      (#x01 (cd-int-stat 3 0) (setq *cd-shell* 0))                        ; GetStat
      (#x02 (setq *cd-setloc* (+ (* (+ (* (from-bcd (aref *cd-param* 0)) 60) (from-bcd (aref *cd-param* 1))) 75)
                                 (from-bcd (aref *cd-param* 2)))
                  *cd-setloc-new* 1)
            (cd-int-stat 3 0))
      (#x03 (when (and (= np 1) (/= (aref *cd-param* 0) 0))               ; Play (track)
              (setq *cd-setloc* (disc-track-start (from-bcd (aref *cd-param* 0)))))
            (cd-int-stat 3 0)
            (cd-start-read 4))
      ((#x04 #x05) (cd-int-stat 3 0))                                     ; Forward, Backward
      ((#x06 #x1B) (cd-int-stat 3 0)                                      ; ReadN, ReadS
       (setq *cd-motor* 1)
       (cond ((= *cd-setloc-new* 1) (cd-start-read 1))
             ((or (= *cd-state* 1) (= *cd-state* 2)) nil)
             (t (setq *cd-setloc* (if (> *cd-lba* 0) (- *cd-lba* 1) 0)) (cd-start-read 1))))
      (#x07 (setq *cd-motor* 1) (cd-int-stat 3 0) (cd-int-stat 2 cd-ack-delay)) ; MotorOn
      (#x08 (cd-int-stat 3 0)                                             ; Stop
            (setq *cd-state* 0 *cd-next-sector* ev-never *cd-motor* 0)
            (cd-int-stat 2 (if (logbitp 7 *cd-mode*) 25845878 13863626)))
      (#x09 (cd-int-stat 3 0)                                             ; Pause
            (let ((was (/= *cd-state* 0)))
              (setq *cd-state* 0 *cd-next-sector* ev-never)
              ;; [PSXSPX] "Response Timings", Second Response: the averages measured on a console
              (cd-int-stat 2 (if was (if (logbitp 7 *cd-mode*) #x10BD93 #x21181C) #x1DF2))))
      (#x0A (setq *cd-mode* #x20 *cd-state* 0 *cd-next-sector* ev-never *cd-motor* 1)    ; Init
            (cd-int-stat 3 0) (cd-int-stat 2 cd-init-delay))
      (#x0B (setq *cd-mute* 1) (cd-int-stat 3 0))
      (#x0C (setq *cd-mute* 0) (cd-int-stat 3 0))
      (#x0D (setq *cd-filter-file* (aref *cd-param* 0) *cd-filter-chan* (aref *cd-param* 1))
            (cd-int-stat 3 0))
      (#x0E (setq *cd-mode* (aref *cd-param* 0)) (cd-int-stat 3 0))
      (#x0F (let ((s (cd-queue 3 0)))                                     ; Getparam
              (cd-push s (cd-stat)) (cd-push s *cd-mode*) (cd-push s 0)
              (cd-push s *cd-filter-file*) (cd-push s *cd-filter-chan*)))
      (#x10 (let ((s (cd-queue 3 0)) (h *cd-ready*))                ; GetlocL: header, subheader
              (dotimes (k 8) (cd-push s (mem-read 8 (+ h 12 k))))))
      (#x11 (let* ((s (cd-queue 3 0)) (lba *cd-lba*) (tr (cd-track-at lba))   ; GetlocP
                   (rel (if (>= lba (disc-track-start tr)) (- lba (disc-track-start tr)) 0)))
              (cd-push s (bcd tr)) (cd-push s 1)
              (cd-push s (bcd (floor rel 4500))) (cd-push s (bcd (mod (floor rel 75) 60))) (cd-push s (bcd (mod rel 75)))
              (cd-push s (bcd (floor lba 4500))) (cd-push s (bcd (mod (floor lba 75) 60))) (cd-push s (bcd (mod lba 75)))))
      (#x12 (cd-int-stat 3 0) (cd-int-stat 2 cd-ack-delay))               ; SetSession
      (#x13 (let ((s (cd-queue 3 0)))                                     ; GetTN
              (cd-push s (cd-stat)) (cd-push s 1) (cd-push s (bcd *disc-tracks*))))
      (#x14 (let* ((s (cd-queue 3 0)) (tr (from-bcd (aref *cd-param* 0)))  ; GetTD
                   (lba (if (or (= tr 0) (> tr *disc-tracks*)) (disc-end-lba) (disc-track-start tr))))
              (cd-push s (cd-stat)) (cd-push s (bcd (floor lba 4500))) (cd-push s (bcd (mod (floor lba 75) 60)))))
      ;; the head stays on Setloc's sector, so a read after the seek starts there ([PSXSPX] "Seek Commands"), not at
      ;; the sector before it as after a paused read
      ((#x15 #x16) (cd-int-stat 3 0)                                      ; SeekL, SeekP
       (setq *cd-lba* *cd-setloc* *cd-state* 0 *cd-next-sector* ev-never)
       (cd-int-stat 2 (if (= c #x15) (cd-read-period 1) (cd-period))))
      (#x19 (let ((s (cd-queue 3 0)))                                     ; Test
              (case (aref *cd-param* 0)
                (#x20 (cd-push s #x94) (cd-push s #x09) (cd-push s #x19) (cd-push s #xC0))
                (t (cd-push s (cd-stat))))))
      (#x1A (cd-int-stat 3 0)                                             ; GetID: Licensed:Mode2
            (let ((s (cd-queue 2 cd-ack-delay)))
              (cd-push s 2) (cd-push s 0) (cd-push s #x20) (cd-push s 0)
              (cd-push s 83) (cd-push s 67) (cd-push s 69) (cd-push s (cd-region-letter))))
      (#x1C (cd-int-stat 3 0) (setq *cd-state* 0 *cd-next-sector* ev-never *cd-mode* 0))  ; Reset
      (#x1E (cd-int-stat 3 0) (cd-int-stat 2 cd-init-delay))              ; ReadTOC
      (t (cd-error #x40))))
  nil)

(declaim (type u8 *cd-region*))
(defparameter *cd-region* 0)

(defun cd-region-letter ()
  "the fourth letter of \"SCEx\": from the license text in sector 4 (\"... Europe\" E, \"... America\" A, else I)"
  (when (= *cd-region* 0)
    (let ((b (stage-alloc 2048)))
      (disc-read-user (+ 150 4) b)
      (setq *cd-region* 73)
      (dotimes (i 2040)
        (when (bytes= (+ b i) "Europe") (setq *cd-region* 69))
        (when (bytes= (+ b i) "America") (setq *cd-region* 65)))))
  *cd-region*)

;;; ---- sectors --------------------------------------------------------------------------------

(defun cd-take-sector (buf)
  "the raw sector at BUF becomes the one INT1 delivers"
  (declare (type u32 buf))
  (guest-move *cd-ready* buf raw-sector)
  (setq *cd-ready-n* (wrap 32 (+ *cd-ready-n* 1)))
  nil)

(defun cd-route (mode2 sub file chan)
  "where a read's sector goes: 0 nowhere, 1 the CPU (INT1), 2 the XA-ADPCM decoder. MODE2 1 for a Mode 2 sector
   of a data track; SUB, FILE, CHAN its subheader's submode, file and channel"
  (declare (type u8 mode2 sub file chan))
  (let* ((audio (and (= mode2 1) (logbitp 2 sub) (logbitp 6 sub)))
         (filter (logbitp 3 *cd-mode*))
         (match (or (not filter) (and (= file *cd-filter-file*) (= chan *cd-filter-chan*)))))
    (cond ((and audio match (logbitp 6 *cd-mode*)) 2)
          ((and audio filter) 0)
          ;; [PSXSPX] "Data/ADPCM Sector Filtering/Delivery": the first attempt takes a data sector of any file and
          ;; channel; only one held back by an interrupt still pending is retried with the filter's
          ((or match (and (= (logand *cd-if* 7) 0) (= *cd-npend* 0))) 1)
          (t 0))))

(defun cd-sector-event ()
  "the head reaches the next sector of a read or a play"
  (when (or (= *cd-state* 1) (= *cd-state* 4))
    (setq *cd-state* (if (= *cd-state* 1) 2 3)))
  ;; DUE: the cycle this sector was due, which the drive's next one counts from: the CPU may have run past it
  (let ((buf *cd-sector*) (lba *cd-lba*) (due (min *cd-next-sector* *now*)))
    (declare (type u64 due))
    (if (= *cd-state* 3)
        ;; CD-DA
        (progn
          (disc-read-sector lba buf)
          (unless (= *cd-mute* 1) (cdda-sector buf))
          (when (logbitp 2 *cd-mode*)
            ;; sectors since the last report, 0 to 9
            (setq *cd-report-n* (if (>= *cd-report-n* 9) 0 (+ *cd-report-n* 1)))
            (when (= *cd-report-n* 0)
              (let* ((s (cd-queue 1 0)) (tr (cd-track-at lba)) (rel (- lba (min lba (disc-track-start tr)))))
                (cd-push s (cd-stat)) (cd-push s (bcd tr)) (cd-push s 1)
                (cd-push s (bcd (floor rel 4500))) (cd-push s (logior #x80 (bcd (mod (floor rel 75) 60))))
                (cd-push s (bcd (mod rel 75))) (cd-push s 0) (cd-push s 0))))
          (setq *cd-lba* (+ lba 1))
          (when (and (logbitp 1 *cd-mode*)
                     (let ((tr (cd-track-at lba))) (and (< tr *disc-tracks*) (>= (+ lba 1) (disc-track-start (+ tr 1))))))
            ;; AutoPause: INT4 at the end of the track
            (setq *cd-state* 0 *cd-next-sector* ev-never)
            (cd-int-stat 4 0)
            (return-from cd-sector-event nil))
          (when (>= *cd-lba* (disc-end-lba))
            (setq *cd-state* 0 *cd-next-sector* ev-never)
            (cd-int-stat 4 0)
            (return-from cd-sector-event nil)))
        (let ((tr (disc-read-sector lba buf)))
          (setq *cd-lba* (+ lba 1)
                *cd-last-rt* (if (and (> tr 0) (= (mem-read 8 (+ buf 15)) 2) (logbitp 6 (mem-read 8 (+ buf 18)))) 1 0))
          (case (cd-route (if (and (> tr 0) (= (mem-read 8 (+ buf 15)) 2)) 1 0)
                          (mem-read 8 (+ buf 18)) (mem-read 8 (+ buf 16)) (mem-read 8 (+ buf 17)))
            (2 (xa-sector buf))
            (1 (cd-take-sector buf)
               (cd-drop 1 0)
               (cd-int-stat 1 0)))))
    (setq *cd-next-sector* (if (= *cd-state* 0) ev-never (+ due (cd-read-period *cd-state*)))))
  nil)

(defun cdrom-event ()
  (when (<= *cd-ack-at* *now*)
    (setq *cd-ack-at* ev-never *cd-busy* 0 *cd-exec* *cd-cmd*)
    (cd-command *cd-cmd*)
    (setq *cd-exec* 0))
  (when (<= *cd-next-sector* *now*)
    ;; above the console's speed a sector waits for a command the program has sent: on the console a command (a
    ;; Pause after the last sector it wants) executes well before the next sector, so none comes in between
    (if (and (= *cd-busy* 1) (cd-fast-p *cd-state*))
        (setq *cd-next-sector* *cd-ack-at*)
        (cd-sector-event)))
  (cd-deliver)
  (cd-schedule))

;;; ---- the registers -------------------------------------------------------------------------

(defun cd-data-taken ()
  "max: the program has read the sector's data (800h bytes, or the header and them with Setmode bit 5), so the next
   sector comes CD-MAX-GAP cycles on when that is sooner"
  (when (and (= *cd-read-speed* 4) (= *cd-state* 2) (cd-fast-p 2) (< (+ *now* cd-max-gap) *cd-next-sector*))
    (setq *cd-next-sector* (+ *now* cd-max-gap))
    (cd-schedule))
  nil)

(defun cd-data-byte ()
  "the next byte of the sector buffer (past its end: the byte at 800h-8 or 924h-4)"
  (if (= *cd-data-size* 0)
      0
      (let ((p *cd-data-pos*))
        (if (< p *cd-data-size*)
            (progn (setq *cd-data-pos* (+ p 1))
                   (when (= (+ p 1) (if (= *cd-data-size* #x924) #x80C #x800)) (cd-data-taken))
                   (mem-read 8 (+ *cd-data* p)))
            (mem-read 8 (+ *cd-data* (- *cd-data-size* (if (= *cd-data-size* #x800) 8 4))))))))

(defun cdrom-dma-read ()
  (logior (cd-data-byte) (ash (cd-data-byte) 8) (ash (cd-data-byte) 16) (ash (cd-data-byte) 24)))

(defun cdrom-read8 (a)
  (declare (type u32 a))
  (case (logand a 3)
    (0 (logior *cd-bank* (ash (if (= *cd-pcount* 0) 1 0) 3) (ash (if (< *cd-pcount* 16) 1 0) 4)
               (ash (if (< *cd-rpos* *cd-rcount*) 1 0) 5)
               (ash (if (and (> *cd-data-size* 0) (< *cd-data-pos* *cd-data-size*)) 1 0) 6)
               (ash *cd-busy* 7)))
    (1 (let ((v (aref *cd-resp* (logand *cd-rpos* 15))))
         (setq *cd-rpos* (logand (+ *cd-rpos* 1) 31))
         (when (>= *cd-rpos* 16) (setq *cd-rpos* 16))
         v))
    (2 (cd-data-byte))
    (t (if (logbitp 0 *cd-bank*) (logior *cd-if* #xE0) (logior *cd-ie* #xE0)))))

(defun cdrom-write8 (a v)
  (declare (type u32 a) (type u8 v))
  (let ((r (logand a 3)) (b *cd-bank*))
    (cond
      ((= r 0) (setq *cd-bank* (logand v 3)))
      ((and (= r 1) (= b 0))                                ; COMMAND
       (setq *cd-cmd* v *cd-busy* 1
             *cd-ack-at* (+ *now* (if (= v #x0A) cd-init-delay cd-ack-delay)))
       (cd-schedule))
      ((and (= r 2) (= b 0))                                ; PARAMETER
       (when (< *cd-pcount* 16)
         (setf (aref *cd-param* *cd-pcount*) v)
         (setq *cd-pcount* (+ *cd-pcount* 1))))
      ((and (= r 3) (= b 0))                                ; HCHPCTL
       ;; [PSXSPX] "CDROM Incoming Data": a Data Request (BFRD 1) "accepts the data for the currently pending
       ;; interrupt", so one written with BFRD already 1 takes the sector delivered since, or the last one again
       ;; when the buffer was read out; for the same sector with bytes left it goes on where it is
       (if (logbitp 7 v)
           (when (or (= *cd-bfrd* 0) (/= *cd-data-n* *cd-ready-n*) (>= *cd-data-pos* *cd-data-size*))
             (setq *cd-bfrd* 1 *cd-data-n* *cd-ready-n*)
             (let ((whole (logbitp 5 *cd-mode*)))
               (guest-move *cd-data* (+ *cd-ready* (if whole 12 24)) (if whole #x924 #x800))
               (setq *cd-data-size* (if whole #x924 #x800) *cd-data-pos* 0)))
           (setq *cd-bfrd* 0 *cd-data-size* 0 *cd-data-pos* 0)))
      ((and (= r 2) (= b 1)) (setq *cd-ie* (logand v #x1F)) (cd-irq-check))   ; HINTMSK
      ((and (= r 3) (= b 1))                                ; HCLRCTL
       (when (and (/= (logand *cd-if* 7) 0) (= (logand *cd-if* (lognot v) 7) 0))
         (setq *cd-int-free-at* (+ *now* cd-int-gap)))
       (setq *cd-if* (logand *cd-if* (lognot (logand v #x1F))))
       (when (logbitp 6 v) (setq *cd-pcount* 0))
       (when (= (logand *cd-if* 7) 0) (setq *cd-rcount* 0 *cd-rpos* 0))
       (cd-deliver)
       (cd-schedule))
      ((and (= r 2) (= b 2)) (setq *cd-atvn0* v))
      ((and (= r 3) (= b 2)) (setq *cd-atvn1* v))
      ((and (= r 1) (= b 3)) (setq *cd-atvn2* v))
      ((and (= r 2) (= b 3)) (setq *cd-atvn3* v))
      ((and (= r 3) (= b 3))                                ; ADPCTL: bit 5 applies the volumes
       (when (logbitp 5 v)
         (setq *cd-atv0* *cd-atvn0* *cd-atv1* *cd-atvn1* *cd-atv2* *cd-atvn2* *cd-atv3* *cd-atvn3*)))
      (t nil)))                                            ; the sound map is not modelled
  nil)
