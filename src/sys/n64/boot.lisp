;;;; boot.lisp - power on and reset; the HLE boot (IPL1 and IPL2 skipped, the cartridge's IPL3 run from DMEM); the PIF ROM.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/core/boot.c and src/core/n64.c (n64_create,
;;;; n64_reset).
;;;;
;;;; On the console, power on runs three stages. IPL1 and IPL2, in the
;;;; PIF's ROM (run by the CPU from BFC0_0000h): a little set-up, then the
;;;; cartridge's header and IPL3 (ROM 000h-FFFh) copied to DMEM and a jump
;;;; to IPL3 at A400_0040h with the boot parameters in s3-s7. IPL3, on the
;;;; cartridge, running from DMEM: RDRAM set up and sized, the first MiB of
;;;; the game copied from ROM 1000h to the header's entry point and checked
;;;; against the CIC's seed, the boot parameters written at 8000_0300h, a
;;;; jump to the game.
;;;;
;;;; The PIF ROM is copyrighted and not given with the kit, so the HLE boot
;;;; skips IPL1 and IPL2 and leaves what they leave: the header and IPL3 in
;;;; DMEM, the end of IPL2 in IMEM (the 6105's IPL3 makes the start of an
;;;; RSP program of those words), the PI's domain 1 timing from the
;;;; header's first word, s3 = 0 (cartridge), s4 = the TV standard, s5 = 0
;;;; (cold reset), s6 = the CIC's seed, s7 = 0 (PIF version), t3 =
;;;; A400_0040h, sp = A400_1FF0h, ra = A400_1550h, Status = CU1 CU0 FR,
;;;; Config = 7006_E463h (as measured on hardware). Then the cartridge's
;;;; own IPL3 runs, from A400_0040h, and does the rest itself: the only way
;;;; to leave a game all that a console does (Banjo-Kazooie and Conker's
;;;; Bad Fur Day draw nothing when started at their entry point with only
;;;; the boot parameters; Donkey Kong 64 waits for a word that the 6105
;;;; IPL3's RSP program writes). Two things are shown to IPL3 as done: the
;;;; RI is configured (the state in which IPL3s skip the Rambus set-up, as
;;;; on a warm reset), and the memory size the set-up would have measured
;;;; is where each retail IPL3 keeps it (3F0h for the 6105, else 318h).
;;;;
;;;; An image with no IPL3 of its own run as a given CIC (--cic) gets the
;;;; end state of a retail IPL3 instead: the first MiB copied to the entry
;;;; point (less 10_0000h for a 6103, 20_0000h for a 6106), the boot
;;;; parameters at 300h-318h, the CPU at the entry point.
;;;;
;;;; LLE only: the PIF ROM itself (--pif FILE: the user's image of it, 7C0h
;;;; bytes at 1FC0_0000h, run from the reset vector instead of the HLE
;;;; boot). The PIF's own part of that boot (what it puts in its RAM for
;;;; IPL1) is not modelled, as in [AETHER64].

(in-package :sys.n64)

