;;;; run.lisp - a Starlet program run by the lle kit: how it is known and loaded, and how the two CPUs share the time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; IMAGE may be a program for Starlet: the console's second boot stage, or an open firmware, in the form in which the
;;;; first stage takes it ([MINI] elfloader/stub.c ioshdr, makebin.py): four big-endian words, the header's size, the
;;;; loader's, the ELF file's and an argument; then the loader, then the ELF file. The user gives it by its path, from
;;;; his own console or built from source; nothing of a firmware is in this tree.
;;;;
;;;; It starts as the first stage leaves the machine: the file at 11000000h, Starlet at the loader's first instruction
;;;; with its MMU off ([MINI] boot2.c boot2_run), boot0's ROM off the map and the SRAM's 64 KiB at FFFF0000h (the
;;;; open loader does both itself, stub.c disable_boot0 and mem_setswap; the console's own expects them *(inferred: it
;;;; writes itself to FFFF0000h and jumps there)*). Broadway is held in reset until Starlet lets it go.
;;;;
;;;; Time: Broadway's clock is three times Starlet's (729 and 243 MHz), and an instruction takes one cycle of its CPU
;;;; here. Starlet runs a slice after each of Broadway's, both of +SLICE+ of Broadway's cycles, so that one sees what the
;;;; other did at most that much later.
;;;;
;;;; Any other IMAGE runs as it did: Broadway, over the high-level services.

(in-package :sys.wii.lle)

