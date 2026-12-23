;;;; di.lisp - the disc interface: registers, cover status, disc image mounting and DMA reads.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [DOLPHIN] Source/Core/Core/HW/DVD/DVDInterface.cpp. The registers
;;;; at 0C006000h (and 0D006000h on Wii), 32 bits each:
;;;;
;;;;   00 DISR       BRK (0), DEINTMASK (1), DEINT (2), TCINTMASK (3),
;;;;                 TCINT (4), BRKINTMASK (5), BRKINT (6); interrupt status
;;;;                 bits are cleared by writing 1
;;;;   04 DICVR      CVR (0: 1 cover open / no disc, 0 cover closed / disc
;;;;                 present, read-only), CVRINTMASK (1), CVRINT (2, W1C)
;;;;   08-10         DICMDBUF0-2 (command words, high byte of 08 is opcode)
;;;;   14 DIMAR      DMA destination physical address (32-byte aligned)
;;;;   18 DILENGTH   DMA length in bytes (32-byte aligned, 0 on completion)
;;;;   1C DICR       TSTART (0), DMA (1), RW (2)
;;;;   20 DIIMMBUF   immediate command result word
;;;;   24 DICFG      drive configuration (read-only: 1)
;;;;
;;;; When no disc is mounted (*DI-FH* < 0), the cover reads open and a command
;;;; (TSTART) is refused and stops the run. When a GameCube disc image
;;;; (.iso/.gcm) is mounted, the cover reads closed and commands execute
;;;; synchronously, raising TCINT/DEINT and PI's DI interrupt line (+INT-DI+):
;;;;   12h INQUIRY        32-byte drive info DMA (model 2001/06/08)
;;;;   A8h READ / READ_ID subcommand 00h reads bytes at DICMDBUF1 << 2 into
;;;;                      DIMAR; subcommand 40h reads the 32-byte disc header
;;;;   ABh SEEK           validates disc offset DICMDBUF1 << 2
;;;;   E0h REQUEST_ERROR  returns (status << 24) | error in DIIMMBUF and clears
;;;;                      the latched error
;;;;   E1h-E4h            audio stream/status/config and stop-motor stubs

(in-package :sys.gc)

