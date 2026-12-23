;;;; ios_bt.lisp - Wii IOS /dev/usb/oh1/57e/305 Bluetooth Wiimote HCI + L2CAP + HID HLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after ios_fs.lisp and before hollywood.lisp (package :sys.gc).
;;;; Status: UNVERIFIED against live Wii titles (exercised by tests/sys/wii/bt.lisp, bt_ext.lisp).
;;;; Provides:
;;;;   - USBV0 ioctlv 0 (CTRLMSG -> HCI command), 1 (BLKMSG EP 0x02 OUT / 0x82 IN ACL),
;;;;     2 (INTRMSG EP 0x81 -> HCI event ring or deferred +IPC-PENDING+)
;;;;   - 16-slot x 260-byte HCI event ring buffer and 16-slot x 384-byte ACL RX ring buffer
;;;;   - Virtual Wiimote 1 (BD_ADDR 00:17:AB:00:00:01, "Nintendo RVL-CNT-01",
;;;;     ACL handle 0x000B) responding to HCI commands, L2CAP signaling (PSM 0x11/0x13),
;;;;     and Wiimote HID output/status/memory/input reports bridged from shared GC/Wii pad state.

(in-package :sys.gc)

(defconstant +bt-evt-slots+ 16)
(defconstant +bt-evt-max+ 260)
(defconstant +bt-acl-slots+ 16)
(defconstant +bt-acl-max+ 384)
(defconstant +bt-pend-slots+ 8)
(defconstant +bt-conn-handle+ #x000B)
(defconstant +bt-cid-ctrl+ #x0040)
(defconstant +bt-cid-intr+ #x0041)
(defconstant +wm-eeprom-size+ #x1800)
(defconstant +wm-link-key+ #xA0)        ; each byte of our remote's link key: ours, no radio checks it

(declaim (notinline ios-bt-notify-acl ios-bt-notify-intr))
(defun ios-bt-notify-acl () nil)
(defun ios-bt-notify-intr () nil)

(declaim (type (simple-array u8 (4160)) *bt-evt-buf*)
         (type (simple-array u8 (6144)) *bt-acl-q* *wm-eeprom*)
         (type (simple-array u16 (16)) *bt-evt-len* *bt-acl-len*)
         (type (simple-array u32 (8))
               *bt-intr-pend-req* *bt-intr-pend-cmd* *bt-intr-pend-pa* *bt-intr-pend-len*
               *bt-acl-pend-req* *bt-acl-pend-cmd* *bt-acl-pend-pa* *bt-acl-pend-max*)
         (type (simple-array u8 (260)) *bt-tmp*)
         (type (simple-array u8 (384)) *bt-acl-tmp*)
         (type (simple-array u8 (64)) *wm-ir-regs*)
         (type (simple-array u8 (10)) *wm-spk-regs*)
         (type u32 *bt-evt-head* *bt-evt-tail* *bt-evt-count*
               *bt-intr-pend-head* *bt-intr-pend-tail* *bt-intr-pend-count*
               *bt-acl-head* *bt-acl-tail* *bt-acl-count*
               *bt-acl-pend-head* *bt-acl-pend-tail* *bt-acl-pend-count*
               *wm-spk-bytes*)
         (type u16 *bt-ctrl-scid* *bt-intr-scid* *wm-buttons* *wm-cc-btns*
               *wm-mp-yaw* *wm-mp-roll* *wm-mp-pitch*
               *wm-bb-tr* *wm-bb-br* *wm-bb-tl* *wm-bb-bl*
               *wm-gt-btns*)
         (type u8 *bt-connected*
               *bt-l2cap-ident* *wm-rumble* *wm-leds* *wm-cont*
               *wm-mode* *wm-ir-en* *wm-spk-en* *wm-spk-mute*
               *wm-ext-type* *wm-ext-init* *wm-ext-sx* *wm-ext-sy* *wm-ext-cz*
               *wm-cc-lx* *wm-cc-ly* *wm-cc-rx* *wm-cc-ry* *wm-cc-lt* *wm-cc-rt*
               *wm-mp-active* *wm-gt-sx* *wm-gt-sy* *wm-gt-whammy*))

(defparameter *bt-evt-buf* (make-array 4160 :element-type 'u8 :initial-element 0))
(defparameter *bt-evt-len* (make-array 16 :element-type 'u16 :initial-element 0))
(defparameter *bt-tmp* (make-array 260 :element-type 'u8 :initial-element 0))
(defparameter *bt-acl-q* (make-array 6144 :element-type 'u8 :initial-element 0))
(defparameter *bt-acl-len* (make-array 16 :element-type 'u16 :initial-element 0))
(defparameter *bt-acl-tmp* (make-array 384 :element-type 'u8 :initial-element 0))
(defparameter *wm-eeprom* (make-array 6144 :element-type 'u8 :initial-element 0))
(defparameter *bt-evt-head* 0)
(defparameter *bt-evt-tail* 0)
(defparameter *bt-evt-count* 0)
(defparameter *bt-intr-pend-req* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *bt-intr-pend-cmd* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *bt-intr-pend-pa* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *bt-intr-pend-len* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *bt-intr-pend-head* 0)
(defparameter *bt-intr-pend-tail* 0)
(defparameter *bt-intr-pend-count* 0)
(defparameter *bt-acl-head* 0)
(defparameter *bt-acl-tail* 0)
(defparameter *bt-acl-count* 0)
(defparameter *bt-acl-pend-req* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *bt-acl-pend-cmd* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *bt-acl-pend-pa* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *bt-acl-pend-max* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *bt-acl-pend-head* 0)
(defparameter *bt-acl-pend-tail* 0)
(defparameter *bt-acl-pend-count* 0)
(defparameter *bt-connected* 0)
(declaim (type u8 *bt-cfg-sent*))
(defparameter *bt-cfg-sent* 0)          ; the channels our configuration request went out for: bit 0 control, 1 interrupt
(defparameter *bt-ctrl-scid* 0)
(defparameter *bt-intr-scid* 0)
(defparameter *bt-l2cap-ident* 1)
(defparameter *wm-rumble* 0)
(defparameter *wm-leds* 0)
(defparameter *wm-cont* 0)
(defparameter *wm-mode* #x30)
(defparameter *wm-ir-en* 0)
(defparameter *wm-spk-en* 0)
(defparameter *wm-spk-mute* 1)
(defparameter *wm-spk-bytes* 0)
(defparameter *wm-spk-regs* (make-array 10 :element-type 'u8 :initial-element 0))
(defparameter *wm-buttons* 0)
(defparameter *wm-ext-type* 0)
(defparameter *wm-ext-init* 0)
(defparameter *wm-ext-sx* #x80)
(defparameter *wm-ext-sy* #x80)
(defparameter *wm-ext-cz* #x03)
(defparameter *wm-cc-lx* #x20)
(defparameter *wm-cc-ly* #x20)
(defparameter *wm-cc-rx* #x10)
(defparameter *wm-cc-ry* #x10)
(defparameter *wm-cc-lt* 0)
(defparameter *wm-cc-rt* 0)
(defparameter *wm-cc-btns* #xFFFF)
(defparameter *wm-mp-active* 0)
(defparameter *wm-mp-yaw* #x1F7F)
(defparameter *wm-mp-roll* #x1F7F)
(defparameter *wm-mp-pitch* #x1F7F)
(defparameter *wm-bb-tr* #x0800)
(defparameter *wm-bb-br* #x0800)
(defparameter *wm-bb-tl* #x0800)
(defparameter *wm-bb-bl* #x0800)
(defparameter *wm-gt-sx* 32)
(defparameter *wm-gt-sy* 32)
(defparameter *wm-gt-whammy* 0)
(defparameter *wm-gt-btns* #xFFFF)
(defparameter *wm-ir-regs* (make-array 64 :element-type 'u8 :initial-element 0))

(defun bt-init-wm-eeprom ()
  "populate virtual controller EEPROM with valid IR and accel calibration blocks"
  (dotimes (i +wm-eeprom-size+) (setf (aref *wm-eeprom* i) 0))
  ;; Two IR calibration block checksums: (sum + 0x55) & 0xFF = 0x55 for zeroed 0x0000..0x0009 and 0x000B..0x0014
  (setf (aref *wm-eeprom* #x000A) #x55
        (aref *wm-eeprom* #x0015) #x55)
  ;; Two identical 10-byte calibration blocks: zero-G (0x80,0x80,0x80,0x00),
  ;; 1-G (0x9A,0x9A,0x9A,0x00), flags 0x00, checksum = (sum + 0x55) & 0xFF = 0xA3
  (dotimes (copy 2)
    (let ((base (if (= copy 0) #x0016 #x0020)))
      (declare (type u32 base))
      (setf (aref *wm-eeprom* (+ base 0)) #x80
            (aref *wm-eeprom* (+ base 1)) #x80
            (aref *wm-eeprom* (+ base 2)) #x80
            (aref *wm-eeprom* (+ base 3)) #x00
            (aref *wm-eeprom* (+ base 4)) #x9A
            (aref *wm-eeprom* (+ base 5)) #x9A
            (aref *wm-eeprom* (+ base 6)) #x9A
            (aref *wm-eeprom* (+ base 7)) #x00
            (aref *wm-eeprom* (+ base 8)) #x00
            (aref *wm-eeprom* (+ base 9)) #xA3)))
  nil)

(defun bt-reset-wm-link ()
  "reset L2CAP channels and Wiimote HID session state"
  (setq *bt-ctrl-scid* 0 *bt-intr-scid* 0 *bt-l2cap-ident* 1 *bt-cfg-sent* 0
        *wm-rumble* 0 *wm-leds* 0 *wm-cont* 0 *wm-mode* #x30
        *wm-ir-en* 0 *wm-spk-en* 0 *wm-spk-mute* 1 *wm-spk-bytes* 0
        *wm-buttons* 0 *wm-ext-init* 0 *wm-mp-active* 0)
  nil)

(defun ios-bt-reset ()
  "reset Bluetooth HCI event ring, ACL RX ring, L2CAP and virtual Wiimote state"
  (setq *bt-evt-head* 0 *bt-evt-tail* 0 *bt-evt-count* 0
        *bt-intr-pend-head* 0 *bt-intr-pend-tail* 0 *bt-intr-pend-count* 0
        *bt-acl-head* 0 *bt-acl-tail* 0 *bt-acl-count* 0
        *bt-acl-pend-head* 0 *bt-acl-pend-tail* 0 *bt-acl-pend-count* 0
        *bt-connected* 0
        *wm-ext-type* 0 *wm-ext-init* 0
        *wm-ext-sx* #x80 *wm-ext-sy* #x80 *wm-ext-cz* #x03
        *wm-cc-lx* #x20 *wm-cc-ly* #x20 *wm-cc-rx* #x10 *wm-cc-ry* #x10
        *wm-cc-lt* 0 *wm-cc-rt* 0 *wm-cc-btns* #xFFFF
        *wm-mp-active* 0 *wm-mp-yaw* #x1F7F *wm-mp-roll* #x1F7F *wm-mp-pitch* #x1F7F
        *wm-bb-tr* #x0800 *wm-bb-br* #x0800 *wm-bb-tl* #x0800 *wm-bb-bl* #x0800
        *wm-gt-sx* 32 *wm-gt-sy* 32 *wm-gt-whammy* 0 *wm-gt-btns* #xFFFF)
  (bt-reset-wm-link)
  (dotimes (i 10)
    (setf (aref *wm-spk-regs* i) 0))
  (dotimes (i 64)
    (setf (aref *wm-ir-regs* i) 0))
  (dotimes (i 8)
    (setf (aref *bt-intr-pend-req* i) 0
          (aref *bt-intr-pend-cmd* i) 0
          (aref *bt-intr-pend-pa* i) 0
          (aref *bt-intr-pend-len* i) 0
          (aref *bt-acl-pend-req* i) 0
          (aref *bt-acl-pend-cmd* i) 0
          (aref *bt-acl-pend-pa* i) 0
          (aref *bt-acl-pend-max* i) 0))
  (dotimes (i 16)
    (setf (aref *bt-evt-len* i) 0
          (aref *bt-acl-len* i) 0))
  (dotimes (i 4160)
    (setf (aref *bt-evt-buf* i) 0))
  (dotimes (i 6144)
    (setf (aref *bt-acl-q* i) 0))
  (bt-init-wm-eeprom)
  nil)

(defun bt-evt-push (len)
  "push LEN bytes from *BT-TMP* into the 16-slot HCI event ring"
  (declare (type u16 len))
  (when (and (< *bt-evt-count* +bt-evt-slots+) (<= len +bt-evt-max+))
    (let ((base (* *bt-evt-tail* +bt-evt-max+)))
      (declare (type u32 base))
      (dotimes (i len)
        (setf (aref *bt-evt-buf* (+ base i)) (aref *bt-tmp* i)))
      (setf (aref *bt-evt-len* *bt-evt-tail*) len)
      (setq *bt-evt-tail* (logand (+ *bt-evt-tail* 1) 15)
            *bt-evt-count* (+ *bt-evt-count* 1))))
  nil)

(defun bt-evt-pop-to-guest (out-pa out-len)
  "pop one HCI event into guest RAM OUT-PA (clamped to OUT-LEN), returning bytes written"
  (declare (type u32 out-pa out-len))
  (if (or (= *bt-evt-count* 0) (= out-pa 0) (= out-len 0))
      0
      (let* ((slot *bt-evt-head*)
             (elen (aref *bt-evt-len* slot))
             (n (if (< out-len elen) out-len elen))
             (base (* slot +bt-evt-max+)))
        (declare (type u32 slot n base) (type u16 elen))
        (dotimes (i n)
          (gc-write8 (+ out-pa i) (aref *bt-evt-buf* (+ base i))))
        (setq *bt-evt-head* (logand (+ *bt-evt-head* 1) 15)
              *bt-evt-count* (- *bt-evt-count* 1))
        n)))

(defun bt-clear-tmp ()
  (dotimes (i +bt-evt-max+) (setf (aref *bt-tmp* i) 0))
  nil)

(defun bt-push-cmd-complete (opcode status)
  "HCI Command Complete (0x0E) with 1-byte status"
  (declare (type u16 opcode) (type u8 status))
  (setf (aref *bt-tmp* 0) #x0E
        (aref *bt-tmp* 1) 4
        (aref *bt-tmp* 2) 1             ; num_hci_cmd_packets
        (aref *bt-tmp* 3) (logand opcode #xFF)
        (aref *bt-tmp* 4) (logand (ash opcode -8) #xFF)
        (aref *bt-tmp* 5) status)
  (bt-evt-push 6)
  nil)

(defun bt-push-cmd-status (opcode status)
  "HCI Command Status (0x0F)"
  (declare (type u16 opcode) (type u8 status))
  (setf (aref *bt-tmp* 0) #x0F
        (aref *bt-tmp* 1) 4
        (aref *bt-tmp* 2) status
        (aref *bt-tmp* 3) 1             ; num_hci_cmd_packets
        (aref *bt-tmp* 4) (logand opcode #xFF)
        (aref *bt-tmp* 5) (logand (ash opcode -8) #xFF))
  (bt-evt-push 6)
  nil)

(defun bt-write-wiimote-addr (off)
  "write virtual Wiimote 1 BD_ADDR (00:17:AB:00:00:01, LSB-first in HCI) into *BT-TMP* at OFF"
  (declare (type u32 off))
  (setf (aref *bt-tmp* off) #x01
        (aref *bt-tmp* (+ off 1)) #x00
        (aref *bt-tmp* (+ off 2)) #x00
        (aref *bt-tmp* (+ off 3)) #xAB
        (aref *bt-tmp* (+ off 4)) #x17
        (aref *bt-tmp* (+ off 5)) #x00)
  nil)

(defmacro bt-tmp-put-ascii (off s)
  `(progn
     ,@(loop for i from 0 below (length s)
             collect `(setf (aref *bt-tmp* (+ ,off ,i)) ,(char-code (char s i))))))

(defun bt-handle-hci-cmd (cmd-pa cmd-len)
  "execute an HCI command from guest RAM CMD-PA and enqueue its HCI event(s)"
  (declare (type u32 cmd-pa cmd-len))
  (when (and (/= cmd-pa 0) (>= cmd-len 3))
    (let ((opcode (logior (gc-read8 cmd-pa) (ash (gc-read8 (+ cmd-pa 1)) 8))))
      (declare (type u16 opcode))
      (cond
        ((= opcode #x0C03)              ; HCI_Reset
         (setq *bt-connected* 0)
         (bt-reset-wm-link)
         (bt-push-cmd-complete #x0C03 0))
        ((= opcode #x1009)              ; HCI_Read_BD_ADDR (host adapter 00:19:1D:00:00:01)
         (setf (aref *bt-tmp* 0) #x0E
               (aref *bt-tmp* 1) 10
               (aref *bt-tmp* 2) 1
               (aref *bt-tmp* 3) #x09
               (aref *bt-tmp* 4) #x10
               (aref *bt-tmp* 5) 0      ; status = OK
               (aref *bt-tmp* 6) #x01
               (aref *bt-tmp* 7) #x00
               (aref *bt-tmp* 8) #x00
               (aref *bt-tmp* 9) #x1D
               (aref *bt-tmp* 10) #x19
               (aref *bt-tmp* 11) #x00)
         (bt-evt-push 12))
        ((= opcode #x1001)              ; HCI_Read_Local_Version_Info
         (setf (aref *bt-tmp* 0) #x0E
               (aref *bt-tmp* 1) 12
               (aref *bt-tmp* 2) 1
               (aref *bt-tmp* 3) #x01
               (aref *bt-tmp* 4) #x10
               (aref *bt-tmp* 5) 0      ; status
               (aref *bt-tmp* 6) #x03   ; HCI version 2.0
               (aref *bt-tmp* 7) #x00
               (aref *bt-tmp* 8) #x00   ; HCI rev
               (aref *bt-tmp* 9) #x03   ; LMP version
               (aref *bt-tmp* 10) #x0F
               (aref *bt-tmp* 11) #x00  ; Broadcom (0x000F)
               (aref *bt-tmp* 12) #x0E
               (aref *bt-tmp* 13) #x22) ; LMP subver
         (bt-evt-push 14))
        ((= opcode #x1003)              ; HCI_Read_Local_Supported_Features
         (setf (aref *bt-tmp* 0) #x0E
               (aref *bt-tmp* 1) 12
               (aref *bt-tmp* 2) 1
               (aref *bt-tmp* 3) #x03
               (aref *bt-tmp* 4) #x10
               (aref *bt-tmp* 5) 0
               (aref *bt-tmp* 6) #xFF (aref *bt-tmp* 7) #xFF
               (aref *bt-tmp* 8) #x8F (aref *bt-tmp* 9) #xFE
               (aref *bt-tmp* 10) #x9B (aref *bt-tmp* 11) #xF9
               (aref *bt-tmp* 12) #x00 (aref *bt-tmp* 13) #x80)
         (bt-evt-push 14))
        ((= opcode #x1005)              ; HCI_Read_Buffer_Size
         (setf (aref *bt-tmp* 0) #x0E
               (aref *bt-tmp* 1) 11
               (aref *bt-tmp* 2) 1
               (aref *bt-tmp* 3) #x05
               (aref *bt-tmp* 4) #x10
               (aref *bt-tmp* 5) 0
               (aref *bt-tmp* 6) #x53 (aref *bt-tmp* 7) #x01  ; ACL max len = 339
               (aref *bt-tmp* 8) #x40                          ; SCO max len = 64
               (aref *bt-tmp* 9) #x0A (aref *bt-tmp* 10) #x00 ; ACL num pkts = 10
               (aref *bt-tmp* 11) #x00 (aref *bt-tmp* 12) #x00) ; SCO num pkts = 0
         (bt-evt-push 13))
        ((= opcode #x0401)              ; HCI_Inquiry
         (bt-push-cmd-status #x0401 0)
         ;; Inquiry Result (0x02): 1 Wiimote
         (setf (aref *bt-tmp* 0) #x02
               (aref *bt-tmp* 1) 15     ; 1 + 14 bytes
               (aref *bt-tmp* 2) 1)     ; num_responses = 1
         (bt-write-wiimote-addr 3)
         (setf (aref *bt-tmp* 9) #x01   ; page_scan_rep_mode
               (aref *bt-tmp* 10) #x00
               (aref *bt-tmp* 11) #x00
               (aref *bt-tmp* 12) #x04  ; CoD = 0x002504 (Wiimote)
               (aref *bt-tmp* 13) #x25
               (aref *bt-tmp* 14) #x00
               (aref *bt-tmp* 15) #x00
               (aref *bt-tmp* 16) #x00)
         (bt-evt-push 17)
         ;; Inquiry Complete (0x01)
         (setf (aref *bt-tmp* 0) #x01
               (aref *bt-tmp* 1) 1
               (aref *bt-tmp* 2) 0)
         (bt-evt-push 3))
        ((= opcode #x0405)              ; HCI_Create_Connection
         (setq *bt-connected* 1)
         (bt-push-cmd-status #x0405 0)
         ;; Connection Complete (0x03): handle 0x000B
         (setf (aref *bt-tmp* 0) #x03
               (aref *bt-tmp* 1) 11
               (aref *bt-tmp* 2) 0      ; status = OK
               (aref *bt-tmp* 3) (logand +bt-conn-handle+ #xFF)
               (aref *bt-tmp* 4) (logand (ash +bt-conn-handle+ -8) #xFF))
         (if (>= cmd-len 9)
             (dotimes (i 6) (setf (aref *bt-tmp* (+ 5 i)) (gc-read8 (+ cmd-pa 3 i))))
             (bt-write-wiimote-addr 5))
         (setf (aref *bt-tmp* 11) #x01  ; link_type = ACL
               (aref *bt-tmp* 12) #x00) ; encryption = disabled
         (bt-evt-push 13))
        ((= opcode #x0406)              ; HCI_Disconnect
         (setq *bt-connected* 0)
         (bt-reset-wm-link)
         (let ((h-lo (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 3)) (logand +bt-conn-handle+ #xFF)))
               (h-hi (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 4)) 0)))
           (declare (type u8 h-lo h-hi))
           (bt-push-cmd-status #x0406 0)
           (setf (aref *bt-tmp* 0) #x05 ; Disconnection Complete
                 (aref *bt-tmp* 1) 4
                 (aref *bt-tmp* 2) 0    ; status = OK
                 (aref *bt-tmp* 3) h-lo
                 (aref *bt-tmp* 4) h-hi
                 (aref *bt-tmp* 5) #x16) ; terminated by local host
           (bt-evt-push 6)))
        ((= opcode #x0419)              ; HCI_Remote_Name_Request
         (bt-push-cmd-status #x0419 0)
         (bt-clear-tmp)
         (setf (aref *bt-tmp* 0) #x07   ; Remote Name Request Complete
               (aref *bt-tmp* 1) 255    ; 1 status + 6 bdaddr + 248 name bytes
               (aref *bt-tmp* 2) 0)
         (if (>= cmd-len 9)
             (dotimes (i 6) (setf (aref *bt-tmp* (+ 3 i)) (gc-read8 (+ cmd-pa 3 i))))
             (bt-write-wiimote-addr 3))
         (bt-tmp-put-ascii 9 "Nintendo RVL-CNT-01")
         (bt-evt-push 257))
        ((= opcode #x0C1A)              ; HCI_Write_Scan_Enable
         (bt-push-cmd-complete #x0C1A 0)
         (let ((scan (if (>= cmd-len 4) (gc-read8 (+ cmd-pa 3)) 0)))
           (declare (type u8 scan))
           (when (and (/= (logand scan #x02) 0) (= *bt-connected* 0))
             ;; Incoming Connection Request (0x04) from paired controller
             (setf (aref *bt-tmp* 0) #x04
                   (aref *bt-tmp* 1) 10)
             (bt-write-wiimote-addr 2)
             (setf (aref *bt-tmp* 8) #x04   ; CoD = 0x002504 (peripheral gamepad)
                   (aref *bt-tmp* 9) #x25
                   (aref *bt-tmp* 10) #x00
                   (aref *bt-tmp* 11) #x01) ; link_type = ACL
             (bt-evt-push 12))))
        ((= opcode #x0409)              ; HCI_Accept_Connection_Request
         (setq *bt-connected* 1)
         (bt-push-cmd-status #x0409 0)
         (setf (aref *bt-tmp* 0) #x03   ; Connection Complete
               (aref *bt-tmp* 1) 11
               (aref *bt-tmp* 2) 0      ; status = OK
               (aref *bt-tmp* 3) (logand +bt-conn-handle+ #xFF)
               (aref *bt-tmp* 4) (logand (ash +bt-conn-handle+ -8) #xFF))
         (if (>= cmd-len 9)
             (dotimes (i 6) (setf (aref *bt-tmp* (+ 5 i)) (gc-read8 (+ cmd-pa 3 i))))
             (bt-write-wiimote-addr 5))
         (setf (aref *bt-tmp* 11) #x01  ; link_type = ACL
               (aref *bt-tmp* 12) #x00) ; encryption = disabled
         (bt-evt-push 13)
         ;; Initiate outbound L2CAP Connection Request for HID Control (PSM 0x0011)
         (bt-l2cap-send-conn-req #x0011 +bt-cid-ctrl+))
        ((= opcode #x040A)              ; HCI_Reject_Connection_Request
         (let ((reason (if (>= cmd-len 10) (gc-read8 (+ cmd-pa 9)) #x0F)))
           (declare (type u8 reason))
           (bt-push-cmd-status #x040A 0)
           (setf (aref *bt-tmp* 0) #x03 ; Connection Complete (rejected)
                 (aref *bt-tmp* 1) 11
                 (aref *bt-tmp* 2) reason
                 (aref *bt-tmp* 3) 0
                 (aref *bt-tmp* 4) 0)
           (if (>= cmd-len 9)
               (dotimes (i 6) (setf (aref *bt-tmp* (+ 5 i)) (gc-read8 (+ cmd-pa 3 i))))
               (bt-write-wiimote-addr 5))
           (setf (aref *bt-tmp* 11) #x01
                 (aref *bt-tmp* 12) #x00)
           (bt-evt-push 13)))
        ((and (>= opcode #x040B) (<= opcode #x040E)) ; Link_Key/PIN_Code Request [Negative] Reply
         (setf (aref *bt-tmp* 0) #x0E
               (aref *bt-tmp* 1) 10     ; num_cmd(1) + opcode(2) + status(1) + bdaddr(6)
               (aref *bt-tmp* 2) 1
               (aref *bt-tmp* 3) (logand opcode #xFF)
               (aref *bt-tmp* 4) (logand (ash opcode -8) #xFF)
               (aref *bt-tmp* 5) 0)     ; status = OK
         (if (>= cmd-len 9)
             (dotimes (i 6) (setf (aref *bt-tmp* (+ 6 i)) (gc-read8 (+ cmd-pa 3 i))))
             (bt-write-wiimote-addr 6))
         (bt-evt-push 12))
        ((= opcode #x0411)              ; HCI_Authentication_Requested
         (let ((h-lo (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 3)) (logand +bt-conn-handle+ #xFF)))
               (h-hi (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 4)) 0)))
           (declare (type u8 h-lo h-hi))
           (bt-push-cmd-status #x0411 0)
           (setf (aref *bt-tmp* 0) #x06 ; Authentication Complete
                 (aref *bt-tmp* 1) 3
                 (aref *bt-tmp* 2) 0
                 (aref *bt-tmp* 3) h-lo
                 (aref *bt-tmp* 4) h-hi)
           (bt-evt-push 5)))
        ((= opcode #x0413)              ; HCI_Set_Connection_Encryption
         (let ((h-lo (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 3)) (logand +bt-conn-handle+ #xFF)))
               (h-hi (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 4)) 0))
               (enc  (if (>= cmd-len 6) (gc-read8 (+ cmd-pa 5)) 0)))
           (declare (type u8 h-lo h-hi enc))
           (bt-push-cmd-status #x0413 0)
           (setf (aref *bt-tmp* 0) #x08 ; Encryption Change
                 (aref *bt-tmp* 1) 4
                 (aref *bt-tmp* 2) 0
                 (aref *bt-tmp* 3) h-lo
                 (aref *bt-tmp* 4) h-hi
                 (aref *bt-tmp* 5) enc)
           (bt-evt-push 6)))
        ((= opcode #x041F)              ; HCI_Read_Clock_Offset
         (let ((h-lo (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 3)) (logand +bt-conn-handle+ #xFF)))
               (h-hi (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 4)) 0)))
           (declare (type u8 h-lo h-hi))
           (bt-push-cmd-status #x041F 0)
           (setf (aref *bt-tmp* 0) #x1C ; Read Clock Offset Complete
                 (aref *bt-tmp* 1) 5
                 (aref *bt-tmp* 2) 0
                 (aref *bt-tmp* 3) h-lo
                 (aref *bt-tmp* 4) h-hi
                 (aref *bt-tmp* 5) 0
                 (aref *bt-tmp* 6) 0)
           (bt-evt-push 7)))
        ((or (= opcode #x0803) (= opcode #x0804)) ; HCI_Sniff_Mode / HCI_Exit_Sniff_Mode
         (let ((h-lo (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 3)) (logand +bt-conn-handle+ #xFF)))
               (h-hi (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 4)) 0))
               (mode (if (= opcode #x0803) 2 0)))
           (declare (type u8 h-lo h-hi mode))
           (bt-push-cmd-status opcode 0)
           (setf (aref *bt-tmp* 0) #x14 ; Mode Change
                 (aref *bt-tmp* 1) 6
                 (aref *bt-tmp* 2) 0
                 (aref *bt-tmp* 3) h-lo
                 (aref *bt-tmp* 4) h-hi
                 (aref *bt-tmp* 5) mode
                 (aref *bt-tmp* 6) 0
                 (aref *bt-tmp* 7) 0)
           (bt-evt-push 8)))
        ((= opcode #x080B)              ; HCI_Switch_Role
         (let ((role (if (>= cmd-len 10) (gc-read8 (+ cmd-pa 9)) 0)))
           (declare (type u8 role))
           (bt-push-cmd-status #x080B 0)
           (setf (aref *bt-tmp* 0) #x12 ; Role Change
                 (aref *bt-tmp* 1) 8
                 (aref *bt-tmp* 2) 0)
           (if (>= cmd-len 9)
               (dotimes (i 6) (setf (aref *bt-tmp* (+ 3 i)) (gc-read8 (+ cmd-pa 3 i))))
               (bt-write-wiimote-addr 3))
           (setf (aref *bt-tmp* 9) role)
           (bt-evt-push 10)))
        ((= opcode #x080D)              ; HCI_Write_Link_Policy_Settings
         (let ((h-lo (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 3)) (logand +bt-conn-handle+ #xFF)))
               (h-hi (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 4)) 0)))
           (declare (type u8 h-lo h-hi))
           (setf (aref *bt-tmp* 0) #x0E
                 (aref *bt-tmp* 1) 6
                 (aref *bt-tmp* 2) 1
                 (aref *bt-tmp* 3) #x0D
                 (aref *bt-tmp* 4) #x08
                 (aref *bt-tmp* 5) 0
                 (aref *bt-tmp* 6) h-lo
                 (aref *bt-tmp* 7) h-hi)
           (bt-evt-push 8)))
        ((= opcode #x0C14)              ; HCI_Read_Local_Name
         (bt-clear-tmp)
         (setf (aref *bt-tmp* 0) #x0E
               (aref *bt-tmp* 1) 252    ; num_cmd(1) + opcode(2) + status(1) + name(248)
               (aref *bt-tmp* 2) 1
               (aref *bt-tmp* 3) #x14
               (aref *bt-tmp* 4) #x0C
               (aref *bt-tmp* 5) 0)
         (bt-tmp-put-ascii 6 "Wii")
         (bt-evt-push 254))
        ((= opcode #x1002)              ; HCI_Read_Local_Supported_Commands
         (bt-clear-tmp)
         (setf (aref *bt-tmp* 0) #x0E
               (aref *bt-tmp* 1) 68     ; num_cmd(1) + opcode(2) + status(1) + mask(64)
               (aref *bt-tmp* 2) 1
               (aref *bt-tmp* 3) #x02
               (aref *bt-tmp* 4) #x10
               (aref *bt-tmp* 5) 0
               ;; Bitmask covering Inquiry, Create/Accept/Reject/Disconnect, Link Key/PIN,
               ;; Auth/Encrypt/Name/Features/Version/Clock Offset, Sniff/Role/Policy,
               ;; Reset/Local Name/Scan Enable, Local Info/Buffer Size/BD_ADDR
               (aref *bt-tmp* 6) #xFF
               (aref *bt-tmp* 7) #x0F
               (aref *bt-tmp* 8) #x03
               (aref *bt-tmp* 9) #xE0
               (aref *bt-tmp* 11) #x0F
               (aref *bt-tmp* 12) #xC0
               (aref *bt-tmp* 13) #x3F
               (aref *bt-tmp* 16) #x03
               (aref *bt-tmp* 20) #x3F)
         (bt-evt-push 70))
        ((= opcode #x041B)              ; HCI_Read_Remote_Supported_Features
         (let ((h-lo (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 3)) (logand +bt-conn-handle+ #xFF)))
               (h-hi (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 4)) 0)))
           (declare (type u8 h-lo h-hi))
           (bt-push-cmd-status #x041B 0)
           (setf (aref *bt-tmp* 0) #x0B
                 (aref *bt-tmp* 1) 11
                 (aref *bt-tmp* 2) 0
                 (aref *bt-tmp* 3) h-lo
                 (aref *bt-tmp* 4) h-hi
                 (aref *bt-tmp* 5) #xBC (aref *bt-tmp* 6) #x02
                 (aref *bt-tmp* 7) #x04 (aref *bt-tmp* 8) #x38
                 (aref *bt-tmp* 9) #x08 (aref *bt-tmp* 10) #x00
                 (aref *bt-tmp* 11) #x00 (aref *bt-tmp* 12) #x00)
           (bt-evt-push 13)))
        ((= opcode #x041D)              ; HCI_Read_Remote_Version_Info
         (let ((h-lo (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 3)) (logand +bt-conn-handle+ #xFF)))
               (h-hi (if (>= cmd-len 5) (gc-read8 (+ cmd-pa 4)) 0)))
           (declare (type u8 h-lo h-hi))
           (bt-push-cmd-status #x041D 0)
           (setf (aref *bt-tmp* 0) #x0C
                 (aref *bt-tmp* 1) 8
                 (aref *bt-tmp* 2) 0
                 (aref *bt-tmp* 3) h-lo
                 (aref *bt-tmp* 4) h-hi
                 (aref *bt-tmp* 5) #x02 ; LMP version
                 (aref *bt-tmp* 6) #x0F (aref *bt-tmp* 7) #x00 ; Broadcom
                 (aref *bt-tmp* 8) #x09 (aref *bt-tmp* 9) #x03) ; subver
           (bt-evt-push 10)))
        ((= opcode #x0C0D)              ; HCI_Read_Stored_Link_Key: the adapter keeps one key, the remote's
         ;; The program's stack takes a remote it finds no key for as a stranger and refuses its channels
         ;; ([DOLPHIN] USB/Bluetooth/BTEmu.cpp CommandReadStoredLinkKey)
         (let ((n (if (and (>= cmd-len 10) (= (gc-read8 (+ cmd-pa 9)) 1)) 1 0))) ; 1: all keys, not one address's
           (declare (type u8 n))
           (when (= n 1)
             (setf (aref *bt-tmp* 0) #x15 ; Return Link Keys: one address and its 16-byte key
                   (aref *bt-tmp* 1) 23
                   (aref *bt-tmp* 2) 1)
             (bt-write-wiimote-addr 3)
             (dotimes (i 16) (setf (aref *bt-tmp* (+ 9 i)) +wm-link-key+))
             (bt-evt-push 25))
           (setf (aref *bt-tmp* 0) #x0E
                 (aref *bt-tmp* 1) 8
                 (aref *bt-tmp* 2) 1
                 (aref *bt-tmp* 3) #x0D
                 (aref *bt-tmp* 4) #x0C
                 (aref *bt-tmp* 5) 0    ; status = OK
                 (aref *bt-tmp* 6) 255  ; the most keys it holds
                 (aref *bt-tmp* 7) 0
                 (aref *bt-tmp* 8) n    ; the keys read
                 (aref *bt-tmp* 9) 0)
           (bt-evt-push 10)))
        (t                              ; Generic HCI config command -> Command Complete OK
         (bt-push-cmd-complete opcode 0)))))
  nil)

;;; ---- ACL RX ring, L2CAP signaling and Wiimote HID reports ----------------------------------

(defun bt-clear-acl-tmp ()
  (dotimes (i +bt-acl-max+) (setf (aref *bt-acl-tmp* i) 0))
  nil)

(defun bt-acl-push (len)
  "push LEN bytes from *BT-ACL-TMP* into the 16-slot ACL RX ring"
  (declare (type u16 len))
  (when (and (< *bt-acl-count* +bt-acl-slots+) (<= len +bt-acl-max+))
    (let ((base (* *bt-acl-tail* +bt-acl-max+)))
      (declare (type u32 base))
      (dotimes (i len)
        (setf (aref *bt-acl-q* (+ base i)) (aref *bt-acl-tmp* i)))
      (setf (aref *bt-acl-len* *bt-acl-tail*) len)
      (setq *bt-acl-tail* (logand (+ *bt-acl-tail* 1) 15)
            *bt-acl-count* (+ *bt-acl-count* 1))))
  nil)

(defun bt-acl-pop-to-guest (out-pa out-len)
  "pop one ACL packet into guest RAM OUT-PA (clamped to OUT-LEN), returning bytes written"
  (declare (type u32 out-pa out-len))
  (if (or (= *bt-acl-count* 0) (= out-pa 0) (= out-len 0))
      0
      (let* ((slot *bt-acl-head*)
             (plen (aref *bt-acl-len* slot))
             (n (if (< out-len plen) out-len plen))
             (base (* slot +bt-acl-max+)))
        (declare (type u32 slot n base) (type u16 plen))
        (dotimes (i n)
          (gc-write8 (+ out-pa i) (aref *bt-acl-q* (+ base i))))
        (setq *bt-acl-head* (logand (+ *bt-acl-head* 1) 15)
              *bt-acl-count* (- *bt-acl-count* 1))
        n)))

(defun bt-acl-send-l2cap (cid payload-len)
  "wrap PAYLOAD-LEN bytes at *BT-ACL-TMP*[8..] in HCI ACL + L2CAP headers for CID and enqueue"
  (declare (type u16 cid) (type u32 payload-len))
  (let ((acl-len (+ 4 payload-len))
        (total (+ 8 payload-len)))
    (declare (type u32 acl-len total))
    (when (<= total +bt-acl-max+)
      (setf (aref *bt-acl-tmp* 0) (logand +bt-conn-handle+ #xFF)
            (aref *bt-acl-tmp* 1) (logior #x20 (logand (ash +bt-conn-handle+ -8) #x0F))
            (aref *bt-acl-tmp* 2) (logand acl-len #xFF)
            (aref *bt-acl-tmp* 3) (logand (ash acl-len -8) #xFF)
            (aref *bt-acl-tmp* 4) (logand payload-len #xFF)
            (aref *bt-acl-tmp* 5) (logand (ash payload-len -8) #xFF)
            (aref *bt-acl-tmp* 6) (logand cid #xFF)
            (aref *bt-acl-tmp* 7) (logand (ash cid -8) #xFF))
      (bt-acl-push (logand total #xFFFF))))
  nil)

(defun bt-l2cap-send-conn-req (psm scid)
  "send an outbound L2CAP Connection Request (0x02) for PSM and local SCID on CID 0x0001"
  (declare (type u16 psm scid))
  (setq *bt-cfg-sent* (logand *bt-cfg-sent* (if (= scid +bt-cid-intr+) 1 2))) ; a new channel, not configured yet
  (setq *bt-l2cap-ident* (if (= *bt-l2cap-ident* 255) 1 (+ *bt-l2cap-ident* 1)))
  (setf (aref *bt-acl-tmp* 8) #x02
        (aref *bt-acl-tmp* 9) *bt-l2cap-ident*
        (aref *bt-acl-tmp* 10) 4
        (aref *bt-acl-tmp* 11) 0
        (aref *bt-acl-tmp* 12) (logand psm #xFF)
        (aref *bt-acl-tmp* 13) (logand (ash psm -8) #xFF)
        (aref *bt-acl-tmp* 14) (logand scid #xFF)
        (aref *bt-acl-tmp* 15) (logand (ash scid -8) #xFF))
  (bt-acl-send-l2cap #x0001 8)
  nil)

(defun bt-l2cap-send-cfg-req (dcid cid)
  "send an outbound L2CAP Configuration Request (0x04) with MTU=185 to host DCID for our channel CID, once a channel: a
   second one takes the host's end of an open channel back into configuration, where what the host writes waits for ever"
  (declare (type u16 dcid cid))
  (let ((bit (if (= cid +bt-cid-intr+) 2 1)))
    (declare (type u8 bit))
    (when (/= (logand *bt-cfg-sent* bit) 0) (return-from bt-l2cap-send-cfg-req nil))
    (setq *bt-cfg-sent* (logior *bt-cfg-sent* bit)))
  (setq *bt-l2cap-ident* (if (= *bt-l2cap-ident* 255) 1 (+ *bt-l2cap-ident* 1)))
  (setf (aref *bt-acl-tmp* 8) #x04
        (aref *bt-acl-tmp* 9) *bt-l2cap-ident*
        (aref *bt-acl-tmp* 10) 8
        (aref *bt-acl-tmp* 11) 0
        (aref *bt-acl-tmp* 12) (logand dcid #xFF)
        (aref *bt-acl-tmp* 13) (logand (ash dcid -8) #xFF)
        (aref *bt-acl-tmp* 14) 0
        (aref *bt-acl-tmp* 15) 0
        (aref *bt-acl-tmp* 16) #x01
        (aref *bt-acl-tmp* 17) #x02
        (aref *bt-acl-tmp* 18) #xB9
        (aref *bt-acl-tmp* 19) #x00)
  (bt-acl-send-l2cap #x0001 12)
  nil)

(defun bt-sample-wm-buttons ()
  "sample shared GC/Wii host pad 0 and map to 16-bit big-endian Wiimote core buttons"
  (let ((s (host-hid-sample 0)))
    (declare (type u64 s))
    (if (not (logbitp 32 s))
        0
        (let ((g (hid-pad-buttons gc-pad s 0))
              (w 0))
          (declare (type u32 g) (type u16 w))
          (when (logbitp 0 g) (setq w (logior w #x0100)))   ; D-Pad Left
          (when (logbitp 1 g) (setq w (logior w #x0200)))   ; D-Pad Right
          (when (logbitp 2 g) (setq w (logior w #x0400)))   ; D-Pad Down
          (when (logbitp 3 g) (setq w (logior w #x0800)))   ; D-Pad Up
          (when (logbitp 12 g) (setq w (logior w #x1000)))  ; Start -> Plus
          (when (logbitp 11 g) (setq w (logior w #x0001)))  ; Y -> Two
          (when (logbitp 10 g) (setq w (logior w #x0002)))  ; X -> One
          (when (logbitp 9 g) (setq w (logior w #x0004)))   ; B -> B
          (when (logbitp 8 g) (setq w (logior w #x0008)))   ; A -> A
          (when (logbitp 6 g) (setq w (logior w #x0010)))   ; L -> Minus
          (when (logbitp 4 g) (setq w (logior w #x0080)))   ; Z -> Home
          w))))

(defun bt-wm-intr-cid ()
  "host destination CID for Wiimote HID input/status/ack reports"
  (if (/= *bt-intr-scid* 0) *bt-intr-scid* *bt-ctrl-scid*))

(defun bt-send-ack (rpt-id err)
  "enqueue Wiimote 0x22 Acknowledge Output Report"
  (declare (type u8 rpt-id err))
  (let ((cid (bt-wm-intr-cid)))
    (declare (type u16 cid))
    (when (/= cid 0)
      (setf (aref *bt-acl-tmp* 8) #xA1
            (aref *bt-acl-tmp* 9) #x22
            (aref *bt-acl-tmp* 10) (logand (ash *wm-buttons* -8) #xFF)
            (aref *bt-acl-tmp* 11) (logand *wm-buttons* #xFF)
            (aref *bt-acl-tmp* 12) rpt-id
            (aref *bt-acl-tmp* 13) err)
      (bt-acl-send-l2cap cid 6)))
  nil)

(defun bt-send-status ()
  "enqueue Wiimote 0x20 Status Information Report (LEDs, speaker, ext flag, battery 0xC8)"
  (let ((cid (bt-wm-intr-cid)))
    (declare (type u16 cid))
    (when (/= cid 0)
      (setf (aref *bt-acl-tmp* 8) #xA1
            (aref *bt-acl-tmp* 9) #x20
            (aref *bt-acl-tmp* 10) (logand (ash *wm-buttons* -8) #xFF)
            (aref *bt-acl-tmp* 11) (logand *wm-buttons* #xFF)
            (aref *bt-acl-tmp* 12) (logior (logand *wm-leds* #xF0)
                                           (if (/= *wm-spk-en* 0) #x04 0)
                                           (if (/= *wm-ext-type* 0) #x02 0))
            (aref *bt-acl-tmp* 13) 0
            (aref *bt-acl-tmp* 14) 0
            (aref *bt-acl-tmp* 15) #xC8)
      (bt-acl-send-l2cap cid 8)))
  nil)

(defun ios-bt-set-extension (ext-type)
  "attach/detach Wiimote extension (0=none, 1=Nunchuk, 2=Classic Controller, 3=MotionPlus, 4=Balance Board) and emit 0x20 status report"
  (declare (type u8 ext-type))
  (setq *wm-ext-type* ext-type
        *wm-ext-init* 0
        *wm-mp-active* 0)
  (bt-send-status)
  (ios-bt-notify-acl)
  nil)

(defun ios-bt-set-nunchuk (sx sy cz)
  "set virtual Nunchuk analog stick (SX, SY) and active-low buttons (CZ: bit0=Z, bit1=C)"
  (declare (type u8 sx sy cz))
  (setq *wm-ext-sx* sx
        *wm-ext-sy* sy
        *wm-ext-cz* (logand cz #x03))
  nil)

(defun bt-write-nunchuk-ext (off)
  "write 6-byte unencrypted Nunchuk payload into *BT-ACL-TMP* at OFF"
  (declare (type u32 off))
  (setf (aref *bt-acl-tmp* (+ off 0)) *wm-ext-sx*
        (aref *bt-acl-tmp* (+ off 1)) *wm-ext-sy*
        (aref *bt-acl-tmp* (+ off 2)) #x80
        (aref *bt-acl-tmp* (+ off 3)) #x80
        (aref *bt-acl-tmp* (+ off 4)) #xB3
        (aref *bt-acl-tmp* (+ off 5)) (logand *wm-ext-cz* #x03))
  nil)

(defun bt-nunchuk-reg-read (roff)
  "read one byte from Nunchuk register offset ROFF (0x00..0xFF)"
  (declare (type u8 roff))
  (cond
    ((= roff #xFA) #x00) ((= roff #xFB) #x00)
    ((= roff #xFC) #xA4) ((= roff #xFD) #x20)
    ((= roff #xFE) #x00) ((= roff #xFF) #x00)
    ;; Calibration block 0x20..0x2F: 0G=(80,80,80,00) 1G=(B3,B3,B3,00) stick=(E0,20,80,E0,20,80)
    ((= roff #x20) #x80) ((= roff #x21) #x80) ((= roff #x22) #x80) ((= roff #x23) #x00)
    ((= roff #x24) #xB3) ((= roff #x25) #xB3) ((= roff #x26) #xB3) ((= roff #x27) #x00)
    ((= roff #x28) #xE0) ((= roff #x29) #x20) ((= roff #x2A) #x80)
    ((= roff #x2B) #xE0) ((= roff #x2C) #x20) ((= roff #x2D) #x80)
    ((= roff #x2E) #xEE) ((= roff #x2F) #x43)
    (t 0)))

(defun ios-bt-set-classic (lx ly rx ry lt rt btns)
  "set virtual Classic Controller sticks (LX/LY 6-bit, RX/RY 5-bit), triggers (LT/RT 5-bit), and active-low BTNS"
  (declare (type u8 lx ly rx ry lt rt) (type u16 btns))
  (setq *wm-cc-lx* (logand lx #x3F)
        *wm-cc-ly* (logand ly #x3F)
        *wm-cc-rx* (logand rx #x1F)
        *wm-cc-ry* (logand ry #x1F)
        *wm-cc-lt* (logand lt #x1F)
        *wm-cc-rt* (logand rt #x1F)
        *wm-cc-btns* btns)
  nil)

(defun bt-write-classic-ext (off)
  "write 6-byte unencrypted Classic Controller payload into *BT-ACL-TMP* at OFF"
  (declare (type u32 off))
  (setf (aref *bt-acl-tmp* (+ off 0))
        (logior (logand *wm-cc-lx* #x3F)
                (ash (logand (ash *wm-cc-rx* -3) #x03) 6))
        (aref *bt-acl-tmp* (+ off 1))
        (logior (logand *wm-cc-ly* #x3F)
                (ash (logand (ash *wm-cc-rx* -1) #x03) 6))
        (aref *bt-acl-tmp* (+ off 2))
        (logior (logand *wm-cc-ry* #x1F)
                (ash (logand (ash *wm-cc-lt* -3) #x03) 5)
                (ash (logand *wm-cc-rx* 1) 7))
        (aref *bt-acl-tmp* (+ off 3))
        (logior (logand *wm-cc-rt* #x1F)
                (ash (logand *wm-cc-lt* #x07) 5))
        (aref *bt-acl-tmp* (+ off 4)) (logand *wm-cc-btns* #xFF)
        (aref *bt-acl-tmp* (+ off 5)) (logand (ash *wm-cc-btns* -8) #xFF))
  nil)

(defun bt-classic-reg-read (roff)
  "read one byte from Classic Controller / Classic Controller Pro register offset ROFF (0x00..0xFF)"
  (declare (type u8 roff))
  (cond
    ((= roff #xFA) (if (= *wm-ext-type* 6) #x01 #x00))
    ((= roff #xFB) #x00)
    ((= roff #xFC) #xA4) ((= roff #xFD) #x20)
    ((= roff #xFE) #x01) ((= roff #xFF) #x01)
    ;; Calibration block 0x20..0x2F: LX/LY (FC,04,80), RX/RY (F8,08,80), pad (00,00), sum=0x600 -> 55/AA
    ((= roff #x20) #xFC) ((= roff #x21) #x04) ((= roff #x22) #x80)
    ((= roff #x23) #xFC) ((= roff #x24) #x04) ((= roff #x25) #x80)
    ((= roff #x26) #xF8) ((= roff #x27) #x08) ((= roff #x28) #x80)
    ((= roff #x29) #xF8) ((= roff #x2A) #x08) ((= roff #x2B) #x80)
    ((= roff #x2C) #x00) ((= roff #x2D) #x00)
    ((= roff #x2E) #x55) ((= roff #x2F) #xAA)
    (t 0)))

(defun ios-bt-set-motionplus (yaw roll pitch)
  "set virtual MotionPlus 14-bit gyro speeds (YAW, ROLL, PITCH)"
  (declare (type u16 yaw roll pitch))
  (setq *wm-mp-yaw* (logand yaw #x3FFF)
        *wm-mp-roll* (logand roll #x3FFF)
        *wm-mp-pitch* (logand pitch #x3FFF))
  nil)

(defun bt-write-motionplus-ext (off)
  "write 6-byte MotionPlus gyro payload into *BT-ACL-TMP* at OFF (slow-mode bits set; UNVERIFIED live)"
  (declare (type u32 off))
  (setf (aref *bt-acl-tmp* (+ off 0)) (logand *wm-mp-yaw* #xFF)
        (aref *bt-acl-tmp* (+ off 1)) (logand *wm-mp-roll* #xFF)
        (aref *bt-acl-tmp* (+ off 2)) (logand *wm-mp-pitch* #xFF)
        (aref *bt-acl-tmp* (+ off 3)) (logior (ash (logand (ash *wm-mp-yaw* -8) #x3F) 2) #x03)
        (aref *bt-acl-tmp* (+ off 4)) (logior (ash (logand (ash *wm-mp-roll* -8) #x3F) 2) #x02)
        (aref *bt-acl-tmp* (+ off 5)) (logior (ash (logand (ash *wm-mp-pitch* -8) #x3F) 2) #x02))
  nil)

(defun bt-motionplus-reg-read (roff active)
  "read one byte from MotionPlus register offset ROFF (0x00..0xFF); ACTIVE=0 unactivated (A6), ACTIVE=1 activated (A4)"
  (declare (type u8 roff active))
  (cond
    ((= roff #xFA) #x00) ((= roff #xFB) #x00)
    ((= roff #xFC) (if (= active 1) #xA4 #xA6))
    ((= roff #xFD) #x20)
    ((= roff #xFE) (if (= active 1) #x04 #x00))
    ((= roff #xFF) #x05)
    (t 0)))

(defun ios-bt-set-balance-board (tr br tl bl)
  "set virtual Balance Board 16-bit sensor values (TR, BR, TL, BL)"
  (declare (type u16 tr br tl bl))
  (setq *wm-bb-tr* tr
        *wm-bb-br* br
        *wm-bb-tl* tl
        *wm-bb-bl* bl)
  nil)

(defun bt-write-balance-board-ext (off avail)
  "write up to AVAIL (max 8) big-endian Balance Board sensor bytes (TR, BR, TL, BL) into *BT-ACL-TMP* at OFF (UNVERIFIED live)"
  (declare (type u32 off avail))
  (let ((n (if (> avail 8) 8 avail)))
    (declare (type u32 n))
    (when (>= n 1) (setf (aref *bt-acl-tmp* (+ off 0)) (logand (ash *wm-bb-tr* -8) #xFF)))
    (when (>= n 2) (setf (aref *bt-acl-tmp* (+ off 1)) (logand *wm-bb-tr* #xFF)))
    (when (>= n 3) (setf (aref *bt-acl-tmp* (+ off 2)) (logand (ash *wm-bb-br* -8) #xFF)))
    (when (>= n 4) (setf (aref *bt-acl-tmp* (+ off 3)) (logand *wm-bb-br* #xFF)))
    (when (>= n 5) (setf (aref *bt-acl-tmp* (+ off 4)) (logand (ash *wm-bb-tl* -8) #xFF)))
    (when (>= n 6) (setf (aref *bt-acl-tmp* (+ off 5)) (logand *wm-bb-tl* #xFF)))
    (when (>= n 7) (setf (aref *bt-acl-tmp* (+ off 6)) (logand (ash *wm-bb-bl* -8) #xFF)))
    (when (>= n 8) (setf (aref *bt-acl-tmp* (+ off 7)) (logand *wm-bb-bl* #xFF))))
  nil)

(defun bt-balance-board-reg-read (roff)
  "read one byte from Balance Board register offset ROFF (0x00..0xFF; synthetic calibration, UNVERIFIED live)"
  (declare (type u8 roff))
  (cond
    ((= roff #xFA) #x00) ((= roff #xFB) #x00)
    ((= roff #xFC) #xA4) ((= roff #xFD) #x20)
    ((= roff #xFE) #x04) ((= roff #xFF) #x02)
    ;; Calibration block 0x24..0x3B: 0kg=0x0800, 17kg=0x1800, 34kg=0x2800 (TR/BR/TL/BL BE u16)
    ((and (>= roff #x24) (<= roff #x3B))
     (let ((rel (- roff #x24)))
       (declare (type u8 rel))
       (if (/= (logand rel 1) 0)
           0
           (cond ((< rel 8) #x08)
                 ((< rel 16) #x18)
                 (t #x28)))))
    (t 0)))

(defun ios-bt-set-guitar (sx sy whammy btns)
  "set virtual Guitar Hero 3 Guitar stick (SX/SY 6-bit), whammy bar (5-bit), and active-low BTNS (16-bit)"
  (declare (type u8 sx sy whammy) (type u16 btns))
  (setq *wm-gt-sx* (logand sx #x3F)
        *wm-gt-sy* (logand sy #x3F)
        *wm-gt-whammy* (logand whammy #x1F)
        *wm-gt-btns* (logand btns #xFFFF))
  nil)

(defun bt-write-guitar-ext (off)
  "write 6-byte unencrypted Guitar Hero 3 Guitar payload into *BT-ACL-TMP* at OFF (UNVERIFIED live)"
  (declare (type u32 off))
  (setf (aref *bt-acl-tmp* (+ off 0)) (logior #xC0 (logand *wm-gt-sx* #x3F))
        (aref *bt-acl-tmp* (+ off 1)) (logior #xC0 (logand *wm-gt-sy* #x3F))
        (aref *bt-acl-tmp* (+ off 2)) #x00
        (aref *bt-acl-tmp* (+ off 3)) (logior #xE0 (logand *wm-gt-whammy* #x1F))
        (aref *bt-acl-tmp* (+ off 4)) (logand (ash *wm-gt-btns* -8) #xFF)
        (aref *bt-acl-tmp* (+ off 5)) (logand *wm-gt-btns* #xFF))
  nil)

(defun bt-guitar-reg-read (roff)
  "read one byte from Guitar Hero 3 Guitar register offset ROFF (0x00..0xFF; UNVERIFIED live)"
  (declare (type u8 roff))
  (cond
    ((= roff #xFA) #x00) ((= roff #xFB) #x00)
    ((= roff #xFC) #xA4) ((= roff #xFD) #x20)
    ((= roff #xFE) #x01) ((= roff #xFF) #x03)
    (t 0)))

(defun bt-push-input-report-raw (buttons)
  "enqueue a Wiimote HID input report for the active *WM-MODE* with core BUTTONS"
  (declare (type u16 buttons))
  (let* ((cid (bt-wm-intr-cid))
         (btns (logior buttons (bt-sample-wm-buttons)))
         (mode *wm-mode*)
         (plen 4))
    (declare (type u16 cid btns) (type u8 mode) (type u32 plen))
    (setq *wm-buttons* btns)
    (when (/= cid 0)
      (bt-clear-acl-tmp)
      (setf (aref *bt-acl-tmp* 8) #xA1
            (aref *bt-acl-tmp* 9) mode
            (aref *bt-acl-tmp* 10) (logand (ash btns -8) #xFF)
            (aref *bt-acl-tmp* 11) (logand btns #xFF))
      (cond
        ((= mode #x30) (setq plen 4))
        ((= mode #x31)
         (setf (aref *bt-acl-tmp* 12) #x80 (aref *bt-acl-tmp* 13) #x80 (aref *bt-acl-tmp* 14) #x9A)
         (setq plen 7))
        ((= mode #x32)
         (cond ((= *wm-ext-type* 1) (bt-write-nunchuk-ext 12))
               ((= *wm-ext-type* 2) (bt-write-classic-ext 12))
               ((and (= *wm-ext-type* 3) (= *wm-mp-active* 1))
                (bt-write-motionplus-ext 12))
               ((= *wm-ext-type* 4) (bt-write-balance-board-ext 12 8))
               ((= *wm-ext-type* 5) (bt-write-guitar-ext 12))
               ((= *wm-ext-type* 6) (bt-write-classic-ext 12)))
         (setq plen 12))
        ((= mode #x33)
         (setf (aref *bt-acl-tmp* 12) #x80 (aref *bt-acl-tmp* 13) #x80 (aref *bt-acl-tmp* 14) #x9A)
         (dotimes (i 12) (setf (aref *bt-acl-tmp* (+ 15 i)) #xFF))
         (setq plen 19))
        ((= mode #x34) (setq plen 23))
        ((= mode #x35)
         (setf (aref *bt-acl-tmp* 12) #x80 (aref *bt-acl-tmp* 13) #x80 (aref *bt-acl-tmp* 14) #x9A)
         (cond ((= *wm-ext-type* 1) (bt-write-nunchuk-ext 15))
               ((= *wm-ext-type* 2) (bt-write-classic-ext 15))
               ((and (= *wm-ext-type* 3) (= *wm-mp-active* 1))
                (bt-write-motionplus-ext 15))
               ((= *wm-ext-type* 4) (bt-write-balance-board-ext 15 8))
               ((= *wm-ext-type* 5) (bt-write-guitar-ext 15))
               ((= *wm-ext-type* 6) (bt-write-classic-ext 15)))
         (setq plen 23))
        ((= mode #x36)
         (dotimes (i 10) (setf (aref *bt-acl-tmp* (+ 12 i)) #xFF))
         (setq plen 23))
        ((= mode #x37)
         (setf (aref *bt-acl-tmp* 12) #x80 (aref *bt-acl-tmp* 13) #x80 (aref *bt-acl-tmp* 14) #x9A)
         (dotimes (i 10) (setf (aref *bt-acl-tmp* (+ 15 i)) #xFF))
         (cond ((= *wm-ext-type* 1) (bt-write-nunchuk-ext 25))
               ((= *wm-ext-type* 2) (bt-write-classic-ext 25))
               ((and (= *wm-ext-type* 3) (= *wm-mp-active* 1))
                (bt-write-motionplus-ext 25))
               ((= *wm-ext-type* 4) (bt-write-balance-board-ext 25 6))
               ((= *wm-ext-type* 5) (bt-write-guitar-ext 25))
               ((= *wm-ext-type* 6) (bt-write-classic-ext 25)))
         (setq plen 23))
        (t (setq plen 4)))
      (bt-acl-send-l2cap cid plen)))
  nil)

(defun ios-bt-push-input-report (buttons)
  "push a Wiimote HID input report and wake any pending BLKMSG IN request"
  (declare (type u16 buttons))
  (bt-push-input-report-raw buttons)
  (ios-bt-notify-acl)
  nil)

(defun bt-handle-wm-read (flags addr size)
  "serve Wiimote 0x17 Read Memory / Registers in 16-byte 0x21 Read Data chunks"
  (declare (type u8 flags) (type u32 addr size))
  (let ((cid (bt-wm-intr-cid))
        (is-reg (if (/= (logand flags #x04) 0) 1 0))
        (cur addr)
        (rem size))
    (declare (type u16 cid) (type u8 is-reg) (type u32 cur rem))
    (when (and (/= cid 0) (> rem 0))
      (if (or (and (= is-reg 1) (>= addr #xA40000) (< addr #xA50000) (= *wm-ext-type* 0))
              (and (= is-reg 1) (>= addr #xA60000) (< addr #xA60100)
                   (not (and (= *wm-ext-type* 3) (= *wm-mp-active* 0)))))
          ;; Unattached extension or inactive/absent MotionPlus registers: return 0xFF with error 7
          (let ((chunk (if (> rem 16) 16 rem)))
            (declare (type u32 chunk))
            (bt-clear-acl-tmp)
            (setf (aref *bt-acl-tmp* 8) #xA1
                  (aref *bt-acl-tmp* 9) #x21
                  (aref *bt-acl-tmp* 10) (logand (ash *wm-buttons* -8) #xFF)
                  (aref *bt-acl-tmp* 11) (logand *wm-buttons* #xFF)
                  (aref *bt-acl-tmp* 12) (logior (ash (- chunk 1) 4) 7)
                  (aref *bt-acl-tmp* 13) (logand (ash cur -8) #xFF)
                  (aref *bt-acl-tmp* 14) (logand cur #xFF))
            (dotimes (i chunk)
              (setf (aref *bt-acl-tmp* (+ 15 i)) #xFF))
            (bt-acl-send-l2cap cid 23))
          ;; EEPROM or speaker/IR/extension registers: chunked 16-byte 0x21 replies
          (dotimes (iter 16)
            (declare (ignore iter))
            (when (and (> rem 0) (< *bt-acl-count* +bt-acl-slots+))
              (let ((chunk (if (> rem 16) 16 rem)))
                (declare (type u32 chunk))
                (bt-clear-acl-tmp)
                (setf (aref *bt-acl-tmp* 8) #xA1
                      (aref *bt-acl-tmp* 9) #x21
                      (aref *bt-acl-tmp* 10) (logand (ash *wm-buttons* -8) #xFF)
                      (aref *bt-acl-tmp* 11) (logand *wm-buttons* #xFF)
                      (aref *bt-acl-tmp* 12) (logand (ash (- chunk 1) 4) #xF0)
                      (aref *bt-acl-tmp* 13) (logand (ash cur -8) #xFF)
                      (aref *bt-acl-tmp* 14) (logand cur #xFF))
                (dotimes (i chunk)
                  (let ((off (+ cur i)))
                    (declare (type u32 off))
                    (setf (aref *bt-acl-tmp* (+ 15 i))
                          (cond
                            ((and (= is-reg 0) (< off +wm-eeprom-size+))
                             (aref *wm-eeprom* off))
                            ((and (= is-reg 1) (>= off #xA20000) (< off #xA2000A))
                             (aref *wm-spk-regs* (- off #xA20000)))
                            ((and (= is-reg 1) (>= off #xB00000) (< off #xB00040))
                             (aref *wm-ir-regs* (- off #xB00000)))
                            ((and (= is-reg 1) (>= off #xA40000) (< off #xA50000)
                                  (= *wm-ext-type* 1))
                             (bt-nunchuk-reg-read (logand off #xFF)))
                            ((and (= is-reg 1) (>= off #xA40000) (< off #xA50000)
                                  (or (= *wm-ext-type* 2) (= *wm-ext-type* 6)))
                             (bt-classic-reg-read (logand off #xFF)))
                            ((and (= is-reg 1) (>= off #xA60000) (< off #xA60100)
                                  (= *wm-ext-type* 3) (= *wm-mp-active* 0))
                             (bt-motionplus-reg-read (logand off #xFF) 0))
                            ((and (= is-reg 1) (>= off #xA40000) (< off #xA40100)
                                  (= *wm-ext-type* 3) (= *wm-mp-active* 1))
                             (bt-motionplus-reg-read (logand off #xFF) 1))
                            ((and (= is-reg 1) (>= off #xA40000) (< off #xA40100)
                                  (= *wm-ext-type* 4))
                             (bt-balance-board-reg-read (logand off #xFF)))
                            ((and (= is-reg 1) (>= off #xA40000) (< off #xA50000)
                                  (= *wm-ext-type* 5))
                             (bt-guitar-reg-read (logand off #xFF)))
                            (t 0)))))
                (bt-acl-send-l2cap cid 23)
                (setq cur (+ cur chunk)
                      rem (- rem chunk))))))))
  nil)

(defun bt-handle-wm-hid (pay-pa pay-len)
  "process a Wiimote HID output report at PAY-PA (header 0x52 or 0xA2)"
  (declare (type u32 pay-pa pay-len))
  (when (>= pay-len 2)
    (let ((hdr (gc-read8 pay-pa))
          (rpt (gc-read8 (+ pay-pa 1))))
      (declare (type u8 hdr rpt))
      (when (or (= hdr #x52) (= hdr #xA2))
        (let ((b2 (if (>= pay-len 3) (gc-read8 (+ pay-pa 2)) 0)))
          (declare (type u8 b2))
          (setq *wm-rumble* (logand b2 1))
          (cond
            ((= rpt #x10) nil)          ; Rumble only
            ((= rpt #x11)               ; Player LEDs
             (setq *wm-leds* (logand b2 #xF0))
             (bt-send-ack #x11 0))
            ((= rpt #x12)               ; Data Reporting Mode
             (when (>= pay-len 4)
               (setq *wm-cont* (if (/= (logand b2 #x04) 0) 1 0)
                     *wm-mode* (gc-read8 (+ pay-pa 3))))
             (bt-send-ack #x12 0)
             (bt-push-input-report-raw *wm-buttons*))
            ((or (= rpt #x13) (= rpt #x1A)) ; IR Camera Enable 1/2
             (setq *wm-ir-en* (if (/= (logand b2 #x04) 0) 1 0))
             (bt-send-ack rpt 0))
            ((or (= rpt #x14) (= rpt #x19)) ; Speaker Enable / Mute
             (if (= rpt #x14)
                 (setq *wm-spk-en* (if (/= (logand b2 #x04) 0) 1 0))
                 (setq *wm-spk-mute* (if (/= (logand b2 #x04) 0) 1 0)))
             (bt-send-ack rpt 0))
            ((= rpt #x18)               ; Speaker Data
             (setq *wm-spk-bytes*
                   (logand (+ *wm-spk-bytes* (logand (ash b2 -3) #x1F)) #xFFFFFFFF)))
            ((= rpt #x15)               ; Status Information Request
             (bt-send-status))
            ((= rpt #x16)               ; Write Memory / Registers
             (when (>= pay-len 7)
               (let ((addr (logior (ash (gc-read8 (+ pay-pa 3)) 16)
                                   (ash (gc-read8 (+ pay-pa 4)) 8)
                                   (gc-read8 (+ pay-pa 5))))
                     (sz (gc-read8 (+ pay-pa 6))))
                 (declare (type u32 addr) (type u8 sz))
                 (let ((n (if (> sz 16) 16 sz)))
                   (declare (type u32 n))
                   (if (= (logand b2 #x04) 0)
                       (dotimes (i n)
                         (when (and (< (+ addr i) +wm-eeprom-size+)
                                    (< (+ 7 i) pay-len))
                           (setf (aref *wm-eeprom* (+ addr i))
                                 (gc-read8 (+ pay-pa 7 i)))))
                       (dotimes (i n)
                         (when (< (+ 7 i) pay-len)
                           (let ((off (+ addr i))
                                 (val (gc-read8 (+ pay-pa 7 i))))
                             (declare (type u32 off) (type u8 val))
                             (cond
                               ((and (>= off #xA40000) (< off #xA50000))
                                (let ((roff (logand off #xFF)))
                                  (declare (type u8 roff))
                                  (when (and (= roff #xF0) (= val #x55))
                                    (setq *wm-ext-init* (logior *wm-ext-init* 1))
                                    (when (= *wm-ext-type* 3)
                                      (setq *wm-mp-active* 0)))
                                  (when (and (= roff #xFB) (= val #x00))
                                    (setq *wm-ext-init* (logior *wm-ext-init* 2)))))
                               ((and (>= off #xA60000) (< off #xA60100))
                                (when (and (= (logand off #xFF) #xFE)
                                           (= *wm-ext-type* 3)
                                           (or (= val #x04) (= val #x05) (= val #x07)))
                                  (setq *wm-mp-active* 1)))
                               ((and (>= off #xA20000) (< off #xA2000A))
                                (setf (aref *wm-spk-regs* (- off #xA20000)) val))
                               ((and (>= off #xB00000) (< off #xB00040))
                                (setf (aref *wm-ir-regs* (- off #xB00000)) val))
                               (t nil)))))))))
             (bt-send-ack #x16 0))
            ((= rpt #x17)               ; Read Memory / Registers
             (when (>= pay-len 8)
               (let ((addr (logior (ash (gc-read8 (+ pay-pa 3)) 16)
                                   (ash (gc-read8 (+ pay-pa 4)) 8)
                                   (gc-read8 (+ pay-pa 5))))
                     (sz (logior (ash (gc-read8 (+ pay-pa 6)) 8)
                                 (gc-read8 (+ pay-pa 7)))))
                 (declare (type u32 addr sz))
                 (bt-handle-wm-read b2 addr sz))))
            (t nil))
          ;; HID SET_REPORT (0x52) on control channel requires a 1-byte HANDSHAKE_SUCCESSFUL (0x00)
          (when (and (= hdr #x52) (/= *bt-ctrl-scid* 0))
            (setf (aref *bt-acl-tmp* 8) #x00)
            (bt-acl-send-l2cap *bt-ctrl-scid* 1))))))
  nil)

(defun bt-handle-l2cap-sig (pay-pa pay-len)
  "process an L2CAP signaling command on CID 0x0001 at PAY-PA"
  (declare (type u32 pay-pa pay-len))
  (when (>= pay-len 4)
    (let ((code (gc-read8 pay-pa))
          (ident (gc-read8 (+ pay-pa 1))))
      (declare (type u8 code ident))
      (cond
        ((= code #x02)                  ; Connection Request
         (when (>= pay-len 8)
           (let* ((psm (logior (gc-read8 (+ pay-pa 4)) (ash (gc-read8 (+ pay-pa 5)) 8)))
                  (scid (logior (gc-read8 (+ pay-pa 6)) (ash (gc-read8 (+ pay-pa 7)) 8)))
                  (dcid 0)
                  (res 2))
             (declare (type u16 psm scid dcid res))
             (cond
               ((= psm #x0011) (setq dcid +bt-cid-ctrl+ *bt-ctrl-scid* scid res 0 *bt-cfg-sent* (logand *bt-cfg-sent* 2)))
               ((= psm #x0013) (setq dcid +bt-cid-intr+ *bt-intr-scid* scid res 0 *bt-cfg-sent* (logand *bt-cfg-sent* 1)))
               (t nil))
             (setf (aref *bt-acl-tmp* 8) #x03
                   (aref *bt-acl-tmp* 9) ident
                   (aref *bt-acl-tmp* 10) 8
                   (aref *bt-acl-tmp* 11) 0
                   (aref *bt-acl-tmp* 12) (logand dcid #xFF)
                   (aref *bt-acl-tmp* 13) (logand (ash dcid -8) #xFF)
                   (aref *bt-acl-tmp* 14) (logand scid #xFF)
                   (aref *bt-acl-tmp* 15) (logand (ash scid -8) #xFF)
                   (aref *bt-acl-tmp* 16) (logand res #xFF)
                   (aref *bt-acl-tmp* 17) (logand (ash res -8) #xFF)
                   (aref *bt-acl-tmp* 18) 0
                   (aref *bt-acl-tmp* 19) 0)
             (bt-acl-send-l2cap #x0001 12))))
        ((= code #x03)                  ; Connection Response (from host)
         (when (>= pay-len 12)
           (let ((dcid (logior (gc-read8 (+ pay-pa 4)) (ash (gc-read8 (+ pay-pa 5)) 8)))
                 (scid (logior (gc-read8 (+ pay-pa 6)) (ash (gc-read8 (+ pay-pa 7)) 8)))
                 (res  (logior (gc-read8 (+ pay-pa 8)) (ash (gc-read8 (+ pay-pa 9)) 8))))
             (declare (type u16 dcid scid res))
             (when (= res 0)
               (cond
                 ((= scid +bt-cid-ctrl+)
                  (setq *bt-ctrl-scid* dcid)
                  (bt-l2cap-send-cfg-req dcid scid)
                  (bt-l2cap-send-conn-req #x0013 +bt-cid-intr+))
                 ((= scid +bt-cid-intr+)
                  (setq *bt-intr-scid* dcid)
                  (bt-l2cap-send-cfg-req dcid scid))
                 (t nil))))))
        ((= code #x04)                  ; Configuration Request
         (when (>= pay-len 8)
           (let* ((dcid (logior (gc-read8 (+ pay-pa 4)) (ash (gc-read8 (+ pay-pa 5)) 8)))
                  (scid (cond ((= dcid +bt-cid-ctrl+) *bt-ctrl-scid*)
                              ((= dcid +bt-cid-intr+) *bt-intr-scid*)
                              (t dcid))))
             (declare (type u16 dcid scid))
             ;; 1. Configuration Response (success)
             (setf (aref *bt-acl-tmp* 8) #x05
                   (aref *bt-acl-tmp* 9) ident
                   (aref *bt-acl-tmp* 10) 6
                   (aref *bt-acl-tmp* 11) 0
                   (aref *bt-acl-tmp* 12) (logand scid #xFF)
                   (aref *bt-acl-tmp* 13) (logand (ash scid -8) #xFF)
                   (aref *bt-acl-tmp* 14) 0
                   (aref *bt-acl-tmp* 15) 0
                   (aref *bt-acl-tmp* 16) 0
                   (aref *bt-acl-tmp* 17) 0)
             (bt-acl-send-l2cap #x0001 10)
             ;; 2. Our own Configuration Request to host (MTU = 185), where the host opened the channel
             (bt-l2cap-send-cfg-req scid dcid))))
        ((= code #x05)                  ; Configuration Response
         (when (>= pay-len 6)
           (let ((scid (logior (gc-read8 (+ pay-pa 4)) (ash (gc-read8 (+ pay-pa 5)) 8))))
             (declare (type u16 scid))
             (when (= scid +bt-cid-intr+)
               (bt-send-status)))))
        ((= code #x08)                  ; Echo Request -> Echo Response (0x09)
         (let* ((echo-len (logior (gc-read8 (+ pay-pa 2)) (ash (gc-read8 (+ pay-pa 3)) 8)))
                (avail (- pay-len 4))
                (n (if (< echo-len avail) echo-len avail))
                (max-n (- +bt-acl-max+ 12)))
           (declare (type u32 echo-len avail n max-n))
           (when (> n max-n) (setq n max-n))
           (setf (aref *bt-acl-tmp* 8) #x09
                 (aref *bt-acl-tmp* 9) ident
                 (aref *bt-acl-tmp* 10) (logand n #xFF)
                 (aref *bt-acl-tmp* 11) (logand (ash n -8) #xFF))
           (dotimes (i n)
             (setf (aref *bt-acl-tmp* (+ 12 i)) (gc-read8 (+ pay-pa 4 i))))
           (bt-acl-send-l2cap #x0001 (+ 4 n))))
        ((= code #x06)                  ; Disconnection Request
         (when (>= pay-len 8)
           (let ((dcid (logior (gc-read8 (+ pay-pa 4)) (ash (gc-read8 (+ pay-pa 5)) 8)))
                 (scid (logior (gc-read8 (+ pay-pa 6)) (ash (gc-read8 (+ pay-pa 7)) 8))))
             (declare (type u16 dcid scid))
             (when (= dcid +bt-cid-ctrl+) (setq *bt-ctrl-scid* 0 *bt-cfg-sent* (logand *bt-cfg-sent* 2)))
             (when (= dcid +bt-cid-intr+) (setq *bt-intr-scid* 0 *bt-cfg-sent* (logand *bt-cfg-sent* 1)))
             (setf (aref *bt-acl-tmp* 8) #x07
                   (aref *bt-acl-tmp* 9) ident
                   (aref *bt-acl-tmp* 10) 4
                   (aref *bt-acl-tmp* 11) 0
                   (aref *bt-acl-tmp* 12) (logand dcid #xFF)
                   (aref *bt-acl-tmp* 13) (logand (ash dcid -8) #xFF)
                   (aref *bt-acl-tmp* 14) (logand scid #xFF)
                   (aref *bt-acl-tmp* 15) (logand (ash scid -8) #xFF))
             (bt-acl-send-l2cap #x0001 8))))
        ((= code #x0A)                  ; Information Request
         (when (>= pay-len 6)
           (let ((info-type (logior (gc-read8 (+ pay-pa 4)) (ash (gc-read8 (+ pay-pa 5)) 8))))
             (declare (type u16 info-type))
             (if (= info-type #x0002)
                 (progn
                   (setf (aref *bt-acl-tmp* 8) #x0B
                         (aref *bt-acl-tmp* 9) ident
                         (aref *bt-acl-tmp* 10) 8
                         (aref *bt-acl-tmp* 11) 0
                         (aref *bt-acl-tmp* 12) #x02
                         (aref *bt-acl-tmp* 13) #x00
                         (aref *bt-acl-tmp* 14) 0
                         (aref *bt-acl-tmp* 15) 0
                         (aref *bt-acl-tmp* 16) 0
                         (aref *bt-acl-tmp* 17) 0
                         (aref *bt-acl-tmp* 18) 0
                         (aref *bt-acl-tmp* 19) 0)
                   (bt-acl-send-l2cap #x0001 12))
                 (progn
                   (setf (aref *bt-acl-tmp* 8) #x0B
                         (aref *bt-acl-tmp* 9) ident
                         (aref *bt-acl-tmp* 10) 4
                         (aref *bt-acl-tmp* 11) 0
                         (aref *bt-acl-tmp* 12) (logand info-type #xFF)
                         (aref *bt-acl-tmp* 13) (logand (ash info-type -8) #xFF)
                         (aref *bt-acl-tmp* 14) 1
                         (aref *bt-acl-tmp* 15) 0)
                   (bt-acl-send-l2cap #x0001 8))))))
        (t nil))))
  nil)

(defun bt-handle-acl-out (data-pa data-len)
  "parse an outbound HCI ACL + L2CAP packet from guest RAM DATA-PA and return ACL TX credit"
  (declare (type u32 data-pa data-len))
  (when (and (/= data-pa 0) (>= data-len 8))
    (let* ((handle (logand (logior (gc-read8 data-pa) (ash (gc-read8 (+ data-pa 1)) 8)) #x0FFF))
           (l2cap-len (logior (gc-read8 (+ data-pa 4)) (ash (gc-read8 (+ data-pa 5)) 8)))
           (dcid (logior (gc-read8 (+ data-pa 6)) (ash (gc-read8 (+ data-pa 7)) 8)))
           (avail (- data-len 8))
           (pay-len (if (< avail l2cap-len) avail l2cap-len)))
      (declare (type u32 l2cap-len avail pay-len) (type u16 handle dcid))
      (cond
        ((= dcid #x0001) (bt-handle-l2cap-sig (+ data-pa 8) pay-len))
        ((or (= dcid +bt-cid-ctrl+) (= dcid +bt-cid-intr+))
         (bt-handle-wm-hid (+ data-pa 8) pay-len))
        (t nil))
      ;; HCI Number_Of_Completed_Packets (0x13) to replenish host ACL TX credit window
      (setf (aref *bt-tmp* 0) #x13
            (aref *bt-tmp* 1) 5
            (aref *bt-tmp* 2) 1
            (aref *bt-tmp* 3) (logand handle #xFF)
            (aref *bt-tmp* 4) (logand (ash handle -8) #xFF)
            (aref *bt-tmp* 5) 1
            (aref *bt-tmp* 6) 0)
      (bt-evt-push 7)))
  nil)

(defun ios-bt-ioctlv (req-pa ioctl in-cnt out-cnt vec-pa)
  "handle USBV0 IOS_Ioctlv on /dev/usb/oh1/57e/305 (0=CTRLMSG, 1=BLKMSG, 2=INTRMSG)"
  (declare (type u32 req-pa ioctl in-cnt out-cnt vec-pa))
  (if (or (= vec-pa 0) (> in-cnt 32) (> out-cnt 32))
      +ios-einval+
      (cond
        ((= ioctl 0)                    ; USBV0_IOCTL_CTRLMSG -> HCI command
         (let* ((total (+ in-cnt out-cnt))
                (idx (if (>= total 7) 6 0)))
           (declare (type u32 total idx))
           (if (= total 0)
               +ios-einval+
               (let ((cmd-pa (ipc-vec-ptr vec-pa idx))
                     (cmd-len (ipc-vec-len vec-pa idx)))
                 (declare (type u32 cmd-pa cmd-len))
                 (if (or (= cmd-pa 0) (< cmd-len 3))
                     +ios-einval+
                     (progn
                       (bt-handle-hci-cmd cmd-pa cmd-len)
                       cmd-len))))))
        ((= ioctl 1)                    ; USBV0_IOCTL_BLKMSG (EP 0x02 OUT / 0x82 IN)
         (if (< (+ in-cnt out-cnt) 3)
             +ios-einval+
             (let ((ep-pa (ipc-vec-ptr vec-pa 0))
                   (ep-len (ipc-vec-len vec-pa 0))
                   (data-pa (ipc-vec-ptr vec-pa 2))
                   (data-len (ipc-vec-len vec-pa 2)))
               (declare (type u32 ep-pa ep-len data-pa data-len))
               (if (or (= ep-pa 0) (= ep-len 0) (= data-pa 0))
                   +ios-einval+
                   (let ((ep (gc-read8 ep-pa)))
                     (declare (type u8 ep))
                     (cond
                       ((= ep #x82)
                        (if (> *bt-acl-count* 0)
                            (bt-acl-pop-to-guest data-pa data-len)
                            (progn
                              (when (< *bt-acl-pend-count* +bt-pend-slots+)
                                (let ((slot *bt-acl-pend-tail*))
                                  (declare (type u32 slot))
                                  (setf (aref *bt-acl-pend-req* slot) req-pa
                                        (aref *bt-acl-pend-cmd* slot) (gc-read32 req-pa)
                                        (aref *bt-acl-pend-pa* slot) data-pa
                                        (aref *bt-acl-pend-max* slot) data-len)
                                  (setq *bt-acl-pend-tail* (logand (+ slot 1) 7)
                                        *bt-acl-pend-count* (+ *bt-acl-pend-count* 1))))
                              +ipc-pending+)))
                       ((= ep #x02)
                        (bt-handle-acl-out data-pa data-len)
                        data-len)
                       (t data-len)))))))
        ((= ioctl 2)                    ; USBV0_IOCTL_INTRMSG (EP 0x81 HCI events)
         (if (< (+ in-cnt out-cnt) 3)
             +ios-einval+
             (let ((out-pa (ipc-vec-ptr vec-pa 2))
                   (out-len (ipc-vec-len vec-pa 2)))
               (declare (type u32 out-pa out-len))
               (if (or (= out-pa 0) (= out-len 0))
                   +ios-einval+
                   (if (> *bt-evt-count* 0)
                       (bt-evt-pop-to-guest out-pa out-len)
                       (progn
                         (when (< *bt-intr-pend-count* +bt-pend-slots+)
                           (let ((slot *bt-intr-pend-tail*))
                             (declare (type u32 slot))
                             (setf (aref *bt-intr-pend-req* slot) req-pa
                                   (aref *bt-intr-pend-cmd* slot) (gc-read32 req-pa)
                                   (aref *bt-intr-pend-pa* slot) out-pa
                                   (aref *bt-intr-pend-len* slot) out-len)
                             (setq *bt-intr-pend-tail* (logand (+ slot 1) 7)
                                   *bt-intr-pend-count* (+ *bt-intr-pend-count* 1))))
                         +ipc-pending+))))))
        (t +ios-einval+))))

(defun ios-bt-has-ready-intr ()
  "1 if a deferred INTRMSG can now be completed from the HCI event ring, else 0"
  (if (and (> *bt-intr-pend-count* 0) (> *bt-evt-count* 0)) 1 0))

(defun ios-bt-complete-intr-req ()
  "pop one HCI event into the oldest pending INTRMSG buffer, write its 3-word reply, and return its REQ-PA"
  (let* ((slot *bt-intr-pend-head*)
         (req-pa (aref *bt-intr-pend-req* slot))
         (cmd (aref *bt-intr-pend-cmd* slot))
         (out-pa (aref *bt-intr-pend-pa* slot))
         (out-len (aref *bt-intr-pend-len* slot))
         (n (bt-evt-pop-to-guest out-pa out-len)))
    (declare (type u32 slot req-pa cmd out-pa out-len n))
    (setq *bt-intr-pend-head* (logand (+ slot 1) 7)
          *bt-intr-pend-count* (- *bt-intr-pend-count* 1))
    (ipc-write-reply req-pa cmd n)
    req-pa))

(defun ios-bt-has-ready-acl ()
  "1 if a deferred BLKMSG IN can now be completed from the ACL RX ring, else 0"
  (if (and (> *bt-acl-pend-count* 0) (> *bt-acl-count* 0)) 1 0))

(defun ios-bt-complete-acl-req ()
  "pop one ACL packet into the oldest pending BLKMSG IN buffer, write its 3-word reply, and return its REQ-PA"
  (let* ((slot *bt-acl-pend-head*)
         (req-pa (aref *bt-acl-pend-req* slot))
         (cmd (aref *bt-acl-pend-cmd* slot))
         (data-pa (aref *bt-acl-pend-pa* slot))
         (data-max (aref *bt-acl-pend-max* slot))
         (n (bt-acl-pop-to-guest data-pa data-max)))
    (declare (type u32 slot req-pa cmd data-pa data-max n))
    (setq *bt-acl-pend-head* (logand (+ slot 1) 7)
          *bt-acl-pend-count* (- *bt-acl-pend-count* 1))
    (ipc-write-reply req-pa cmd n)
    req-pa))