;; what is left of IPL2 at the start of IMEM, where it ran: its last instructions
(declaim (type (simple-array (unsigned-byte 32) (8)) *ipl2-tail*))
(defparameter *ipl2-tail*
  (make-array 8 :element-type '(unsigned-byte 32)
                :initial-contents '(#x3C0DBFC0 #x8DA807FC #x25AD07C0 #x31080080
                                    #x5500FFFC #x3C0DBFC0 #x8DA80024 #x3C0BB000)))

;; what the machine keeps for itself among the 64DD's addresses (README.md, "Memory")
(own-memory (+hidden-base+ (ash +rdram-8mb+ -1)) (+save-base+ +flash-size+) (+flash-page+ 128) (+eeprom-mem+ #x800)
            (+mempak-mem+ (* 4 +mempak-size+)) (+isv-mem+ #x1000))

(defmacro gpr (n) `(aref (mips-gpr *cpu*) ,n))
(defmacro cop0 (n) `(aref (mips-cop0 *cpu*) ,n))

(defun n64-power-on ()
  "what stays across resets, at power on: RDRAM and its hidden bits clear (the console's are not
   defined at power on; zero is the kit's choice, the same every run), the EEPROM erased, blank
   Controller Paks, a pad in port 1 with one"
  (guest-zero 0 *rdram-size*)
  (guest-zero +hidden-base+ (ash *rdram-size* -1))
  (dotimes (i 256) (mem-write 64 (+ +eeprom-mem+ (* 8 i)) #xFFFFFFFFFFFFFFFF))
  (dotimes (port 4)
    (mempak-format port)
    (setf (aref *pad-on* port) (if (= port 0) 1 0) (aref *mempak-dirty* port) 0))
  (pif-set-pak 0 pak-memory)
  nil)

(defun n64-reset ()
  "the machine reset: the CPU at the reset vector, every device in its reset state. RDRAM keeps
   what it holds, as across the console's reset button (games read osResetType and keep data in
   RDRAM over it; [AETHER64] n64_reset clears it, which the console does not)"
  (rsp-sync)
  (rsp-thr-reset)
  (sched-reset)
  (setq *now* 0 *insns* 0 *frames* 0 *n64-stop* 0)
  (rdram-reset-chips 0)
  (vr4300-reset *cpu*)
  (setf (rdp-rdram-size *rdp*) *rdram-size*)
  (rdp-reset *rdp*)                     ; keeps RDRAM's hidden bits
  (sp-reset)
  (dp-reset)
  (mi-registers-reset)
  (ai-reset)
  (pi-reset)
  (si-registers-reset)
  (ri-registers-reset)
  (pif-reset)
  (vi-reset)                            ; schedules the first line
  (setq *eeprom-size* (cond ((= *save-type* +save-eeprom-16k+) 2048)
                            ((or (= *save-type* +save-eeprom-4k+) (= *save-type* +save-unknown+)) 512)
                            (t 0)))
  nil)

(defun entry-adjust (cic)
  (declare (type u8 cic))
  (case cic (3 #x100000) (5 #x200000) (t 0)))

(defun boot-registers ()
  "s3-s7, t3, sp, ra, Status and Config as IPL2 leaves them"
  (setf (gpr 19) 0                                  ; s3: ROM type, the cartridge
        (gpr 20) *tv*                               ; s4: the TV standard
        (gpr 21) 0                                  ; s5: cold reset
        (gpr 22) (cic-seed *cic*)                   ; s6: the CIC's seed
        (gpr 23) 0                                  ; s7: the PIF's version
        (gpr 11) #xFFFFFFFFA4000040                 ; t3
        (gpr 29) #xFFFFFFFFA4001FF0                 ; sp
        (gpr 31) #xFFFFFFFFA4001550)                ; ra
  (setf (cop0 12) #x34000000                        ; Status: CU1 CU0 FR
        (cop0 16) #x7006E463)                       ; Config, as measured on hardware (n64-systemtest)
  nil)

(defun n64-hle-boot (cic-override)
  "after N64-RESET: IPL1 and IPL2's work done, the CPU at IPL3 (or, with no IPL3 of the image's own
   and a CIC given, at the entry point as IPL3 leaves it)"
  (declare (type u8 cic-override))
  ;; libultra's functions found when the CPU reaches the entry point (src/sys/n64/libultra.lisp)
  (sys.n64.libultra:ultra-reset (wrap 32 (cart-entry)) *rdram-size*)
  ;; IPL2: the header and IPL3 to DMEM
  (guest-move +dmem+ +rom-base+ +cart-boot-size+)
  ;; the PI's domain 1 timing from the header's first word
  (let ((bsd (mem-read 32 +rom-base+)))
    (setf (devreg pi latency 0) (logand bsd #xFF) (devreg pi pulse 0) (logand (ash bsd -8) #xFF)
          (devreg pi page-size 0) (logand (ash bsd -16) #xF) (devreg pi release 0) (logand (ash bsd -20) 3)))
  ;; the RDRAM interface configured, as IPL3 leaves it
  (setf (devreg ri mode) #x0E (devreg ri config) #x40 (devreg ri select) #x14 (devreg ri refresh) #x00063634)
  (rdram-reset-chips 1)
  (boot-registers)
  (if (or (/= *cart-cic* +cic-unknown+) (= cic-override 0))
      (progn
        (dotimes (i 8) (mem-write 32 (+ +imem+ (* 4 i)) (aref *ipl2-tail* i)))
        (rsp-imem-written 0 32)
        (if (/= *cart-cic* +cic-unknown+)
            (progn
              (mem-write 32 (if (= *cart-cic* +cic-6105+) #x3F0 #x318) *rdram-size*)
              (say 1 "boot: IPL3 of CIC " (udec *cic*) ", seed " (hex (cic-seed *cic*) 2) ", RDRAM "
                   (udec (ash *rdram-size* -20)) " MiB"))
            (say 1 "boot: an IPL3 of no known CIC (CRC-32 " (hex *boot-crc* 8) "): run from DMEM"))
        (mips-reset *cpu* #xA4000040))
      ;; no IPL3 to run: what a retail one would have done
      (let* ((entry (wrap 32 (- (cart-entry) (entry-adjust *cic*))))
             (dest (logand entry #x1FFFFFFF))
             (len (if (<= *rom-size* +cart-boot-size+) 0 (min #x100000 (- *rom-size* +cart-boot-size+)))))
        (if (> (+ dest len) *rdram-size*)
            (say 0 "boot: the entry point " (hex entry 8) " is outside RDRAM")
            (guest-move dest (+ +rom-base+ +cart-boot-size+) len))
        (mem-write 32 #x300 *tv*)                   ; osTvType
        (mem-write 32 #x304 0)                      ; osRomType: the cartridge
        (mem-write 32 #x308 #xB0000000)             ; osRomBase
        (mem-write 32 #x30C 0)                      ; osResetType: cold
        (mem-write 32 #x310 (cic-seed *cic*))       ; osCicId
        (mem-write 32 #x314 0)                      ; osVersion
        (mem-write 32 #x318 *rdram-size*)           ; osMemSize
        (when (= *cic* +cic-6105+) (mem-write 32 #x3F0 *rdram-size*))
        (setf (cop0 1) 31)                          ; Random
        (say 1 "boot: HLE to the entry point " (hex entry 8) ", CIC " (udec *cic*))
        (mips-reset *cpu* entry)))
  nil)

;; LLE: the PIF ROM (a user's image of it; games never see it)
(build-case
  (:hle)
  (t
   (defun n64-load-pif (i)
     "the PIF ROM image named by command-line argument I (7C0h bytes) -> 0, or an error"
     (declare (type u32 i))
     (arg-file-load (size i +pif-rom+ +pif-rom-size+ +pif-rom-size+) "boot" "the PIF ROM image"
       0))))
