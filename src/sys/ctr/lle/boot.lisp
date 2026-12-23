;;;; boot.lisp - Nintendo 3DS LLE reset, FIRM parser/loader, and file loading.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ctr.lle)

(defun lle-reset ()
  "Reset all LLE subsystems and CPUs."
  (lle-zero-range +dsp-code+ #x80000)
  (lle-zero-range +arm9-itcm+ #x8000)
  (lle-zero-range +arm9-dtcm+ #x4000)
  (lle-zero-range +dsp-data+ #x40000)
  (lle-zero-range +arm9-wram+ #x180000)
  (lle-zero-range +axi-wram+ #x80000)
  (lle-zero-range +fcram-phys+ #x10000)
  (setq *linear-base* +fcram-phys+ *openrom-9* 0 *openrom-11* 0)
  (cfg-reset)
  (irq-reset)
  (pxi-reset)
  (crypto-reset)
  (dsp-reset)
  (io-reset)
  (arm-reset *arm11-0*)
  (arm-reset *arm11-1*)
  (arm-reset-of arm946e *arm9*)
  (dotimes (i 32)
    (setf (aref (arm-cp15 *arm11-0*) i) 0
          (aref (arm-cp15 *arm11-1*) i) 0
          (aref (arm-cp15 *arm9*) i) 0))
  (setf (arm-halted *arm11-0*) 0
        (arm-halted *arm11-1*) 0
        (arm-halted *arm9*) 0
        (arm-vbase *arm11-0*) 0
        (arm-vbase *arm11-1*) 0
        (arm-vbase *arm9*) 0
        (aref (arm-cp15 *arm11-0*) +cp15-mpidr+) 0
        (aref (arm-cp15 *arm11-1*) +cp15-mpidr+) 1
        ;; ARM946E-S reset TCM defaults: ITCM [0, 128 MiB) and DTCM [#xFFF00000, 16 KiB)
        (aref (arm-cp15 *arm9*) +cp15-control+) #x00050000
        (aref (arm-cp15 *arm9*) +cp15-itcm+) #x00000024
        (aref (arm-cp15 *arm9*) +cp15-dtcm+) #xFFF0000A)
  (setq *bus-master* 0 *arm11-1-awake* 0 *lle-stop* 0 *lle-fault* 0
        *lle-insns* 0 *lle-arm9-insns* 0 *lle-dsp-insns* 0
        *cpu-insns* 0 *ticks* 0 *vblanks* 0
        *lle-ticks* 0 *lle-next-vblank* +frame-ticks+
        *lle-frames* 0 *lle-unmapped* 0 *unanswered-n* 0
        *firm-arm11-entry* 0 *firm-arm9-entry* 0 *firm-ok* 0)
  nil)

(defmacro lle-set-hivecs (cpu)
  (if (a32-has :cp15)
      `(progn
         (setf (aref (arm-cp15 ,cpu) +cp15-control+)
               (logior (aref (arm-cp15 ,cpu) +cp15-control+) #x2000))
         (setf (arm-vbase ,cpu) #xFFFF0000))
      'nil))

(defun lle-coldboot-reset ()
  "Initialize ARM9/ARM11 reset vectors to #xFFFF0000 (SVC mode, IRQ+FIQ masked, CP15 HIVECS) and wake Core 1."
  (setf (arm-pc *arm11-0*) #xFFFF0000
        (arm-cpsr *arm11-0*) #xD3
        (arm-halted *arm11-0*) 0
        (arm-pc *arm11-1*) #xFFFF0000
        (arm-cpsr *arm11-1*) #xD3
        (arm-halted *arm11-1*) 0
        (arm-pc *arm9*) #xFFFF0000
        (arm-cpsr *arm9*) #xD3
        (arm-halted *arm9*) 0
        (aref (arm-cp15 *arm11-0*) +cp15-mpidr+) 0
        (aref (arm-cp15 *arm11-1*) +cp15-mpidr+) 1)
  (lle-set-hivecs *arm11-0*)
  (lle-set-hivecs *arm11-1*)
  (lle-set-hivecs *arm9*)
  (when (and (< *tmio-sd-fh* 0) (= *tmio-sd-size* 0))
    (tmio-sd-set-absent-quiet))
  (setq *bus-master* 0 *arm11-1-awake* 1)
  nil)

(defconstant +firm-max+ #x400000)       ; a FIRM partition's size, and [FASTBOOT3DS]'s limit (arm9/firm.h)

(defun lle-parse-firm (ea size)
  "Validate FIRM header at EA of SIZE bytes; -> 1 on valid header, else 0."
  (declare (type u32 ea size))
  (if (or (< size #x200) (/= (mem-read 32 ea :le) #x4D524946))
      0
      (progn
        (setq *firm-arm11-entry* (mem-read 32 (+ ea #x08) :le)
              *firm-arm9-entry*  (mem-read 32 (+ ea #x0C) :le)
              *firm-ok* 1)
        1)))

(defun firm-section-bad (ea size k)
  "is section K of the FIRM at EA not inside its SIZE bytes, or without the SHA-256 that its header gives? -> 1, said, or 0"
  (declare (type u32 ea size k))
  (let* ((hdr (+ ea #x40 (* k #x30))) (off (mem-read 32 hdr :le)) (sz (mem-read 32 (+ hdr #x08) :le)))
    (declare (type u32 hdr off sz))
    (cond
      ((= sz 0) 0)
      ((or (< off #x200) (> off size) (> sz (- size off)))
       (say 0 "ctr: the FIRM's section " (udec k) " is " (hex sz 8) "h bytes at " (hex off 8) "h, outside its file of "
            (hex size 8) "h")
       1)
      (t
       (let ((d (stage-alloc 32)) (bad 0))
         (declare (type u32 d) (type u8 bad))
         (sha256-message (+ ea off) sz d)
         (dotimes (i 32)
           (when (/= (mem-read 8 (+ d i)) (mem-read 8 (+ hdr #x10 i))) (setq bad 1)))
         (when (= bad 1) (say 0 "ctr: the FIRM's section " (udec k) " has not the SHA-256 that its header gives"))
         bad)))))

(defun lle-check-firm (ea size)
  "a FIRM file of SIZE bytes at EA, as a boot manager checks one ([GODMODE9] arm9/source/game/firm.c, ValidateFirm): -> 1, or
   0 and why. Its RSA signature is not looked at: the ROM's key is not here."
  (declare (type u32 ea size))
  (cond
    ((= (lle-parse-firm ea size) 0) (say 0 "ctr: not a FIRM: its first word is not FIRM") 0)
    ((= *firm-arm9-entry* 0) (say 0 "ctr: the FIRM has no entry for the ARM9") 0)
    (t (dotimes (k 4)
         (when (= (firm-section-bad ea size k) 1) (return-from lle-check-firm 0)))
       1)))

(defun lle-load-firm-mem (ea size)
  "The FIRM at flat EA copied to its places and both CPUs at its entries (openrom.lisp, FIRM-START); -> 1 or 0. The ARM9
   copies every section; a section's copy method (+0Ch) says what with, 0 the NDMA, 1 the XDMA, 2 the CPU ([GODMODE9]
   arm9/source/game/firm.h, [FASTBOOT3DS] source/arm9/firm.c), which makes no difference here."
  (declare (type u32 ea size))
  (if (= (lle-parse-firm ea size) 0)
      0
      (progn
        (dotimes (s 4)
          (let* ((hdr (+ ea #x40 (* s #x30)))
                 (off (mem-read 32 hdr :le))
                 (addr (mem-read 32 (+ hdr #x04) :le))
                 (sz (mem-read 32 (+ hdr #x08) :le)))
            (declare (type u32 hdr off addr sz))
            (when (and (> sz 0) (<= (+ off sz) size))
              (dotimes (j sz)
                (lle-write8 1 (wrap 32 (+ addr j)) (mem-read 8 (+ ea off j)))))))
        (firm-start *firm-arm11-entry* *firm-arm9-entry*)
        1)))

(defun lle-load-file (path len dst max-bytes)
  "Load binary file PATH (length LEN) into flat DST up to MAX-BYTES; -> bytes read or < 0."
  (declare (type u32 path len dst max-bytes))
  (let ((fd (host-file-open path len)))
    (declare (type s32 fd))
    (if (< fd 0)
        -1
        (let* ((fsz (host-file-size fd))
               (to-read (if (<= fsz 0) 0 (if (< fsz max-bytes) fsz max-bytes)))
               (off 0))
          (declare (type s64 fsz to-read) (type u32 off))
          (loop while (< off to-read)
                do (let* ((rem (- to-read off))
                          (chunk (if (< rem #x4000) rem #x4000))
                          (rd (host-file-read fd off (+ dst off) chunk)))
                     (declare (type s64 rem chunk rd))
                     (when (<= rd 0) (return))
                     (setq off (+ off rd))))
          (host-file-close fd)
          to-read))))
