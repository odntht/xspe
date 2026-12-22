;;;; main.lisp - the Nintendo 3DS as a program: load an application, run it, a frame each vblank.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The 3DS's part of the emulator binary of XSPE_MACHINE=ctr (README.md);
;;;; the shared options, the run loop and save states are the run interface's
;;;; (src/run/machine.lisp). IMAGE is an application: a CIA (.cia), an NCSD
;;;; (.3ds, .cci), an NCCH (.cxi) or a 3DSX (.3dsx), decrypted or encrypted
;;;; (with the user's keys: loader/crypt.lisp). Frames are vblanks, 60 a
;;;; second of the guest's clock (268111856 ticks a second).

(defpackage :sys.ctr.main
  (:use :cl :core :lib :isa.a32 :sys.ctr :run))

(in-package :sys.ctr.main)

(declaim (type u64 *opt-state-hash*) (type u32 *opt-keys* *opt-update* *opt-dlc* *opt-boot9* *opt-boot11* *opt-nand* *opt-sd* *opt-otp*))
(defparameter *opt-state-hash* 0)
(defparameter *opt-keys* arg-none)
(defparameter *opt-update* arg-none)
(defparameter *opt-dlc* arg-none)
(defparameter *opt-boot9* arg-none)
(defparameter *opt-boot11* arg-none)
(defparameter *opt-nand* arg-none)
(defparameter *opt-sd* arg-none)
(defparameter *opt-otp* arg-none)

(define-machine-options "IMAGE: a 3DS application: .cia, .3ds/.cci, .cxi (decrypted, or encrypted with the keys) or .3dsx (or .firm in LLE)"
  (:path "--keys" *opt-keys* "FILE" "aes_keys.txt (Azahar's format, from your own console), read in place for an encrypted IMAGE (default: ~/.3ds/aes_keys.txt)")
  (:path "--update" *opt-update* "FILE" "an update's CIA, NCSD or NCCH, laid over the game's (default: the one a cartridge image holds, if any)")
  (:path "--dlc" *opt-dlc* "FILE" "a DLC's CIA, the game's add-on content (default: none)")
  (:path "--boot9" *opt-boot9* "FILE" "ARM9 boot ROM (64 KiB, LLE mode only)")
  (:path "--boot11" *opt-boot11* "FILE" "ARM11 boot ROM (64 KiB, LLE mode only)")
  (:path "--nand" *opt-nand* "FILE" "eMMC NAND image (LLE mode only)")
  (:path "--sd" *opt-sd* "FILE" "3DS SD card image (raw) attached to TMIO SD slot")
  (:path "--otp" *opt-otp* "FILE" "OTP fuse memory (256 B, LLE mode only)")
  (:setting "--swkbd-text" "SWKBD_TEXT" "TEXT" "the text the software keyboard answers in the player's place, UTF-8 (default: none: the game's own text, else the user name)")
  (:flag "--state-hash" *opt-state-hash* "at the end: a hash of the CPU's registers and of the code and heap"))

(defmacro hash-mix (h w) `(setq ,h (wrap 64 (* (logxor ,h ,w) #x100000001B3))))

(defun state-hash ()
  "the CPU's registers and the code's pages, by 64-bit words (FNV-1a's step [FNV])"
  (let ((h #xCBF29CE484222325) (c *cpu*) (a +code-base+)
        (end (+ (aref *seg-addr* 2) (* +page+ (aref *seg-pages* 2)))))
    (declare (type u64 h a end))
    (dotimes (i 16) (hash-mix h (aref (arm-r c) i)))
    (hash-mix h (arm-cpsr c))
    (loop while (< a end)
          do (hash-mix h (mem-read 64 a :le))
             (setq a (+ a 8)))
    h))

;; the keys the load read and made (loader/crypt.lisp) are left out: a state is a file
(define-state :packages (:sys.ctr) :except (*v-key* *v-tkey* *ck-gen* *ck-t* *sc-y* *sc-out* *dc-key* *dlc-tkey*))

(defun apply-options () (setq *fmt-verbose* (min *opt-log* 3)))

;; the top screen above the bottom one, as the console's two LCDs: 400x240 and 320x240
(defun machine-size () (+ 400 (* 65536 480)))
(defun machine-title-id () (title-hex *title-id* 16))
(define-machine-counters :frames *vblanks* :insns *cpu-insns* :clock (floor (* *ticks* 1000000) +cpu-hz+)
                         :loaded ((apply-options) (mem-realias) (rec-reset-if-any)))
(defun machine-peek (address)
  (declare (type u32 address))
  (if (= *lle-active* 1) (ctr-lle-peek address) (mem-read 32 address :le)))
;; a block translated from a CRO's pages must not run once ldr:ro takes them away or shows others there
(defun sys.ctr::cpu-code-changed () (rec-reset-if-any) nil)

(defun machine-boot ()
  (apply-options)
  (stage-reset)
  (let* ((p (stage-alloc 4096)) (n (host-arg *opt-image* p 4096)))
    (if (= *lle-active* 1)
        (let* ((b9 (stage-path-arg *opt-boot9*)) (b9n *path-arg-len*)
               (b11 (stage-path-arg *opt-boot11*)) (b11n *path-arg-len*)
               (nd (stage-path-arg *opt-nand*)) (ndn *path-arg-len*)
               (sd (stage-path-arg *opt-sd*)) (sdn *path-arg-len*)
               (ot (stage-path-arg *opt-otp*)) (otn *path-arg-len*)
               (rc (ctr-lle-boot p (if (> n 0) (wrap 32 n) 0) b9 b9n b11 b11n)))
          (declare (type u32 b9 b9n b11 b11n nd ndn sd sdn ot otn rc))
          (when (and (= rc 0) (> ndn 0)) (setq rc (ctr-lle-load-nand nd ndn)))
          (when (and (= rc 0) (> sdn 0)) (setq rc (ctr-lle-load-sd sd sdn)))
          (when (and (= rc 0) (> otn 0)) (setq rc (ctr-lle-load-otp ot otn)))
          rc)
        (if (<= n 0)
            fmt-e-io
            (let* ((k (stage-path-arg *opt-keys*)) (kn *path-arg-len*)
                   (u (stage-path-arg *opt-update*)) (un *path-arg-len*)
                   (d (stage-path-arg *opt-dlc*)) (dn *path-arg-len*))
              (declare (type u32 k kn u un d dn))
              (keys-options k kn)
              (ctr-boot p (wrap 32 n) u un d dn))))))

(defun machine-run (until)
  "the CPU to the next vblank, then the vblank"
  (declare (type u64 until) (ignorable until))
  (if (= *lle-active* 1)
      (let ((lr (ctr-lle-run until)))
        (declare (type u32 lr))
        (cond ((= lr +cpu-go+) +run-go+)
              ((= lr +cpu-stop+) +run-exit+)
              (t +run-fault+)))
      (let ((r (cpu-run *next-vblank*)))
        (when (= r +cpu-go+)
          (setq *vblanks* (+ *vblanks* 1) *next-vblank* (+ *next-vblank* +frame-ticks+))
          (hle-vblank)
          (ctr-gpu-vblank))
        (cond ((= r +cpu-go+) +run-go+)
              ((= *cpu-faulted* 1) +run-fault+)
              (t +run-exit+)))))

(defun machine-status ()
  (say 0 "ok frame " (udec *vblanks*) " insns " (udec *cpu-insns*) " pc " (hex (arm-pc *cpu*) 8)))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (if (= *lle-active* 1)
      (ctr-lle-summary real-us)
      (progn
        (when (>= *fmt-verbose* 2) (say-trail))
        (hle-say-summary)
        (gpu-say-summary)
        (rec-say-summary)
        (say 0 "run: instructions " (udec *cpu-insns*) ", SVCs " (udec *svc-count*) ", vblanks " (udec *vblanks*)
             ", virtual " (udec (floor *ticks* (floor +cpu-hz+ 1000))) " ms, real " (udec (floor real-us 1000)) " ms")
        (when (= *opt-state-hash* 1)
          (say 0 "run: state hash " (hex (state-hash) 16))))))

(define-machine-entry)
