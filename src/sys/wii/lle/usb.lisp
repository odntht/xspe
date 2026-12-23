;;;; usb.lisp - the Wii's two full-speed USB controllers, 0D050000h and 0D060000h, as Starlet's drivers have them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each is an OpenHCI controller (src/dev/usb/ohci) with two ports on its root hub: its registers' table has two port words
;;;; ([WIIBREW] Hardware/USB Host Controller, whose word for their byte order is "reversed little endian": a word reads as the
;;;; number it is on Starlet's big-endian bus). Its interrupt is bit 5 of the Hollywood's flags for the first, 6 for the second
;;;; ([WIIBREW] Hardware/Hollywood IRQs), up while the controller's line is.
;;;;
;;;; In memory its words are little-endian, as the specification has them: the console's own driver stores the addresses of its
;;;; interrupt table so, turned round from the CPU's order *(seen in a run)*.
;;;;
;;;; A port's power is good after 2 ms *(the least that the register can say; the console's own number is not known. It is not 0:
;;;; the firmware's driver waits for a timer of that length, and one of no length never ends)*.
;;;;
;;;; Time: a frame's bit times are of 12 MHz, 60.75 of Broadway's cycles each. The controllers are brought up to the machine's
;;;; time before each access, and by the run at their next frame.
;;;;
;;;; The console's Bluetooth module sits on the second's first port *(which of the two is a guess)*: btusb.lisp.

(in-package :sys.gc)

(declaim (type dev.usb.ohci:ohci *usb-0* *usb-1*) (type u64 *usb-bits* *usb-event*))
(defparameter *usb-0* (dev.usb.ohci:make-ohci))
(defparameter *usb-1* (dev.usb.ohci:make-ohci))
(defparameter *usb-bits* 0)             ; the bit times that both have seen
(defparameter *usb-event* #xFFFFFFFFFFFFFFFF) ; the cycle of the next frame of either

(defun usb-asks ()
  "the Hollywood's flags whose controller's line is up"
  (logior (if (= (dev.usb.ohci:ohci-line *usb-0*) 1) +hw-irq-ohci0+ 0) (if (= (dev.usb.ohci:ohci-line *usb-1*) 1) +hw-irq-ohci1+ 0)))

(defun hw-lines-again ()
  "HOLLYWOOD.LISP's: the lines are levels, so a flag that was cleared while its line is up is set again"
  (let ((bits (logior (usb-asks) (wlan-asks))))
    (declare (type u32 bits))
    (setq *hw-ppc-irq-flag* (logior *hw-ppc-irq-flag* bits) *hw-arm-irq-flag* (logior *hw-arm-irq-flag* bits)))
  nil)

(defun usb-lines ()
  "both lines into the Hollywood's flags, and the cycle of the next frame"
  (let ((bits (usb-asks)) (both (logior +hw-irq-ohci0+ +hw-irq-ohci1+))
        (w (min (dev.usb.ohci:ohci-to-event *usb-0*) (dev.usb.ohci:ohci-to-event *usb-1*))))
    (declare (type u32 bits both w))
    (setq *hw-ppc-irq-flag* (logior (logandc2 *hw-ppc-irq-flag* both) bits)
          *hw-arm-irq-flag* (logior (logandc2 *hw-arm-irq-flag* both) bits)
          *usb-event* (if (= w dev.usb.ohci:+ohci-never+) #xFFFFFFFFFFFFFFFF (ceiling (* 243 (+ *usb-bits* w)) 4)))
    (hw-update-irqs))
  nil)

(defun usb-sync ()
  "both controllers brought up to the machine's time"
  (let* ((now (floor (* *now* 4) 243)) (n (wrap 32 (min (- now *usb-bits*) #xFFFFFFF))))
    (declare (type u64 now) (type u32 n))
    (when (> n 0)
      (dev.usb.ohci:ohci-advance *usb-0* n)
      (dev.usb.ohci:ohci-advance *usb-1* n)
      (setq *usb-bits* (+ *usb-bits* n))
      (usb-lines)))
  nil)

(defun usb-reset ()
  "both as power leaves them, over the two memories"
  (macrolet ((one (o)
               `(progn (dev.usb.ohci:ohci-set-ports ,o 2)
                       (dev.usb.ohci:ohci-set-power-good ,o 1)
                       (dev.usb.ohci:ohci-set-memory ,o 0 #xFFFFFFFF (+ +mem2-base+ +mem2-size+))
                       (dev.usb.ohci:ohci-reset ,o))))
    (dev.usb.ohci:ohci-attach-dev *usb-1* 0)
    (one *usb-0*)
    (one *usb-1*))
  (setq *usb-bits* (floor (* *now* 4) 243))
  (usb-lines))

(defun hw-ohci-read (off)
  "HOLLYWOOD.LISP's: a register of either controller"
  (declare (type u32 off))
  (usb-sync)
  (if (< off #x60000) (dev.usb.ohci:ohci-read *usb-0* (logand off #xFFC)) (dev.usb.ohci:ohci-read *usb-1* (logand off #xFFC))))

(defun hw-ohci-write (off v)
  "HOLLYWOOD.LISP's: a register of either controller"
  (declare (type u32 off v))
  (usb-sync)
  (if (< off #x60000)
      (dev.usb.ohci:ohci-write *usb-0* (logand off #xFFC) v #xFFFFFFFF)
      (dev.usb.ohci:ohci-write *usb-1* (logand off #xFFC) v #xFFFFFFFF))
  (usb-lines))
