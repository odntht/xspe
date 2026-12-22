;;;; pif.lisp - the PIF: its RAM, the joybus (controllers, Controller and Rumble Paks, the EEPROM), the CIC's challenge.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/interfaces/pif.c and src/core/n64.c ([N64BREW]
;;;; "PIF-NUS", "Joybus Protocol", "Controller Pak", "Rumble Pak").
;;;;
;;;; The PIF's boot ROM (1FC0_0000h, 7C0h bytes: zero unless the user gives
;;;; one, --pif) and its 64 bytes of RAM (1FC0_07C0h) are in the core's guest
;;;; memory at their physical addresses. The RAM is the joybus's command
;;;; buffer; byte 63 is the PIF's control byte. When an SI DMA writes it
;;;; (si.lisp) with bit 0 set, the rest is a command block, and the PIF
;;;; runs it again at every read back (libultra writes its "read the pads"
;;;; block once and then only reads). The block is, channel by channel
;;;; (0-3 the controller ports, 4 the cartridge's EEPROM):
;;;;
;;;;   [tx length] [rx length] [tx bytes ...] [rx bytes ...]
;;;;
;;;; with tx length 00h (skip to the next channel), FDh (a channel reset,
;;;; skipped), FEh (the end) and FFh (padding). A device that does not
;;;; answer sets bit 7 of the rx length byte. Bit 1 of the control byte is
;;;; the CIC-NUS-6105's challenge (30 nibbles before the control byte
;;;; replaced by the answer; only that CIC answers); bit 3 says boot ended.
;;;;
;;;; Controller commands: 00h and FFh (info, reset: type 0005h and the
;;;; accessory's status: 01h present, 02h absent, 03h newly inserted until
;;;; asked, plus 04h after a bad address checksum), 01h (the buttons and
;;;; the stick), 02h and 03h (read and write 32 bytes of the accessory at a
;;;; 16-bit address whose low 5 bits are a checksum of the rest, the data
;;;; followed by its CRC-8, inverted when nothing answers). A Controller
;;;; Pak is 32 KiB of SRAM at 0; a Rumble Pak identifies itself at 8000h
;;;; (80h after 80h was written there) and drives its motor from C000h.
;;;; EEPROM commands: 00h and FFh (info: 0080h 4 Kbit, 00C0h 16 Kbit), 04h
;;;; and 05h (read and write an 8-byte block; a 4 Kbit part ignores the
;;;; block number's top two bits). There is no real-time clock (none in
;;;; [AETHER64]).
;;;;
;;;; The pads: port N's buttons and stick are taken from the platform
;;;; (HOST-HID-SAMPLE, N64-PAD) at each vertical blank (pad-update):
;;;; A cross, B square, Z L2 or R2, START start, the D-pad, L L1, R R1, the
;;;; C buttons the right stick (and C-up triangle, C-down circle), the
;;;; stick the left stick (+-80). Port 0 has a Controller Pak in it
;;;; (blank), as [AETHER64]'s machine starts.
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