(defconstant +di-buf-size+ 4096)
(defconstant +gcm-magic+ #xC2339F3D)
(defconstant +wii-magic+ #x5D1C9EA3)
(defconstant +wbfs-magic+ #x57424653)
(defconstant +wbfs-max-blocks+ 4608)
(defconstant +wbfs-err-none+ #x0000)
(defconstant +wbfs-err-magic+ #x0001)
(defconstant +wbfs-err-shift+ #x0002)
(defconstant +wbfs-err-truncated+ #x0004)
(defconstant +wbfs-err-slot+ #x0008)
(defconstant +wbfs-err-wii-magic+ #x0010)
(defconstant +wbfs-err-wlba-empty+ #x0020)
(defconstant +wbfs-err-wlba-oob+ #x0040)
(defconstant +wbfs-err-part-table+ #x0080)
(defconstant +wbfs-err-part-header+ #x0100)
(defconstant +wii-part-table-off+ #x40000)
(defconstant +wii-cluster-raw+ #x8000)
(defconstant +wii-cluster-hdr+ #x400)
(defconstant +wii-cluster-data+ #x7C00)

(defconstant +di-sr-brk+ #x01)
(defconstant +di-sr-de-mask+ #x02)
(defconstant +di-sr-de-int+ #x04)
(defconstant +di-sr-tc-mask+ #x08)
(defconstant +di-sr-tc-int+ #x10)
(defconstant +di-sr-brk-mask+ #x20)
(defconstant +di-sr-brk-int+ #x40)

(defconstant +di-cvr-open+ #x01)
(defconstant +di-cvr-mask+ #x02)
(defconstant +di-cvr-int+ #x04)

(defconstant +di-err-none+ #x000000)
(defconstant +di-err-invalid-cmd+ #x052000)
(defconstant +di-err-out-of-range+ #x052100)
(defconstant +di-err-invalid-field+ #x052400)

(declaim (type (simple-array (unsigned-byte 32) (10)) *di-regs*)
         (type (simple-array (unsigned-byte 8) (16)) *wii-common-key* *wii-title-key*)
         (type (simple-array (unsigned-byte 16) (4608)) *wbfs-wlba*)
         (type s32 *di-fh*) (type u8 *wii-key-read*)
         (type u64 *di-size* *wii-part-off* *wii-part-data-off* *wii-part-data-size* *wii-part-tmd-off*
               *wbfs-file-size*)
         (type u32 *di-buf* *di-hdr-buf* *di-sec-buf* *di-sec-cache* *di-error*
               *wii-part-tmd-size* *wii-title-id-hi* *wii-title-id-lo* *wbfs-n-blocks*
               *wbfs-integrity-flags* *wbfs-oob-blocks*)
         (type u8 *di-said* *wii-disc-p* *wii-no-crypt* *wii-part-open*
               *wbfs-active* *wbfs-sec-shift*))
(defparameter *wii-common-key*           ; the user's, from --keys (WII-KEYS-LOAD); zeros until then
  (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *wii-key-read* 0)          ; 1 once it is there
(defparameter *di-regs* (make-array 10 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *di-fh* -1)                ; open host handle of the mounted disc image, or -1
(defparameter *di-size* 0)               ; size in bytes of the mounted disc image
(defparameter *di-buf* 0)                ; 4 KiB staging buffer for chunked DMA reads
(defparameter *di-hdr-buf* 0)            ; 1088-byte staging buffer for boot.bin and DOL headers
(defparameter *di-sec-buf* 0)            ; 33 KiB (#x8100) staging buffer for Wii cluster decrypt & partition meta
(defparameter *di-sec-cache* #xFFFFFFFF) ; cached Wii cluster index, or FFFFFFFFh
(defparameter *di-error* 0)              ; latched 24-bit drive error for REQUEST_ERROR (E0h)
(defparameter *di-said* 0)               ; 1 once an unknown DI command has been logged
(defparameter *wii-disc-p* 0)            ; 1 when a Wii disc image is mounted
(defparameter *wii-no-crypt* 0)          ; 1 when disc header 61h disables partition encryption
(defparameter *wii-part-open* 0)         ; 1 when a Wii partition is open
(defparameter *wii-part-off* 0)          ; physical disc offset of the open partition
(defparameter *wii-part-data-off* 0)     ; physical disc offset of open partition's data clusters
(defparameter *wii-part-data-size* 0)    ; physical byte size of open partition's data area
(defparameter *wii-part-tmd-off* 0)      ; physical disc offset of open partition's TMD
(defparameter *wii-part-tmd-size* 0)     ; byte size of open partition's TMD
(defparameter *wii-title-key* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *wii-title-id-hi* 0)       ; high 32 bits of open partition's Title ID
(defparameter *wii-title-id-lo* 0)       ; low 32 bits of open partition's Title ID
;; WBFS container state (UNVERIFIED on live games): WLBA block map under di-image-read
(defparameter *wbfs-active* 0)           ; 1 when the mounted disc is a WBFS container
(defparameter *wbfs-sec-shift* 0)        ; log2 of WBFS block size (typically 21 = 2 MiB)
(defparameter *wbfs-n-blocks* 0)         ; logical block count (last used WLBA index + 1)
(defparameter *wbfs-file-size* 0)        ; raw host file size in bytes
(defparameter *wbfs-integrity-flags* 0)  ; bitmask of +wbfs-err-*+ flags from last open/check
(defparameter *wbfs-oob-blocks* 0)       ; count of non-zero WLBA entries pointing past EOF
(defparameter *wbfs-wlba* (make-array +wbfs-max-blocks+ :element-type '(unsigned-byte 16) :initial-element 0))

(defun wii-disc-reset ()
  "clear Wii disc, WBFS container and open-partition state"
  (setq *di-sec-cache* #xFFFFFFFF
        *wii-disc-p* 0 *wii-no-crypt* 0 *wii-part-open* 0
        *wii-part-off* 0 *wii-part-data-off* 0 *wii-part-data-size* 0
        *wii-part-tmd-off* 0 *wii-part-tmd-size* 0
        *wii-title-id-hi* 0 *wii-title-id-lo* 0
        *wbfs-active* 0 *wbfs-sec-shift* 0 *wbfs-n-blocks* 0 *wbfs-file-size* 0
        *wbfs-integrity-flags* 0 *wbfs-oob-blocks* 0)
  (dotimes (i 16) (setf (aref *wii-title-key* i) 0))
  nil)

(defun wbfs-magic-p (word)
  (declare (type u32 word))
  (= word +wbfs-magic+))

(defun wbfs-range-mapped-p (off len)
  "return T when every WBFS block covering logical range [OFF, OFF+LEN) is mapped and in-bounds"
  (declare (type u64 off len))
  (when (or (= *wbfs-active* 0) (= len 0) (> off *di-size*) (> len (- *di-size* off)))
    (return-from wbfs-range-mapped-p nil))
  (let* ((shift *wbfs-sec-shift*)
         (blk-sz (ash (the u64 1) shift))
         (max-phys (floor *wbfs-file-size* blk-sz))
         (first-blk (floor off blk-sz))
         (last-blk (floor (+ off (- len 1)) blk-sz)))
    (declare (type u8 shift) (type u64 blk-sz max-phys first-blk last-blk))
    (when (or (>= last-blk (the u64 *wbfs-n-blocks*))
              (>= last-blk (the u64 +wbfs-max-blocks+)))
      (return-from wbfs-range-mapped-p nil))
    (let ((b (wrap 32 first-blk))
          (end (wrap 32 last-blk)))
      (declare (type u32 b end))
      (loop
        (let ((wlba (aref *wbfs-wlba* b)))
          (declare (type u16 wlba))
          (when (or (= wlba 0) (>= (the u64 wlba) max-phys))
            (return-from wbfs-range-mapped-p nil)))
        (when (>= b end) (return t))
        (setq b (+ b 1))))))

(defun wbfs-read (h off dst len)
  "read LEN bytes from logical disc offset OFF of the mounted WBFS container into staging DST -> bytes read or -1 (UNVERIFIED on live games)"
  (declare (type u32 h dst len) (type u64 off))
  (let* ((shift *wbfs-sec-shift*)
         (blk-sz (ash (the u64 1) shift))
         (blk-mask (- blk-sz 1))
         (done 0))
    (declare (type u8 shift) (type u64 blk-sz blk-mask) (type u32 done))
    (when (or (> off *di-size*) (> (the u64 len) (- *di-size* off)))
      (return-from wbfs-read -1))
    (loop
      (when (>= done len) (return (the s64 done)))
      (let* ((cur (+ off (the u64 done)))
             (blk-idx (wrap 32 (floor cur blk-sz)))
             (in-blk (logand cur blk-mask))
             (take (min (- len done) (wrap 32 (- blk-sz in-blk)))))
        (declare (type u64 cur in-blk) (type u32 blk-idx take))
        (when (>= blk-idx *wbfs-n-blocks*)
          (return-from wbfs-read -1))
        (let ((wlba (aref *wbfs-wlba* blk-idx)))
          (declare (type u16 wlba))
          (if (= wlba 0)
              (guest-zero (+ dst done) take)
              (let ((phys-off (+ (ash (the u64 wlba) shift) in-blk)))
                (declare (type u64 phys-off))
                (when (or (> phys-off *wbfs-file-size*)
                          (> (the u64 take) (- *wbfs-file-size* phys-off))
                          (/= (host-file-read h phys-off (+ dst done) take) (the s64 take)))
                  (return-from wbfs-read -1)))))
        (setq done (+ done take))))))

(defun wbfs-validate-partition (h disc-size)
  "verify Wii partition table (40000h) and DATA partition header/TMD/cluster 0 are mapped -> flags"
  (declare (type u32 h) (type u64 disc-size))
  (let ((flags 0)
        (tbl (+ *di-sec-buf* #x8000))
        (ent (+ *di-sec-buf* #x8020))
        (part-off 0))
    (declare (type u32 flags tbl ent) (type u64 part-off))
    (when (or (< disc-size (+ +wii-part-table-off+ #x20))
              (not (wbfs-range-mapped-p +wii-part-table-off+ #x20))
              (/= (wbfs-read h +wii-part-table-off+ tbl #x20) #x20))
      (say 0 "wbfs: partition table at 00040000 is unmapped or scrubbed")
      (return-from wbfs-validate-partition +wbfs-err-part-table+))
    (dotimes (g 4)
      (when (= part-off 0)
        (let* ((cnt (mem-read 32 (+ tbl (* 8 g))))
               (off (ash (the u64 (mem-read 32 (+ tbl (* 8 g) 4))) 2))
               (lim (min cnt 16)))
          (declare (type u32 cnt lim) (type u64 off))
          (when (<= off disc-size)
            (dotimes (j lim)
              (when (= part-off 0)
                (let ((eoff (+ off (* (the u64 j) 8))))
                  (declare (type u64 eoff))
                  (when (and (<= eoff (- disc-size 8))
                             (wbfs-range-mapped-p eoff 8)
                             (= (wbfs-read h eoff ent 8) 8))
                    (let ((poff (ash (the u64 (mem-read 32 ent)) 2))
                          (ptype (mem-read 32 (+ ent 4))))
                      (declare (type u64 poff) (type u32 ptype))
                      (when (and (= ptype 0) (>= poff +wii-part-table-off+) (< poff disc-size))
                        (setq part-off poff)))))))))))
    (when (= part-off 0)
      (say 0 "wbfs: no DATA partition found in partition table at 00040000")
      (return-from wbfs-validate-partition +wbfs-err-part-table+))
    (when (or (> #x2C0 (- disc-size part-off))
              (not (wbfs-range-mapped-p part-off #x2C0))
              (/= (wbfs-read h part-off *di-sec-buf* #x2C0) #x2C0))
      (say 0 "wbfs: DATA partition header at " (hex part-off 8) " is unmapped or scrubbed")
      (return-from wbfs-validate-partition +wbfs-err-part-header+))
    (let* ((tmd-size (mem-read 32 (+ *di-sec-buf* #x2A4)))
           (tmd-rel (ash (the u64 (mem-read 32 (+ *di-sec-buf* #x2A8))) 2))
           (data-rel (ash (the u64 (mem-read 32 (+ *di-sec-buf* #x2B8))) 2))
           (data-size (ash (the u64 (mem-read 32 (+ *di-sec-buf* #x2BC))) 2))
           (tmd-off (+ part-off tmd-rel))
           (data-off (+ part-off data-rel)))
      (declare (type u32 tmd-size) (type u64 tmd-rel data-rel data-size tmd-off data-off))
      (when (or (= tmd-size 0)
                (> tmd-off disc-size)
                (> (the u64 tmd-size) (- disc-size tmd-off))
                (not (wbfs-range-mapped-p tmd-off (the u64 tmd-size))))
        (say 0 "wbfs: DATA partition TMD at " (hex tmd-off 8) " (" (udec tmd-size)
             " bytes) is unmapped or out of bounds")
        (setq flags (logior flags +wbfs-err-part-header+)))
      (when (or (< data-size +wii-cluster-raw+)
                (> data-off disc-size)
                (> data-size (- disc-size data-off))
                (not (wbfs-range-mapped-p data-off +wii-cluster-raw+)))
        (say 0 "wbfs: DATA partition first cluster at " (hex data-off 8) " is unmapped or out of bounds")
        (setq flags (logior flags +wbfs-err-part-header+))))
    flags))

(defun wbfs-open (h size)
  "validate a WBFS container header, WLBA map and partition layout; return logical disc size or 0 (UNVERIFIED on live games)"
  (declare (type u32 h) (type u64 size))
  (setq *wbfs-active* 0 *wbfs-sec-shift* 0 *wbfs-n-blocks* 0 *wbfs-file-size* 0
        *wbfs-integrity-flags* 0 *wbfs-oob-blocks* 0)
  (when (= *di-hdr-buf* 0) (setq *di-hdr-buf* (stage-alloc #x440)))
  (when (= *di-sec-buf* 0) (setq *di-sec-buf* (stage-alloc #x8100)))
  (when (or (< size #x200) (/= (host-file-read h 0 *di-hdr-buf* #x200) #x200))
    (setq *wbfs-integrity-flags* +wbfs-err-magic+)
    (say 0 "wbfs: image too small or unreadable (" (udec size) " bytes)")
    (return-from wbfs-open 0))
  (unless (= (mem-read 32 *di-hdr-buf*) +wbfs-magic+)
    (setq *wbfs-integrity-flags* +wbfs-err-magic+)
    (say 0 "wbfs: bad magic " (hex (mem-read 32 *di-hdr-buf*) 8) " (expected 57424653)")
    (return-from wbfs-open 0))
  (let ((hd-sectors (mem-read 32 (+ *di-hdr-buf* 4)))
        (hd-shift (mem-read 8 (+ *di-hdr-buf* 8)))
        (wbfs-shift (mem-read 8 (+ *di-hdr-buf* 9)))
        (flags 0))
    (declare (type u32 hd-sectors flags) (type u8 hd-shift wbfs-shift))
    (when (or (< hd-shift 9) (> hd-shift 16)
              (< wbfs-shift 16) (> wbfs-shift 27)
              (< wbfs-shift hd-shift))
      (setq *wbfs-integrity-flags* +wbfs-err-shift+)
      (say 0 "wbfs: invalid sector shift (hd=" (udec hd-shift) ", wbfs=" (udec wbfs-shift) ")")
      (return-from wbfs-open 0))
    (let* ((hd-sz (ash (the u32 1) hd-shift))
           (wbfs-sz (ash (the u64 1) wbfs-shift))
           (expected-size (ash (the u64 hd-sectors) hd-shift))
           (scan-max (min (- hd-sz 12) 500))
           (slot -1))
      (declare (type u32 hd-sz scan-max) (type u64 wbfs-sz expected-size) (type s32 slot))
      (when (or (= hd-sectors 0) (< size expected-size))
        (setq flags (logior flags +wbfs-err-truncated+))
        (say 0 "wbfs: truncated image (" (udec size) " bytes, header expects "
             (udec expected-size) " bytes)"))
      (dotimes (i scan-max)
        (when (/= (mem-read 8 (+ *di-hdr-buf* 12 i)) 0)
          (setq slot i)
          (return)))
      (when (< slot 0)
        (setq *wbfs-integrity-flags* (logior flags +wbfs-err-slot+))
        (say 0 "wbfs: no active disc slot in disc_table")
        (return-from wbfs-open 0))
      (let* ((n-per-disc (min (the u64 +wbfs-max-blocks+)
                              (floor (the u64 286864) (ash (the u64 1) (- wbfs-shift 15)))))
             (raw-info-sz (+ #x100 (* (wrap 32 n-per-disc) 2)))
             (disc-info-sz (logandc2 (+ raw-info-sz (- hd-sz 1)) (- hd-sz 1)))
             (disc-info-off (+ (the u64 hd-sz) (* (the u64 slot) (the u64 disc-info-sz))))
             (wlba-off (+ disc-info-off #x100))
             (wlba-end (min size wbfs-sz)))
        (declare (type u64 n-per-disc disc-info-off wlba-off wlba-end)
                 (type u32 raw-info-sz disc-info-sz))
        (when (or (>= wlba-off wlba-end)
                  (/= (host-file-read h disc-info-off *di-hdr-buf* #x100) #x100))
          (setq *wbfs-integrity-flags* (logior flags +wbfs-err-slot+))
          (say 0 "wbfs: disc info header at " (hex disc-info-off 8) " is out of bounds or unreadable")
          (return-from wbfs-open 0))
        (let ((disc-magic (mem-read 32 (+ *di-hdr-buf* #x18))))
          (declare (type u32 disc-magic))
          (when (/= disc-magic +wii-magic+)
            (setq *wbfs-integrity-flags* (logior flags +wbfs-err-wii-magic+))
            (say 0 "wbfs: missing Wii disc magic 5D1C9EA3 (got " (hex disc-magic 8) ")")
            (return-from wbfs-open 0)))
        (let* ((avail-entries (ash (- wlba-end wlba-off) -1))
               (n-entries (min (the u32 +wbfs-max-blocks+) (wrap 32 avail-entries)))
               (wlba-bytes (* n-entries 2)))
          (declare (type u64 avail-entries) (type u32 n-entries wlba-bytes))
          (when (or (= n-entries 0)
                    (/= (host-file-read h wlba-off *di-sec-buf* wlba-bytes) (the s64 wlba-bytes)))
            (setq *wbfs-integrity-flags* (logior flags +wbfs-err-wlba-empty+))
            (say 0 "wbfs: WLBA table unreadable or empty")
            (return-from wbfs-open 0))
          (dotimes (i +wbfs-max-blocks+) (setf (aref *wbfs-wlba* i) 0))
          (let ((last-used 0)
                (found 0)
                (oob-count 0)
                (max-phys (floor size wbfs-sz)))
            (declare (type u32 last-used oob-count) (type u8 found) (type u64 max-phys))
            (dotimes (i n-entries)
              (let ((wlba (mem-read 16 (+ *di-sec-buf* (* i 2)))))
                (declare (type u16 wlba))
                (setf (aref *wbfs-wlba* i) wlba)
                (when (> wlba 0)
                  (setq last-used i found 1)
                  (when (>= (the u64 wlba) max-phys)
                    (setq oob-count (+ oob-count 1))))))
            (when (= found 0)
              (setq *wbfs-integrity-flags* (logior flags +wbfs-err-wlba-empty+))
              (say 0 "wbfs: WLBA table has no mapped blocks")
              (return-from wbfs-open 0))
            (when (> oob-count 0)
              (setq flags (logior flags +wbfs-err-wlba-oob+)
                    *wbfs-oob-blocks* oob-count)
              (say 0 "wbfs: " (udec oob-count) " WLBA block entries point past EOF ("
                   (udec size) " bytes, " (udec max-phys) " physical blocks)"))
            (let* ((n-blocks (+ last-used 1))
                   (disc-size (ash (the u64 n-blocks) wbfs-shift)))
              (declare (type u32 n-blocks) (type u64 disc-size))
              (setq *wbfs-active* 1
                    *wbfs-sec-shift* wbfs-shift
                    *wbfs-n-blocks* n-blocks
                    *wbfs-file-size* size
                    *di-size* disc-size
                    *di-sec-cache* #xFFFFFFFF)
              (unless (wbfs-range-mapped-p 0 #x100)
                (setq flags (logior flags +wbfs-err-wii-magic+))
                (say 0 "wbfs: logical disc header (block 0) is unmapped or scrubbed"))
              (setq flags (logior flags (wbfs-validate-partition h disc-size))
                    *wbfs-integrity-flags* flags)
              disc-size)))))))

(defun wbfs-check-integrity (h size)
  "validate a WBFS container on handle H (SIZE bytes) -> bitmask of +wbfs-err-*+ flags (0 = OK)"
  (declare (type u32 h) (type u64 size))
  (wbfs-open h size)
  *wbfs-integrity-flags*)

(defun di-disc-present-p ()
  "is a disc image currently mounted in the drive?"
  (>= *di-fh* 0))

(defun di-update-irq ()
  "update PI's DI interrupt line from DISR and DICVR (and notify Hollywood on Wii)"
  (let* ((sr (aref *di-regs* 0)) (cvr (aref *di-regs* 1))
         (on (if (or (and (logbitp 2 sr) (logbitp 1 sr))
                     (and (logbitp 4 sr) (logbitp 3 sr))
                     (and (logbitp 6 sr) (logbitp 5 sr))
                     (and (logbitp 2 cvr) (logbitp 1 cvr)))
                 1 0)))
    (declare (type u32 sr cvr) (type u8 on))
    (pi-set +int-di+ on)
    (hw-di-irq on))
  nil)

(defun di-reset ()
  (when (>= *di-fh* 0)
    (host-file-close (wrap 32 *di-fh*))
    (setq *di-fh* -1 *di-size* 0 *rvz-stride* 0))
  (dotimes (i 10) (setf (aref *di-regs* i) 0))
  (setf (aref *di-regs* 1) +di-cvr-open+
        (aref *di-regs* 9) 1)            ; DICFG: hardware default
  (setq *di-error* 0 *di-said* 0)
  (wii-disc-reset)
  (when (= *di-buf* 0) (setq *di-buf* (stage-alloc +di-buf-size+)))
  (when (= *di-hdr-buf* 0) (setq *di-hdr-buf* (stage-alloc #x440)))
  (pi-set +int-di+ 0)
  nil)

(defun di-unmount ()
  "eject any mounted disc image: cover reads open and CVRINT is raised"
  (when (>= *di-fh* 0)
    (host-file-close (wrap 32 *di-fh*))
    (setq *di-fh* -1 *di-size* 0 *rvz-stride* 0))
  (wii-disc-reset)
  (setf (aref *di-regs* 1) (logior (aref *di-regs* 1) +di-cvr-open+ +di-cvr-int+))
  (di-update-irq)
  nil)

(defun di-mount-handle (h size)
  "mount open host file handle H (SIZE bytes) as the inserted disc: cover reads closed"
  (declare (type s32 h) (type u64 size))
  (when (and (>= *di-fh* 0) (/= *di-fh* h))
    (host-file-close (wrap 32 *di-fh*)))
  (setq *di-fh* h *di-size* size *rvz-stride* 0 *di-error* +di-err-none+)
  (wii-disc-reset)
  (when (= *di-hdr-buf* 0) (setq *di-hdr-buf* (stage-alloc #x440)))
  (let ((hu (wrap 32 h)))
    (declare (type u32 hu))
    (when (= (host-file-read hu 0 *di-hdr-buf* 4) 4)
      (let ((w0 (mem-read 32 *di-hdr-buf*)))
        (declare (type u32 w0))
        (cond ((rvz-magic-p w0)
               (setq *di-size* (rvz-open hu size))
               (when (= *di-size* 0)
                 (di-unmount)
                 (return-from di-mount-handle nil)))
              ((and (= +gc-wii+ 1) (wbfs-magic-p w0))
               (setq *di-size* (wbfs-open hu size))
               (when (= *di-size* 0)
                 (di-unmount)
                 (return-from di-mount-handle nil))))))
    (when (and (= +gc-wii+ 1)
               (= (di-image-read hu 0 *di-hdr-buf* #x80) #x80)
               (= (mem-read 32 (+ *di-hdr-buf* #x18)) +wii-magic+))
      (setq *wii-disc-p* 1
            *wii-no-crypt* (if (/= (mem-read 8 (+ *di-hdr-buf* #x61)) 0) 1 0))))
  (setf (aref *di-regs* 1) (logandc2 (aref *di-regs* 1) +di-cvr-open+))
  (di-update-irq)
  t)

(defun di-image-read (h off dst len)
  (declare (type u32 h dst len) (type u64 off))
  (cond ((and (/= *rvz-stride* 0) (= h *di-fh*)) (rvz-read h off dst len))
        ((and (= *wbfs-active* 1) (= h *di-fh*)) (wbfs-read h off dst len))
        (t (host-file-read h off dst len))))

(defun di-dma-read-handle (h disc-off mar len)
  "stream LEN bytes from open host file H at DISC-OFF into physical RAM at MAR -> 0 or -1"
  (declare (type u32 h mar len) (type u64 disc-off))
  (when (= *di-buf* 0) (setq *di-buf* (stage-alloc +di-buf-size+)))
  (let ((done 0))
    (declare (type u32 done))
    (loop
      (when (>= done len) (return 0))
      (let* ((chunk (min (- len done) +di-buf-size+))
             (got (di-image-read h (+ disc-off (the u64 done)) *di-buf* chunk)))
        (declare (type u32 chunk) (type s64 got))
        (when (/= got chunk) (return -1))
        (dotimes (i chunk)
          (gc-write8 (+ mar done i) (mem-read 8 (+ *di-buf* i))))
        (setq done (+ done chunk))))))

(defun di-dma-read (disc-off mar len)
  "stream LEN bytes from the mounted disc at DISC-OFF into physical RAM at MAR -> 0 or -1"
  (declare (type u64 disc-off) (type u32 mar len))
  (if (or (< *di-fh* 0)
          (> disc-off *di-size*)
          (> len (- *di-size* disc-off))
          (> (the u64 len) (- (the u64 #x100000000) (the u64 mar))))
      -1
      (di-dma-read-handle (wrap 32 *di-fh*) disc-off mar len)))

;;; ---- the common key: the user's, from a file --------------------------------------------------
;;; A partition's title key lies in its ticket, encrypted with the console's common key. That key is the user's, from
;;; their own console, and is read from the file that --keys names (lib's keyfile.lisp, the reader of every machine's
;;; keys files): a line "wii_common_key = 32 hex digits", or a file of the key's 16 bytes alone, as a console's own
;;; tools write it. No such line fits in 16 bytes, so the two are never taken for each other. Without the key an
;;; encrypted disc is refused by name; no other one is tried.

(defconstant +wii-keys-max+ #x100000)   ; a keys file is a few KiB: past 1 MiB it is not one

;; the user's files beside IMAGE; the Wii's src/sys/wii/title.lisp defines it again, and lle/nand.lisp once more
(declaim (notinline wii-files-load))
(defun wii-files-load (titles titles-n nand nand-n nand-rw otp otp-n make make-n)
  "each file by the address of its path and its length, 0 where it is not given -> 0, or -1 with the reason said"
  (declare (type u32 titles titles-n nand nand-n nand-rw otp otp-n make make-n)
           (ignore titles titles-n nand nand-n nand-rw otp otp-n make make-n))
  0)

;; a medium that a machine has beside the disc, in a save state (src/sys/wii/lle/nand.lisp defines them again)
(declaim (notinline gc-media-note gc-media-forget gc-media-check))
(defun gc-media-note () "a state is about to be saved" nil)
(defun gc-media-forget () "a state is about to be loaded" nil)
(defun gc-media-check (r)
  "a load gave R -> R, or -4 when the state's medium is not this run's, said"
  (declare (type s32 r))
  r)

(defun wii-keys-load (path len)
  "the common key from the host file named by the LEN bytes staged at PATH (LEN 0: none was named) -> 1, or 0, with why
   said when the file has none. The file's text is zeroed, and no key is ever said"
  (declare (type u32 path len))
  (setq *wii-key-read* 0)
  (dotimes (i 16) (setf (aref *wii-common-key* i) 0))
  (when (= len 0) (return-from wii-keys-load 0))
  (let* ((top *stage-top*) (key (stage-alloc 16)) (text (keyfile-stage path len +wii-keys-max+)) (size *keyfile-len*) (r 0))
    (declare (type u32 top key text size) (type s32 r))
    (unless (= text 0)
      (if (= size 16)
          (progn (guest-move key text 16) (setq r 1))
          (setq r (keyfile-find-name text size "wii_common_key" key 16)))
      (guest-zero text size))
    (if (= r 1)
        (progn (dotimes (i 16) (setf (aref *wii-common-key* i) (mem-read 8 (+ key i))))
               (setq *wii-key-read* 1))
        (progn
          (say-on 0 "wii: the keys file " (text path len) " (--keys) ")
          (cond ((/= text 0)
                 (if (= r 0)
                     (say 0 "has no line wii_common_key = 32 hex digits, and is not the key's 16 bytes alone: it has "
                          (udec size) " bytes")
                     (say 0 "has a wii_common_key that is not 32 hex digits")))
                ((= *keyfile-state* -2) (say 0 "cannot be opened"))
                ((= *keyfile-state* -3)
                 (say 0 "has " (udec (wrap 64 (max 0 *keyfile-size*))) " bytes: a keys file has from 1 to " (udec +wii-keys-max+)))
                (t (say 0 "could not be read whole")))))
    (guest-zero key 16)
    (setq *stage-top* top)
    *wii-key-read*))

(defun wii-key-missing ()
  "1 when the mounted disc is encrypted and there is no common key, with what is asked for said; else 0"
  (if (or (/= *wii-no-crypt* 0) (= *wii-key-read* 1))
      0
      (progn
        (say 0 "wii: the disc is encrypted, and there is no key for it: --keys FILE names a file with a line"
             " wii_common_key = 32 hex digits, or one of the key's 16 bytes alone, from your own console")
        1)))

;;; ---- Wii encrypted partition table, title-key decryption and cluster streaming --------------

(defun wii-open-partition (part-off)
  "open Wii partition at physical disc offset PART-OFF, decrypt its title key -> 0 or -1"
  (declare (type u64 part-off))
  (when (or (< *di-fh* 0) (> part-off *di-size*) (> #x2C0 (- *di-size* part-off)))
    (setq *wii-part-open* 0 *di-sec-cache* #xFFFFFFFF)
    (return-from wii-open-partition -1))
  (when (= *di-sec-buf* 0) (setq *di-sec-buf* (stage-alloc #x8100)))
  (setq *wii-part-open* 0 *di-sec-cache* #xFFFFFFFF)
  (when (= (wii-key-missing) 1) (return-from wii-open-partition -1))
  (let* ((hu (wrap 32 *di-fh*))
         (got (di-image-read hu part-off *di-sec-buf* #x2C0)))
    (declare (type u32 hu) (type s64 got))
    (when (/= got #x2C0) (return-from wii-open-partition -1))
    (let* ((tmd-size (mem-read 32 (+ *di-sec-buf* #x2A4)))
           (tmd-rel (ash (the u64 (mem-read 32 (+ *di-sec-buf* #x2A8))) 2))
           (data-rel (ash (the u64 (mem-read 32 (+ *di-sec-buf* #x2B8))) 2))
           (data-size (ash (the u64 (mem-read 32 (+ *di-sec-buf* #x2BC))) 2))
           (tmd-off (+ part-off tmd-rel))
           (data-off (+ part-off data-rel))
           (iv-ea (+ *di-sec-buf* #x8000))
           (key-ea (+ *di-sec-buf* #x8010)))
      (declare (type u32 tmd-size iv-ea key-ea)
               (type u64 tmd-rel data-rel data-size tmd-off data-off))
      (when (or (= data-size 0) (> data-off *di-size*) (> data-size (- *di-size* data-off)))
        (return-from wii-open-partition -1))
      (when (and (> tmd-size 0) (or (> tmd-off *di-size*) (> (the u64 tmd-size) (- *di-size* tmd-off))))
        (return-from wii-open-partition -1))
      ;; IV = 8-byte Title ID (ticket + 1DCh) followed by 8 zero bytes
      (dotimes (i 8)
        (mem-write 8 (+ iv-ea i) (mem-read 8 (+ *di-sec-buf* #x1DC i)))
        (mem-write 8 (+ iv-ea 8 i) 0))
      ;; Encrypted Title Key (ticket + 1BFh, 16 bytes) decrypted with the common key; a disc without encryption has
      ;; no use for it
      (dotimes (i 16)
        (mem-write 8 (+ key-ea i) (mem-read 8 (+ *di-sec-buf* #x1BF i))))
      (when (= *wii-no-crypt* 0)
        (aes-set-key-table *wii-common-key* 0 128)
        (aes-set-iv iv-ea)
        (aes-cbc-decrypt key-ea 16))
      (dotimes (i 16) (setf (aref *wii-title-key* i) (mem-read 8 (+ key-ea i))))
      (setq *wii-title-id-hi* (mem-read 32 (+ *di-sec-buf* #x1DC))
            *wii-title-id-lo* (mem-read 32 (+ *di-sec-buf* #x1E0))
            *wii-part-off* part-off
            *wii-part-tmd-off* tmd-off
            *wii-part-tmd-size* tmd-size
            *wii-part-data-off* data-off
            *wii-part-data-size* data-size
            *wii-part-open* 1
            *di-sec-cache* #xFFFFFFFF)
      0)))

(defun wii-find-partition-by-type (wanted-type)
  "scan Wii partition table at 40000h for the first partition matching WANTED-TYPE (0=GAME/DATA, 1=UPDATE, 2=CHANNEL) -> physical offset or 0"
  (declare (type u32 wanted-type))
  (when (or (< *di-fh* 0) (< *di-size* (+ +wii-part-table-off+ #x20)))
    (return-from wii-find-partition-by-type 0))
  (when (= *di-sec-buf* 0) (setq *di-sec-buf* (stage-alloc #x8100)))
  (let* ((hu (wrap 32 *di-fh*))
         (tbl (+ *di-sec-buf* #x8000))
         (ent (+ *di-sec-buf* #x8020)))
    (declare (type u32 hu tbl ent))
    (when (/= (di-image-read hu +wii-part-table-off+ tbl #x20) #x20)
      (return-from wii-find-partition-by-type 0))
    (dotimes (g 4 0)
      (let* ((cnt (mem-read 32 (+ tbl (* 8 g))))
             (off (ash (the u64 (mem-read 32 (+ tbl (* 8 g) 4))) 2))
             (lim (min cnt 16)))
        (declare (type u32 cnt lim) (type u64 off))
        (when (<= off *di-size*)
          (dotimes (j lim)
            (let ((eoff (+ off (* (the u64 j) 8))))
              (declare (type u64 eoff))
              (when (and (<= eoff (- *di-size* 8))
                         (= (di-image-read hu eoff ent 8) 8))
                (let ((poff (ash (the u64 (mem-read 32 ent)) 2))
                      (ptype (mem-read 32 (+ ent 4))))
                  (declare (type u64 poff) (type u32 ptype))
                  (when (and (= ptype wanted-type) (>= poff +wii-part-table-off+) (< poff *di-size*))
                    (return-from wii-find-partition-by-type poff)))))))))))

(defun wii-find-data-partition ()
  "scan Wii partition table at 40000h for the first DATA (type 0) partition -> physical offset or 0"
  (wii-find-partition-by-type 0))

(defun wii-fetch-cluster (cluster)
  "read and decrypt Wii partition cluster CLUSTER into *DI-SEC-BUF* -> 0 or -1"
  (declare (type u32 cluster))
  (when (= *di-sec-cache* cluster) (return-from wii-fetch-cluster 0))
  (when (or (< *di-fh* 0) (= *wii-part-open* 0)) (return-from wii-fetch-cluster -1))
  (when (= *di-sec-buf* 0) (setq *di-sec-buf* (stage-alloc #x8100)))
  (let* ((rel (* (the u64 cluster) +wii-cluster-raw+))
         (raw-off (+ *wii-part-data-off* rel)))
    (declare (type u64 rel raw-off))
    (when (or (> +wii-cluster-raw+ *wii-part-data-size*)
              (> rel (- *wii-part-data-size* +wii-cluster-raw+))
              (> +wii-cluster-raw+ *di-size*)
              (> raw-off (- *di-size* +wii-cluster-raw+)))
      (return-from wii-fetch-cluster -1))
    (let ((got (di-image-read (wrap 32 *di-fh*) raw-off *di-sec-buf* +wii-cluster-raw+)))
      (declare (type s64 got))
      (when (/= got +wii-cluster-raw+)
        (setq *di-sec-cache* #xFFFFFFFF)
        (return-from wii-fetch-cluster -1)))
    (when (= *wii-no-crypt* 0)
      ;; IV is raw ciphertext bytes 3D0h..3DFh of the cluster header (before touching hash block)
      (aes-set-key-table *wii-title-key* 0 128)
      (aes-set-iv (+ *di-sec-buf* #x3D0))
      (aes-cbc-decrypt (+ *di-sec-buf* +wii-cluster-hdr+) +wii-cluster-data+))
    (setq *di-sec-cache* cluster)
    0))

(defun wii-part-read (log-off dst len)
  "read LEN decrypted bytes from logical offset LOG-OFF of the open Wii partition into staging DST -> 0 or -1"
  (declare (type u64 log-off) (type u32 dst len))
  (when (or (< *di-fh* 0) (= *wii-part-open* 0) (and (> len 0) (= dst 0)))
    (return-from wii-part-read -1))
  (let ((done 0))
    (declare (type u32 done))
    (loop
      (when (>= done len) (return 0))
      (let* ((cur (+ log-off (the u64 done)))
             (cluster (wrap 32 (floor cur +wii-cluster-data+)))
             (in-off (wrap 32 (mod cur +wii-cluster-data+)))
             (chunk (min (- len done) (- +wii-cluster-data+ in-off))))
        (declare (type u64 cur) (type u32 cluster in-off chunk))
        (when (/= (wii-fetch-cluster cluster) 0) (return -1))
        (let ((src (+ *di-sec-buf* +wii-cluster-hdr+ in-off)))
          (declare (type u32 src))
          (dotimes (i chunk)
            (mem-write 8 (+ dst done i) (mem-read 8 (+ src i)))))
        (setq done (+ done chunk))))))

(defun wii-part-dma-read (log-off mar len)
  "stream LEN decrypted bytes from logical offset LOG-OFF of the open Wii partition into physical RAM at MAR -> 0 or -1"
  (declare (type u64 log-off) (type u32 mar len))
  (when (or (< *di-fh* 0)
            (= *wii-part-open* 0)
            (> (the u64 len) (- (the u64 #x100000000) (the u64 mar))))
    (return-from wii-part-dma-read -1))
  (let ((done 0))
    (declare (type u32 done))
    (loop
      (when (>= done len) (return 0))
      (let* ((cur (+ log-off (the u64 done)))
             (cluster (wrap 32 (floor cur +wii-cluster-data+)))
             (in-off (wrap 32 (mod cur +wii-cluster-data+)))
             (chunk (min (- len done) (- +wii-cluster-data+ in-off))))
        (declare (type u64 cur) (type u32 cluster in-off chunk))
        (when (/= (wii-fetch-cluster cluster) 0) (return -1))
        (let ((src (+ *di-sec-buf* +wii-cluster-hdr+ in-off)))
          (declare (type u32 src))
          (dotimes (i chunk)
            (gc-write8 (+ mar done i) (mem-read 8 (+ src i)))))
        (setq done (+ done chunk))))))

(defun di-finish-ok ()
  (setf (aref *di-regs* 7) (logandc2 (aref *di-regs* 7) 1)
        (aref *di-regs* 0) (logior (aref *di-regs* 0) +di-sr-tc-int+))
  (setq *di-error* +di-err-none+)
  (di-update-irq)
  nil)

(defun di-finish-err (err)
  (declare (type u32 err))
  (setf (aref *di-regs* 7) (logandc2 (aref *di-regs* 7) 1)
        (aref *di-regs* 0) (logior (aref *di-regs* 0) +di-sr-de-int+))
  (setq *di-error* err)
  (di-update-irq)
  nil)

(defun di-cmd-inquiry (mar dlen)
  "INQUIRY (12h): 32-byte drive info DMA into physical RAM at MAR"
  (declare (type u32 mar dlen))
  (let ((n (if (> dlen 0) (min dlen 32) 32)))
    (declare (type u32 n))
    (dotimes (i 32) (mem-write 8 (+ *di-buf* i) 0))
    (mem-write 32 *di-buf* #x00000002)         ; revision 0, device code 2
    (mem-write 32 (+ *di-buf* 4) #x20010608)   ; drive date 2001-06-08
    (dotimes (i n) (gc-write8 (+ mar i) (mem-read 8 (+ *di-buf* i))))
    (setf (aref *di-regs* 5) (wrap 32 (+ mar n))
          (aref *di-regs* 6) 0))
  (di-finish-ok))

(defun di-exec-cmd ()
  "execute the command in DICMDBUF0-2 when DICR.TSTART is written 1"
  (if (< *di-fh* 0)
      (progn
        (say 0 "di: the command " (hex (aref *di-regs* 2) 8) " " (hex (aref *di-regs* 3) 8) " "
             (hex (aref *di-regs* 4) 8) " is not described (no disc drive): the run stops (pc "
             (hex (wrap 32 (ppu-pc *cpu*)) 8) ")")
        (setq *gc-stop* 3))
      (let* ((cmd0 (aref *di-regs* 2))
             (cmd1 (aref *di-regs* 3))
             (cmd2 (aref *di-regs* 4))
             (mar-mask (if (= +gc-wii+ 1) #x1FFFFFE0 #x03FFFFE0))
             (mar (logand (aref *di-regs* 5) mar-mask))
             (dlen (aref *di-regs* 6))
             (op (ldb (byte 8 24) cmd0)))
        (declare (type u32 cmd0 cmd1 cmd2 mar-mask mar dlen) (type u8 op))
        (case op
          (#x12 (di-cmd-inquiry mar dlen))
          (#xA8
           (let ((sub (logand cmd0 #xFF)))
             (declare (type u8 sub))
             (cond ((= sub #x00)
                    (let ((disc-off (ash (the u64 cmd1) 2))
                          (n (if (> dlen 0) dlen cmd2)))
                      (declare (type u64 disc-off) (type u32 n))
                      (if (= (di-dma-read disc-off mar n) 0)
                          (progn
                            (setf (aref *di-regs* 5) (wrap 32 (+ mar n))
                                  (aref *di-regs* 6) 0)
                            (di-finish-ok))
                          (di-finish-err +di-err-out-of-range+))))
                   ((= sub #x40)
                    (let ((n (if (> dlen 0) (min dlen #x20) #x20)))
                      (declare (type u32 n))
                      (if (= (di-dma-read 0 mar n) 0)
                          (progn
                            (setf (aref *di-regs* 5) (wrap 32 (+ mar n))
                                  (aref *di-regs* 6) 0)
                            (di-finish-ok))
                          (di-finish-err +di-err-out-of-range+))))
                   (t (di-finish-err +di-err-invalid-field+)))))
          (#xAB
           (let ((disc-off (ash (the u64 cmd1) 2)))
             (declare (type u64 disc-off))
             (if (<= disc-off *di-size*)
                 (di-finish-ok)
                 (di-finish-err +di-err-out-of-range+))))
          (#xE0
           ;; status byte 0 = DVD_STATUS_READY; low 24 bits = latched error code
           (setf (aref *di-regs* 8) *di-error*)
           (di-finish-ok))
          (#xE2
           (setf (aref *di-regs* 8) 0)
           (di-finish-ok))
          ((#xE1 #xE3 #xE4)
           (di-finish-ok))
          (t
           (when (= *di-said* 0)
             (setq *di-said* 1)
             (say 1 "di: command " (hex cmd0 8) " " (hex cmd1 8) " " (hex cmd2 8)
                  " is not described, returning invalid command (pc "
                  (hex (wrap 32 (ppu-pc *cpu*)) 8) ")"))
           (di-finish-err +di-err-invalid-cmd+)))))
  nil)

(defun di-read32 (off)
  (declare (type u32 off))
  (if (and (< off #x28) (= (mod off 4) 0))
      (aref *di-regs* (ash off -2))
      (progn (io-unknown +dev-di+ off 32 0 0) 0)))

(defun di-write32 (off v)
  (declare (type u32 off v))
  (cond ((or (>= off #x28) (/= (mod off 4) 0)) (io-unknown +dev-di+ off 32 1 v))
        ((= off #x00)
         (let* ((old (aref *di-regs* 0))
                (masks (logand v (logior +di-sr-de-mask+ +di-sr-tc-mask+ +di-sr-brk-mask+)))
                (kept (logandc2 (logand old (logior +di-sr-de-int+ +di-sr-tc-int+ +di-sr-brk-int+))
                                (logand v (logior +di-sr-de-int+ +di-sr-tc-int+ +di-sr-brk-int+)))))
           (declare (type u32 old masks kept))
           (when (logbitp 0 v)
             (setq kept (logior kept +di-sr-brk-int+))
             (setf (aref *di-regs* 7) (logandc2 (aref *di-regs* 7) 1)))
           (setf (aref *di-regs* 0) (logior masks kept))
           (di-update-irq)))
        ((= off #x04)
         ;; bit 0 is read-only cover state (0 closed when disc present, 1 open); bit 1 mask; bit 2 W1C
         (let ((cover (if (di-disc-present-p) 0 +di-cvr-open+)))
           (declare (type u32 cover))
           (setf (aref *di-regs* 1)
                 (logior cover (logand v +di-cvr-mask+)
                         (logandc2 (logand (aref *di-regs* 1) +di-cvr-int+) (logand v +di-cvr-int+))))
           (di-update-irq)))
        ((= off #x14)
         (setf (aref *di-regs* 5) (logand v (if (= +gc-wii+ 1) #x1FFFFFE0 #x03FFFFE0))))
        ((= off #x18)
         (setf (aref *di-regs* 6) (logand v #xFFFFFFE0)))
        ((= off #x1C)
         (setf (aref *di-regs* 7) (logand v 7))
         (when (logbitp 0 v) (di-exec-cmd)))
        ((= off #x24) nil)               ; DICFG is read-only
        (t (setf (aref *di-regs* (ash off -2)) v)))
  nil)
