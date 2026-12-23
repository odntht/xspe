;;;; css.lisp - the S/370 channels: channel programs (CAW, CCWs), the CSW, and the I/O instructions' answers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What the channels of an IBM System/370 do between the CPU's I/O instructions
;;;; (src/isa/s390/io.lisp) and the devices ([S370POP] chapter 12, "Input/Output
;;;; Operations", and chapter 13 for the instructions):
;;;;
;;;;   * A device is a slot: its address (channel and unit, 16 bits), its kind and
;;;;     its unit number for the machine (CSS-ATTACH). An address with no slot is not
;;;;     operational (condition code 3).
;;;;   * START I/O fetches the CAW at real 72 (key bits 0-3, the first CCW's absolute
;;;;     address bits 8-31) and runs the channel program: format-0 CCWs (12-28: the
;;;;     command byte, the data address, the flags CD, CC, SLI, SKIP, PCI, IDA and the
;;;;     count), TRANSFER IN CHANNEL, data chaining (the CCWs of one command, their
;;;;     data gathered into one buffer for the device), command chaining when the
;;;;     device ends with channel end and device end, the status modifier skipping a
;;;;     CCW (12-38), incorrect length unless SLI (12-44), indirect data addressing
;;;;     (2K IDAWs, 12-35) and the storage keys of the CAW (the machine's
;;;;     CSS-CHECK-BLOCK). The program runs at once; its ending status becomes an
;;;;     I/O interruption *css-latency* units of the machine's time later
;;;;     (CSS-TICK), as a channel works beside the CPU. A device that waits (a
;;;;     console read with no line typed) answers +CSS-WAIT+: the program stays in
;;;;     the device, busy, until the machine resumes it (CSS-RESUME). So does a
;;;;     program of more than *css-turn* commands in one go, until the machine's
;;;;     next CSS-GO-ON: one that loops for ever then still leaves the CPU its turn
;;;;     to halt it.
;;;;   * The CSW of an ending ([S370POP] 13-9): key, the address of the last CCW
;;;;     used + 8, the unit status, the channel status, the residual count. It is
;;;;     stored at real 64 (the machine's CSS-STORE-CSW) when the interruption is
;;;;     taken, or by TEST I/O or CLEAR I/O when they clear it. START I/O and HALT
;;;;     I/O store its two status bytes alone (CSS-STORE-STATUS; 13-19, 13-28).
;;;;     A program that ends inside a data chain gives the CCW it was at: its
;;;;     address and its own residual count, with incorrect length whatever its SLI
;;;;     says (13-41, 13-42).
;;;;   * The condition codes are the manual's (13-20 to 13-35) as Hercules gives
;;;;     them to MVS ([HYPERION] channel.c, startio, testio, haltio): START I/O 2
;;;;     when the device is working or the ending of its last program is still
;;;;     pending, which stays so; 1 with the status stored, busy, when an attention
;;;;     is pending (13-31), and 1 when the channel finds an error before the
;;;;     device is given a command (a first CCW that is a TIC, 13-71), else 0; TEST
;;;;     I/O 2 working, 1 pending (stored and cleared), else 0; HALT I/O 0 with an
;;;;     interruption pending, else 1 with zero status stored, and the interruption
;;;;     of a halted program comes after it (13-24); TEST CHANNEL 1 when a device of
;;;;     the channel has an interruption pending.
;;;;
;;;; Not described: the multiplexer channel's interleaving, logout, PCI as an
;;;; interruption of its own (a PCI flag shows in the ending CSW's channel status, as
;;;; when the program ends before the PCI is taken, 12-42), read backward with data
;;;; chaining, SIOF's deferred condition code (SIOF is SIO but for an immediate first command), and data that a data
;;;; chain reads into its own later CCWs (13-42: the chain is fetched before the
;;;; device's data). Each refusal is counted in *css-checks* and ends the program
;;;; with a program check.

(in-package :dev.bus.css)

(defconstant +css-slots+ 512)
(defconstant +css-none+ #xFFFF)
(defconstant +css-wait+ #xFFFFFFFF)       ; a device's answer: the command waits
(defconstant +css-more+ #x1000000)        ; a device's answer, bit 24: it had more data than the count
(defconstant +css-immed+ #x2000000)       ; bit 25: an immediate command, channel end at initiation
(defconstant +css-max-segs+ 64)           ; the CCWs of one data chain
(defconstant +css-idle+ 256)              ; the chained commands with no data that are a program check (13-71)

;; *css-busy*: a program is in the device
(defconstant +busy-waits+ 1)              ; its command waits (CSS-RESUME)
(defconstant +busy-runs+ 2)               ; the channel runs it now
(defconstant +busy-turn+ 3)               ; it had its turn (CSS-GO-ON)
;; *css-pend*: a status is pending
(defconstant +pend-end+ 1)                ; a program's ending, in the subchannel
(defconstant +pend-attention+ 2)          ; the device's attention

;; unit status (12-48) and channel status (12-50) bits
(defconstant +us-attention+ #x80)
(defconstant +us-sm+ #x40)
(defconstant +us-busy+ #x10)
(defconstant +us-ce+ #x08)
(defconstant +us-de+ #x04)
(defconstant +us-uc+ #x02)
(defconstant +us-ue+ #x01)
(defconstant +cs-pci+ #x80)
(defconstant +cs-il+ #x40)
(defconstant +cs-prog+ #x20)
(defconstant +cs-prot+ #x10)

;; CCW flags (byte 4)
(defconstant +f-cd+ #x80)
(defconstant +f-cc+ #x40)
(defconstant +f-sli+ #x20)
(defconstant +f-skip+ #x10)
(defconstant +f-pci+ #x08)
(defconstant +f-ida+ #x04)

(declaim (type (simple-array u16 (65536)) *css-map*)
         (type (simple-array u16 (512)) *css-addr* *css-unit*)
         (type (simple-array u8 (512)) *css-kind* *css-busy* *css-pend* *css-key* *css-chained*)
         (type (simple-array u64 (512)) *css-csw* *css-due*)
         (type (simple-array u32 (512)) *css-ccwa*)
         (type (simple-array u8 (65536)) *css-buf*)
         (type (simple-array u32 (64)) *seg-addr* *seg-count* *seg-ccw*)
         (type (simple-array u8 (64)) *seg-flags*)
         (type u32 *css-count* *css-programs* *css-ccws* *css-checks* *css-npend* *css-given* *css-turn*
               *css-immed-end*)
         (type u64 *css-latency*))

(defvar *css-map* (make-array 65536 :element-type 'u16 :initial-element +css-none+) "address -> slot")
(defvar *css-addr* (make-array 512 :element-type 'u16 :initial-element 0))
(defvar *css-unit* (make-array 512 :element-type 'u16 :initial-element 0))
(defvar *css-kind* (make-array 512 :element-type 'u8 :initial-element 0))
(defvar *css-busy* (make-array 512 :element-type 'u8 :initial-element 0) "a program is in the device: waiting, running or between its turns")
(defvar *css-pend* (make-array 512 :element-type 'u8 :initial-element 0) "status pending (from *css-due*): a program's ending or an attention")
(defvar *css-key* (make-array 512 :element-type 'u8 :initial-element 0))
(defvar *css-chained* (make-array 512 :element-type 'u8 :initial-element 0))
(defvar *css-csw* (make-array 512 :element-type 'u64 :initial-element 0) "the status to present")
(defvar *css-due* (make-array 512 :element-type 'u64 :initial-element 0) "when it may be presented")
(defvar *css-ccwa* (make-array 512 :element-type 'u32 :initial-element 0) "a waiting program's CCW")
(defvar *css-chan* (make-array 256 :element-type 'u8 :initial-element 0) "1: the channel is installed")
(defvar *css-buf* (make-array 65536 :element-type 'u8 :initial-element 0) "one command's data")
(defvar *seg-addr* (make-array 64 :element-type 'u32 :initial-element 0))
(defvar *seg-count* (make-array 64 :element-type 'u32 :initial-element 0))
(defvar *seg-ccw* (make-array 64 :element-type 'u32 :initial-element 0) "8 past each CCW, as a CSW names it")
(defvar *seg-flags* (make-array 64 :element-type 'u8 :initial-element 0))
(defparameter *css-count* 0 "the slots attached")
(defparameter *css-npend* 0 "the slots with status pending or due")
(defparameter *css-programs* 0 "channel programs started")
(defparameter *css-ccws* 0 "commands given to devices")
(defparameter *css-checks* 0 "programs ended with a program or protection check")
(defparameter *css-given* 0 "1: the program now starting gave a command to its device")
(defparameter *css-immed-end* 0 "1: the program now starting ended at its first command, an immediate one")
(defparameter *css-turn* 65536 "the commands of a program in one go")
(defparameter *css-latency* 20480 "the machine's time from a program's end to its interruption")

;;; ---- what the machine defines again ------------------------------------------------------

(declaim (notinline css-device-start css-device-ccw css-device-halt css-check-block css-store-csw css-now
                    css-store-chanid css-store-status css-caw))

(defun css-device-start (kind unit)
  "a channel program starts on device UNIT of KIND"
  (declare (type u8 kind) (type u16 unit) (ignore kind unit))
  nil)

(defun css-device-ccw (kind unit cmd count chained)
  "the device runs command CMD on COUNT bytes of *css-buf* (CHAINED 1: command-chained) -> its unit
   status in bits 0-7, the residual count in bits 8-23 and in bit 24 a one when the device had more data
   than COUNT (incorrect length too) and in bit 25 a one for an immediate command (+CSS-IMMED+: channel
   end at initiation, no data); or +CSS-WAIT+. With unit check no data counts as given or taken"
  (declare (type u8 kind cmd chained) (type u16 unit) (type u32 count) (ignore kind unit cmd chained))
  (logior +us-ce+ +us-de+ (ash count 8)))

(defun css-device-halt (kind unit)
  "a waiting command of device UNIT is ended by HALT I/O"
  (declare (type u8 kind) (type u16 unit) (ignore kind unit))
  nil)

(defun css-check-block (a key write)
  "the channel's access to absolute address A's 2K block with storage KEY (WRITE 1: a store) -> 0, 1 a
   protection check, 2 an address outside the storage (a program check); the R and C bits are the
   machine's to set"
  (declare (type u32 a) (type u8 key write) (ignore a key write))
  0)

(defun css-store-csw (csw)
  "store the doubleword CSW at real 64"
  (declare (type u64 csw) (ignore csw))
  nil)

(defun css-store-status (status)
  "store the 16-bit STATUS, unit and channel, at real 68: the rest of the CSW stays"
  (declare (type u16 status) (ignore status))
  nil)

(defun css-caw ()
  "the channel address word at real 72"
  0)

(defun css-store-chanid (word)
  "store the channel ID word at real 168"
  (declare (type u32 word) (ignore word))
  nil)

(defun css-now ()
  "the machine's time, for *css-due*"
  0)

;;; ---- the devices -----------------------------------------------------------------------------

(defun css-reset ()
  (dotimes (i 65536) (setf (aref *css-map* i) +css-none+))
  (dotimes (i +css-slots+)
    (setf (aref *css-busy* i) 0 (aref *css-pend* i) 0 (aref *css-due* i) 0))
  (dotimes (i 256) (setf (aref *css-chan* i) 0))
  (setq *css-count* 0 *css-npend* 0)
  nil)

(defun css-install (chan)
  "the channel CHAN is installed: TEST CHANNEL and STORE CHANNEL ID answer for it with no device on it"
  (declare (type u8 chan))
  (setf (aref *css-chan* chan) 1)
  nil)

(defun css-attach (addr kind unit)
  "put device UNIT of KIND at ADDR -> its slot, or +CSS-NONE+ when the table is full or ADDR taken"
  (declare (type u16 addr unit) (type u8 kind))
  (if (or (>= *css-count* +css-slots+) (/= (aref *css-map* addr) +css-none+))
      +css-none+
      (let ((s *css-count*))
        (setf (aref *css-map* addr) s (aref *css-addr* s) addr (aref *css-kind* s) kind
              (aref *css-unit* s) unit (aref *css-chan* (ash addr -8)) 1)
        (setq *css-count* (+ s 1))
        s)))

(defun css-slot (addr)
  (declare (type u16 addr))
  (aref *css-map* addr))

;;; ---- the data of one command ------------------------------------------------------------------

(defun css-move (s a count flags off write)
  "move COUNT bytes between *css-buf* at OFF and the storage at data address A of a CCW with FLAGS:
   WRITE 1 storage to buffer (a write command), 0 buffer to storage; IDA follows the IDAWs; SKIP
   stores nothing. -> 0, else the channel status of the check"
  (declare (type u16 s) (type u32 a count off) (type u8 flags write))
  (let ((key (aref *css-key* s))
        (ida (/= (logand flags +f-ida+) 0))
        (skip (and (= write 0) (/= (logand flags +f-skip+) 0)))
        (p a) (idaw-a a) (left count) (o off))
    (declare (type u8 key) (type u32 p idaw-a left o))
    ;; with IDA, A holds the first IDAW: its address, then one IDAW at each 2K boundary (12-35)
    (when ida
      (let ((c (if (/= (logand idaw-a 3) 0) 2 (css-check-block idaw-a key 0))))
        (unless (= c 0) (return-from css-move (if (= c 1) +cs-prot+ +cs-prog+))))
      (setq p (mem-read 32 idaw-a :be))
      ;; bits 0-7 of an IDAW must be zero (13-71)
      (when (> p #xFFFFFF) (return-from css-move +cs-prog+)))
    (loop while (> left 0)
          do (let* ((room (- #x800 (logand p #x7FF))) (n (min room left)))
               (declare (type u32 room n))
               (unless skip
                 (let ((c (css-check-block p key (logxor write 1))))
                   (unless (= c 0) (return-from css-move (if (= c 1) +cs-prot+ +cs-prog+)))))
               (unless skip
                 (if (= write 1)
                     (dotimes (i n) (setf (aref *css-buf* (logand (+ o i) #xFFFF)) (mem-read 8 (+ p i))))
                     (dotimes (i n) (mem-write 8 (+ p i) (aref *css-buf* (logand (+ o i) #xFFFF))))))
               (setq left (- left n) o (+ o n) p (logand (+ p n) #xFFFFFF))
               (when (and ida (> left 0))
                 (setq idaw-a (+ idaw-a 4))
                 (let ((c (css-check-block idaw-a key 0)))
                   (unless (= c 0) (return-from css-move (if (= c 1) +cs-prot+ +cs-prog+))))
                 (setq p (mem-read 32 idaw-a :be))
                 ;; an IDAW after the first must name a 2K boundary
                 (unless (= (logand p #xFF0007FF) 0) (return-from css-move +cs-prog+)))))
    0))

;;; ---- a channel program -----------------------------------------------------------------------

(defun css-end (s ccwa us cs resid)
  "the program of slot S ends: its CSW (the key, CCW address CCWA, the statuses, the residual count)
   pending after the latency"
  (declare (type u16 s) (type u32 ccwa resid) (type u8 us cs))
  (setf (aref *css-busy* s) 0
        (aref *css-csw* s) (logior (ash (aref *css-key* s) 60) (ash (logand ccwa #xFFFFFF) 32)
                                   (ash us 24) (ash cs 16) (logand resid #xFFFF))
        (aref *css-due* s) (+ (css-now) *css-latency*))
  (when (= (aref *css-pend* s) 0) (setq *css-npend* (+ *css-npend* 1)))
  (setf (aref *css-pend* s) +pend-end+)
  (unless (= (logand cs (logior +cs-prog+ +cs-prot+)) 0)
    (setq *css-checks* (+ *css-checks* 1))
    (say 2 "css: device " (hex (aref *css-addr* s) 4) ": channel status " (hex cs 2) " unit status " (hex us 2)
         ", the CCW before " (hex ccwa 6) ", key " (hex (aref *css-key* s) 1) ", that CCW "
         (hex (if (>= ccwa 8) (mem-read 64 (- ccwa 8) :be) 0) 16)))
  nil)

(defun css-fetch-ccw (s a)
  "the CCW at absolute address A for slot S, or #xFFFFFFFFFFFFFFFF when it may not be fetched"
  (declare (type u16 s) (type u32 a))
  (if (or (/= (logand a 7) 0) (/= (css-check-block a (aref *css-key* s) 0) 0))
      #xFFFFFFFFFFFFFFFF
      (mem-read 64 a :be)))

(defun css-run (s ccwa first)
  "run slot S's program from the CCW at CCWA until it ends or its device waits; FIRST, when not zero, is the
   first CCW itself (the IPL's implied CCW)"
  (declare (type u16 s) (type u32 ccwa) (type u64 first))
  (let ((a ccwa) (prev-tic 0) (pci 0) (implied first) (turn 0) (idle 0))
    (declare (type u32 a turn idle) (type u8 prev-tic pci) (type u64 implied))
    (setf (aref *css-busy* s) +busy-runs+)
    (loop
      (let ((w (if (/= implied 0) implied (css-fetch-ccw s a))))
        (declare (type u64 w))
        (setq implied 0)
        (when (= w #xFFFFFFFFFFFFFFFF)
          (return-from css-run (css-end s (+ a 8) 0 +cs-prog+ 0)))
        (let ((cmd (bit-field w 56 8)) (data (bit-field w 32 24)) (count (bit-field w 0 16)))
          (declare (type u8 cmd) (type u32 data count))
          (cond
            ;; TRANSFER IN CHANNEL: not the first CCW, nor after another TIC (12-33)
            ((= (logand cmd #x0F) 8)
             (when (or (= prev-tic 1) (= a ccwa) (/= (logand data 7) 0))
               (return-from css-run (css-end s (+ a 8) 0 +cs-prog+ 0)))
             (setq prev-tic 1 a data))
            ;; bits 38 and 39 must be zero (no suspend function; 13-38, 13-71)
            ((or (= (logand cmd #x0F) 0) (= count 0) (/= (bit-field w 24 2) 0))
             (return-from css-run (css-end s (+ a 8) 0 +cs-prog+ 0)))
            ((>= turn *css-turn*)
             (setf (aref *css-busy* s) +busy-turn+ (aref *css-ccwa* s) a)
             (return-from css-run nil))
            (t
             (setq prev-tic 0 turn (+ turn 1))
             ;; the data chain: this CCW and each after it while CD is one (12-30)
             (let ((nseg 0) (total 0) (next (+ a 8)) (fl (bit-field w 24 8)) (tic 0))
               (declare (type u32 nseg total next) (type u8 fl tic))
               (setf (aref *seg-addr* 0) data (aref *seg-count* 0) count (aref *seg-flags* 0) fl
                     (aref *seg-ccw* 0) next)
               (setq nseg 1 total count)
               (loop while (/= (logand fl +f-cd+) 0)
                     do (let ((v (css-fetch-ccw s next)))
                          (declare (type u64 v))
                          (when (= v #xFFFFFFFFFFFFFFFF)
                            (return-from css-run (css-end s (+ next 8) 0 +cs-prog+ 0)))
                          (if (= (bit-field v 56 4) 8)
                              (progn
                                ;; not two after each other here either (13-53)
                                (when (= tic 1) (return-from css-run (css-end s (+ next 8) 0 +cs-prog+ 0)))
                                (setq tic 1 next (bit-field v 32 24)))
                              (progn
                                (when (or (>= nseg +css-max-segs+) (= (bit-field v 0 16) 0) (/= (bit-field v 24 2) 0)
                                          (> (+ total (bit-field v 0 16)) 65535))
                                  (return-from css-run (css-end s (+ next 8) 0 +cs-prog+ 0)))
                                (setq fl (bit-field v 24 8) tic 0)
                                (setf (aref *seg-addr* nseg) (bit-field v 32 24)
                                      (aref *seg-count* nseg) (bit-field v 0 16)
                                      (aref *seg-flags* nseg) fl
                                      (aref *seg-ccw* nseg) (+ next 8))
                                (setq nseg (+ nseg 1) total (+ total (bit-field v 0 16)) next (+ next 8))))))
               (dotimes (i nseg)
                 (when (/= (logand (aref *seg-flags* i) +f-pci+) 0) (setq pci 1)))
               (let ((write (if (= (logand cmd 3) 1) 1 0))
                     (control (= (logand cmd 3) 3)))
                 ;; a write's data from storage (a control command's too: its data are the device's)
                 (when (or (= write 1) control)
                   (let ((off 0))
                     (declare (type u32 off))
                     (dotimes (i nseg)
                       (let ((c (css-move s (aref *seg-addr* i) (aref *seg-count* i) (aref *seg-flags* i) off 1)))
                         (unless (= c 0) (return-from css-run (css-end s (aref *seg-ccw* i) 0 c (aref *seg-count* i)))))
                       (setq off (+ off (aref *seg-count* i))))))
                 (setq *css-ccws* (+ *css-ccws* 1) *css-given* 1)
                 (let ((r (css-device-ccw (aref *css-kind* s) (aref *css-unit* s) cmd total
                                          (aref *css-chained* s))))
                   (declare (type u32 r))
                   (when (= r +css-wait+)
                     (setf (aref *css-busy* s) +busy-waits+ (aref *css-ccwa* s) a)
                     (return-from css-run nil))
                   (let* ((us (logand r #xFF))
                          (immed (/= (logand r +css-immed+) 0))
                          (check (/= (logand us +us-uc+) 0))
                          (moved (if (or check immed) 0 (- total (min total (bit-field r 8 16)))))
                          (cs (if (= pci 1) +cs-pci+ 0)) (cur 0) (past (aref *seg-count* 0)))
                     (declare (type u8 us cs) (type u32 moved cur past))
                     ;; the CCW the program is at: the one whose count is not used up, for the next takes over with
                     ;; the last byte (13-42); PAST the bytes up to its end. An immediate command moves no data: CD
                     ;; is ignored, its CCW's count is left (13-55)
                     (loop while (and (not immed) (< (+ cur 1) nseg) (>= moved past))
                           do (setq cur (+ cur 1) past (+ past (aref *seg-count* cur))))
                     ;; a read's or sense's data to storage, over the chain's CCWs
                     (when (and (= write 0) (not control) (> moved 0))
                       (let ((off 0) (left moved))
                         (declare (type u32 off left))
                         (dotimes (i nseg)
                           (when (> left 0)
                             (let* ((n (min left (aref *seg-count* i)))
                                    (c (css-move s (aref *seg-addr* i) n (aref *seg-flags* i) off 0)))
                               (declare (type u32 n))
                               (unless (= c 0)
                                 (return-from css-run
                                   (css-end s (aref *seg-ccw* i) us (logior cs c) (- (aref *seg-count* i) n))))
                               (setq off (+ off n) left (- left n)))))))
                     ;; incorrect length (13-41, 13-70): the CCW's count is not used up, or the device had more; not
                     ;; with SLI, which counts for nothing where data chaining was to go on; with a unit check too
                     (when (and (not immed) (or (/= moved past) (= (bit-at r 24) 1))
                                (or (< (+ cur 1) nseg) (= (logand fl +f-sli+) 0)))
                       (setq cs (logior cs +cs-il+)))
                     (setq idle (if (and (> moved 0) (/= cmd #x03)) 0 (+ idle 1)))    ; 03: no operation
                     (if (and (= (logand (if immed (aref *seg-flags* 0) fl) (logior +f-cc+ +f-cd+)) +f-cc+)
                              (= (logand us (logior +us-uc+ +us-ue+)) 0)
                              (= (logand cs +cs-il+) 0)
                              (= (logand us (logior +us-ce+ +us-de+)) (logior +us-ce+ +us-de+)))
                         ;; command chaining; the status modifier skips one CCW (12-38)
                         (progn
                           (when (>= idle +css-idle+)
                             (return-from css-run (css-end s (aref *seg-ccw* cur) 0 (logior cs +cs-prog+) 0)))
                           (setf (aref *css-chained* s) 1)
                           (setq a (+ (aref *seg-ccw* cur) (if (/= (logand us +us-sm+) 0) 8 0))))
                         (progn
                           ;; the first command immediate, nothing chained: START I/O stores the status
                           (when (and immed (= (aref *css-chained* s) 0)) (setq *css-immed-end* 1))
                           (return-from css-run (css-end s (aref *seg-ccw* cur) us cs (- past moved)))))))))))))))
  nil)

;;; ---- initial program loading ------------------------------------------------------------------

(defun css-ipl (addr)
  "the IPL's channel program on the device at ADDR ([S370POP] 4-35): an implied CAW of key 0 and an implied
   first CCW, a read (02) of 24 bytes at 0 with command chaining and SLI, then the CCWs at 8 and 16 and on.
   No interruption is left for its ending -> its CSW, or #xFFFFFFFFFFFFFFFF when the device is not operational
   or waits"
  (declare (type u16 addr))
  (let ((s (aref *css-map* addr)))
    (if (= s +css-none+)
        #xFFFFFFFFFFFFFFFF
        (progn
          (when (/= (aref *css-pend* s) 0)
            (setf (aref *css-pend* s) 0)
            (setq *css-npend* (- *css-npend* 1)))
          (setf (aref *css-key* s) 0 (aref *css-chained* s) 0 (aref *css-busy* s) 0)
          (setq *css-programs* (+ *css-programs* 1))
          (css-device-start (aref *css-kind* s) (aref *css-unit* s))
          (css-run s 0 (logior (ash #x02 56) (ash (logior +f-cc+ +f-sli+) 24) 24))
          (if (/= (aref *css-busy* s) 0)
              (progn (setf (aref *css-busy* s) 0) #xFFFFFFFFFFFFFFFF)
              (progn
                (setf (aref *css-pend* s) 0)
                (setq *css-npend* (- *css-npend* 1))
                (aref *css-csw* s)))))))

;;; ---- the instructions --------------------------------------------------------------------------

(defun css-clear-pending (s)
  (declare (type u16 s))
  (when (/= (aref *css-pend* s) 0)
    (setf (aref *css-pend* s) 0)
    (setq *css-npend* (- *css-npend* 1)))
  nil)

(defun css-take-csw (s)
  "store slot S's pending CSW at 64 and clear it"
  (declare (type u16 s))
  (css-store-csw (aref *css-csw* s))
  (css-clear-pending s)
  nil)

(defun css-take-status (s busy)
  "store the status bytes of slot S's pending CSW, with BUSY's unit status, and clear it"
  (declare (type u16 s) (type u8 busy))
  (css-store-status (logior (bit-field (aref *css-csw* s) 16 16) (ash busy 8)))
  (css-clear-pending s)
  nil)

(defun css-sio (addr fast)
  "START I/O (FAST 0) or START I/O FAST RELEASE (1) to ADDR -> the condition code ([S370POP] 13-27 to 13-31;
   the deferred condition code of SIOF is not described: SIOF is SIO but for an immediate first command)"
  (declare (type u16 addr) (type u8 fast))
  (let ((s (aref *css-map* addr)))
    (cond ((= s +css-none+) 3)
          ((/= (aref *css-busy* s) 0) 2)
          ((= (aref *css-pend* s) +pend-end+) 2)
          ((/= (aref *css-pend* s) 0) (css-take-status s +us-busy+) 1)
          (t
           ;; the CAW at 72 (13-37): key bits 0-3, bits 4-7 zero, the CCW address in bits 8-31
           (let ((caw (css-caw)))
             (declare (type u32 caw))
             (setf (aref *css-key* s) (ash caw -28) (aref *css-chained* s) 0)
             (setq *css-programs* (+ *css-programs* 1) *css-given* 0 *css-immed-end* 0)
             (css-device-start (aref *css-kind* s) (aref *css-unit* s))
             (if (/= (bit-field caw 24 4) 0)
                 (css-end s 0 0 +cs-prog+ 0)
                 (css-run s (logand caw #xFFFFFF) 0))
             ;; an error found before the device was given a command: no operation was initiated, the
             ;; status stored by START I/O (13-28, and 13-71 for a first CCW that is a TIC)
             (cond ((and (= *css-given* 0) (= (aref *css-busy* s) 0)) (css-take-status s 0) 1)
                   ;; an immediate first command, not chained: START I/O stores the CSW's status portion and no
                   ;; interruption is left; START I/O FAST RELEASE leaves the interruption (13-28, 13-31)
                   ((and (= fast 0) (= *css-immed-end* 1)) (css-take-status s 0) 1)
                   (t 0)))))))

(defun css-tio (addr)
  "TEST I/O ([S370POP] 13-34)"
  (declare (type u16 addr))
  (let ((s (aref *css-map* addr)))
    (cond ((= s +css-none+) 3)
          ((/= (aref *css-busy* s) 0) 2)
          ((/= (aref *css-pend* s) 0) (css-take-csw s) 1)
          (t 0))))

(defun css-hio (addr)
  "HALT I/O or HALT DEVICE ([S370POP] 13-19 to 13-25): zero status bytes stored with condition code 1; a program in
   the device ends, and its interruption follows with channel end, device end and the count not used"
  (declare (type u16 addr))
  (let ((s (aref *css-map* addr)))
    (cond ((= s +css-none+) 3)
          ((/= (aref *css-busy* s) 0)
           (css-device-halt (aref *css-kind* s) (aref *css-unit* s))
           (let ((a (aref *css-ccwa* s)))
             (css-store-status 0)
             (css-end s (+ a 8) (logior +us-ce+ +us-de+) 0 (mem-read 16 (+ a 6) :be)))
           1)
          ((/= (aref *css-pend* s) 0) 0)
          (t (css-store-status 0) 1))))

(defun css-clrio (addr)
  "CLEAR I/O ([S370POP] 13-17): as TEST I/O, a waiting program ended"
  (declare (type u16 addr))
  (let ((s (aref *css-map* addr)))
    (cond ((= s +css-none+) 3)
          ((/= (aref *css-busy* s) 0)
           (css-device-halt (aref *css-kind* s) (aref *css-unit* s))
           (setf (aref *css-busy* s) 0)
           (css-store-csw (logior (ash (aref *css-key* s) 60) (ash (+ (aref *css-ccwa* s) 8) 32)))
           1)
          ((/= (aref *css-pend* s) 0) (css-take-csw s) 1)
          (t 0))))

(defun css-tch (chan)
  "TEST CHANNEL ([S370POP] 13-33): 3 for a channel not installed, 1 when one of its devices has
   status pending"
  (declare (type u8 chan))
  (let ((pend 0))
    (declare (type u8 pend))
    (dotimes (s *css-count*)
      (when (and (= (ash (aref *css-addr* s) -8) chan) (/= (aref *css-pend* s) 0))
        (setq pend 1)))
    (cond ((= (aref *css-chan* chan) 0) 3) ((= pend 1) 1) (t 0))))

(defun css-stidc (chan)
  "STORE CHANNEL ID ([S370POP] 13-32): channel 0 a byte multiplexer (type 1), the others block
   multiplexers (type 2), at real 168"
  (declare (type u8 chan))
  (if (= (css-tch chan) 3)
      3
      (progn (css-store-chanid (if (= chan 0) #x10000000 #x20000000)) 0)))

(defun css-tick ()
  "the statuses whose time has come are presented -> true when one is pending"
  (> *css-npend* 0))

(defun css-pending-p ()
  (> *css-npend* 0))

(defun css-take (mask)
  "the I/O interruption taken among the channels of MASK (channel N at bit 31-N) whose status is
   due: its address, its CSW stored; or #xFFFFFFFF"
  (declare (type u32 mask))
  (let ((now (css-now)))
    (declare (type u64 now))
    (dotimes (s *css-count*)
      (let ((ch (ash (aref *css-addr* s) -8)))
        (when (and (/= (aref *css-pend* s) 0) (< ch 32) (= (bit-at mask (- 31 ch)) 1)
                   (>= now (aref *css-due* s)))
          (css-take-csw s)
          (return-from css-take (aref *css-addr* s)))))
    #xFFFFFFFF))

(defun css-resume (addr)
  "the device at ADDR can go on with its waiting command: the program runs again from it"
  (declare (type u16 addr))
  (let ((s (aref *css-map* addr)))
    (when (and (/= s +css-none+) (= (aref *css-busy* s) +busy-waits+))
      (css-run s (aref *css-ccwa* s) 0)))
  nil)

(defun css-go-on ()
  "the programs that had their turn of *css-turn* commands have the next"
  (dotimes (s *css-count*)
    (when (= (aref *css-busy* s) +busy-turn+) (css-run s (aref *css-ccwa* s) 0)))
  nil)

(defun css-attention (addr)
  "the device at ADDR presents attention (a console's request key), when it has no program, not even the one the
   channel runs now, and no status pending -> 1 when presented"
  (declare (type u16 addr))
  (let ((s (aref *css-map* addr)))
    (if (or (= s +css-none+) (/= (aref *css-busy* s) 0) (/= (aref *css-pend* s) 0))
        0
        (progn
          (setf (aref *css-key* s) 0)
          (css-end s 0 +us-attention+ 0 0)
          (setf (aref *css-pend* s) +pend-attention+)
          1))))