(defconstant +pif-rom+ #x1FC00000)
(defconstant +pif-ram+ #x1FC007C0)
(defconstant +pif-rom-size+ #x7C0)
(defconstant +eeprom-mem+ #x20421000)   ; 2 KiB (machine-private guest memory)
(defconstant +mempak-mem+ #x20430000)   ; 4 x 32 KiB
(defconstant +mempak-size+ #x8000)

(defconstant pak-none 0)
(defconstant pak-memory 1)
(defconstant pak-rumble 2)

(declaim (type (simple-array (unsigned-byte 8) (4)) *pad-on* *pak* *pak-seen* *pak-addr-error* *rumble-on*
               *rumble* *mempak-dirty*)
         (type (simple-array (unsigned-byte 16) (4)) *pad-buttons*)
         (type (simple-array (signed-byte 8) (4)) *pad-x* *pad-y*)
         (type u32 *eeprom-size*) (type u8 *eeprom-dirty* *joybus-armed*))
(defparameter *pad-on* (make-array 4 :element-type '(unsigned-byte 8) :initial-contents '(1 0 0 0)))
(defparameter *pad-buttons* (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *pad-x* (make-array 4 :element-type '(signed-byte 8) :initial-element 0))
(defparameter *pad-y* (make-array 4 :element-type '(signed-byte 8) :initial-element 0))
(defparameter *pak* (make-array 4 :element-type '(unsigned-byte 8) :initial-contents '(1 0 0 0)))
(defparameter *pak-seen* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pak-addr-error* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *rumble-on* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))   ; identified
(defparameter *rumble* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))      ; motor running
(defparameter *mempak-dirty* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *eeprom-size* 512)       ; 0 (none), 512 (4 Kbit), 2048 (16 Kbit)
(defparameter *eeprom-dirty* 0)
(defparameter *joybus-armed* 0)        ; a command block is in place: run it at every read

(defmacro pif-ram (i) `(mem-read 8 (+ +pif-ram+ ,i)))
(defmacro set-pif-ram (i v) `(mem-write 8 (+ +pif-ram+ ,i) ,v))

(defun pif-reset ()
  "the PIF's RAM cleared; the pads, their paks and the EEPROM stay"
  (guest-zero +pif-ram+ 64)
  (setq *joybus-armed* 0)
  nil)

(defun pif-set-pak (port pak)
  "PAK in PORT's accessory slot: the next status says it is newly inserted"
  (declare (type u8 port pak))
  (setf (aref *pak* (logand port 3)) pak (aref *pak-seen* (logand port 3)) 0
        (aref *rumble-on* (logand port 3)) 0 (aref *rumble* (logand port 3)) 0)
  nil)

(defun mempak-format (port)
  "a blank Controller Pak in PORT: the ID sector (four copies), the page table and its backup"
  (declare (type u8 port))
  (let* ((top *stage-top*) (m (+ +mempak-mem+ (* port +mempak-size+))) (id (stage-alloc 32)) (sum 0) (sum8 0))
    (declare (type u32 top m id sum) (type u8 sum8))
    (guest-zero m +mempak-size+)
    ;; the ID sector: a serial number, device ID 1, one bank, two checksums of its first 14 halfwords
    (guest-zero id 32)
    (put-literal id "XSPE N64 CONTROLLER PAK")
    (mem-write 8 (+ id 25) 1)
    (mem-write 8 (+ id 26) 1)
    (dotimes (i 14) (setq sum (logand (+ sum (mem-read 16 (+ id (* 2 i)))) #xFFFF)))
    (mem-write 16 (+ id 28) sum)
    (mem-write 16 (+ id 30) (logand (- #xFFF2 sum) #xFFFF))
    (dotimes (k 4)                      ; at 20h, 60h, 80h, C0h
      (guest-move (+ m (case k (0 #x20) (1 #x60) (2 #x80) (t #xC0))) id 32))
    (setq *stage-top* top)
    ;; the page table at page 1, its backup at page 2: pages 0-4 reserved, the rest free (0003h);
    ;; the first entry holds the sum of the others
    (loop for p from 5 below 128 do
      (mem-write 8 (+ m #x100 (* 2 p) 1) 3)
      (setq sum8 (logand (+ sum8 3) #xFF)))
    (mem-write 8 (+ m #x101) sum8)
    (guest-move (+ m #x200) (+ m #x100) #x100))
  nil)

(defun pif-read (p)
  (declare (type u32 p))
  (let ((o (- p +pif-rom+)))
    (if (< o +pif-rom-size+)
        (mem-read 32 p)
        (mem-read 32 (+ +pif-ram+ (logand (- o +pif-rom-size+) #x3C))))))

(defun pif-write (p v mask)
  (declare (type u32 p v mask))
  (let ((o (- p +pif-rom+)))
    (unless (< o +pif-rom-size+)       ; the ROM
      (let ((a (+ +pif-ram+ (logand (- o +pif-rom-size+) #x3C))))
        (mem-write 32 a (logior (logand (mem-read 32 a) (lognot mask)) (logand v mask))))))
  nil)

;;; ---- the accessories -----------------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 8) (11)) *addr-bit-value*))
(defparameter *addr-bit-value*
  (make-array 11 :element-type '(unsigned-byte 8)
                 :initial-contents '(#x15 #x1F #x0B #x16 #x19 #x07 #x0E #x1C #x0D #x1A #x01)))

(defun addr-checksum (addr)
  "the 5-bit checksum of an accessory address: each of bits 15..5 adds its own value"
  (declare (type u16 addr))
  (let ((sum 0))
    (declare (type u8 sum))
    (dotimes (k 11)
      (when (logbitp (+ k 5) addr) (setq sum (logxor sum (aref *addr-bit-value* k)))))
    sum))

(defun data-crc (ea)
  "the CRC-8 of the 32 guest bytes at EA: polynomial 85h, MSB first, from 0"
  (declare (type u32 ea))
  (let ((crc 0))
    (declare (type u8 crc))
    (dotimes (i 32)
      (setq crc (logxor crc (mem-read 8 (+ ea i))))
      (dotimes (b 8)
        (setq crc (if (logbitp 7 crc) (logxor (logand (ash crc 1) #xFF) #x85) (logand (ash crc 1) #xFF)))))
    crc))

(defun pak-for (port addr)
  "the accessory an access sees: none until the console asked for status since it went in, none for a bad checksum"
  (declare (type u8 port) (type u16 addr))
  (if (/= (logand addr #x1F) (addr-checksum (logand addr #xFFE0)))
      (progn (setf (aref *pak-addr-error* port) 1) pak-none)
      (if (= (aref *pak-seen* port) 1) (aref *pak* port) pak-none)))

(defun pak-read (port addr out)
  "32 bytes of PORT's accessory at ADDR, and their CRC, to guest OUT"
  (declare (type u8 port) (type u16 addr) (type u32 out))
  (let ((pak (pak-for port addr)) (a (logand addr #xFFE0)))
    (guest-zero out 32)
    (cond ((and (= pak pak-memory) (< a +mempak-size+))
           (guest-move out (+ +mempak-mem+ (* port +mempak-size+) a) 32))
          ((and (= pak pak-rumble) (>= a #x8000))
           (let ((b (if (< a #xC000) (if (= (aref *rumble-on* port) 1) #x80 0) (aref *rumble* port))))
             (dotimes (i 32) (mem-write 8 (+ out i) b)))))
    (mem-write 8 (+ out 32) (logxor (data-crc out) (if (= pak pak-none) #xFF 0))))
  nil)

(defun pak-write (port addr data)
  "32 guest bytes at DATA to PORT's accessory at ADDR -> the CRC to answer"
  (declare (type u8 port) (type u16 addr) (type u32 data))
  (let ((pak (pak-for port addr)) (a (logand addr #xFFE0)))
    (cond ((and (= pak pak-memory) (< a +mempak-size+))
           (guest-move (+ +mempak-mem+ (* port +mempak-size+) a) data 32)
           (setf (aref *mempak-dirty* port) 1))
          ((and (= pak pak-rumble) (>= a #xC000))
           (setf (aref *rumble* port) (logand (mem-read 8 (+ data 31)) 1)))
          ((and (= pak pak-rumble) (>= a #x8000))
           (setf (aref *rumble-on* port) (if (= (mem-read 8 (+ data 31)) #x80) 1 0))))
    (logxor (data-crc data) (if (= pak pak-none) #xFF 0))))

;;; ---- the joybus ----------------------------------------------------------------------------------

(defun controller-command (port tx txn rx rxn)
  "a controller command at guest TX (TXN bytes), its answer to RX (RXN bytes) -> 1, or 0 when nothing answers"
  (declare (type u8 port) (type u32 tx txn rx rxn))
  (if (or (= (aref *pad-on* port) 0) (= txn 0))
      0
      (let ((cmd (mem-read 8 tx)))
        (cond ((or (= cmd #x00) (= cmd #xFF))           ; info, reset
               (if (< rxn 3)
                   0
                   (let ((status (cond ((= (aref *pak* port) pak-none) 2)
                                       ((= (aref *pak-seen* port) 1) 1)
                                       (t 3))))
                     (when (= (aref *pak-addr-error* port) 1) (setq status (logior status 4)))
                     (setf (aref *pak-seen* port) 1 (aref *pak-addr-error* port) 0)
                     (when (= cmd #xFF) (setf (aref *pad-x* port) 0 (aref *pad-y* port) 0))
                     (mem-write 8 rx 5) (mem-write 8 (+ rx 1) 0) (mem-write 8 (+ rx 2) status)
                     1)))
              ((= cmd #x01)                             ; the buttons and the stick
               (if (< rxn 4)
                   0
                   (progn
                     (mem-write 16 rx (aref *pad-buttons* port))
                     (mem-write 8 (+ rx 2) (logand (aref *pad-x* port) #xFF))
                     (mem-write 8 (+ rx 3) (logand (aref *pad-y* port) #xFF))
                     1)))
              ((= cmd #x02)                             ; read the accessory
               (if (or (< txn 3) (< rxn 33))
                   0
                   (progn (pak-read port (mem-read 16 (+ tx 1)) rx) 1)))
              ((= cmd #x03)                             ; write the accessory
               (if (or (< txn 35) (< rxn 1))
                   0
                   (progn (mem-write 8 rx (pak-write port (mem-read 16 (+ tx 1)) (+ tx 3))) 1)))
              (t (say 2 "pif: unknown controller command " (hex cmd 2)) 0)))))

(defun eeprom-command (tx txn rx rxn)
  "a command to the cartridge's EEPROM (channel 4) -> 1, or 0 when nothing answers"
  (declare (type u32 tx txn rx rxn))
  (if (or (= *eeprom-size* 0) (= txn 0))
      0
      (let ((cmd (mem-read 8 tx)) (blocks (ash *eeprom-size* -3)))
        (cond ((or (= cmd #x00) (= cmd #xFF))
               (if (< rxn 3)
                   0
                   (progn (mem-write 8 rx 0) (mem-write 8 (+ rx 1) (if (= *eeprom-size* 2048) #xC0 #x80))
                          (mem-write 8 (+ rx 2) 0)              ; not busy: writes complete at once
                          1)))
              ((= cmd #x04)
               (if (or (< txn 2) (< rxn 8))
                   0
                   (progn (guest-move rx (+ +eeprom-mem+ (* 8 (mod (mem-read 8 (+ tx 1)) blocks))) 8) 1)))
              ((= cmd #x05)
               (if (or (< txn 10) (< rxn 1))
                   0
                   (progn (guest-move (+ +eeprom-mem+ (* 8 (mod (mem-read 8 (+ tx 1)) blocks))) (+ tx 2) 8)
                          (setq *eeprom-dirty* 1)
                          (mem-write 8 rx 0)
                          1)))
              (t (say 2 "pif: unknown cartridge command " (hex cmd 2)) 0)))))

(defun run-joybus ()
  "the command block in PIF RAM, channel by channel"
  (let ((channel 0) (i 0) (done 0))
    (declare (type u32 channel i) (type u8 done))
    (loop while (and (= done 0) (< i 63) (< channel 5)) do
      (let ((txl (pif-ram i)))
        (cond ((= txl #xFE) (setq done 1))
              ((or (= txl #xFF) (= txl #xFD)) (setq i (+ i 1)))
              ((= txl 0) (setq channel (+ channel 1) i (+ i 1)))
              ((>= (+ i 1) 63) (setq done 1))
              (t
               (set-pif-ram (+ i 1) (logand (pif-ram (+ i 1)) #x3F))     ; the last run's error bits
               (let* ((txn (logand txl #x3F)) (rxn (pif-ram (+ i 1))))
                 (if (> (+ i 2 txn rxn) 63)
                     (setq done 1)
                     (let* ((tx (+ +pif-ram+ i 2)) (rx (+ tx txn))
                            (ok (if (< channel 4)
                                    (controller-command channel tx txn rx rxn)
                                    (eeprom-command tx txn rx rxn))))
                       (when (= ok 0) (set-pif-ram (+ i 1) (logior (pif-ram (+ i 1)) #x80)))
                       (setq i (+ i 2 txn rxn) channel (+ channel 1)))))))))
    nil))

(defun pif-poll ()
  "PIF RAM is about to be read back: the command block runs, if one is in place"
  (when (= *joybus-armed* 1) (run-joybus))
  nil)

;;; ---- the CIC-NUS-6105's challenge ---------------------------------------------------------------

;; [AETHER64] pif.c: the 6105 answers a nibble at a time, each the key
;; plus five times the nibble asked, then the next key from one of two
;; tables, which one depending on the answer too (X-Scale's algorithm, from
;; the chip). Banjo-Tooie asks, and shows nothing if the answer differs.
(declaim (type (simple-array (unsigned-byte 8) (32)) *cic-lut*))
(defparameter *cic-lut*
  (make-array 32 :element-type '(unsigned-byte 8)
                 :initial-contents '(#x4 #x7 #xA #x7 #xE #x5 #xE #x1 #xC #xF #x8 #xF #x6 #x3 #x6 #x9
                                     #x4 #x1 #xA #x7 #xE #x5 #xE #x1 #xC #x9 #x8 #x5 #x6 #x3 #xC #x9)))

(defun cic-challenge ()
  "the 30 nibbles at PIF RAM 30h-3Eh replaced by the 6105's answer; 2Eh and 2Fh cleared"
  (let ((lut 0) (key #xB))
    (declare (type u32 lut key))
    (dotimes (i 30)
      (let* ((byte (pif-ram (+ #x30 (ash i -1))))
             (asked (if (= (logand i 1) 0) (ash byte -4) (logand byte #xF)))
             (a (logand (+ key (* 5 asked)) #xF))
             (sign (ash a -3))
             (mag (logand (if (= sign 1) (lognot a) a) 7))
             (next (if (= (mod mag 3) 1) sign (- 1 sign))))
        (declare (type u32 byte asked a sign mag next))
        (set-pif-ram (+ #x30 (ash i -1))
                     (if (= (logand i 1) 0) (logior (logand byte #x0F) (ash a 4)) (logior (logand byte #xF0) a)))
        (setq key (aref *cic-lut* (+ lut a)))
        (when (and (= lut 16) (or (= a 1) (= a 9))) (setq next 1))
        (when (and (= lut 16) (or (= a #xB) (= a #xE))) (setq next 0))
        (setq lut (if (= next 1) 16 0))))
    (set-pif-ram #x2E 0)
    (set-pif-ram #x2F 0))
  nil)

(defun pif-process ()
  "PIF RAM was written (an SI DMA): act on the control byte"
  (let ((ctrl (pif-ram 63)))
    (when (logbitp 0 ctrl)
      (setq *joybus-armed* 1 ctrl (logand ctrl #xFE))
      (set-pif-ram 63 ctrl))
    (when (logbitp 1 ctrl)
      (if (= *cic* +cic-6105+)
          (cic-challenge)
          (say 1 "pif: a CIC challenge to a CIC that is not a 6105"))
      ;; PIF RAM now holds the answer, not a command block
      (setq *joybus-armed* 0 ctrl 0)
      (set-pif-ram 63 0))
    (when (logbitp 3 ctrl)                 ; IPL3: boot has ended (stops the lockout timer)
      (set-pif-ram 63 (logand ctrl #xF7))))
  nil)

;;; ---- the pads from the platform ------------------------------------------------------------------

(defun stick (v)
  "a platform axis (0..255, centre 80h) as the N64 stick's (+-80)"
  (declare (type u32 v))
  (let ((c (- (logand v #xFF) 128)))
    (declare (type (signed-byte 32) c))
    (max -80 (min 80 (truncate (* c 80) 127)))))

;; the N64 controller's controls (bits 15..0: A B Z Start Up Down Left Right _ _ L R C-up C-down C-left C-right;
;; control stick sx/sy 0..255) solved onto *HID-CONTROLS* (src/lib/hid.lisp)
(defhid-pad n64-pad
  (a       :button :place (30 10)   :bit 15)
  (b       :button :place (20 0)    :bit 14)
  (z       :button :place (-30 -40) :bit 13)
  (start   :button :place (0 -5)    :bit 12 :role :start)
  (up      :button :place (-30 -10) :bit 11)
  (down    :button :place (-30 10)  :bit 10)
  (left    :button :place (-40 0)   :bit 9)
  (right   :button :place (-20 0)   :bit 8)
  (l       :button :place (-30 -30) :bit 5)
  (r       :button :place (30 -30)  :bit 4)
  (c-up    :button :place (15 10)   :bit 3)
  (c-down  :button :place (15 30)   :bit 2)
  (c-left  :button :place (5 20)    :bit 1)
  (c-right :button :place (25 20)   :bit 0)
  (sx      :axis   :axis :x :place (-15 20) :form :u8)
  (sy      :axis   :axis :y :place (-15 20) :form :u8))

(defun pad-update ()
  "the four ports' buttons and sticks from the abstract HID state, at a vertical blank"
  (kit-touch-poll)
  (dotimes (port 4)
    (let ((s (host-hid-sample port)))
      (declare (type u64 s))
      (if (not (logbitp 32 s))
          (setf (aref *pad-on* port) 0 (aref *pad-buttons* port) 0 (aref *pad-x* port) 0 (aref *pad-y* port) 0)
          (let ((btn (hid-pad-buttons n64-pad s port)))
            (declare (type u32 btn))
            ;; Touch overlay convenience on port 0: B (circle) also fires N64 B, Y (triangle)/Select (-) fire N64 Z.
            (when (and (= port 0) (= (kit-touch-visible-p) 1))
              (let ((tb (kit-touch-pad-bits)))
                (declare (type u64 tb))
                (when (logbitp 13 tb) (setq btn (logior btn (ash 1 14))))
                (when (or (logbitp 12 tb) (logbitp 0 tb)) (setq btn (logior btn (ash 1 13))))))
            (setf (aref *pad-on* port) 1
                  (aref *pad-buttons* port) btn
                  (aref *pad-x* port) (stick (hid-pad-axis n64-pad sx port s))
                  (aref *pad-y* port) (- (stick (hid-pad-axis n64-pad sy port s))))))))
  nil)
