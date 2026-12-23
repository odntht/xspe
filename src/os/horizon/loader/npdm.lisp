;;;; npdm.lisp - the program's metadata, main.npdm.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An NPDM (Switchbrew "NPDM"): "META", the flags at 0x0C (bit 0: 64-bit
;;;; instructions; bits 1-3: the address space type, 3 for 39 bits), the main
;;;; thread's priority at 0x0E and core at 0x0F, the system resource size at
;;;; 0x14 ([SCARLETNX] src/nx/runtime/main.c), its stack size at 0x1C, the
;;;; name at 0x20 (16 bytes), the ACI's offset and size at 0x70 and 0x74; the
;;;; ACI, "ACI0", has the program id at 0x10 and kernel capabilities at
;;;; 0x30 and 0x34 (ThreadInfo: bits 0-3 = 7; [SCARLETNX] src/nx/runtime/main.c,
;;;; read_npdm); the ACID's offset and size at 0x78 and 0x7C. A program
;;;; without one gets the defaults of params.lisp (ScarletNX's default_npdm,
;;;; after Eden's program_metadata.cpp, GetDefault). The FAC and the SAC are
;;;; not read yet.
;;;;
;;;; The ACID tells the machine (params.lisp, +ACID-MAGIC+): its magic at
;;;; this build's offset is this machine's program; at the other machine's
;;;; (+ACID-MAGIC-OTHER+) it is refused by name, once, FMT-E-UNSUPPORTED;
;;;; at neither, the NPDM is malformed. An NPDM with no ACID (a size of 0)
;;;; tells no machine, and is read as this one's.

(in-package :os.horizon)

(declaim (type u8 *npdm-is64* *npdm-aspace* *npdm-prio* *npdm-core* *npdm-ounce*)
         (type u32 *npdm-stack* *npdm-name* *npdm-sysres*)
         (type u64 *npdm-title* *npdm-core-mask* *npdm-prio-mask*))
(defparameter *npdm-is64* 1)
(defparameter *npdm-aspace* 3)
(defparameter *npdm-prio* 44)
(defparameter *npdm-core* 0)
(defparameter *npdm-ounce* 0)
(defparameter *npdm-stack* +stack-size-default+)
(defparameter *npdm-title* 0)
(defparameter *npdm-name* 0)    ; the staged NPDM's name field (16 bytes), or 0
(defparameter *npdm-sysres* 0)  ; the system resource size: GetInfo 16, and what 21 and 22 leave out
(defparameter *npdm-core-mask* #xF)                    ; cores 0-3 until ThreadInfo capability says
(defparameter *npdm-prio-mask* #xFFFFFFFFFFFFFFF0)     ; priorities 4-63 until ThreadInfo capability says

(defun npdm-default ()
  (setq *npdm-is64* 1 *npdm-aspace* 3 *npdm-prio* 44 *npdm-core* 0 *npdm-ounce* 0
        *npdm-stack* +stack-size-default+ *npdm-title* 0 *npdm-name* 0 *npdm-sysres* 0
        *npdm-core-mask* #xF *npdm-prio-mask* #xFFFFFFFFFFFFFFF0))

(defmacro say-acid-other ()
  `(say 0 "npdm: refused: the NPDM is " ,*acid-other*))

(defun npdm-acid-at (f acid acid-size at)
  "whether the ACID of ACID-SIZE bytes at F + ACID has its magic at AT"
  (declare (type u32 f acid acid-size at))
  (and (>= acid-size (+ at 4)) (bytes= (+ f acid at) "ACID")))

(defun npdm-acid-check (f size)
  "the ACID of the NPDM of SIZE bytes staged at F: this machine's, or none ->
   FMT-OK; the other machine's -> FMT-E-UNSUPPORTED (said); else FMT-E-FORMAT"
  (declare (type u32 f size))
  (let ((acid (f32 f #x78)) (acid-size (f32 f #x7C)))
    (when (and (/= acid-size 0) (<= acid size) (<= acid-size (- size acid))
               (npdm-acid-at f acid acid-size #x300))
      (setq *npdm-ounce* 1))
    (cond ((= acid-size 0) fmt-ok)
          ((or (> acid size) (> acid-size (- size acid))) fmt-e-format)
          ((npdm-acid-at f acid acid-size +acid-magic+) fmt-ok)
          ((npdm-acid-at f acid acid-size +acid-magic-other+) (say-acid-other) fmt-e-unsupported)
          (t fmt-e-format))))

(defun npdm-caps-read (base aci-size)
  "read ThreadInfo capability from ACI0 at BASE (ACI-SIZE bytes) ([SCARLETNX] src/nx/runtime/main.c, read_npdm)"
  (declare (type u32 base aci-size))
  (when (>= aci-size #x38)
    (let ((caps (f32 base #x30)) (caps-size (f32 base #x34)))
      (declare (type u32 caps caps-size))
      (when (and (< caps aci-size) (<= caps-size (- aci-size caps)))
        (let ((i 0))
          (declare (type u32 i))
          (loop while (<= (+ i 4) caps-size) do
            (let ((cap (f32 base (+ caps i))))
              (declare (type u32 cap))
              (when (= (logand cap #xF) 7)
                (let ((lowest (ldb (byte 6 4) cap))
                      (highest (ldb (byte 6 10) cap))
                      (min-core (ldb (byte 8 16) cap))
                      (max-core (ldb (byte 8 24) cap)))
                  (declare (type u32 lowest highest min-core max-core))
                  (if (or (> highest lowest) (> min-core max-core) (>= max-core +cores+))
                      (say 0 "npdm: its thread capability " (hex cap 8)
                           " is not one the kernel takes, the defaults apply")
                      (let ((cmask (logand (wrap 64 (- (ash 2 max-core) 1))
                                           (lognot (wrap 64 (- (ash 1 min-core) 1)))))
                            (pmask (logand (if (= lowest 63)
                                               #xFFFFFFFFFFFFFFFF
                                               (wrap 64 (- (ash 2 lowest) 1)))
                                           (lognot (wrap 64 (- (ash 1 highest) 1))))))
                        (declare (type u64 cmask pmask))
                        (setq *npdm-core-mask* cmask *npdm-prio-mask* pmask))))
                (return)))
            (setq i (+ i 4))))))))

(defun npdm-read (f size)
  "read the NPDM of SIZE bytes staged at F -> FMT-OK, or FMT-E-FORMAT"
  (declare (type u32 f size))
  (npdm-default)
  (if (or (< size #x80) (> size #x4000) (not (bytes= f "META")))
      fmt-e-format
      (let ((aci (f32 f #x70)) (aci-size (f32 f #x74)))
        (if (or (> aci size) (> aci-size (- size aci)) (< aci-size #x18) (not (bytes= (+ f aci) "ACI0")))
            fmt-e-format
            (let ((flags (mem-read 8 (+ f #x0C)))
                  (stack (f32 f #x1C)))
              (setq *npdm-is64* (logand flags 1)
                    *npdm-aspace* (logand (ash flags -1) 7)
                    *npdm-prio* (mem-read 8 (+ f #x0E))
                    *npdm-core* (mem-read 8 (+ f #x0F))
                    *npdm-sysres* (f32 f #x14)
                    *npdm-stack* (if (= stack 0) +stack-size-default+ stack)
                    *npdm-name* (+ f #x20)
                    *npdm-title* (logior (f32 f (+ aci #x10)) (ash (f32 f (+ aci #x14)) 32)))
              (npdm-caps-read (+ f aci) aci-size)
              (npdm-acid-check f size))))))

;;; ---- active process address space regions (39-bit 64-bit vs 32-bit) ------------------------

(defun aspace-end ()
  "upper bound of the active process's address space (4 GiB for 32-bit, 2^+aspace-bits+ for 64-bit)"
  (if (= *npdm-is64* 0) #x100000000 (ash 1 +aspace-bits+)))

(defun aspace-say ()
  "a build's smaller address space said, with the console's (cmake/guestspace.cmake)"
  (when (/= +aspace-bits+ 39)
    (say 0 "horizon: the guest's address space is " (udec (ash +aspace-top+ -30)) " GiB (" (udec +aspace-bits+)
         " bits), not the console's 512 GiB (39 bits): the build's XSPE_GUEST_SPACE_BITS")))

(defun aspace-code-end ()
  "upper bound of the active process's code region (1 GiB for 32-bit, +code-end+ for 64-bit)"
  (if (= *npdm-is64* 0) #x40000000 +code-end+))

(defun aspace-aslr-base ()
  (if (= *npdm-is64* 0) #x00200000 +aslr-region-base+))

(defun aspace-aslr-size ()
  (if (= *npdm-is64* 0) #xFFE00000 (- +aslr-region-end+ +aslr-region-base+)))

(defun aspace-alias-base ()
  (if (= *npdm-is64* 0)
      (if (= *npdm-aspace* 2) 0 #x40000000)
      +alias-region-base+))

(defun aspace-alias-size ()
  (if (= *npdm-is64* 0)
      (if (= *npdm-aspace* 2) 0 #x40000000)
      +alias-region-size+))

(defun aspace-heap-base ()
  (if (= *npdm-is64* 0) #x80000000 +heap-region-base+))

(defun aspace-heap-size ()
  (if (= *npdm-is64* 0)
      (if (= *npdm-aspace* 2) #x80000000 #x40000000)
      +heap-region-size+))

(defun aspace-stack-base ()
  (if (= *npdm-is64* 0) 0 +stack-region-base+))

(defun aspace-stack-size ()
  (if (= *npdm-is64* 0) 0 +stack-region-size+))

(defun aspace-kern-base ()
  (if (= *npdm-is64* 0) 0 (+ +stack-region-base+ +stack-region-size+)))

(defun aspace-kern-size ()
  (if (= *npdm-is64* 0) 0 (ash 1 30)))
