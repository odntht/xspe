;;;; dol.lisp - DOL and GCM disc image loader, and the CPU and low memory as the IPL/apploader leaves them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A DOL ([DOLPHIN] Source/Core/Core/Boot/DolReader.cpp) is a header of
;;;; 100h bytes, big-endian: the file offsets of 7 text and 11 data
;;;; sections (00, 1C), their addresses (48, 64) and sizes (90, AC), the
;;;; BSS's address and size (D8, DC) and the entry (E0). Each section is
;;;; copied to MEM1 at its address's physical one (the BATs' 80000000h and
;;;; C0000000h both map MEM1 from 0: the address without its top two
;;;; bits), and the BSS zeroed; a section or a BSS outside MEM1 or the file
;;;; is refused, said.
;;;;
;;;; A GameCube disc image (.iso / .gcm, [DOLPHIN] Boot/Boot_BS2Emu.cpp)
;;;; carries the magic word C2339F3Dh at 1Ch, the main DOL offset at 420h,
;;;; the FST offset, size and max size at 424h-42Ch, and bi2.bin at 440h
;;;; (8 KiB). In HLE mode, the disc image is mounted in the disc interface
;;;; (di.lisp: cover closed, DMA reads live) while the loader acts as the
;;;; apploader: it streams the main DOL into MEM1, places the FST and
;;;; bi2.bin at the top of MEM1, copies the 32-byte disc header to 0000h
;;;; and populates the OS arena/FST/BI2 globals (30h-3Ch, F0h, F4h).
;;;;
;;;; No IPL runs (the hle mode). The program starts as the IPL leaves a
;;;; program it boots ([DOLPHIN] Boot/Boot_BS2Emu.cpp, the executable's
;;;; boot in Boot.cpp: SetupMSR, SetupHID, SetupBAT, SetupGCMemory,
;;;; CopyDefaultExceptionHandlers):
;;;;
;;;;   MSR    FP, IR, DR, RI
;;;;   HID0   #x0011C464 (BHT, BTIC, DCFA, DCE, ICE, NHR, DPM, DCFI written:
;;;;          it reads 0), HID1 #x80000000, HID2 #xE0000000 (LSQE, WPE, PSE)
;;;;   BATs   IBAT0, DBAT0 80000000h -> 0 (256 MiB, cached), DBAT1
;;;;          C0000000h -> 0 (256 MiB, cache-inhibited, guarded)
;;;;   low memory  0D15EA5Eh at 20 (booted by the boot ROM), MEM1's size at
;;;;          28, the console type at 2C (3: a retail console, the
;;;;          revision C Flipper's, pi.lisp), NTSC at CC, ARAM's size at D0,
;;;;          the bus's and the core's clocks at F8 and FC; rfi at 300, 800
;;;;          and C00 (the default DSI, FP unavailable and system call
;;;;          handlers)
;;;;   pc     the entry
;;;;
;;;; [DOLPHIN] gives the console type of a development kit (it notes games
;;;; that fail with the retail ID); this machine is a retail console.

(in-package :sys.gc)

(declaim (type u32 *dol-entry* *dol-ea* *gcm-arena-lo* *gcm-arena-hi* *gcm-fst-addr* *gcm-fst-size*
               *gcm-bi2-addr* *gcm-sim-mem*)
         (type u8 *gcm-boot*)
         (type (simple-array (unsigned-byte 8) (32)) *gcm-hdr*))
(defparameter *dol-entry* 0)
(defparameter *dol-ea* 0)              ; standalone DOL file in staging memory
(defparameter *gcm-boot* 0)            ; 1 when booted from a GameCube disc image (.iso/.gcm/.rvz/.wia)
(defparameter *gcm-arena-lo* 0)
(defparameter *gcm-arena-hi* 0)
(defparameter *gcm-fst-addr* 0)
(defparameter *gcm-fst-size* 0)
(defparameter *gcm-bi2-addr* 0)
(defparameter *gcm-sim-mem* +mem1-size+)
(defparameter *gcm-hdr* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))

