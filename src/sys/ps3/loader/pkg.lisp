;;;; pkg.lisp - PS3 PKG archives (PS3HEN debug and retail): header, metadata, SHA-1/AES-CTR decryption, install.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A PS3 package (.pkg) begins with a 192-byte big-endian header:
;;;;   0x00  magic         u32   0x7F504B47 ("\x7FPKG")
;;;;   0x04  revision      u16   0x8000 bit set = retail (finalized), clear = debug (PS3HEN / SDK)
;;;;   0x06  pkg_type      u16   0x0001 = PS3 (0x0002 = PSP/Vita, refused here)
;;;;   0x08  meta_offset   u32   metadata TLV table offset (usually 0xC0)
;;;;   0x0C  meta_count    u32   number of metadata TLV entries
;;;;   0x10  header_size   u32   total header + metadata size
;;;;   0x14  item_count    u32   number of 32-byte item records at data_offset
;;;;   0x18  total_size    u64   total PKG file size
;;;;   0x20  data_offset   u64   encrypted payload start offset
;;;;   0x28  data_size     u64   encrypted payload byte length
;;;;   0x30  content_id    u8[48] 36-byte ASCII content ID + 12 zero bytes
;;;;   0x60  qa_digest     u8[16] debug PKG SHA-1 cipher seed
;;;;   0x70  data_riv      u8[16] retail PKG AES-128-CTR initial IV
;;;;
;;;; Encryption of the payload [data_offset .. data_offset + data_size):
;;;;   * Debug / PS3HEN (revision bit 15 clear): 16-byte block stream cipher.
;;;;     For 16-byte block index B, form 64 bytes:
;;;;       qa_digest[0..7] || qa_digest[0..7] || qa_digest[8..15] || qa_digest[8..15]
;;;;       || 24 zero bytes || B (u64 big-endian)
;;;;     and XOR block B with the first 16 bytes of SHA-1 of those 64 bytes.
;;;;   * Retail (revision bit 15 set): AES-128-CTR with *PKG-AES-KEY* (gpkg_key)
;;;;     and 128-bit big-endian IV = data_riv + B.
;;;;
;;;; Inside the decrypted payload, item_count records of 32 bytes each describe
;;;; directories (type 0x04 / 0x12) and files (0x01 NPDRM SELF, 0x02 EDAT,
;;;; 0x03 regular, 0x09 SDAT, 0x0E regular, ...). Standard items unpack into
;;;; <FS_ROOT>/dev_hdd0/game/<TITLE_ID>/<name>. PS3HEN custom-path items
;;;; starting with "dev_hdd0/" unpack directly under <FS_ROOT>/dev_hdd0/...;
;;;; "dev_rewrite/" and "dev_blind/" map safely under <FS_ROOT>/dev_flash/...
;;;;
;;;; Format facts from [PSDEVWIKI-PKG] and RPCS3's Loader/PKG.{h,cpp} (facts only).
;;;;
;;;; Entry points:
;;;;   (pkg-probe path-ea path-len) -> 0 not a PKG, 1 valid magic, 2 .pkg suffix without magic
;;;;   (pkg-unpack-file pkg-ea pkg-len root-ea root-len) -> extracted file count >= 0 or < 0
;;;;   (pkg-load-for-boot h root-ea root-len) -> unpacks PKG and loads USRDIR/EBOOT.BIN into staging

(in-package :sys.ps3.loader)

;;; ---- layouts and constants ------------------------------------------------------------------

(define-guest-struct pkg-header
  (magic u32)
  (revision u16) (pkg-type u16)
  (meta-offset u32) (meta-count u32)
  (header-size u32) (item-count u32)
  (total-size u64)
  (data-offset u64) (data-size u64)
  (content-id u8 48)
  (qa-digest u8 16)
  (data-riv u8 16))

(define-guest-struct pkg-item-record
  (name-offset u32) (name-size u32)
  (data-offset u64) (data-size u64)
  (flags u32) (pad u32))

