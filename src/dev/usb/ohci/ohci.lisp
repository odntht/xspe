;;;; ohci.lisp - an OpenHCI USB host controller: its registers, root hub, frames, lists and done queue, with no device on its ports.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [OHCI] OpenHCI 1.0a, the sections named below. [PCSX2]
;;;; pcsx2/USB/qemu-usb/usb-ohci.cpp (QEMU's OHCI: read, not copied) where the
;;;; specification leaves a value to the implementation, and named where this
;;;; description reads the specification another way.
;;;;
;;;; The controller derives from the baseline device (src/dev/dev): its
;;;; registers are the baseline's register file at their offsets of [OHCI]
;;;; table 7-1, a write gives the byte lanes it touches, the interrupt is the
;;;; baseline's line 0. The registers past HcRhPortStatus[NDP] are the
;;;; baseline's plain ones.
;;;;
;;;; - The registers (7.1-7.3). HcRevision (00h) reads 10h. HcControl (04h)
;;;;   keeps bits 0-10. HcCommandStatus (08h): a 1 written sets HCR, CLF, BLF
;;;;   or OCR; SOC reads 0. HcInterruptStatus (0Ch): a 1 written clears its
;;;;   bit. HcInterruptEnable and HcInterruptDisable (10h, 14h): a 1 written
;;;;   sets or clears the enable, both read the enables. HcHCCA (18h), its 8
;;;;   low bits 0. HcControlHeadED, HcControlCurrentED, HcBulkHeadED,
;;;;   HcBulkCurrentED (20h-2Ch), their 4 low bits 0. HcFmInterval (34h: FI,
;;;;   FSMPS, FIT), HcPeriodicStart (40h, 14 bits), HcLSThreshold (44h, 12
;;;;   bits). HcPeriodCurrentED (1Ch), HcDoneHead (30h), HcFmRemaining (38h)
;;;;   and HcFmNumber (3Ch) are the controller's: a write changes nothing.
;;;; - The resets. A hardware reset (OHCI-RESET) leaves USBRESET, every
;;;;   register at its reset value and the root hub reset. HCR, the software
;;;;   reset (7.1.3), is done in the write that asks for it and reads 0 after
;;;;   it: USBSUSPEND, the registers at their reset values but HcControl's IR
;;;;   and RWC (7.1.2) and the root hub's. FSMPS, "TBD" at reset in 7.3.1, is
;;;;   0. MIE is clear after either: both 7.1.5's and 7.1.6's tables give 0b
;;;;   ([PCSX2] sets it, reading 7.1.6's "this field is set after a hardware
;;;;   or software reset" as the enable; *(unverified)* which a controller
;;;;   does).
;;;; - The states (6.2). A write of HcControl that enters USBOPERATIONAL
;;;;   loads FrameRemaining with FrameInterval, increments FrameNumber, puts
;;;;   the done queue's counter at 7 and starts the Control Bulk Service Ratio
;;;;   over; one that enters USBRESET resets the root hub (5.1.2.1). Frames
;;;;   run in USBOPERATIONAL only; in another state FrameRemaining holds
;;;;   *(this description's reading: the specification does not say)*. The
;;;;   controller never changes the state itself: nothing on its ports
;;;;   signals a resume.
;;;; - Frames (6.3, 7.3). FrameRemaining counts down a bit time (12 MHz) at a
;;;;   time from FrameInterval to 0, so a frame is FrameInterval + 1 bit
;;;;   times. At each frame boundary, in this order: when the done queue's
;;;;   counter is 0 and WritebackDoneHead clear, HcDoneHead goes to
;;;;   HccaDoneHead (HCCA + 84h; bit 0 set when an enabled interrupt is
;;;;   pending, 4.4.2.3), HcDoneHead is 0, WritebackDoneHead is set and the
;;;;   counter is 7 again, else a counter neither 7 nor 0 counts down
;;;;   (6.4.5.1); FrameRemainingToggle takes FrameIntervalToggle; FrameNumber
;;;;   is incremented and written to HccaFrameNumber (HCCA + 80h, the pad at
;;;;   82h 0); StartOfFrame is set, and FrameNumberOverflow when FrameNumber's
;;;;   bit 15 changed since the last such write (6.5.6); then the frame's
;;;;   lists.
;;;; - Lists (6.4). The time a transaction takes on the bus is the USB
;;;;   specification's and is not described: a frame's whole service happens
;;;;   at its start, each section of 6.4.1's figure 6-3 with the time it
;;;;   asks for. So HcPeriodicStart, FSLargestDataPacket and HcLSThreshold
;;;;   are kept and decide nothing, and no SchedulingOverrun comes. First the
;;;;   control and bulk lists until neither holds work: an ED at a time from
;;;;   the list's CurrentED register, which then takes its NextED; at a
;;;;   list's end (CurrentED 0) its Filled bit set starts it again from its
;;;;   HeadED with the bit cleared, clear ends it for the frame; an ED with a
;;;;   TD to serve sets the bit (6.4.2.2, 6.4.3). CBSR + 1 control EDs that
;;;;   got a transaction go before one bulk ED, a count kept across frames,
;;;;   and a list with nothing to serve gives its turn to the other
;;;;   (6.4.1.1.2). Then, with PLE, the periodic list of
;;;;   HccaInterruptTable[FrameNumber mod 32], each ED once; an isochronous
;;;;   ED met with IE clear ends it (6.4.2.1); HcPeriodCurrentED is where it
;;;;   ended. A frame's service visits +OHCI-FRAME-VISITS+ EDs at most:
;;;;   without a transaction's time, a list that loops or keeps work that
;;;;   never retires would not end; the frame's service stops there, refused
;;;;   once by name.
;;;; - An ED (4.2) skipped (K) or halted (H), or with HeadP at TailP, holds
;;;;   no work. Serving one is one transaction of its first TD (6.4.1.2).
;;;; - A general TD (4.3.1): no device answers the transaction, a
;;;;   transmission error (4.3.1.3.6.1). ConditionCode becomes
;;;;   DEVICENOTRESPONDING and ErrorCount is incremented; the third error in
;;;;   a row retires the TD and halts the ED. ErrorCount is then 3: table
;;;;   4-2's "for each transmission error, this value is incremented"
;;;;   *(unverified against a controller; [PCSX2] retires at the first error
;;;;   and leaves ErrorCount)*. A TD whose PID is neither the ED's nor a
;;;;   SETUP, OUT or IN of its own (DP 11b, reserved) is refused: left on its
;;;;   queue, its ED taken as one with no TD, said once.
;;;; - An isochronous TD (4.3.2): R is FrameNumber - StartingFrame in 16
;;;;   bits, signed. R below 0: nothing. R above FrameCount: the TD is
;;;;   retired with DATAOVERRUN, the ED not halted, and the ED's next TD is
;;;;   looked at (4.3.2.3.5.3). Else the frame's packet goes out: Offset[R]
;;;;   becomes its PacketStatusWord, size 0, DEVICENOTRESPONDING for an IN,
;;;;   NOERROR for an OUT, whose loss nothing reports (4.3.2.3.5.1); at
;;;;   FrameCount the TD is retired with NOERROR. The direction is the ED's:
;;;;   one that names none (D 00b or 11b) is refused, said once.
;;;; - Retiring a TD (6.4.4.6): the ED's HeadP takes its NextTD, its NextTD
;;;;   takes HcDoneHead, HcDoneHead takes the TD; its DelayInterrupt below
;;;;   the done queue's counter loads the counter, an error loads 0. A
;;;;   general TD's toggleCarry is its last data toggle: the TD's own when
;;;;   its T field's high bit is set, else the carry as it was (4.3.1.3.4).
;;;; - The root hub (7.4): NDP ports (OHCI-SET-PORTS), none with a device.
;;;;   HcRhDescriptorA resets to NoPowerSwitching and NDP, HcRhDescriptorB
;;;;   to 0 (implementation-specific: [PCSX2]'s values); PSM, NPS, OCPM,
;;;;   NOCP and POTPGT can be written, and DeviceRemovable and
;;;;   PortPowerControlMask. With NoPowerSwitching PortPowerStatus reads 1
;;;;   and the power commands do nothing; without it SetGlobalPower and
;;;;   ClearGlobalPower (HcRhStatus) switch the ports that
;;;;   PowerSwitchingMode and PortPowerControlMask leave to them, and
;;;;   SetPortPower and ClearPortPower the others (7.4.4). SetPortEnable,
;;;;   SetPortSuspend and SetPortReset on a port with no device set
;;;;   ConnectStatusChange; a 1 written to a change bit clears it.
;;;;   SetRemoteWakeupEnable and ClearRemoteWakeupEnable set and clear
;;;;   DeviceRemoteWakeupEnable (both written: clear). A change of
;;;;   HcRhStatus or of a port sets RootHubStatusChange (6.5.7).
;;;; - The interrupt (6.5): the line is up while MIE is set, an enabled bit
;;;;   of HcInterruptStatus is set and InterruptRouting is clear: there is no
;;;;   SMI pin, so with it set no interrupt comes, and OwnershipChange stays 0
;;;;   (7.1.4) whatever OCR asks.
;;;; - Memory. The machine gives the controller the memory it masters
;;;;   (OHCI-SET-MEMORY). An access outside it is a system error: the frame's
;;;;   service ends, UnrecoverableError is set and no frame runs until a reset
;;;;   (7.1.4: "HC should not proceed with any processing").
;;;; Not described yet: devices on the ports, so no transfer moves data and
;;;; no port is ever connected, enabled, suspended or in reset; overcurrent
;;;; (OCI, OCIC and the ports' POCI and OCIC read 0); ResumeDetected.
;;;;
;;;; The machine maps the registers (OHCI-READ, OHCI-WRITE at a word's byte
;;;; offset), moves the controller's time in bit times (OHCI-ADVANCE,
;;;; OHCI-TO-EVENT: the bit times to the next frame boundary) and routes its
;;;; line (OHCI-LINE).

(in-package :dev.usb.ohci)

(defconstant +ohci-never+ +usb-hc-never+)
(defconstant +ohci-frame-visits+ +usb-hc-visits+)

;; the registers' byte offsets ([OHCI] table 7-1)
(defconstant +r-revision+ #x00)
(defconstant +r-control+ #x04)
(defconstant +r-status+ #x08)
(defconstant +r-istat+ #x0C)
(defconstant +r-ienable+ #x10)
(defconstant +r-idisable+ #x14)
(defconstant +r-hcca+ #x18)
(defconstant +r-per-cur+ #x1C)
(defconstant +r-ctrl-head+ #x20)
(defconstant +r-ctrl-cur+ #x24)
(defconstant +r-bulk-head+ #x28)
(defconstant +r-bulk-cur+ #x2C)
(defconstant +r-done+ #x30)
(defconstant +r-fmi+ #x34)
(defconstant +r-fmr+ #x38)
(defconstant +r-fmn+ #x3C)
(defconstant +r-pstart+ #x40)
(defconstant +r-lst+ #x44)
(defconstant +r-rha+ #x48)
(defconstant +r-rhb+ #x4C)
(defconstant +r-rhs+ #x50)
(defconstant +r-port+ #x54)
;; HcControl's functional states (HCFS, bits 6-7)
(defconstant +hcfs-reset+ 0)
(defconstant +hcfs-operational+ 2)
(defconstant +hcfs-suspend+ 3)
;; HcInterruptStatus and HcInterruptEnable
(defconstant +i-wdh+ #x2)
(defconstant +i-sf+ #x4)
(defconstant +i-ue+ #x10)
(defconstant +i-fno+ #x20)
(defconstant +i-rhsc+ #x40)
(defconstant +i-events+ #x4000007F)      ; SO, WDH, SF, RD, UE, FNO, RHSC, OC
;; HcRhDescriptorA: PowerSwitchingMode, NoPowerSwitching, and what the driver may write (PSM, NPS, OCPM, NOCP, POTPGT)
(defconstant +rha-psm+ #x100)
(defconstant +rha-nps+ #x200)
(defconstant +rha-writable+ #xFF001B00)
;; HcRhPortStatus
(defconstant +p-ccs+ #x01)
(defconstant +p-pes+ #x02)
(defconstant +p-pss+ #x04)
(defconstant +p-prs+ #x10)
(defconstant +p-pps+ #x100)
(defconstant +p-csc+ #x10000)
(defconstant +p-prsc+ #x100000)
(defconstant +p-changes+ #x1F0000)       ; CSC, PESC, PSSC, OCIC, PRSC
;; condition codes ([OHCI] table 4-7)
(defconstant +cc-stall+ 4)
(defconstant +cc-not-responding+ 5)
(defconstant +cc-data-overrun+ 8)

(defstruct (ohci (:include usb-hc) (:conc-name ohci-))
  (ports 1 :type u32)                     ; NDP, the root hub's downstream ports
  (power-good 0 :type u32)                ; POTPGT, the time a port needs after its power is on, in 2 ms
  (done-count 7 :type u32)                ; the done queue's interrupt counter
  (ratio 1 :type u32)                     ; control EDs still to get a transaction before a bulk ED
  (fno 0 :type u32)                       ; 1: FrameNumber's bit 15 changed since HccaFrameNumber was written
  (kbd-port 15 :type u32)                 ; root-hub port carrying a USB HID boot keyboard (15: none)
  (kbd (make-usb-hid-kbd) :type usb-hid-kbd)
  (dev-port 15 :type u32)                 ; the port with a device that the machine describes (15: none)
  (device (make-usb-dev) :type usb-dev)
  (waiting 0 :type u32))                  ; the lists' Filled bits where a device had nothing yet, for the next frame

(defmacro ohci-r (o off) `(dev-reg ,o ,off))

(defun ohci-hcfs (o) (declare (type ohci o)) (ldb (byte 2 6) (ohci-r o +r-control+)))

(defun ohci-running-p (o)
  "frames run: USBOPERATIONAL, and no system error"
  (declare (type ohci o))
  (and (= (ohci-hcfs o) +hcfs-operational+) (= (ohci-fault o) 0)))

(defun ohci-set-ports (o n)
  "N downstream ports on the root hub, 1 to 15 ([OHCI] 7.4.1's NDP); the next OHCI-RESET shows them"
  (declare (type ohci o) (type u32 n))
  (setf (ohci-ports o) n)
  nil)

(defun ohci-set-power-good (o n)
  "the root hub's ports need N x 2 ms after their power is on ([OHCI] 7.4.1's POTPGT, which each controller has its own of);
   the next OHCI-RESET shows it"
  (declare (type ohci o) (type u32 n))
  (setf (ohci-power-good o) n)
  nil)

(defun ohci-attach-hid-kbd (o port)
  "attach a USB 1.1 HID Boot Keyboard to root-hub PORT (0..NDP-1, or 15 to detach); effective on next OHCI-RESET"
  (declare (type ohci o) (type u32 port))
  (setf (ohci-kbd-port o) port)
  nil)

(defun ohci-attach-dev (o port)
  "the machine's own device (OHCI-DEVICE, src/dev/usb/core/usbdev.lisp) on PORT, or 15 for none; there from the next OHCI-RESET
   on, as a part that is built in: a driver may ask the devices only once, when it first looks at the ports"
  (declare (type ohci o) (type u32 port))
  (setf (ohci-dev-port o) port)
  nil)

;;; ---- memory, as the controller masters it: little-endian words ------------------------------

(defun ohci-set-memory (o flat mask limit)
  "the controller's memory: bus address A below LIMIT is the flat address FLAT + (A & MASK)"
  (declare (type ohci o) (type u32 flat mask) (type u64 limit))
  (usb-hc-set-memory o flat mask limit))

(defun ohci-set-wide-memory (o bus-base limit)
  "the controller's memory in the wide space: bus address A in [BUS-BASE, BUS-BASE + LIMIT) -> A - BUS-BASE"
  (declare (type ohci o) (type u64 bus-base limit))
  (usb-hc-set-wide-memory o bus-base limit))

(defmacro rd32 (o a) `(usb-hc-rd32 ,o ,a))
(defmacro wr32 (o a v) `(usb-hc-wr32 ,o ,a ,v))
(defmacro rd8 (o a) `(usb-hc-rd8 ,o ,a))
(defmacro wr8 (o a v) `(usb-hc-wr8 ,o ,a ,v))

;;; ---- the interrupt ----------------------------------------------------------------------------

(defun irq-update (o)
  "the line: MIE, an enabled event pending, and InterruptRouting clear ([OHCI] 6.5)"
  (declare (type ohci o))
  (setf (dev-irq o)
        (if (and (logbitp 31 (ohci-r o +r-ienable+))
                 (not (logbitp 8 (ohci-r o +r-control+)))
                 (/= (logand (ohci-r o +r-istat+) (ohci-r o +r-ienable+) +i-events+) 0))
            1 0))
  nil)

(defun set-istat (o bits)
  (declare (type ohci o) (type u32 bits))
  (dev-set-bits o +r-istat+ bits)
  (irq-update o))

(defun ohci-line (o)
  "the interrupt line: 1 while it is up"
  (declare (type ohci o))
  (usb-hc-line o))

;;; ---- the resets -----------------------------------------------------------------------------

(defun hub-reset (o)
  "the root hub at its reset values: NoPowerSwitching with NDP ports, plus any attached device"
  (declare (type ohci o))
  (setf (ohci-r o +r-rha+) (logior +rha-nps+ (ohci-ports o) (ash (ohci-power-good o) 24)) (ohci-r o +r-rhb+) 0 (ohci-r o +r-rhs+) 0)
  (dotimes (i 15) (setf (ohci-r o (+ +r-port+ (* 4 i))) 0))
  (when (< (ohci-kbd-port o) (ohci-ports o))
    (usb-hid-kbd-reset (ohci-kbd o))
    (setf (ohci-r o (+ +r-port+ (* 4 (ohci-kbd-port o)))) (logior +p-ccs+ +p-csc+)))
  (when (< (ohci-dev-port o) (ohci-ports o))
    (usb-dev-reset (ohci-device o))
    (setf (ohci-r o (+ +r-port+ (* 4 (ohci-dev-port o)))) (logior +p-ccs+ +p-csc+)))
  nil)

(defun soft-reset (o)
  "HCR ([OHCI] 7.1.3): USBSUSPEND, the registers at their reset values but HcControl's IR and RWC and the root hub's"
  (declare (type ohci o))
  (setf (ohci-r o +r-control+) (logior (logand (ohci-r o +r-control+) #x300) (ash +hcfs-suspend+ 6))
        (ohci-r o +r-status+) 0 (ohci-r o +r-istat+) 0 (ohci-r o +r-ienable+) 0 (ohci-r o +r-hcca+) 0
        (ohci-r o +r-per-cur+) 0 (ohci-r o +r-ctrl-head+) 0 (ohci-r o +r-ctrl-cur+) 0
        (ohci-r o +r-bulk-head+) 0 (ohci-r o +r-bulk-cur+) 0 (ohci-r o +r-done+) 0
        (ohci-r o +r-fmi+) #x2EDF (ohci-r o +r-fmr+) 0 (ohci-r o +r-fmn+) 0
        (ohci-r o +r-pstart+) 0 (ohci-r o +r-lst+) #x628
        (ohci-frame-left o) 0 (ohci-done-count o) 7 (ohci-fno o) 0 (ohci-fault o) 0)
  (irq-update o))

(defun ohci-reset (o)
  "a hardware reset: USBRESET, every register at its reset value, the root hub reset"
  (declare (type ohci o))
  (dev-reset o)
  (soft-reset o)
  (setf (ohci-r o +r-revision+) #x10 (ohci-r o +r-control+) 0 (ohci-ratio o) 1 (ohci-visits o) 0)
  (hub-reset o))

;;; ---- the root hub ---------------------------------------------------------------------------

(defun port-index (o off)
  "the port whose HcRhPortStatus is at byte offset OFF, or 15 when OFF is none's"
  (declare (type ohci o) (type u32 off))
  (usb-port-index off +r-port+ (ohci-ports o) 4 15))

(defun port-global-p (o i)
  "port I's power follows the global commands: PowerSwitchingMode 0, or its PortPowerControlMask bit clear"
  (declare (type ohci o) (type u32 i))
  (or (= (logand (ohci-r o +r-rha+) +rha-psm+) 0) (not (logbitp (+ 17 i) (ohci-r o +r-rhb+)))))

(defun global-power (o on)
  "SetGlobalPower (ON 1) or ClearGlobalPower (0) -> 1 when a port's power changed"
  (declare (type ohci o) (type u32 on))
  (let ((changed 0))
    (declare (type u32 changed))
    (when (= (logand (ohci-r o +r-rha+) +rha-nps+) 0)
      (dotimes (i (ohci-ports o))
        (when (port-global-p o i)
          (let* ((old (ohci-r o (+ +r-port+ (* 4 i))))
                 (p (if (= on 1) (logior old +p-pps+) (logand old (lognot +p-pps+)))))
            (declare (type u32 old p))
            (unless (= p old)
              (setf (ohci-r o (+ +r-port+ (* 4 i))) p)
              (setq changed 1))))))
    changed))

(defun rhs-write (o v)
  "HcRhStatus's commands ([OHCI] 7.4.3), the bits written as 1 in V"
  (declare (type ohci o) (type u32 v))
  (let* ((old (ohci-r o +r-rhs+)) (s old) (changed 0))
    (declare (type u32 old s changed))
    (when (logbitp 15 v) (setq s (logior s #x8000)))                      ; SetRemoteWakeupEnable
    (when (logbitp 31 v) (setq s (logand s (lognot #x8000))))             ; ClearRemoteWakeupEnable
    (setf (ohci-r o +r-rhs+) s)
    (unless (= s old) (setq changed 1))
    (when (logbitp 0 v) (setq changed (logior changed (global-power o 0))))   ; ClearGlobalPower
    (when (logbitp 16 v) (setq changed (logior changed (global-power o 1))))  ; SetGlobalPower
    (unless (= changed 0) (set-istat o +i-rhsc+)))
  nil)

(defun port-write (o i v)
  "HcRhPortStatus[I]'s commands ([OHCI] 7.4.4), the bits written as 1 in V"
  (declare (type ohci o) (type u32 i v))
  (let* ((off (+ +r-port+ (* 4 i))) (old (ohci-r o off)) (p (logand old (lognot (logand v +p-changes+)))))
    (declare (type u32 off old p))
    (if (or (= i (ohci-kbd-port o)) (= i (ohci-dev-port o)))
        (progn
          (when (logbitp 0 v) (setq p (logand p (lognot +p-pes+))))        ; ClearPortEnable
          (when (logbitp 1 v) (setq p (logior p +p-pes+)))                 ; SetPortEnable
          (when (logbitp 2 v) (setq p (logior p +p-pss+)))                 ; SetPortSuspend
          (when (logbitp 3 v) (setq p (logand p (lognot +p-pss+))))        ; ClearSuspendStatus
          (when (logbitp 4 v)                                              ; SetPortReset
            (if (= i (ohci-kbd-port o)) (usb-hid-kbd-reset (ohci-kbd o)) (usb-dev-reset (ohci-device o)))
            (setq p (logior (logand p (lognot +p-prs+)) +p-ccs+ +p-pes+ +p-prsc+)))
          (setq p (logior p +p-ccs+)))
        ;; SetPortEnable, SetPortSuspend, SetPortReset: nothing is connected
        (unless (= (logand v #x16) 0) (setq p (logior p +p-csc+))))
    (when (and (= (logand (ohci-r o +r-rha+) +rha-nps+) 0) (not (port-global-p o i)))
      (when (logbitp 8 v) (setq p (logior p +p-pps+)))                    ; SetPortPower
      (when (logbitp 9 v) (setq p (logand p (lognot +p-pps+)))))          ; ClearPortPower
    (setf (ohci-r o off) p)
    (unless (= p old) (set-istat o +i-rhsc+)))
  nil)

;;; ---- the registers ----------------------------------------------------------------------------

(defun frame-number-step (o)
  "FrameNumber incremented; a change of its bit 15 is kept for the next HccaFrameNumber ([OHCI] 6.5.6)"
  (declare (type ohci o))
  (let* ((was (ohci-r o +r-fmn+)) (now (logand (+ was 1) #xFFFF)))
    (declare (type u32 was now))
    (setf (ohci-r o +r-fmn+) now)
    (unless (= (logand (logxor was now) #x8000) 0) (setf (ohci-fno o) 1)))
  nil)

(defun control-write (o v)
  "HcControl written ([OHCI] 7.1.2, 6.2): entering USBOPERATIONAL starts the frames, entering USBRESET resets the
   root hub"
  (declare (type ohci o) (type u32 v))
  (let ((was (ohci-hcfs o)))
    (declare (type u32 was))
    (setf (ohci-r o +r-control+) (logand v #x7FF))
    (unless (= (ohci-hcfs o) was)
      (cond ((= (ohci-hcfs o) +hcfs-operational+)
             (setf (ohci-frame-left o) (+ (logand (ohci-r o +r-fmi+) #x3FFF) 1) (ohci-done-count o) 7
                   (ohci-ratio o) (+ (logand v 3) 1))
             (frame-number-step o))
            ((= (ohci-hcfs o) +hcfs-reset+) (hub-reset o)))))
  (irq-update o))

(defun ohci-read (o off)
  "the register word at byte offset OFF"
  (declare (type ohci o) (type u32 off))
  (cond ((= off +r-idisable+) (ohci-r o +r-ienable+))
        ((= off +r-fmr+)
         (logior (ohci-r o +r-fmr+) (if (= (ohci-frame-left o) 0) 0 (wrap 32 (- (ohci-frame-left o) 1)))))
        ((and (< (port-index o off) 15) (/= (logand (ohci-r o +r-rha+) +rha-nps+) 0))
         (logior (ohci-r o off) +p-pps+))
        (t (dev-read o off))))

(defun ohci-write (o off v mask)
  "the lanes MASK selects of V to the register word at byte offset OFF"
  (declare (type ohci o) (type u32 off v mask))
  (cond ((= off +r-control+) (control-write o (dev-merge (ohci-r o off) v mask)))
        ((= off +r-status+)
         (dev-set-bits o off (logand v mask #xF))
         (when (logbitp 0 (ohci-r o off)) (soft-reset o)))
        ((= off +r-istat+) (dev-w1c o off v mask) (irq-update o))
        ((= off +r-ienable+) (dev-set-bits o off (logand v mask (logior +i-events+ #x80000000))) (irq-update o))
        ((= off +r-idisable+) (dev-clear-bits o +r-ienable+ (logand v mask)) (irq-update o))
        ((= off +r-hcca+) (dev-store o off v (logand mask #xFFFFFF00)))
        ((or (= off +r-ctrl-head+) (= off +r-ctrl-cur+) (= off +r-bulk-head+) (= off +r-bulk-cur+))
         (dev-store o off v (logand mask #xFFFFFFF0)))
        ((= off +r-fmi+) (dev-store o off v (logand mask #xFFFF3FFF)))
        ((= off +r-pstart+) (dev-store o off v (logand mask #x3FFF)))
        ((= off +r-lst+) (dev-store o off v (logand mask #xFFF)))
        ((= off +r-rha+) (dev-store o off v (logand mask +rha-writable+)))
        ((= off +r-rhb+) (dev-store o off v (logand mask #xFFFEFFFE)))
        ((= off +r-rhs+) (rhs-write o (logand v mask)))
        ((< (port-index o off) 15) (port-write o (port-index o off) (logand v mask)))
        ((< off +r-port+) nil)             ; HcRevision, HcPeriodCurrentED, HcDoneHead, HcFmRemaining, HcFmNumber
        (t (dev-store o off v mask)))
  nil)

;;; ---- transfers: a TD's one transaction, the done queue, the lists ------------------------------

(defun retire (o ed td low error)
  "TD leaves ED's queue for the done queue ([OHCI] 6.4.4.6): the ED's HeadP is its NextTD with the bits LOW
   (toggleCarry, Halted); its NextTD the old HcDoneHead; HcDoneHead the TD; its DelayInterrupt, 0 with ERROR 1,
   loads the done queue's counter when below it"
  (declare (type ohci o) (type u32 ed td low error))
  (let ((di (if (= error 1) 0 (ldb (byte 3 21) (rd32 o td)))))
    (declare (type u32 di))
    (wr32 o (+ ed 8) (logior (logand (rd32 o (+ td 8)) #xFFFFFFF0) low))
    (wr32 o (+ td 8) (ohci-r o +r-done+))
    (setf (ohci-r o +r-done+) td)
    (when (and (/= di 7) (< di (ohci-done-count o))) (setf (ohci-done-count o) di)))
  nil)

(defun td-len (cbp be)
  "byte length of a general TD buffer [CBP..BE] spanning at most two 4 KiB pages ([OHCI] 4.3.1.2)"
  (declare (type u32 cbp be))
  (cond ((= cbp 0) 0)
        ((= (logand cbp #xFFFFF000) (logand be #xFFFFF000)) (+ (- be cbp) 1))
        (t (+ (- 4096 (logand cbp #xFFF)) (+ (logand be #xFFF) 1)))))

(defun td-addr (cbp be off)
  "DMA bus address of byte OFF inside general TD buffer [CBP..BE]"
  (declare (type u32 cbp be off))
  (let ((n0 (- 4096 (logand cbp #xFFF))))
    (declare (type u32 n0))
    (if (or (= (logand cbp #xFFFFF000) (logand be #xFFFFF000)) (< off n0))
        (wrap 32 (+ cbp off))
        (wrap 32 (+ (logand be #xFFFFF000) (- off n0))))))

(defun retire-ok (o ed td w ncbp next-tog)
  "complete and retire TD with CC=NOERROR, updating CurrentBufferPointer and data toggle"
  (declare (type ohci o) (type u32 ed td w ncbp next-tog))
  (wr32 o td (dpb 0 (byte 4 28) (dpb 0 (byte 2 26) (dpb (logior 2 (logand next-tog 1)) (byte 2 24) w))))
  (wr32 o (+ td 4) ncbp)
  (retire o ed td (ash (logand next-tog 1) 1) 0))

(defun rd32-any (o a)
  "the little-endian word at the bus address A, which need not be a multiple of 4"
  (declare (type ohci o) (type u32 a))
  (logior (rd8 o a) (ash (rd8 o (+ a 1)) 8) (ash (rd8 o (+ a 2)) 16) (ash (rd8 o (+ a 3)) 24)))
(defun packets (n mps)
  "how many packets of MPS bytes N bytes take, its lowest bit: what they do to the toggle"
  (declare (type u32 n mps))
  (logand (max 1 (ceiling n mps)) 1))

(defun service-hid-kbd (o ed flags head periodic)
  "attempt to serve ED's first TD on the attached HID boot keyboard -> 0 NAK, 1 retired, 2 no matching device"
  (declare (type ohci o) (type u32 ed flags head periodic))
  (let ((kp (ohci-kbd-port o)) (k (ohci-kbd o)))
    (declare (type u32 kp) (type usb-hid-kbd k))
    (if (or (>= kp (ohci-ports o))
            (not (logbitp 1 (ohci-r o (+ +r-port+ (* 4 kp)))))
            (/= (logand flags #x7F) (usb-hid-kbd-addr k)))
        2
        (let* ((td (logand head #xFFFFFFF0)) (w (rd32 o td))
               (cbp (rd32 o (+ td 4))) (be (rd32 o (+ td 12)))
               (en (ldb (byte 4 7) flags)) (edir (ldb (byte 2 11) flags))
               (dp (if (or (= edir 1) (= edir 2)) edir (ldb (byte 2 19) w)))
               (tlen (td-len cbp be))
               (td-t (ldb (byte 2 24) w))
               (cur-tog (if (>= td-t 2) (logand td-t 1) (ldb (byte 1 1) head))))
          (declare (type u32 td w cbp be en edir dp tlen td-t cur-tog))
          (cond
            ;; Control endpoint 0
            ((= en 0)
             (cond
               ((= dp 0)                                                  ; SETUP
                (when (>= tlen 8)
                  (let ((lo (logior (rd8 o (td-addr cbp be 0))
                                    (ash (rd8 o (td-addr cbp be 1)) 8)
                                    (ash (rd8 o (td-addr cbp be 2)) 16)
                                    (ash (rd8 o (td-addr cbp be 3)) 24)))
                        (hi (logior (rd8 o (td-addr cbp be 4))
                                    (ash (rd8 o (td-addr cbp be 5)) 8)
                                    (ash (rd8 o (td-addr cbp be 6)) 16)
                                    (ash (rd8 o (td-addr cbp be 7)) 24))))
                    (declare (type u32 lo hi))
                    (usb-hid-kbd-setup k lo hi)))
                (retire-ok o ed td w 0 1)
                1)
               ((= dp 2)                                                  ; IN (data or status stage)
                (let ((rem (usb-hid-kbd-ep0-rem k)))
                  (declare (type u32 rem))
                  (if (and (> tlen 0) (> rem 0))
                      (let* ((n (min tlen rem))
                             (ncbp (if (< n tlen) (td-addr cbp be n) 0)))
                        (declare (type u32 n ncbp))
                        (dotimes (i n) (wr8 o (td-addr cbp be i) (usb-hid-kbd-ep0-take k)))
                        (retire-ok o ed td w ncbp (logxor cur-tog 1)))
                      (progn
                        (usb-hid-kbd-ep0-status-in k)
                        (retire-ok o ed td w (if (> tlen 0) cbp 0) (logxor cur-tog 1)))))
                1)
               (t                                                         ; OUT (data or status stage)
                (retire-ok o ed td w 0 (logxor cur-tog 1))
                1)))
            ;; Interrupt IN endpoint 1 (8-byte HID Boot Keyboard report)
            ((and (= en 1) (= dp 2) (= periodic 1))
             (if (and (/= (usb-hid-kbd-cfg k) 0) (= (usb-hid-kbd-poll k) 1))
                 (let* ((n (min tlen 8))
                        (ncbp (if (< n tlen) (td-addr cbp be n) 0)))
                   (declare (type u32 n ncbp))
                   (dotimes (i n) (wr8 o (td-addr cbp be i) (usb-hid-kbd-report-byte k i)))
                   (retire-ok o ed td w ncbp (logxor cur-tog 1))
                   1)
                 0))
            ((= periodic 1) 0)
            (t 2))))))

(defun retire-stall (o ed td w)
  "TD ends with STALL and its endpoint halts ([OHCI] table 4-7, 6.4.4)"
  (declare (type ohci o) (type u32 ed td w))
  (wr32 o td (dpb +cc-stall+ (byte 4 28) w))
  (retire o ed td (logior 1 (logand (rd32 o (+ ed 8)) 2)) 1))

(defun service-dev (o ed flags head periodic)
  "ED's first TD on the machine's own device -> 0 NAK, 1 retired, 2 it is not that device's. A TD moves at once, whatever
   packets it takes; the toggle counts them"
  (declare (type ohci o) (type u32 ed flags head periodic) (ignore periodic))
  (let ((p (ohci-dev-port o)) (d (ohci-device o)))
    (declare (type u32 p) (type usb-dev d))
    (if (or (>= p (ohci-ports o)) (not (logbitp 1 (ohci-r o (+ +r-port+ (* 4 p))))) (/= (logand flags #x7F) (usb-dev-addr d)))
        2
        (let* ((td (logand head #xFFFFFFF0)) (w (rd32 o td)) (cbp (rd32 o (+ td 4))) (be (rd32 o (+ td 12)))
               (en (ldb (byte 4 7) flags)) (edir (ldb (byte 2 11) flags)) (dp (if (or (= edir 1) (= edir 2)) edir (ldb (byte 2 19) w)))
               (len (td-len cbp be)) (mps (max 1 (ldb (byte 11 16) flags))) (tg (ldb (byte 2 24) w))
               (tog (if (>= tg 2) (logand tg 1) (ldb (byte 1 1) head))))
          (declare (type u32 td w cbp be en edir dp len mps tg tog))
          (cond
            ((and (/= len 0) (/= (wrap 32 (+ cbp (- len 1))) be))
             (dev-refuse o 3 "ohci: a buffer in two pages that are not neighbours is not described for the machine's own device: its TD waits")
             0)
            ((= en 0)
             (cond ((= dp 0)
                    (when (>= len 8) (usb-dev-setup d (rd32-any o cbp) (rd32-any o (+ cbp 4))))
                    (retire-ok o ed td w 0 1)
                    1)
                   ((= (usb-dev-stall d) 1) (retire-stall o ed td w) 1)
                   ((= dp 2)
                    (let ((n (min len (usb-dev-ep0-left d))))
                      (declare (type u32 n))
                      (dotimes (i n) (wr8 o (+ cbp i) (usb-dev-ep0-take d)))
                      (when (= len 0) (usb-dev-ep0-done d))
                      (retire-ok o ed td w (if (< n len) (+ cbp n) 0) (logxor tog (packets n mps)))
                      1))
                   (t (when (/= len 0) (usb-dev-told d (usb-dev-lo d) (usb-dev-hi d) cbp len))
                      (retire-ok o ed td w 0 (logxor tog (packets len mps)))
                      1)))
            ((= dp 2)
             (let ((n (usb-dev-in d en cbp len)))
               (declare (type u32 n))
               (if (= n +usb-nak+)
                   0
                   (progn (retire-ok o ed td w (if (< n len) (+ cbp n) 0) (logxor tog (packets n mps))) 1))))
            ((= (usb-dev-out d en cbp len) 1) (retire-ok o ed td w 0 (logxor tog (packets len mps))) 1)
            (t 0))))))

(defun service-general (o ed flags head periodic)
  "the transaction of ED's first general TD: routed to any attached device, else DEVICENOTRESPONDING ([OHCI] 4.3.1.3.6.1)"
  (declare (type ohci o) (type u32 ed flags head periodic))
  (let ((r (service-hid-kbd o ed flags head periodic)))
    (declare (type u32 r))
    (when (= r 2) (setq r (service-dev o ed flags head periodic)))
    (if (/= r 2)
        r
        (let* ((td (logand head #xFFFFFFF0)) (w (rd32 o td)) (ec (ldb (byte 2 26) w)))
          (declare (type u32 td w ec))
          (if (< ec 2)
              (wr32 o td (dpb +cc-not-responding+ (byte 4 28) (dpb (+ ec 1) (byte 2 26) w)))
              (progn
                (wr32 o td (dpb +cc-not-responding+ (byte 4 28) (dpb 3 (byte 2 26) w)))
                ;; halted, the carry the TD's own toggle or as it was
                (retire o ed td (logior 1 (if (logbitp 25 w) (ash (ldb (byte 1 24) w) 1) (logand head 2))) 1)))
          1))))

(defun service-iso (o ed flags head tail)
  "ED's isochronous TDs in this frame ([OHCI] 4.3.2.3): the late ones retired, then the frame's packet of the first
   that is not, which no device answers -> 1 when a packet went out, else 0"
  (declare (type ohci o) (type u32 ed flags head tail))
  (let ((h head) (sent 0) (go-on 1) (d (ldb (byte 2 11) flags)))
    (declare (type u32 h sent go-on d))
    (when (or (= d 0) (= d 3))
      (dev-refuse o 1 "ohci: an isochronous ED that names no direction (D 00b or 11b) is refused: its TDs are not served")
      (setq go-on 0))
    (loop while (and (= go-on 1) (/= (logand h #xFFFFFFF0) tail) (= (ohci-fault o) 0)) do
      (let* ((td (logand h #xFFFFFFF0)) (w (rd32 o td)) (fc (ldb (byte 3 24) w))
             (r (wrap 16 (- (ohci-r o +r-fmn+) (logand w #xFFFF)))))
        (declare (type u32 td w fc r))
        (cond ((logbitp 15 r) (setq go-on 0))                             ; its first frame is still to come
              ((> r fc)                                                   ; its last frame passed
               (if (= (ohci-visits o) 0)
                   (setq go-on 0)
                   (progn
                     (setf (ohci-visits o) (- (ohci-visits o) 1))
                     (wr32 o td (dpb +cc-data-overrun+ (byte 4 28) w))
                     (retire o ed td (logand h 2) 1)
                     (setq h (rd32 o (+ ed 8))))))
              (t
               (let* ((a (+ td 16 (* 4 (ash r -1)))) (sh (* 16 (logand r 1)))
                      (psw (if (= d 2) (ash +cc-not-responding+ 12) 0)))
                 (declare (type u32 a sh psw))
                 (wr32 o a (dpb psw (byte 16 sh) (rd32 o a)))
                 (when (= r fc)
                   (wr32 o td (dpb 0 (byte 4 28) w))
                   (retire o ed td (logand h 2) 0))
                 (setq sent 1 go-on 0))))))
    sent))

(defun reserved-pid-p (o flags head)
  "the ED leaves the PID to its first TD (D 00b or 11b), which names the reserved one (DP 11b)"
  (declare (type ohci o) (type u32 flags head))
  (let ((d (ldb (byte 2 11) flags)))
    (declare (type u32 d))
    (and (or (= d 0) (= d 3)) (= (ldb (byte 2 19) (rd32 o (logand head #xFFFFFFF0))) 3))))

(defun service-ed (o ed filled)
  "the ED at bus address ED served once ([OHCI] 6.4.3); FILLED is its list's Filled bit of HcCommandStatus, 0 for
   the periodic list -> 0 no transaction, 1 one, 2 an isochronous ED of the periodic list with IE clear"
  (declare (type ohci o) (type u32 ed filled))
  (let ((flags (rd32 o ed)) (tail (logand (rd32 o (+ ed 4)) #xFFFFFFF0)) (head (rd32 o (+ ed 8))))
    (declare (type u32 flags tail head))
    (cond ((and (= filled 0) (logbitp 15 flags) (not (logbitp 3 (ohci-r o +r-control+)))) 2)
          ((or (logbitp 14 flags) (logbitp 0 head) (= (logand head #xFFFFFFF0) tail)) 0)
          ((and (not (logbitp 15 flags)) (reserved-pid-p o flags head))
           (dev-refuse o 0 "ohci: a general TD with the reserved PID (DP 11b) is refused: left on its queue, its ED as one with no TD")
           0)
          (t (if (logbitp 15 flags)
                 (progn (dev-set-bits o +r-status+ filled)
                        (service-iso o ed flags head tail))
                 (let ((r (service-general o ed flags head (if (= filled 0) 1 0))))
                   (declare (type u32 r))
                   ;; a TD is on the list, so it stays filled ([OHCI] 7.1.3); one that a device put off is for the next frame
                   (if (= r 0) (setf (ohci-waiting o) (logior (ohci-waiting o) filled)) (dev-set-bits o +r-status+ filled))
                   r))))))

(defun visit-p (o)
  "the frame's service may visit another ED; refused once when it may not"
  (declare (type ohci o))
  (usb-hc-visit-p o 2 "ohci: a frame's lists still ask for service after 16384 endpoint descriptors were visited: the frame's service stops there (the time of a transaction on the bus, which ends a frame's service, is not described)"))

(defun nonperiodic-step (o bulk)
  "one ED of the control list (BULK 0) or the bulk list (1) served from its CurrentED ([OHCI] 6.4.2.2) -> 0 the
   list has nothing to serve now, 1 an ED without a transaction, 2 one with a transaction"
  (declare (type ohci o) (type u32 bulk))
  (let ((cur (if (= bulk 1) +r-bulk-cur+ +r-ctrl-cur+)) (hd (if (= bulk 1) +r-bulk-head+ +r-ctrl-head+))
        (filled (if (= bulk 1) 4 2)))
    (declare (type u32 cur hd filled))
    (if (not (logbitp (+ 4 bulk) (ohci-r o +r-control+)))
        0
        (progn
          (when (and (= (ohci-r o cur) 0) (/= (logand (ohci-r o +r-status+) filled) 0))
            (setf (ohci-r o cur) (ohci-r o hd))
            (dev-clear-bits o +r-status+ filled))
          (let ((ed (ohci-r o cur)))
            (declare (type u32 ed))
            (if (or (= ed 0) (not (visit-p o)))
                0
                (let ((r (service-ed o ed filled)))
                  (declare (type u32 r))
                  (setf (ohci-r o cur) (logand (rd32 o (+ ed 12)) #xFFFFFFF0))
                  (+ r 1))))))))

(defun service-nonperiodic (o)
  "the control and bulk lists until neither has work: CBSR + 1 control EDs with a transaction, then a bulk ED
   ([OHCI] 6.4.1.1.2)"
  (declare (type ohci o))
  (let ((control 1) (bulk 1))
    (declare (type u32 control bulk))
    (loop while (or (= control 1) (= bulk 1)) do
      (if (and (= control 1) (or (> (ohci-ratio o) 0) (= bulk 0)))
          (let ((r (nonperiodic-step o 0)))
            (declare (type u32 r))
            (cond ((= r 0) (setq control 0))
                  ((and (= r 2) (> (ohci-ratio o) 0)) (setf (ohci-ratio o) (- (ohci-ratio o) 1)))))
          (progn
            (when (= (nonperiodic-step o 1) 0) (setq bulk 0))
            (setf (ohci-ratio o) (+ (logand (ohci-r o +r-control+) 3) 1))))))
  (dev-set-bits o +r-status+ (ohci-waiting o))
  (setf (ohci-waiting o) 0)
  nil)

(defun service-periodic (o)
  "the periodic list of this frame, each ED once ([OHCI] 6.4.2.2)"
  (declare (type ohci o))
  (when (logbitp 2 (ohci-r o +r-control+))
    (let ((ed (logand (rd32 o (+ (ohci-r o +r-hcca+) (* 4 (logand (ohci-r o +r-fmn+) 31)))) #xFFFFFFF0)) (go-on 1))
      (declare (type u32 ed go-on))
      (loop while (and (= go-on 1) (/= ed 0)) do
        (if (and (visit-p o) (/= (service-ed o ed 0) 2))
            (setq ed (logand (rd32 o (+ ed 12)) #xFFFFFFF0))
            (setq go-on 0)))
      (setf (ohci-r o +r-per-cur+) ed)))
  nil)

;;; ---- time ----------------------------------------------------------------------------------------

(defun frame-boundary (o)
  "a frame's start ([OHCI] 6.3, 6.4.5.1): the done queue written back when its counter is 0, the frame number,
   StartOfFrame, then the frame's lists"
  (declare (type ohci o))
  (let ((c (ohci-done-count o)))
    (declare (type u32 c))
    (cond ((and (= c 0) (= (logand (ohci-r o +r-istat+) +i-wdh+) 0))
           (wr32 o (+ (ohci-r o +r-hcca+) #x84)
                 (logior (ohci-r o +r-done+)
                         (if (= (logand (ohci-r o +r-istat+) (ohci-r o +r-ienable+) +i-events+) 0) 0 1)))
           (setf (ohci-r o +r-done+) 0 (ohci-done-count o) 7)
           (set-istat o +i-wdh+))
          ((and (/= c 0) (/= c 7)) (setf (ohci-done-count o) (- c 1)))))
  (setf (ohci-r o +r-fmr+) (logand (ohci-r o +r-fmi+) #x80000000))
  (frame-number-step o)
  (wr32 o (+ (ohci-r o +r-hcca+) #x80) (ohci-r o +r-fmn+))
  (set-istat o (logior +i-sf+ (if (= (ohci-fno o) 1) +i-fno+ 0)))
  (setf (ohci-fno o) 0 (ohci-visits o) +ohci-frame-visits+)
  (service-nonperiodic o)
  (service-periodic o)
  (when (= (ohci-fault o) 1) (set-istat o +i-ue+))
  nil)

(defun ohci-advance (o bits)
  "BITS bit times (12 MHz) pass: the frame boundaries they cross"
  (declare (type ohci o) (type u32 bits))
  (usb-hc-advance-loop o bits (ohci-running-p o)
                       (+ (logand (ohci-r o +r-fmi+) #x3FFF) 1)
                       (frame-boundary o)))

(defun ohci-to-event (o)
  "the bit times to the next frame boundary, or +OHCI-NEVER+ when no frame runs"
  (declare (type ohci o))
  (usb-hc-to-event o (ohci-running-p o)))