(defconstant +slice+ 96)
(defconstant +starlet-load+ #x11000000)

(declaim (type u8 *starlet-program* *starlet-said*))
(defparameter *starlet-program* 0)      ; 1: IMAGE is a program for Starlet, and it runs
(defparameter *starlet-said* 0)

(defun starlet-program-form (hdr size)
  "is the file of SIZE bytes whose first 16 are at HDR a program for Starlet? -> where its ELF file starts, or 0"
  (declare (type u32 hdr) (type u64 size))
  (let ((head (mem-read 32 hdr)) (loader (mem-read 32 (+ hdr 4))) (elf (mem-read 32 (+ hdr 8))))
    (declare (type u32 head loader elf))
    (if (and (>= head 16) (<= head 256) (= (logand head 3) 0) (> loader 0) (< loader #x100000) (> elf 52)
             (<= (+ (the u64 head) loader elf) size))
        (+ head loader)
        0)))

(defun sys.gc::dol-load-other (h size hdr)
  "DOL-LOAD's hook: the open file H, SIZE bytes, its first 32 at HDR -> 1 taken, 0 not a program for Starlet, else an
   error (said)"
  (declare (type u32 h hdr) (type u64 size))
  (setq *starlet-program* 0)
  (let ((elf (starlet-program-form hdr size)) (b (stage-alloc 16)))
    (declare (type u32 elf b))
    (cond ((or (= elf 0) (< (host-file-read h elf b 8) 8) (/= (mem-read 32 b) #x7F454C46)) 0)
          ((/= (mem-read 16 (+ b 4)) #x0102)
           (say 0 "wii: IMAGE has the form of a program for Starlet, but its ELF file is not a 32-bit big-endian one: not run")
           fmt-e-format)
          ((> size #x1000000)
           (say 0 "wii: IMAGE is a program for Starlet of " (udec size) " bytes, more than the 16 MiB it is loaded into: not run")
           fmt-e-format)
          (t (let ((ea (stage-alloc (wrap 32 size))))
               (declare (type u32 ea))
               (if (/= (host-file-read h 0 ea (wrap 32 size)) size)
                   (progn (say 0 "wii: IMAGE could not be read to its end") fmt-e-io)
                   (progn
                     (dotimes (i (wrap 32 size)) (sys.gc::gc-write8 (+ +starlet-load+ i) (mem-read 8 (+ ea i))))
                     (setq *starlet-program* 1)
                     (say 1 "wii: IMAGE is a program for Starlet, " (udec size) " bytes; Broadway waits in reset")
                     1)))))))

(defun starlet-boot ()
  "the machine as the first boot stage leaves it, Starlet at the program's loader"
  (starlet-reset)
  (sys.gc::usb-reset)
  (sys.gc::wlan-start)
  (starlet-set-ipc-lle 1)
  (sys.gc::hw-write32 #x18C #x1000)
  (sys.gc::hw-write32 #x060 (logior sys.gc::*hw-srnprot* #x20))
  (sys.gc::hw-write32 #x194 (logandc2 sys.gc::*hw-resets* #x30))
  (setf (arm-pc *starlet*) (+ +starlet-load+ (sys.gc::gc-read32 +starlet-load+)))
  (setq *starlet-said* 0)
  nil)

(defun sys.gc::image-boot ()
  "the CPUs where IMAGE starts"
  (if (= *starlet-program* 1) (starlet-boot) (sys.gc::dol-boot))
  nil)

(defun starlet-print ()
  "Starlet's semihosting call 4: the text at R1 is its log's (Arm, Semihosting, SYS_WRITE0): shown with --log 2"
  (let ((p (aref (arm-r *starlet*) 1)) (n 0))
    (declare (type u32 p n))
    (when (>= *fmt-verbose* 2)
      (loop while (< n 256)
            do (let ((c (starlet-read8 (wrap 32 (+ p n)))))
                 (declare (type u8 c))
                 (if (= c 0) (setq n 256)
                     (progn (host-write-char (if (or (= c 10) (and (>= c 32) (< c 127))) c 46)) (setq n (+ n 1))))))
      (setf (arm-exc *starlet*) 0)))
  nil)

(defun starlet-run (n)
  "N of Starlet's instructions; one its core refuses stops the run, said"
  (declare (type u32 n))
  (dotimes (i n)
    (when (= sys.gc::*gc-stop* 0)
      (sys.gc::hw-check-alarm)
      (starlet-update-irqs)
      (let ((pc (arm-pc *starlet*)))
        (declare (type u32 pc))
        (setq *starlet-fetch-pending* 1)
        (arm-step-of arm926ej *starlet*)
        (setq *starlet-fetch-pending* 0)
        (let ((e (arm-exc *starlet*)))
          (when (/= e 0)
            (when (and (= e +exc-syscall+) (= (aref (arm-r *starlet*) 0) 4)) (starlet-print) (setf (arm-exc *starlet*) e))
            (when (= (arm-take-exception *starlet*) 0)
              (say 0 "wii: Starlet's instruction at " (hex pc 8) " is refused by its core's description, the run stops")
              (setq sys.gc::*gc-stop* 3)))))
      (setq *starlet-insns* (+ *starlet-insns* 1))))
  nil)

(defun broadway-slice (cpu until)
  "Broadway up to the cycle UNTIL, or only the time where it is held in reset"
  (declare (type isa.ppc:ppu cpu) (type u64 until))
  (loop while (and (< sys.gc::*now* until) (= sys.gc::*gc-stop* 0))
        do (progn
             (cond ((sys.gc::hw-ppc-in-reset-p)
                    (setq sys.gc::*now* (min until (max (+ sys.gc::*now* 1) sys.gc::*next-event*))))
                   ((= (sys.gc::take-interrupt cpu) 0) (sys.gc::gc-steps cpu sys.gc::*cpi*))
                   (t (setq sys.gc::*now* (+ sys.gc::*now* sys.gc::*cpi*))))
             (when (and (= sys.gc::*gc-stop* 0) (>= sys.gc::*now* sys.gc::*next-event*)) (sys.gc::run-events))))
  nil)

(declaim (type u64 *starlet-owed*))
(defparameter *starlet-owed* 0)         ; Broadway's cycles that Starlet has not had yet

(defun both-slice (cpu)
  "Broadway a slice, then Starlet for the time that has passed: a slice of a recompiled Broadway ends with its block, which may
   be far past the slice's end"
  (declare (type isa.ppc:ppu cpu))
  (let ((before sys.gc::*now*))
    (declare (type u64 before))
    (broadway-slice cpu (+ before +slice+))
    (when (>= sys.gc::*now* sys.gc::*usb-event*) (sys.gc::usb-sync))
    (setq *starlet-owed* (+ *starlet-owed* (- sys.gc::*now* before)))
    (let ((n (wrap 32 (min (floor *starlet-owed* 3) #xFFFFFFFF))))
      (declare (type u32 n))
      (setq *starlet-owed* (- *starlet-owed* (* 3 n)))
      (starlet-run n)))
  nil)

(defun sys.gc::gc-run ()
  "LOOP.LISP's, with Starlet beside Broadway where IMAGE is a program for it"
  (let ((cpu sys.gc::*cpu*))
    (if (= *starlet-program* 0)
        (sys.gc::gc-run-alone)
        (run-until-frame-end (sys.gc::*gc-stop* sys.gc::*frame-done* sys.gc::*insns* sys.gc::*insn-limit*
                              sys.gc::*frames* sys.gc::*frame-limit*)
            (both-slice cpu))))
  nil)

(defun sys.gc::gc-say-other ()
  "the summary's line of Starlet"
  (when (= *starlet-program* 1)
    (say 0 "run: Starlet: instructions " (udec *starlet-insns*) ", pc " (hex (arm-pc *starlet*) 8) ", unmapped accesses "
         (udec *starlet-unmapped*) ", MMU faults " (udec *starlet-mmu-faults*))
    (if (sys.gc::hw-ppc-in-reset-p)
        (say 0 "run: Broadway stands in reset")
        (say 0 "run: Broadway was let go")))
  nil)