(defun dol-phys (a)
  "a DOL section's address in MEM1"
  (declare (type u32 a))
  (logand a #x3FFFFFFF))

(defun dol-ram-ok (pa size)
  "does SIZE bytes at physical PA fit in MEM1, or in MEM2 on Wii?"
  (declare (type u32 pa size))
  (or (= size 0)
      (<= (+ pa size) +mem1-size+)
      (and (= +gc-wii+ 1) (>= pa +mem2-base+) (<= (+ pa size) (+ +mem2-base+ +mem2-size+)))))

(defun dol-section-ok (off addr size file-size)
  (declare (type u32 off addr size file-size))
  (or (= size 0)
      (and (<= (+ off size) file-size) (dol-ram-ok (dol-phys addr) size))))

;; the header's word at O of the DOL at D
(defmacro dol-word (o) `(mem-read 32 (+ d ,o)))

(defun dol-load-from-handle (h dol-off dol-max)
  "stream a DOL starting at DOL-OFF inside open host file H (DOL-MAX bytes available) into RAM -> 0 or error"
  (declare (type u32 h) (type u64 dol-off dol-max))
  (when (< dol-max #x100)
    (say 0 "dol: DOL in disc image is truncated (" (udec dol-max) " bytes)")
    (return-from dol-load-from-handle fmt-e-format))
  (when (= *di-hdr-buf* 0) (setq *di-hdr-buf* (stage-alloc #x440)))
  (let ((got (di-image-read h dol-off *di-hdr-buf* #x100)))
    (declare (type s64 got))
    (when (/= got #x100)
      (say 0 "dol: cannot read DOL header at disc offset " (hex dol-off 8))
      (return-from dol-load-from-handle fmt-e-io)))
  (let ((d *di-hdr-buf*) (bad 0) (max-end 0))
    (declare (type u32 d max-end) (type u8 bad))
    ;; Zero BSS before copying sections: Metrowerks DOL BSS spans .bss through
    ;; .sbss2 overlapping initialized .sdata/.sdata2 (matching IPL/apploader and Dolphin DolReader.cpp).
    (let* ((bss (dol-word #xD8)) (bss-size (dol-word #xDC)) (bpa (dol-phys bss)))
      (declare (type u32 bss bss-size bpa))
      (if (not (dol-ram-ok bpa bss-size))
          (progn (say 0 "dol: the BSS (" (hex bss 8) ", " (udec bss-size) " bytes) is outside RAM")
                 (setq bad 1))
          (progn
            (dotimes (k bss-size) (gc-write8 (+ bpa k) 0))
            (when (and (> bss-size 0) (< bpa +mem1-size+) (> (+ bpa bss-size) max-end))
              (setq max-end (+ bpa bss-size))))))
    (dotimes (i 18)
      (let* ((off (dol-word (* 4 i))) (addr (dol-word (+ #x48 (* 4 i)))) (sz (dol-word (+ #x90 (* 4 i))))
             (pa (dol-phys addr)))
        (declare (type u32 off addr sz pa))
        (if (or (= sz 0) (and (<= (+ (the u64 off) (the u64 sz)) dol-max) (dol-ram-ok pa sz)))
            (unless (= sz 0)
              (when (/= (di-dma-read-handle h (+ dol-off (the u64 off)) pa sz) 0) (setq bad 1))
              (when (and (< pa +mem1-size+) (> (+ pa sz) max-end)) (setq max-end (+ pa sz))))
            (progn
              (say 0 "dol: section " (udec i) " (offset " (hex off 8) ", address " (hex addr 8) ", "
                   (udec sz) " bytes) is outside the disc or RAM")
              (setq bad 1)))))
    (setq *dol-entry* (dol-word #xE0)
          *gcm-arena-lo* (logior #x80000000 (min +mem1-size+ (logand (+ max-end 31) #xFFFFFFE0))))
    (if (= bad 1) fmt-e-format 0)))

(defun gcm-load-handle (h size)
  "mount a GameCube disc image (.iso/.gcm/.rvz/.wia) from open handle H (SIZE bytes) and HLE-boot its main DOL -> 0 or error"
  (declare (type s32 h) (type u64 size))
  (unless (di-mount-handle h size)
    (say 0 "gcm: invalid or unsupported RVZ/WIA image")
    (return-from gcm-load-handle fmt-e-format))
  (setq size *di-size*)
  (let ((hu (wrap 32 h)))
    (declare (type u32 hu))
    (when (or (/= (di-image-read hu 0 *di-hdr-buf* #x440) #x440)
              (/= (mem-read 32 (+ *di-hdr-buf* #x1C)) +gcm-magic+))
      (di-unmount)
      (say 0 "gcm: cannot read boot header (0440h bytes)")
      (return-from gcm-load-handle fmt-e-io))
    (dotimes (i 32) (setf (aref *gcm-hdr* i) (mem-read 8 (+ *di-hdr-buf* i))))
    (let* ((dol-off (mem-read 32 (+ *di-hdr-buf* #x420)))
           (fst-off (mem-read 32 (+ *di-hdr-buf* #x424)))
           (fst-size (mem-read 32 (+ *di-hdr-buf* #x428)))
           (fst-max (mem-read 32 (+ *di-hdr-buf* #x42C)))
           (fst-span (max fst-size fst-max))
           (top-pa +mem1-size+))
      (declare (type u32 dol-off fst-off fst-size fst-max fst-span top-pa))
      (when (or (< dol-off #x440) (>= (the u64 dol-off) size))
        (di-unmount)
        (say 0 "gcm: main DOL offset " (hex dol-off 8) " is outside the disc (" (udec size) " bytes)")
        (return-from gcm-load-handle fmt-e-format))
      (let ((r (dol-load-from-handle hu (the u64 dol-off) (- size (the u64 dol-off)))))
        (declare (type s32 r))
        (when (/= r 0)
          (di-unmount)
          (return-from gcm-load-handle r)))
      (if (> fst-size 0)
          (if (and (<= (+ (the u64 fst-off) (the u64 fst-size)) size)
                   (<= fst-span (- +mem1-size+ #x4000)))
              (let ((fst-pa (logand (- +mem1-size+ fst-span) #xFFFFFFE0)))
                (declare (type u32 fst-pa))
                (when (/= (di-dma-read (the u64 fst-off) fst-pa fst-size) 0)
                  (di-unmount)
                  (say 0 "gcm: cannot read FST at " (hex fst-off 8))
                  (return-from gcm-load-handle fmt-e-io))
                (setq *gcm-fst-addr* (logior #x80000000 fst-pa)
                      *gcm-fst-size* fst-span
                      top-pa fst-pa))
              (progn
                (di-unmount)
                (say 0 "gcm: FST (" (hex fst-off 8) ", " (udec fst-size) " bytes) is outside the disc or MEM1")
                (return-from gcm-load-handle fmt-e-format)))
          (setq *gcm-fst-addr* 0 *gcm-fst-size* 0))
      (if (and (>= size #x2440) (>= top-pa #x6000))
          (let ((bi2-pa (logand (- top-pa #x2000) #xFFFFFFE0)))
            (declare (type u32 bi2-pa))
            (when (/= (di-dma-read #x440 bi2-pa #x2000) 0)
              (di-unmount)
              (say 0 "gcm: cannot read bi2.bin")
              (return-from gcm-load-handle fmt-e-io))
            (let ((sim (mem-read 32 (+ bi2-pa 4))))
              (declare (type u32 sim))
              (setq *gcm-sim-mem* (if (/= sim 0) sim +mem1-size+)
                    *gcm-bi2-addr* (logior #x80000000 bi2-pa)
                    top-pa bi2-pa)))
          (setq *gcm-bi2-addr* 0 *gcm-sim-mem* +mem1-size+))
      (setq *gcm-arena-hi* (logior #x80000000 top-pa)
            *gcm-boot* 1)
      (say 1 "gcm: " (udec size) " bytes, dol " (hex dol-off 8) ", fst " (hex fst-off 8)
           " (" (udec fst-size) " bytes), entry " (hex *dol-entry* 8))
      0)))

(defun wii-dol-load (dol-off)
  "stream a DOL from logical offset DOL-OFF of the open Wii partition into MEM1/MEM2 -> 0 or error"
  (declare (type u64 dol-off))
  (when (= *di-hdr-buf* 0) (setq *di-hdr-buf* (stage-alloc #x440)))
  (when (/= (wii-part-read dol-off *di-hdr-buf* #x100) 0)
    (say 0 "wii: cannot read DOL header at partition offset " (hex dol-off 8))
    (return-from wii-dol-load fmt-e-io))
  (let ((d *di-hdr-buf*) (bad 0) (max-end 0))
    (declare (type u32 d max-end) (type u8 bad))
    ;; Zero BSS before copying sections: Metrowerks DOL BSS spans .bss through
    ;; .sbss2 overlapping initialized .sdata/.sdata2 (matching IPL/apploader and Dolphin DolReader.cpp).
    (let* ((bss (dol-word #xD8)) (bss-size (dol-word #xDC)) (bpa (dol-phys bss)))
      (declare (type u32 bss bss-size bpa))
      (if (not (dol-ram-ok bpa bss-size))
          (progn (say 0 "wii: the BSS (" (hex bss 8) ", " (udec bss-size) " bytes) is outside RAM")
                 (setq bad 1))
          (progn
            (dotimes (k bss-size) (gc-write8 (+ bpa k) 0))
            (when (and (> bss-size 0) (< bpa +mem1-size+) (> (+ bpa bss-size) max-end))
              (setq max-end (+ bpa bss-size))))))
    (dotimes (i 18)
      (let* ((off (dol-word (* 4 i))) (addr (dol-word (+ #x48 (* 4 i)))) (sz (dol-word (+ #x90 (* 4 i))))
             (pa (dol-phys addr)))
        (declare (type u32 off addr sz pa))
        (if (or (= sz 0) (dol-ram-ok pa sz))
            (unless (= sz 0)
              (when (/= (wii-part-dma-read (+ dol-off (the u64 off)) pa sz) 0) (setq bad 1))
              (when (and (< pa +mem1-size+) (> (+ pa sz) max-end)) (setq max-end (+ pa sz))))
            (progn
              (say 0 "wii: DOL section " (udec i) " (offset " (hex off 8) ", address " (hex addr 8) ", "
                   (udec sz) " bytes) is outside RAM")
              (setq bad 1)))))
    (setq *dol-entry* (dol-word #xE0)
          *gcm-arena-lo* (logior #x80000000 (min +mem1-size+ (logand (+ max-end 31) #xFFFFFFE0))))
    (if (= bad 1) fmt-e-format 0)))

(defun wii-disc-load-handle (h size)
  "mount a Wii disc image from open handle H (SIZE bytes), open its DATA partition, and HLE-boot its main DOL -> 0 or error"
  (declare (type s32 h) (type u64 size))
  (unless (di-mount-handle h size)
    (say 0 "wii: invalid or unsupported disc image")
    (return-from wii-disc-load-handle fmt-e-format))
  ;; before anything past the disc's header is read (the check of a WBFS container has looked at the partition table,
  ;; which is not encrypted)
  (when (= (wii-key-missing) 1)
    (di-unmount)
    (return-from wii-disc-load-handle fmt-e-nokey))
  (setq size *di-size*)
  (let ((part-off (wii-find-data-partition)))
    (declare (type u64 part-off))
    (when (or (= part-off 0) (/= (wii-open-partition part-off) 0))
      (di-unmount)
      (say 0 "wii: cannot find or open DATA partition")
      (return-from wii-disc-load-handle fmt-e-format)))
  (when (/= (wii-part-read 0 *di-hdr-buf* #x440) 0)
    (di-unmount)
    (say 0 "wii: cannot read partition boot.bin (0440h bytes)")
    (return-from wii-disc-load-handle fmt-e-io))
  (dotimes (i 32) (setf (aref *gcm-hdr* i) (mem-read 8 (+ *di-hdr-buf* i))))
  ;; Wii boot.bin 0420h..042Ch store 4-byte word offsets and sizes (<< 2)
  (let* ((dol-off (ash (the u64 (mem-read 32 (+ *di-hdr-buf* #x420))) 2))
         (fst-off (ash (the u64 (mem-read 32 (+ *di-hdr-buf* #x424))) 2))
         (fst-size (ash (mem-read 32 (+ *di-hdr-buf* #x428)) 2))
         (fst-max (ash (mem-read 32 (+ *di-hdr-buf* #x42C)) 2))
         (fst-span (max fst-size fst-max))
         (top-pa +mem1-size+))
    (declare (type u64 dol-off fst-off) (type u32 fst-size fst-max fst-span top-pa))
    (when (< dol-off #x440)
      (di-unmount)
      (say 0 "wii: main DOL offset " (hex dol-off 8) " is invalid")
      (return-from wii-disc-load-handle fmt-e-format))
    (let ((r (wii-dol-load dol-off)))
      (declare (type s32 r))
      (when (/= r 0)
        (di-unmount)
        (return-from wii-disc-load-handle r)))
    (if (> fst-size 0)
        (if (<= fst-span (- +mem1-size+ #x4000))
            (let ((fst-pa (logand (- +mem1-size+ fst-span) #xFFFFFFE0)))
              (declare (type u32 fst-pa))
              (when (/= (wii-part-dma-read fst-off fst-pa fst-size) 0)
                (di-unmount)
                (say 0 "wii: cannot read FST at " (hex fst-off 8))
                (return-from wii-disc-load-handle fmt-e-io))
              (setq *gcm-fst-addr* (logior #x80000000 fst-pa)
                    *gcm-fst-size* fst-span
                    top-pa fst-pa))
            (progn
              (di-unmount)
              (say 0 "wii: FST (" (hex fst-off 8) ", " (udec fst-size) " bytes) does not fit in MEM1")
              (return-from wii-disc-load-handle fmt-e-format)))
        (setq *gcm-fst-addr* 0 *gcm-fst-size* 0))
    (if (>= top-pa #x6000)
        (let ((bi2-pa (logand (- top-pa #x2000) #xFFFFFFE0)))
          (declare (type u32 bi2-pa))
          (if (= (wii-part-dma-read #x440 bi2-pa #x2000) 0)
              (let ((sim (mem-read 32 (+ bi2-pa 4))))
                (declare (type u32 sim))
                (setq *gcm-sim-mem* (if (/= sim 0) sim +mem1-size+)
                      *gcm-bi2-addr* (logior #x80000000 bi2-pa)
                      top-pa bi2-pa))
              (setq *gcm-bi2-addr* 0 *gcm-sim-mem* +mem1-size+)))
        (setq *gcm-bi2-addr* 0 *gcm-sim-mem* +mem1-size+))
    (setq *gcm-arena-hi* (logior #x80000000 top-pa)
          *gcm-boot* 1)
    (say 1 "wii: disc " (udec size) " bytes, part " (hex *wii-part-off* 8) ", dol " (hex dol-off 8)
         ", fst " (hex fst-off 8) " (" (udec fst-size) " bytes), entry " (hex *dol-entry* 8))
    0))

(declaim (notinline dol-load-other))
(defun dol-load-other (h size hdr)
  "a file DOL-LOAD does not know by its disc's magic: H open, SIZE bytes, its first 32 at HDR -> 1 taken by another CPU
   of the machine, 0 not (it is read as a DOL), else an error, said (src/sys/wii/lle/run.lisp defines it again)"
  (declare (type u32 h hdr) (type u64 size) (ignore h size hdr))
  0)

(defun dol-load (path-arg)
  "the DOL or GameCube disc image (.iso/.gcm/.rvz/.wia) named by command-line argument PATH-ARG into RAM -> 0, or an error (said)"
  (declare (type u32 path-arg))
  (setq *gcm-boot* 0 *gcm-arena-lo* 0 *gcm-arena-hi* 0 *gcm-fst-addr* 0 *gcm-fst-size* 0
        *gcm-bi2-addr* 0 *gcm-sim-mem* +mem1-size+)
  (let* ((name (stage-alloc 4096))
         (len (host-arg path-arg name 4000))
         (h (if (< len 0) -1 (host-file-open name (wrap 32 len)))))
    (declare (type u32 name) (type s32 len h))
    (cond ((< len 0) (say 0 "dol: no image was named (argument " (udec path-arg) ")") fmt-e-io)
          ((< h 0) (say 0 "dol: cannot open the image " (text name len)) fmt-e-io)
          (t
           (let* ((hu (wrap 32 h)) (size (host-file-size hu)))
             (declare (type u32 hu) (type s64 size))
             (when (< size 0)
               (host-file-close hu)
               (say 0 "dol: cannot read the size of the image " (text name len))
               (return-from dol-load fmt-e-io))
             (when (= *di-hdr-buf* 0) (setq *di-hdr-buf* (stage-alloc #x440)))
             ;; Container magic precedes the logical DVD header.
             (when (and (>= size #x20)
                        (= (host-file-read hu 0 *di-hdr-buf* #x20) #x20))
               (let ((w0 (mem-read 32 *di-hdr-buf*))
                     (w18 (mem-read 32 (+ *di-hdr-buf* #x18)))
                     (w1c (mem-read 32 (+ *di-hdr-buf* #x1C))))
                 (declare (type u32 w0 w18 w1c))
                 (when (and (= +gc-wii+ 1) (or (= w18 +wii-magic+) (wbfs-magic-p w0)))
                   (return-from dol-load (wii-disc-load-handle h (the u64 size))))
                 (when (rvz-magic-p w0)
                   (when (and (= +gc-wii+ 1)
                              (/= (rvz-open hu (the u64 size)) 0)
                              (= (rvz-read hu 0 *di-hdr-buf* #x20) #x20)
                              (= (mem-read 32 (+ *di-hdr-buf* #x18)) +wii-magic+))
                     (return-from dol-load (wii-disc-load-handle h (the u64 size))))
                   (return-from dol-load (gcm-load-handle h (the u64 size))))
                 (when (= w1c +gcm-magic+)
                   (return-from dol-load (gcm-load-handle h (the u64 size))))))
             (when (>= size #x20)
               (let ((other (dol-load-other hu (the u64 size) *di-hdr-buf*)))
                 (declare (type s32 other))
                 (when (/= other 0)
                   (host-file-close hu)
                   (return-from dol-load (if (= other 1) 0 other)))))
             (let ((max (if (= +gc-wii+ 1) (+ +mem1-size+ +mem2-size+) +mem1-size+)))
               (declare (type u32 max))
               (cond ((or (< size #x100) (> size (the s64 max)))
                      (host-file-close hu)
                      (say 0 "dol: the DOL " (text name len) " is " (dec size) " bytes, outside 256 to " (udec max))
                      fmt-e-format)
                     (t
                      (setq *dol-ea* (stage-alloc (wrap 32 size)))
                      (if (< (host-file-read hu 0 *dol-ea* (wrap 32 size)) size)
                          (progn
                            (host-file-close hu)
                            (say 0 "dol: the DOL " (text name len) " could not be read whole (" (dec size) " bytes)")
                            fmt-e-io)
                          (progn
                            (host-file-close hu)
                            (dol-parse (wrap 32 size))))))))))))

(defun dol-parse (size)
  "the DOL at *DOL-EA* (SIZE bytes) into MEM1 -> 0, or fmt-e-format (said)"
  (declare (type u32 size))
  (let ((d *dol-ea*) (bad 0))
    (declare (type u32 d) (type u8 bad))
    (progn
      ;; Zero BSS before copying sections: Metrowerks DOL BSS spans .bss through
      ;; .sbss2 overlapping initialized .sdata/.sdata2 (matching IPL/apploader and Dolphin DolReader.cpp).
      (let ((bss (dol-word #xD8)) (bss-size (dol-word #xDC)))
        (declare (type u32 bss bss-size))
        (if (not (dol-ram-ok (dol-phys bss) bss-size))
            (progn (say 0 "dol: the BSS (" (hex bss 8) ", " (udec bss-size) " bytes) is outside RAM")
                   (setq bad 1))
            (dotimes (k bss-size) (mem-write 8 (+ (dol-phys bss) k) 0))))
      (dotimes (i 18)
        (let ((off (dol-word (* 4 i))) (addr (dol-word (+ #x48 (* 4 i)))) (sz (dol-word (+ #x90 (* 4 i)))))
          (declare (type u32 off addr sz))
          (if (dol-section-ok off addr sz size)
              (dotimes (k sz) (mem-write 8 (+ (dol-phys addr) k) (mem-read 8 (+ d off k))))
              (progn
                (say 0 "dol: section " (udec i) " (offset " (hex off 8) ", address " (hex addr 8) ", "
                     (udec sz) " bytes) is outside the file or MEM1")
                (setq bad 1)))))
      (setq *dol-entry* (dol-word #xE0)))
    (if (= bad 1)
        fmt-e-format
        (progn (say 1 "dol: " (udec size) " bytes, entry " (hex *dol-entry* 8)) 0))))

(declaim (notinline dol-boot-more))
(defun dol-boot-more ()
  "extra CPU and low-memory setup after DOL-BOOT (src/sys/wii/hollywood.lisp defines it again)"
  nil)

(defun dol-boot ()
  "the CPU and low memory as the IPL/apploader leaves them, pc at the entry"
  (let ((cpu *cpu*))
    ;; An entry below 80000000h is a physical address: the program of a title in the console's own memory, which the
    ;; system starts with address translation off, and which sets up everything itself ([DOLPHIN] IOS/IOS.cpp)
    (setf (ppu-msr cpu) (if (< 0 *dol-entry* #x80000000) 0 #x2032) ; else, and with no program loaded, FP IR DR RI
          (aref (ppu-spr cpu) 1008) #x0011C464            ; HID0 (DCFI reads 0)
          (aref (ppu-spr cpu) 1009) #x80000000            ; HID1
          (aref (ppu-spr cpu) 920) #xE0000000             ; HID2: LSQE WPE PSE
          (aref (ppu-spr cpu) 528) #x80001FFF (aref (ppu-spr cpu) 529) #x00000002
          (aref (ppu-spr cpu) 536) #x80001FFF (aref (ppu-spr cpu) 537) #x00000002
          (aref (ppu-spr cpu) 538) #xC0001FFF (aref (ppu-spr cpu) 539) #x0000002A
          (ppu-pc cpu) *dol-entry* (ppu-npc cpu) *dol-entry*)
    (when (= *gcm-boot* 1)
      (dotimes (i 32) (mem-write 8 i (aref *gcm-hdr* i)))
      (mem-write 32 #x24 1)
      (mem-write 32 #x30 0) ; OS_ARENA_LO left 0 so OSInit uses _stack_addr ([DOLPHIN] Boot_BS2Emu.cpp)
      (mem-write 32 #x34 *gcm-arena-hi*)
      (mem-write 32 #x38 *gcm-fst-addr*)
      (mem-write 32 #x3C *gcm-fst-size*)
      (mem-write 32 #xF0 *gcm-sim-mem*)
      (mem-write 32 #xF4 *gcm-bi2-addr*))
    (mem-write 32 #x20 #x0D15EA5E)
    (mem-write 32 #x28 +mem1-size+)
    (mem-write 32 #x2C 3)
    (mem-write 32 #xCC 0)
    (mem-write 32 #xD0 +aram-size+)
    (mem-write 32 #xF8 #x09A7EC80)                       ; 162 MHz
    (mem-write 32 #xFC #x1CF7C580)                       ; 486 MHz
    (mem-write 32 #x300 #x4C000064)                      ; rfi
    (mem-write 32 #x800 #x4C000064)
    (mem-write 32 #xC00 #x4C000064))
  (dol-boot-more)
  nil)

(declaim (notinline image-boot))
(defun image-boot ()
  "the CPU where IMAGE starts (src/sys/wii/lle/run.lisp defines it again)"
  (dol-boot)
  nil)
