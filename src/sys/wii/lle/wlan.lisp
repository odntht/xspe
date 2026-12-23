;;;; wlan.lisp - the console's wireless card on its SD controller, 0D080000h: only what the firmware needs of it to start.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The controller is a standard SD host controller (src/dev/storage/sdhci), the card a BCM4318 with one IO function
;;;; (src/dev/net/wlan). Its interrupt is bit 8 of the Hollywood's flags ([WIIBREW] Hardware/Hollywood IRQs), up while the
;;;; controller's line is. The console's own firmware waits for this card before most of its other parts start *(seen in a run:
;;;; with an empty slot it sends nothing to it and goes no further)*. There is no network behind it.
;;;;
;;;; The slot at the front, 0D070000h, is HOLLYWOOD.LISP's own yet.

(in-package :sys.gc)

;; What the controller can do. No source gives the value. The wireless card's driver gives up unless bit 22 is set, that it
;; moves data by itself (SDMA), and the timeout's clock is 30h, 48 MHz (bits 5-0, in MHz by bit 7) *(seen in a run)*; the
;; base clock is taken for the same (13-8), and 3.3 V alone (24) *(both inferred)*
(defconstant +sd-caps+ #x014030B0)

(declaim (type dev.storage.sdhci:sdhci *wlan-sd*) (type dev.net.wlan:wlan *wlan*))
(defparameter *wlan* (dev.net.wlan:make-wlan))
(defparameter *wlan-sd* (dev.storage.sdhci:make-sdhci))

(defun wlan-asks ()
  "the Hollywood's flag of the controller while its line is up"
  (if (= (dev:dev-irq *wlan-sd*) 1) +hw-irq-sdhc1+ 0))

(defun wlan-lines ()
  "the line into the Hollywood's flags"
  (let ((bits (wlan-asks)))
    (declare (type u32 bits))
    (setq *hw-ppc-irq-flag* (logior (logandc2 *hw-ppc-irq-flag* +hw-irq-sdhc1+) bits)
          *hw-arm-irq-flag* (logior (logandc2 *hw-arm-irq-flag* +hw-irq-sdhc1+) bits))
    (hw-update-irqs))
  nil)

(defun wlan-start ()
  "the controller and its card as power leaves them"
  (dev:dev-reset *wlan-sd*)
  (when (= (dev.storage.sdhci::sdhci-stage *wlan-sd*) 0) (dev.storage.sdhci:sdhci-attach *wlan-sd*))
  (setf (dev.storage.sdhci:sdhci-flat *wlan-sd*) 1 (dev:dev-reg *wlan-sd* #x40) +sd-caps+)
  (setf (dev.net.wlan:wl-mac-hi *wlan*) #x0017AB00 (dev.net.wlan:wl-mac-lo *wlan*) #x0002) ; as NCD-WRITE-MAC's
  (dev.net.wlan:wlan-reset *wlan*)
  (dev.storage.sdcard:sdio-attach (dev.storage.sdhci:sdhci-card *wlan-sd*) 1)
  (wlan-lines))

(defun hw-wlan-read32 (reg)
  "HOLLYWOOD.LISP's: a register of the controller"
  (declare (type u32 reg))
  (let ((v (dev.storage.sdhci:sdhci-read *wlan-sd* reg)))
    (declare (type u32 v))
    (wlan-lines)
    v))

(defun hw-wlan-write32 (reg v)
  "HOLLYWOOD.LISP's: a register of the controller"
  (declare (type u32 reg v))
  (dev.storage.sdhci:sdhci-write *wlan-sd* reg v #xFFFFFFFF)
  (wlan-lines))

;; the shared card's hooks (src/dev/storage/sdcard/sdio.lisp): the one card of IO functions that this machine has
(defun dev.storage.sdcard:sdio-io (c fn addr ea n rising write)
  (declare (type dev.storage.sdcard:sdcard c) (type u32 fn addr ea n rising write) (ignore c))
  (dev.net.wlan:wlan-io *wlan* fn addr ea n rising write))
(defun dev.storage.sdcard:sdio-cis (c addr)
  (declare (type dev.storage.sdcard:sdcard c) (type u32 addr) (ignore c))
  (dev.net.wlan:wlan-cis *wlan* addr))
(defun dev.storage.sdcard:sdio-enable (c fns)
  (declare (type dev.storage.sdcard:sdcard c) (type u32 fns) (ignore c))
  (dev.net.wlan:wlan-power *wlan* fns))
