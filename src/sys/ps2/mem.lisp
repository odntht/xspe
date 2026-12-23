;;;; mem.lisp - the EE's memory map: RAM and its mirrors, the scratchpad, VU memories, the IOP's RAM, the I/O ranges; the bus the R5900 sees.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [EEUM] "Memory Map", ps2tek "EE Memory Map" [PS2TEK]. Physical:
;;;;
;;;;   #x00000000  32 MiB main RAM (mirrored up to #x0FFFFFFF)
;;;;   #x10000000  EE registers: timers, IPU, GIF, VIF0/1, the FIFOs, DMAC,
;;;;               INTC, SIF (io.lisp)
;;;;   #x11000000  VU0 micro (4 KiB), #x11004000 VU0 data (4 KiB),
;;;;   #x11008000  VU1 micro (16 KiB), #x1100C000 VU1 data (16 KiB)
;;;;   #x12000000  the GS's privileged registers (src/isa/gs/priv.lisp)
;;;;   #x1C000000  the IOP's 2 MiB RAM
;;;;   #x1FC00000  the boot ROM (absent: reads 0)
;;;;
;;;; Virtual: kseg0 (#x80000000) and kseg1 (#xA0000000) are the physical
;;;; space; kuseg is translated by the TLB, which the kernel fills at
;;;; boot with fixed mappings that games keep [PS2TEK] "TLB": RAM at 0,
;;;; its uncached mirror at #x20000000 and uncached accelerated one at
;;;; #x30000000, the registers, VU memories and GS at #x10000000-#x1FFFFFFF
;;;; one to one, and the 16 KiB scratchpad (SPR) at #x70000000. Those
;;;; mappings are applied here directly (the EE kernel is HLE, and games
;;;; do not write the TLB); a TLB miss is not raised (TODO).
;;;;
;;;; The core's flat guest memory (big-endian words, src/core/mem.lisp)
;;;; holds each of them at its physical address, the scratchpad at
;;;; #x70000000; the loader's staging (src/lib) is at #x60000000, out of
;;;; the EE's reach. The EE is little-endian: a value read is the byte
;;;; swap of the core's.

(in-package :sys.ps2)

;;; ---- code lines (the recompiler) -------------------------------------------------------------
;; A recompiler (src/rec/ps2.lisp) translates the EE's code from RAM; what it translated must not change under it.
;; It marks the 256-byte lines of RAM it read code from (*CODE-LINES*); a write into a marked line unmarks it and
;; queues it (*CODE-DIRTY*), and the recompiler drops the blocks that may hold its code before it runs another (all
;; of them when more lines were written than the queue holds: *CODE-OVERFLOW*), as the PS1's (src/sys/ps1/sched.lisp).
;; Every writer of guest memory in this package is this file's: MEM-WRITE, GUEST-MOVE, GUEST-ZERO and ISO-READ-RAW
;; shadow core's and lib's (package.lisp) and check the lines they write, so the EE's stores, the DMA channels, the
;; IPU, the SIF, the IOP's modules and the kernel's calls all count; a write elsewhere than the EE's RAM costs a
;; compare. A build whose CPU runs in its interpreter only (the interp switch) has none of this.
;; the lines, the queue, CODE-MARK, CODE-LINE-CHECK and CODE-RANGE-CHECK (core, DEFINE-CODE-WATCH)
(define-code-watch :base 0 :bytes #x2000000 :views (0 #x80000000)) ; the EE's RAM: 00000000h, kseg0

(defmacro code-write (p)
  "flat P was written (above)"
  `(build-case (:interp nil) (t (code-line-check ,p))))

(defmacro mem-write (n ea value &optional (order :be))
  "core's MEM-WRITE, its first and last byte's lines checked (above)"
  (let ((a (gensym "EA")))
    `(let ((,a (ldb (byte 32 0) ,ea)))
       (code-write ,a)
       ,@(when (> n 8) `((code-write (ldb (byte 32 0) (+ ,a ,(1- (ash n -3)))))))
       (core:mem-write ,n ,a ,value ,order))))

(defun guest-move (dst src n)
  "lib's GUEST-MOVE, the lines it writes checked (above)"
  (declare (type (unsigned-byte 32) dst src) (type (unsigned-byte 64) n))
  (build-case (:interp nil) (t (code-range-check dst n)))
  (lib:guest-move dst src n))

(defun guest-zero (ea n)
  "lib's GUEST-ZERO, the lines it writes checked (above)"
  (declare (type (unsigned-byte 32) ea) (type (unsigned-byte 64) n))
  (build-case (:interp nil) (t (code-range-check ea n)))
  (lib:guest-zero ea n))

(defun iso-read-raw (lba n ea)
  "lib's ISO-READ-RAW, the lines it writes checked (above)"
  (declare (type (unsigned-byte 32) lba n ea))
  (build-case (:interp nil) (t (code-range-check ea n)))
  (lib:iso-read-raw lba n ea))

(declaim (type mips *ee*))
(defvar *ee* (make-mips) "the EE's R5900 core")

(defconstant +ram-size+ #x2000000)
(defconstant +spr-flat+ #x70000000)
(defconstant +iop-flat+ #x1C000000)
(defconstant +iop-size+ #x200000)
(defconstant +vu0-micro+ #x11000000)
(defconstant +vu0-data+ #x11004000)
(defconstant +vu1-micro+ #x11008000)
(defconstant +vu1-data+ #x1100C000)

;; what a virtual address is: below 2^32 the flat address of memory; else
;; the kind (above bit 32) and the physical address of a device
(defconstant +map-io+ #x100000000)      ; EE registers, #x10000000-#x10FFFFFF
(defconstant +map-gs+ #x200000000)      ; GS privileged registers
(defconstant +map-none+ #x300000000)    ; nothing there: reads 0, writes are lost

(defun ee-phys-map (p)
  "the map of physical address P (29 bits)"
  (declare (type (unsigned-byte 32) p))
  (cond ((< p #x10000000) (logand p (- +ram-size+ 1)))
        ((< p #x11000000) (+ +map-io+ p))
        ((< p #x11010000) p)
        ((< p #x12000000) +map-none+)
        ((< p #x12002000) (+ +map-gs+ (- p #x12000000)))
        ((and (>= p #x1C000000) (< p #x1C200000)) p)
        (t +map-none+)))

(defun ee-map (va)
  "the map of virtual address VA: flat memory (< 2^32) or a device (MAP- kinds)"
  (declare (type (unsigned-byte 32) va))
  (if (< va #x80000000)
      (case (ash va -28)
        ((0 2 3) (logand va (- +ram-size+ 1)))
        (1 (ee-phys-map va))
        (7 (if (< (logand va #x0FFFFFFF) #x4000) (+ +spr-flat+ (logand va #x3FFF)) +map-none+))
        (t +map-none+))
      (if (< va #xC0000000)
          (ee-phys-map (logand va #x1FFFFFFF))
          +map-none+)))

;;; ---- RAM as the EE sees it (little-endian), at physical addresses ---------------------------

(defun ram-read8 (pa) (declare (type (unsigned-byte 32) pa)) (mem-read 8 pa))
(defun ram-read16 (pa) (declare (type (unsigned-byte 32) pa)) (bswap 16 (mem-read 16 pa)))
(defun ram-read32 (pa) (declare (type (unsigned-byte 32) pa)) (bswap 32 (mem-read 32 pa)))
(defun ram-read64 (pa) (declare (type (unsigned-byte 32) pa)) (bswap 64 (mem-read 64 pa)))
(defun ram-write8 (pa v) (declare (type (unsigned-byte 32) pa) (type (unsigned-byte 8) v)) (mem-write 8 pa v))
(defun ram-write16 (pa v) (declare (type (unsigned-byte 32) pa) (type (unsigned-byte 16) v)) (mem-write 16 pa (bswap 16 v)))
(defun ram-write32 (pa v) (declare (type (unsigned-byte 32) pa) (type (unsigned-byte 32) v)) (mem-write 32 pa (bswap 32 v)))
(defun ram-write64 (pa v) (declare (type (unsigned-byte 32) pa) (type (unsigned-byte 64) v)) (mem-write 64 pa (bswap 64 v)))

(defun ee-addr (va)
  "the flat address of the EE's virtual address VA when it is memory, else 0 (HLE arguments)"
  (declare (type (unsigned-byte 32) va))
  (let ((m (ee-map va)))
    (if (< m #x100000000) m 0)))

;;; ---- the bus (src/isa/mips/state.lisp, "A machine's bus") -------------------------------------

;; 1 while the IOP's R3000A runs (iopcpu.lisp): the bus is then its memory map
(declaim (type (unsigned-byte 8) *iop-bus*))
(defparameter *iop-bus* 0)

(defmacro define-ee-bus (n)
  (let ((read (intern (format nil "MIPS-BUS-READ~D" n) :isa.mips))
        (write (intern (format nil "MIPS-BUS-WRITE~D" n) :isa.mips)))
    `(progn
       (defun ,read (va)
         (declare (type (unsigned-byte 32) va))
         ,@(if (<= n 32)
               `((if (= *iop-bus* 1)
                     (iop-bus-read ,n va)
                     (progn
                       ,@(when (= n 32)
                           ;; a fetch after the EE's VCALLMS: VU0's program runs first (vu.lisp)
                           '((when (logbitp 0 (aref (mips-cop2c *ee*) 29)) (vu0-callms-pending))))
                       (ee-bus-read ,n va))))
               `((ee-bus-read ,n va))))
       ;; SB and SH give the data lines (src/isa/mips/bus.lisp): the value is
       ;; the byte or halfword of the access's lanes (little-endian), for the
       ;; EE's map as for the IOP's
       (defun ,write (va ,(if (< n 32) 'lines 'v))
         (declare (type (unsigned-byte 32) va) (type (unsigned-byte ,(max n 32)) ,(if (< n 32) 'lines 'v)))
         ,(let ((body (if (<= n 32)
                          `(if (= *iop-bus* 1) (iop-bus-write ,n va v) (ee-bus-write ,n va v))
                          `(ee-bus-write ,n va v))))
            (if (< n 32)
                `(let ((v (ldb (byte ,n (* 8 (logand va ,(- 4 (/ n 8))))) lines))) ,body)
                body))
         nil))))

(defmacro ee-bus-read (n va)
  `(if (< ,va +ram-size+)
       ,(if (= n 8) `(mem-read 8 ,va) `(bswap ,n (mem-read ,n ,va)))
       (let ((m (ee-map ,va)))
         (if (< m #x100000000)
             ,(if (= n 8) '(mem-read 8 m) `(bswap ,n (mem-read ,n m)))
             (ee-device-read m ,n)))))

(defmacro vu1-micro-note (p)
  "flat P, no RAM, is written: VU1's micro memory changes there (isa.vu's *VU-MICRO-WRITTEN*)"
  `(when (= (ash ,p -14) ,(ash +vu1-micro+ -14)) (setq isa.vu::*vu-micro-written* 1)))

(defmacro ee-bus-write (n va v)
  `(if (< ,va +ram-size+)
       ,(if (= n 8) `(mem-write 8 ,va ,v) `(mem-write ,n ,va (bswap ,n ,v)))
       (let ((m (ee-map ,va)))
         (if (< m #x100000000)
             (progn (vu1-micro-note m) ,(if (= n 8) `(mem-write 8 m ,v) `(mem-write ,n m (bswap ,n ,v))))
             (ee-device-write m ,n ,v)))))

(define-ee-bus 8)
(define-ee-bus 16)
(define-ee-bus 32)
(define-ee-bus 64)
(define-ee-bus 128)

(defun ee-device-read (m bits)
  "a read of BITS at device map M"
  (declare (type (unsigned-byte 64) m) (type (unsigned-byte 8) bits))
  (let ((kind (ash m -32)) (p (ldb (byte 32 0) m)))
    (case kind
      (1 (if (= bits 128)
             (logior (io-read64 p) (ash (io-read64 (+ p 8)) 64))
             (ldb (byte bits 0) (if (= bits 64) (io-read64 p) (ash (io-read32 (logand p #xFFFFFFFC)) (- (* 8 (logand p 3))))))))
      (2 (let ((v (gs-priv-read *gsm* p)))
           (if (>= bits 64) v (ldb (byte bits (* 8 (logand p 7))) v))))
      (t 0))))

(defun ee-device-write (m bits v)
  "a write of BITS of V at device map M"
  (declare (type (unsigned-byte 64) m) (type (unsigned-byte 8) bits) (type (unsigned-byte 128) v))
  (let ((kind (ash m -32)) (p (ldb (byte 32 0) m)))
    (case kind
      (1 (cond ((= bits 128) (io-write128 p (ldb (byte 64 0) v) (ldb (byte 64 64) v)))
               ((= bits 64) (io-write32 p (ldb (byte 32 0) v)) (io-write32 (+ p 4) (ldb (byte 32 32) v)))
               ((= bits 32) (io-write32 p (ldb (byte 32 0) v)))
               (t (let* ((a (logand p #xFFFFFFFC)) (sh (* 8 (logand p 3))))
                    (io-write32 a (dpb (ldb (byte bits 0) v) (byte bits sh) (io-read32 a)))))))
      (2 (gs-priv-write *gsm* p (ldb (byte 64 0) v) (if (>= bits 64) 64 32)))
      (t nil)))
  nil)

(defun mips-bus-read32-peek (va)
  "a word of memory at VA without touching a device (--peek)"
  (declare (type (unsigned-byte 32) va))
  (let ((a (ee-addr va))) (if (= a 0) 0 (ram-read32 a))))