(defconstant +pkg-magic+ #x7F504B47)     ; "\x7FPKG"
(defconstant +pkg-header-min+ #xC0)      ; 192 bytes
(defconstant +pkg-type-ps3+ 1)
(defconstant +pkg-rev-retail+ #x8000)
(defconstant +pkg-item-size+ 32)
(defconstant +pkg-max-items+ 65536)
(defconstant +pkg-chunk-size+ 65536)
(defconstant +pkg-path-max+ 4096)

;; Metadata TLV IDs
(defconstant +pkg-meta-drm-type+ 1)
(defconstant +pkg-meta-content-type+ 2)
(defconstant +pkg-meta-install-dir+ #x0E)

;; Item record entry types (flags & 0xFF)
(defconstant +pkg-entry-npdrm+ #x01)
(defconstant +pkg-entry-edat+ #x02)
(defconstant +pkg-entry-regular+ #x03)
(defconstant +pkg-entry-folder+ #x04)
(defconstant +pkg-entry-sdat+ #x09)
(defconstant +pkg-entry-folder-alt+ #x12)

;;; ---- state for one PKG operation ------------------------------------------------------------

(declaim (type u8 *pkg-retail*)
         (type u32 *pkg-items* *pkg-drm-type* *pkg-content-type* *pkg-title-len*
               *pkg-install-dir-len* *pkg-eboot-item* *pkg-sfo-item* *pkg-files-extracted*
               *pkg-eboot-ea* *pkg-eboot-size*)
         (type u64 *pkg-data-offset* *pkg-data-size*)
         (type (simple-array (unsigned-byte 8) (16)) *pkg-riv* *pkg-ctr-iv*)
         (type (simple-array (unsigned-byte 8) (64)) *pkg-dbg-key*)
         (type (simple-array (unsigned-byte 8) (20)) *pkg-dbg-hash*)
         (type (simple-array (unsigned-byte 8) (32)) *pkg-title-id* *pkg-install-dir*))

(defparameter *pkg-retail* 0)
(defparameter *pkg-items* 0)
(defparameter *pkg-drm-type* 0)
(defparameter *pkg-content-type* 0)
(defparameter *pkg-data-offset* 0)
(defparameter *pkg-data-size* 0)
(defparameter *pkg-riv* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pkg-ctr-iv* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pkg-dbg-key* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pkg-dbg-hash* (make-array 20 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pkg-title-id* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pkg-title-len* 0)
(defparameter *pkg-install-dir* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pkg-install-dir-len* 0)
(defparameter *pkg-eboot-item* #xFFFFFFFF)
(defparameter *pkg-sfo-item* #xFFFFFFFF)
(defparameter *pkg-files-extracted* 0)
(defparameter *pkg-eboot-ea* 0)
(defparameter *pkg-eboot-size* 0)

;;; ---- probing & path helpers -----------------------------------------------------------------

(defun pkg-probe (path len)
  "Inspect host PATH (LEN bytes): 0 missing/dir/other, 1 valid \\x7FPKG magic,
   2 .pkg suffix without valid magic."
  (declare (type u32 path len))
  (let ((h (host-file-open path len)))
    (declare (type s32 h))
    (when (< h 0) (return-from pkg-probe 0))
    (let* ((top *stage-top*) (buf (stage-alloc 16))
           (got (if (= buf 0) -1 (host-file-read h 0 buf 4))))
      (declare (type u32 top buf) (type s64 got))
      (host-file-close h)
      (let ((res (cond ((< got 0) 0)
                       ((and (>= got 4) (= (mem-read 32 buf) +pkg-magic+)) 1)
                       ((path-has-suffix path len ".pkg") 2)
                       (t 0))))
        (setq *stage-top* top)
        res))))

(defun pkg-probe-handle (h)
  "T when open host file H begins with \\x7FPKG."
  (declare (type s32 h))
  (let* ((top *stage-top*) (buf (stage-alloc 16)))
    (declare (type u32 top buf))
    (when (= buf 0) (return-from pkg-probe-handle nil))
    (let ((ok (and (= (host-file-read h 0 buf 4) 4) (= (mem-read 32 buf) +pkg-magic+))))
      (setq *stage-top* top)
      ok)))

(defun pkg-safe-dirname-p (ea len)
  "T when LEN bytes at EA form a valid single directory name (1..31 printable non-slash chars, not . or ..)."
  (declare (type u32 ea len))
  (when (or (= len 0) (>= len 32)) (return-from pkg-safe-dirname-p nil))
  (when (and (= len 1) (= (mem-read 8 ea) 46)) (return-from pkg-safe-dirname-p nil))
  (when (and (= len 2) (= (mem-read 8 ea) 46) (= (mem-read 8 (+ ea 1)) 46))
    (return-from pkg-safe-dirname-p nil))
  (dotimes (i len t)
    (let ((c (mem-read 8 (+ ea i))))
      (declare (type u8 c))
      (when (or (< c 33) (> c 126) (= c 47) (= c 92) (= c 58))
        (return nil)))))

(defun pkg-sanitize-path (src len dst max)
  "Normalize PKG entry path SRC (LEN bytes) into DST (cap MAX): convert '\\' to '/',
   strip leading '/' and './', reject NUL or '..' traversal -> length >= 0, or -1 on error."
  (declare (type u32 src len dst max))
  (let ((i 0) (out 0))
    (declare (type u32 i out))
    (loop while (< i len) do
      (let ((c (mem-read 8 (+ src i))))
        (declare (type u8 c))
        (when (= c 0) (return-from pkg-sanitize-path -1))
        (when (or (= c 47) (= c 92))
          (setq i (+ i 1)))
        (unless (or (= c 47) (= c 92)) (return))))
    (loop while (< i len) do
      (let ((seg-start i))
        (declare (type u32 seg-start))
        (loop while (and (< i len)
                         (let ((c (mem-read 8 (+ src i))))
                           (and (/= c 47) (/= c 92)))) do
          (when (= (mem-read 8 (+ src i)) 0) (return-from pkg-sanitize-path -1))
          (setq i (+ i 1)))
        (let ((seg-len (- i seg-start)))
          (declare (type u32 seg-len))
          (cond ((= seg-len 0) nil)
                ((and (= seg-len 1) (= (mem-read 8 (+ src seg-start)) 46)) nil)
                ((and (= seg-len 2)
                      (= (mem-read 8 (+ src seg-start)) 46)
                      (= (mem-read 8 (+ src seg-start 1)) 46))
                 (return-from pkg-sanitize-path -1))
                (t
                 (when (> out 0)
                   (when (>= out max) (return-from pkg-sanitize-path -1))
                   (mem-write 8 (+ dst out) 47)
                   (setq out (+ out 1)))
                 (when (> (+ out seg-len) max) (return-from pkg-sanitize-path -1))
                 (guest-move (+ dst out) (+ src seg-start) seg-len)
                 (setq out (+ out seg-len)))))
        (loop while (and (< i len)
                         (let ((c (mem-read 8 (+ src i))))
                           (or (= c 47) (= c 92)))) do
          (setq i (+ i 1)))))
    (the s32 out)))

(defun pkg-prefix-ci-p (ea len lit-ea lit-len)
  "T when LEN bytes at EA start with LIT-LEN bytes at LIT-EA (ASCII case-insensitive)."
  (declare (type u32 ea len lit-ea lit-len))
  (and (>= len lit-len) (bytes-equal-ci ea lit-ea lit-len)))

(defun pkg-name-eq-ci-p (ea len lit-ea lit-len)
  (declare (type u32 ea len lit-ea lit-len))
  (and (= len lit-len) (bytes-equal-ci ea lit-ea lit-len)))

;;; ---- payload decryption (random-access retail AES-128-CTR and debug SHA-1 stream) -----------

(defun pkg-add-iv128 (base-arr block-idx out-arr)
  "Compute 128-bit big-endian OUT-ARR = BASE-ARR + BLOCK-IDX."
  (declare (type (simple-array (unsigned-byte 8) (16)) base-arr out-arr) (type u64 block-idx))
  (let ((carry block-idx))
    (declare (type u64 carry))
    (loop for i from 15 downto 0 do
      (let ((sum (+ (the u64 (aref base-arr i)) (logand carry #xFF))))
        (declare (type u64 sum))
        (setf (aref out-arr i) (logand sum #xFF))
        (setq carry (+ (ash carry -8) (ash sum -8))))))
  nil)

(defun pkg-decrypt-blocks-debug (ea len start-block)
  "Decrypt LEN bytes (at guest EA, starting at 16-byte block START-BLOCK) using PS3 Debug PKG SHA-1 cipher."
  (declare (type u32 ea len) (type u64 start-block))
  (let ((done 0) (blk start-block))
    (declare (type u32 done) (type u64 blk))
    (loop while (< done len) do
      ;; Store big-endian 64-bit block index at *pkg-dbg-key*[0x38..0x3F]
      (dotimes (k 8)
        (setf (aref *pkg-dbg-key* (+ 56 k)) (ldb (byte 8 (* 8 (- 7 k))) blk)))
      (sha1-start)
      (dotimes (k 64) (sha1-byte (aref *pkg-dbg-key* k)))
      (sha1-finish *pkg-dbg-hash*)
      (let ((n (min 16 (- len done))))
        (declare (type u32 n))
        (dotimes (j n)
          (let ((p (+ ea done j)))
            (mem-write 8 p (logxor (mem-read 8 p) (aref *pkg-dbg-hash* j)))))
        (setq done (+ done n) blk (+ blk 1)))))
  nil)

(defun pkg-decrypt-range (h off dst len)
  "Read and decrypt LEN bytes from payload offset OFF of open PKG H into guest DST -> 0 or < 0.
   Handles arbitrary non-16-byte-aligned OFF safely."
  (declare (type s32 h) (type u64 off) (type u32 dst len))
  (when (= len 0) (return-from pkg-decrypt-range 0))
  (when (> (+ off len) *pkg-data-size*) (return-from pkg-decrypt-range fmt-e-format))
  (let* ((start-block (floor off 16))
         (lead (wrap 32 (mod off 16)))
         (aligned-off (* start-block 16))
         (need (+ lead len)))
    (declare (type u64 start-block aligned-off) (type u32 lead need))
    (if (= lead 0)
        (progn
          (when (< (host-file-read h (+ *pkg-data-offset* aligned-off) dst len) len)
            (return-from pkg-decrypt-range ldr-e-io))
          (if (= *pkg-retail* 1)
              (progn
                (pkg-add-iv128 *pkg-riv* start-block *pkg-ctr-iv*)
                (aes-set-key-table *pkg-aes-key* 0 128)
                (aes-set-iv-table *pkg-ctr-iv* 0)
                (aes-ctr dst len))
              (pkg-decrypt-blocks-debug dst len start-block))
          0)
        ;; Unaligned start offset: decrypt from aligned block boundary in scratch, then copy
        (let* ((top *stage-top*)
               (tmp (stage-alloc (+ need 16))))
          (declare (type u32 top tmp))
          (when (= tmp 0) (return-from pkg-decrypt-range ldr-e-space))
          (when (< (host-file-read h (+ *pkg-data-offset* aligned-off) tmp need) need)
            (setq *stage-top* top)
            (return-from pkg-decrypt-range ldr-e-io))
          (if (= *pkg-retail* 1)
              (progn
                (pkg-add-iv128 *pkg-riv* start-block *pkg-ctr-iv*)
                (aes-set-key-table *pkg-aes-key* 0 128)
                (aes-set-iv-table *pkg-ctr-iv* 0)
                (aes-ctr tmp need))
              (pkg-decrypt-blocks-debug tmp need start-block))
          (guest-move dst (+ tmp lead) len)
          (setq *stage-top* top)
          0))))

;;; ---- header & metadata parsing --------------------------------------------------------------

(defun pkg-set-title-from-guest (ea len)
  (declare (type u32 ea len))
  (when (pkg-safe-dirname-p ea len)
    (dotimes (i len) (setf (aref *pkg-title-id* i) (mem-read 8 (+ ea i))))
    (setq *pkg-title-len* len)
    t))

(defun pkg-parse-metadata (h meta-off meta-cnt)
  "Walk metadata TLV entries at META-OFF to capture DRM type, content type and optional install dir."
  (declare (type s32 h) (type u32 meta-off meta-cnt))
  (setq *pkg-drm-type* 0 *pkg-content-type* 0 *pkg-install-dir-len* 0)
  (when (or (= meta-cnt 0) (< meta-off +pkg-header-min+) (>= meta-off *pkg-data-offset*))
    (return-from pkg-parse-metadata 0))
  (let* ((top *stage-top*)
         (hdr (stage-alloc 8))
         (val (stage-alloc 128))
         (pos (the u64 meta-off))
         (limit *pkg-data-offset*))
    (declare (type u32 top hdr val) (type u64 pos limit))
    (when (= val 0) (return-from pkg-parse-metadata ldr-e-space))
    (dotimes (i (min meta-cnt 64))
      (when (> (+ pos 8) limit) (return))
      (when (< (host-file-read h pos hdr 8) 8) (return))
      (let ((id (mem-read 32 hdr))
            (sz (mem-read 32 (+ hdr 4))))
        (declare (type u32 id sz))
        (setq pos (+ pos 8))
        (when (> (+ pos sz) limit) (return))
        (cond
          ((and (= id +pkg-meta-drm-type+) (= sz 4))
           (when (= (host-file-read h pos val 4) 4)
             (setq *pkg-drm-type* (mem-read 32 val))))
          ((and (= id +pkg-meta-content-type+) (= sz 4))
           (when (= (host-file-read h pos val 4) 4)
             (setq *pkg-content-type* (mem-read 32 val))))
          ((and (= id +pkg-meta-install-dir+) (> sz 0) (<= sz 64))
           (when (= (host-file-read h pos val sz) sz)
             (let ((slen (cstr-len val sz)))
               (declare (type u32 slen))
               (when (pkg-safe-dirname-p val slen)
                 (dotimes (k slen) (setf (aref *pkg-install-dir* k) (mem-read 8 (+ val k))))
                 (setq *pkg-install-dir-len* slen))))))
        (setq pos (+ pos sz))))
    (setq *stage-top* top)
    0))

(defun pkg-parse-header (h fsize)
  "Read and validate the 192-byte PS3 PKG header and metadata -> 0 or negative LDR-E-*."
  (declare (type s32 h) (type s64 fsize))
  (when (< fsize +pkg-header-min+)
    (say 0 "pkg: file smaller than 192-byte header")
    (return-from pkg-parse-header ldr-e-format))
  (let* ((top *stage-top*)
         (hdr (stage-alloc +pkg-header-min+)))
    (declare (type u32 top hdr))
    (when (= hdr 0) (return-from pkg-parse-header ldr-e-space))
    (when (< (host-file-read h 0 hdr +pkg-header-min+) +pkg-header-min+)
      (setq *stage-top* top)
      (return-from pkg-parse-header ldr-e-io))
    (let ((magic (guest-ref pkg-header magic hdr))
          (rev (guest-ref pkg-header revision hdr))
          (ptype (guest-ref pkg-header pkg-type hdr))
          (moff (guest-ref pkg-header meta-offset hdr))
          (mcnt (guest-ref pkg-header meta-count hdr))
          (icnt (guest-ref pkg-header item-count hdr))
          (doff (guest-ref pkg-header data-offset hdr))
          (dsize (guest-ref pkg-header data-size hdr)))
      (declare (type u32 magic moff mcnt icnt) (type (unsigned-byte 16) rev ptype)
               (type u64 doff dsize))
      (when (/= magic +pkg-magic+)
        (setq *stage-top* top)
        (say 0 "pkg: bad magic " (hex magic 8))
        (return-from pkg-parse-header ldr-e-format))
      (when (/= ptype +pkg-type-ps3+)
        (setq *stage-top* top)
        (say 0 "pkg: unsupported package type " (hex ptype 4) " (only PS3 type 1 is supported)")
        (return-from pkg-parse-header ldr-e-unsupported))
      (when (or (= icnt 0) (> icnt +pkg-max-items+)
                (< doff +pkg-header-min+) (> doff fsize)
                (> dsize (- fsize doff))
                (> (* (the u64 icnt) +pkg-item-size+) dsize))
        (setq *stage-top* top)
        (say 0 "pkg: invalid data bounds or item count (" (udec icnt) ")")
        (return-from pkg-parse-header ldr-e-format))
      (setq *pkg-retail* (if (/= (logand rev +pkg-rev-retail+) 0) 1 0)
            *pkg-items* icnt
            *pkg-data-offset* doff
            *pkg-data-size* dsize
            *pkg-title-len* 0
            *pkg-eboot-item* #xFFFFFFFF
            *pkg-sfo-item* #xFFFFFFFF
            *pkg-files-extracted* 0)
      ;; Load retail RIV (+0x70) and debug QA digest (+0x60) into cipher state
      (dotimes (i 16)
        (setf (aref *pkg-riv* i) (mem-read 8 (+ hdr #x70 i))))
      (dotimes (i 64) (setf (aref *pkg-dbg-key* i) 0))
      (dotimes (i 8)
        (let ((lo (mem-read 8 (+ hdr #x60 i)))
              (hi (mem-read 8 (+ hdr #x68 i))))
          (setf (aref *pkg-dbg-key* i) lo
                (aref *pkg-dbg-key* (+ 8 i)) lo
                (aref *pkg-dbg-key* (+ 16 i)) hi
                (aref *pkg-dbg-key* (+ 24 i)) hi)))
      ;; Default TITLE_ID from content_id[7..15] when formatted as XX0000-TITLEID00_00-...
      (let ((cid (+ hdr #x30)))
        (declare (type u32 cid))
        (when (and (= (mem-read 8 (+ cid 6)) 45) (pkg-safe-dirname-p (+ cid 7) 9))
          (pkg-set-title-from-guest (+ cid 7) 9)))
      (if (= *pkg-retail* 1)
          (say 1 "pkg: retail, " (udec icnt) " items, content " (text (+ hdr #x30) (cstr-len (+ hdr #x30) 36)))
          (say 1 "pkg: debug (PS3HEN), " (udec icnt) " items, content " (text (+ hdr #x30) (cstr-len (+ hdr #x30) 36))))
      (setq *stage-top* top)
      (pkg-parse-metadata h moff mcnt))))

;;; ---- item scanning & extraction -------------------------------------------------------------

(defun pkg-entry-dir-p (flags)
  (declare (type u32 flags))
  (let ((ty (logand flags #xFF)))
    (declare (type u8 ty))
    (or (= ty +pkg-entry-folder+) (= ty +pkg-entry-folder-alt+))))

(defun pkg-write-streamed-file (h item-off item-size out-path out-len chunk-ea)
  "Decrypt ITEM-SIZE bytes from payload offset ITEM-OFF in 64 KiB chunks and write OUT-PATH -> 0 or < 0."
  (declare (type s32 h) (type u64 item-off item-size) (type u32 out-path out-len chunk-ea))
  ;; Ensure parent directory exists
  (let ((slash out-len))
    (declare (type u32 slash))
    (loop while (and (> slash 0) (/= (mem-read 8 (+ out-path (- slash 1))) 47)) do
      (setq slash (- slash 1)))
    (when (> slash 1)
      (let ((mr (pup-mkdirs out-path (- slash 1))))
        (when (< mr 0) (return-from pkg-write-streamed-file mr)))))
  (let ((oh (host-file-create out-path out-len)))
    (declare (type s32 oh))
    (when (< oh 0)
      (say 0 "pkg: cannot create " (text out-path out-len))
      (return-from pkg-write-streamed-file ldr-e-io))
    (let ((done 0))
      (declare (type u64 done))
      (loop while (< done item-size) do
        (let ((take (if (< (- item-size done) +pkg-chunk-size+)
                        (wrap 32 (- item-size done))
                        +pkg-chunk-size+)))
          (declare (type u32 take))
          (let ((dr (pkg-decrypt-range h (+ item-off done) chunk-ea take)))
            (when (< dr 0)
              (host-file-close oh)
              (return-from pkg-write-streamed-file dr)))
          (let ((wr (host-file-write oh done chunk-ea take)))
            (declare (type s64 wr))
            (when (/= wr take)
              (host-file-close oh)
              (return-from pkg-write-streamed-file ldr-e-io)))
          (setq done (+ done take)))))
    (host-file-close oh)
    0))

(defun pkg-build-dest-path (dst max root-ea root-len rel-ea rel-len lit-ea)
  "Map sanitized PKG relative path REL-EA into host path DST under ROOT-EA:
   - dev_hdd0/... -> <ROOT>/dev_hdd0/... (PS3HEN custom HDD path)
   - dev_rewrite/... or dev_blind/... -> <ROOT>/dev_flash/... (PS3HEN flash path, sandboxed)
   - anything else -> <ROOT>/dev_hdd0/game/<TITLE_ID>/<REL>
   -> length written to DST, or #xFFFFFFFF on overflow."
  (declare (type u32 dst max root-ea root-len rel-ea rel-len lit-ea))
  (let ((rlen root-len))
    (declare (type u32 rlen))
    (loop while (and (> rlen 1) (= (mem-read 8 (+ root-ea (- rlen 1))) 47)) do
      (setq rlen (- rlen 1)))
    (let ((pos (pup-append-bytes dst 0 max root-ea rlen)))
      (declare (type u32 pos))
      (when (= pos #xFFFFFFFF) (return-from pkg-build-dest-path #xFFFFFFFF))
      (when (and (> pos 0) (/= (mem-read 8 (+ dst (- pos 1))) 47))
        (when (>= pos max) (return-from pkg-build-dest-path #xFFFFFFFF))
        (mem-write 8 (+ dst pos) 47)
        (setq pos (+ pos 1)))
      (cond
        ((pkg-prefix-ci-p rel-ea rel-len lit-ea (put-literal lit-ea "dev_hdd0/"))
         (pup-append-bytes dst pos max rel-ea rel-len))
        ((pkg-prefix-ci-p rel-ea rel-len lit-ea (put-literal lit-ea "dev_rewrite/"))
         (setq pos (pup-append-bytes dst pos max lit-ea (put-literal lit-ea "dev_flash/")))
         (if (= pos #xFFFFFFFF) #xFFFFFFFF
             (pup-append-bytes dst pos max (+ rel-ea 12) (- rel-len 12))))
        ((pkg-prefix-ci-p rel-ea rel-len lit-ea (put-literal lit-ea "dev_blind/"))
         (setq pos (pup-append-bytes dst pos max lit-ea (put-literal lit-ea "dev_flash/")))
         (if (= pos #xFFFFFFFF) #xFFFFFFFF
             (pup-append-bytes dst pos max (+ rel-ea 10) (- rel-len 10))))
        (t
         (setq pos (pup-append-bytes dst pos max lit-ea (put-literal lit-ea "dev_hdd0/game/")))
         (when (= pos #xFFFFFFFF) (return-from pkg-build-dest-path #xFFFFFFFF))
         (when (> (+ pos *pkg-title-len* 1) max) (return-from pkg-build-dest-path #xFFFFFFFF))
         (dotimes (k *pkg-title-len*)
           (mem-write 8 (+ dst pos k) (aref *pkg-title-id* k)))
         (setq pos (+ pos *pkg-title-len*))
         (mem-write 8 (+ dst pos) 47)
         (setq pos (+ pos 1))
         (pup-append-bytes dst pos max rel-ea rel-len))))))

(defun pkg-extract-open (h fsize root-ea root-len load-sfo-p)
  "Validate and unpack already-open PKG handle H into ROOT-EA -> file count >= 0, or < 0.
   Records *PKG-SFO-ITEM*, *PKG-EBOOT-ITEM* and *PKG-TITLE-ID*."
  (declare (type s32 h) (type s64 fsize) (type u32 root-ea root-len) (type u8 load-sfo-p))
  (let ((hr (pkg-parse-header h fsize)))
    (when (< hr 0) (return-from pkg-extract-open hr)))
  (let* ((top *stage-top*)
         (table-bytes (* *pkg-items* +pkg-item-size+))
         (table-ea (stage-alloc (+ table-bytes 16)))
         (raw-name (stage-alloc 1024))
         (clean-name (stage-alloc 1024))
         (full-path (stage-alloc +pkg-path-max+))
         (lit-ea (stage-alloc 64))
         (chunk-ea (stage-alloc +pkg-chunk-size+)))
    (declare (type u32 top table-bytes table-ea raw-name clean-name full-path lit-ea chunk-ea))
    (when (= chunk-ea 0)
      (setq *stage-top* top)
      (return-from pkg-extract-open ldr-e-space))
    ;; Decrypt the entire item table once (starting at payload offset 0)
    (let ((tr (pkg-decrypt-range h 0 table-ea table-bytes)))
      (when (< tr 0)
        (setq *stage-top* top)
        (return-from pkg-extract-open tr)))
    ;; Pass 1: validate all items, locate PARAM.SFO and USRDIR/EBOOT.BIN
    (dotimes (i *pkg-items*)
      (let* ((rec (+ table-ea (* i +pkg-item-size+)))
             (noff (guest-ref pkg-item-record name-offset rec))
             (nsz (guest-ref pkg-item-record name-size rec))
             (doff (guest-ref pkg-item-record data-offset rec))
             (dsz (guest-ref pkg-item-record data-size rec))
             (flags (guest-ref pkg-item-record flags rec)))
        (declare (type u32 rec noff nsz flags) (type u64 doff dsz))
        (when (or (= nsz 0) (> nsz 1023)
                  (> (+ (the u64 noff) nsz) *pkg-data-size*)
                  (and (not (pkg-entry-dir-p flags)) (> (+ doff dsz) *pkg-data-size*)))
          (say 0 "pkg: corrupt item record " (udec i) " (wrong key or malformed PKG)")
          (setq *stage-top* top)
          (return-from pkg-extract-open ldr-e-decrypt))
        (let ((nr (pkg-decrypt-range h noff raw-name nsz)))
          (when (< nr 0)
            (setq *stage-top* top)
            (return-from pkg-extract-open nr)))
        (let ((clen (pkg-sanitize-path raw-name nsz clean-name 1023)))
          (declare (type s32 clen))
          (when (<= clen 0)
            (say 0 "pkg: refusing unsafe path in item " (udec i))
            (setq *stage-top* top)
            (return-from pkg-extract-open ldr-e-format))
          (when (not (pkg-entry-dir-p flags))
            (when (and (= *pkg-sfo-item* #xFFFFFFFF)
                       (or (pkg-name-eq-ci-p clean-name clen lit-ea (put-literal lit-ea "PARAM.SFO"))
                           (and (pkg-prefix-ci-p clean-name clen lit-ea (put-literal lit-ea "dev_hdd0/game/"))
                                (>= clen 24)
                                (bytes-equal-ci (+ clean-name (- clen 10)) lit-ea (put-literal lit-ea "/PARAM.SFO")))))
              (setq *pkg-sfo-item* i))
            (when (and (= *pkg-eboot-item* #xFFFFFFFF)
                       (or (pkg-name-eq-ci-p clean-name clen lit-ea (put-literal lit-ea "USRDIR/EBOOT.BIN"))
                           (and (pkg-prefix-ci-p clean-name clen lit-ea (put-literal lit-ea "dev_hdd0/game/"))
                                (>= clen 31)
                                (bytes-equal-ci (+ clean-name (- clen 17)) lit-ea (put-literal lit-ea "/USRDIR/EBOOT.BIN")))))
              (setq *pkg-eboot-item* i))))))
    ;; Resolve TITLE_ID: PARAM.SFO > metadata 0x0E > content_id[7..15] > "PKG000000"
    (when (/= *pkg-sfo-item* #xFFFFFFFF)
      (let* ((rec (+ table-ea (* *pkg-sfo-item* +pkg-item-size+)))
             (so (guest-ref pkg-item-record data-offset rec))
             (ss (guest-ref pkg-item-record data-size rec)))
        (declare (type u32 rec) (type u64 so ss))
        (when (and (>= ss 20) (<= ss +pkg-chunk-size+))
          (when (= (pkg-decrypt-range h so chunk-ea (wrap 32 ss)) 0)
            (when (= (psf-check chunk-ea (wrap 32 ss)) 0)
              (let ((tid-e (psf-entry chunk-ea "TITLE_ID")))
                (declare (type u32 tid-e))
                (when (/= tid-e 0)
                  (pkg-set-title-from-guest (psf-value chunk-ea tid-e)
                                            (psf-length chunk-ea tid-e))))
              (when (= load-sfo-p 1)
                (psf-say chunk-ea "TITLE_ID")
                (psf-say chunk-ea "TITLE")
                (psf-say chunk-ea "CATEGORY")
                (psf-say chunk-ea "APP_VER")
                (psf-say chunk-ea "PS3_SYSTEM_VER")
                (hle-set-game-sfo chunk-ea (wrap 32 ss))))))))
    (when (and (= *pkg-title-len* 0) (> *pkg-install-dir-len* 0))
      (dotimes (k *pkg-install-dir-len*)
        (setf (aref *pkg-title-id* k) (aref *pkg-install-dir* k)))
      (setq *pkg-title-len* *pkg-install-dir-len*))
    (when (= *pkg-title-len* 0)
      (let ((n (put-literal lit-ea "PKG000000")))
        (dotimes (k n) (setf (aref *pkg-title-id* k) (mem-read 8 (+ lit-ea k))))
        (setq *pkg-title-len* n)))
    ;; Pass 2: create directories and stream out files
    (dotimes (i *pkg-items*)
      (let* ((rec (+ table-ea (* i +pkg-item-size+)))
             (noff (guest-ref pkg-item-record name-offset rec))
             (nsz (guest-ref pkg-item-record name-size rec))
             (doff (guest-ref pkg-item-record data-offset rec))
             (dsz (guest-ref pkg-item-record data-size rec))
             (flags (guest-ref pkg-item-record flags rec)))
        (declare (type u32 rec noff nsz flags) (type u64 doff dsz))
        (pkg-decrypt-range h noff raw-name nsz)
        (let* ((clen (pkg-sanitize-path raw-name nsz clean-name 1023))
               (flen (pkg-build-dest-path full-path (- +pkg-path-max+ 1) root-ea root-len clean-name clen lit-ea)))
          (declare (type s32 clen) (type u32 flen))
          (when (= flen #xFFFFFFFF)
            (setq *stage-top* top)
            (return-from pkg-extract-open ldr-e-space))
          (if (pkg-entry-dir-p flags)
              (let ((mr (pup-mkdirs full-path flen)))
                (when (< mr 0)
                  (setq *stage-top* top)
                  (return-from pkg-extract-open mr)))
              (let ((wr (pkg-write-streamed-file h doff dsz full-path flen chunk-ea)))
                (when (< wr 0)
                  (setq *stage-top* top)
                  (return-from pkg-extract-open wr))
                (setq *pkg-files-extracted* (+ *pkg-files-extracted* 1)))))))
    (setq *stage-top* top)
    (the s32 *pkg-files-extracted*)))

;;; ---- public entry points --------------------------------------------------------------------

(defun pkg-unpack-file (pkg-ea pkg-len root-ea root-len)
  "Validate and unpack PS3 .pkg at host path PKG-EA into FS_ROOT directory ROOT-EA
   -> extracted file count >= 0, or negative LDR-E-*."
  (declare (type u32 pkg-ea pkg-len root-ea root-len))
  (let ((h (host-file-open pkg-ea pkg-len)))
    (declare (type s32 h))
    (when (< h 0)
      (say 0 "pkg: cannot open " (text pkg-ea pkg-len))
      (return-from pkg-unpack-file ldr-e-io))
    (let ((fsize (host-file-size h)))
      (declare (type s64 fsize))
      (when (< fsize 0)
        (host-file-close h)
        (return-from pkg-unpack-file ldr-e-io))
      (let ((res (pkg-extract-open h fsize root-ea root-len 0)))
        (host-file-close h)
        res))))

(defun pkg-read-fs-root (ea max)
  "Read host FS_ROOT setting into EA (cap MAX), defaulting to \"./kit-fs\" -> length."
  (declare (type u32 ea max))
  (let ((c0 (host-setting-byte "FS_ROOT" 0)))
    (declare (type s32 c0))
    (if (< c0 0)
        (put-literal ea "./kit-fs")
        (let ((n 0))
          (declare (type u32 n))
          (loop while (< n max) do
            (let ((c (host-setting-byte "FS_ROOT" n)))
              (declare (type s32 c))
              (when (< c 0) (return))
              (mem-write 8 (+ ea n) c)
              (setq n (+ n 1))))
          n))))

(defun pkg-load-for-boot (h max-image)
  "Unpack open PKG handle H into FS_ROOT and stage its USRDIR/EBOOT.BIN into *PKG-EBOOT-EA* /
   *PKG-EBOOT-SIZE* -> 0 or negative LDR-E-*. Closes H before returning."
  (declare (type s32 h) (type u32 max-image))
  (setq *pkg-eboot-ea* 0 *pkg-eboot-size* 0)
  (let ((fsize (host-file-size h)))
    (declare (type s64 fsize))
    (when (< fsize 0)
      (host-file-close h)
      (return-from pkg-load-for-boot ldr-e-io))
    (let* ((root-ea (stage-alloc 4096))
           (root-len (if (= root-ea 0) 0 (pkg-read-fs-root root-ea 4095))))
      (declare (type u32 root-ea root-len))
      (when (= root-ea 0)
        (host-file-close h)
        (return-from pkg-load-for-boot ldr-e-space))
      (let ((nfiles (pkg-extract-open h fsize root-ea root-len 1)))
        (declare (type s32 nfiles))
        (when (< nfiles 0)
          (host-file-close h)
          (return-from pkg-load-for-boot nfiles))
        (when (= *pkg-eboot-item* #xFFFFFFFF)
          (host-file-close h)
          (say 0 "pkg: unpacked " (udec nfiles) " files; no USRDIR/EBOOT.BIN to boot")
          (return-from pkg-load-for-boot ldr-e-notfound))
        ;; Decrypt USRDIR/EBOOT.BIN directly into staging for ldr-boot
        (let* ((rec-ea (stage-alloc +pkg-item-size+)))
          (declare (type u32 rec-ea))
          (when (= rec-ea 0)
            (host-file-close h)
            (return-from pkg-load-for-boot ldr-e-space))
          (let ((rr (pkg-decrypt-range h (* (the u64 *pkg-eboot-item*) +pkg-item-size+) rec-ea +pkg-item-size+)))
            (when (< rr 0)
              (host-file-close h)
              (return-from pkg-load-for-boot rr)))
          (let ((eoff (guest-ref pkg-item-record data-offset rec-ea))
                (esize (guest-ref pkg-item-record data-size rec-ea)))
            (declare (type u64 eoff esize))
            (when (or (= esize 0) (> esize max-image))
              (host-file-close h)
              (return-from pkg-load-for-boot ldr-e-space))
            (let ((ea (stage-alloc (wrap 32 esize))))
              (declare (type u32 ea))
              (when (= ea 0)
                (host-file-close h)
                (return-from pkg-load-for-boot ldr-e-space))
              (let ((dr (pkg-decrypt-range h eoff ea (wrap 32 esize))))
                (host-file-close h)
                (when (< dr 0) (return-from pkg-load-for-boot dr)))
              (setq *pkg-eboot-ea* ea *pkg-eboot-size* (wrap 32 esize))
              0)))))))
