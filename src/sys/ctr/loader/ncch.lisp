;;;; ncch.lisp - an NCCH: its header, the ExHeader, the ExeFS's .code placed as the process's segments, the RomFS, the SMDH.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The layouts are 3DBrew's "NCCH", "NCCH/Extended Header", "ExeFS",
;;;; "RomFS" and "SMDH" pages [3DBREW], as ScarletNX's loader reads them
;;;; [SCARLETNX src/3ds/loader/ncch.c, romfs.c, smdh.c]:
;;;;
;;;;   * the header (#x200 bytes): "NCCH" at #x100, the content size in media
;;;;     units of #x200 bytes at #x104, the program ID at #x118, the
;;;;     ExHeader's size at #x180 (#x400), the flags at #x188 (byte 5 the
;;;;     content type, bit 1 executable; byte 7 bit 2 NoCrypto), the ExeFS's
;;;;     offset and size (units) at #x1A0, the RomFS's at #x1B0;
;;;;   * the ExHeader at #x200: the code set's name (8 bytes), its flags at #xD
;;;;     (bit 0: .code is compressed), the text, read-only and data segments'
;;;;     address, pages and size at #x10, #x20, #x30, the main thread's stack
;;;;     size at #x1C, the BSS size at #x3C; the access control info at #x200:
;;;;     the program ID, the ARM11 local capabilities' flag 0 at #x20E (bits
;;;;     4-7 the Old 3DS system mode), the main thread's priority at #x20F,
;;;;     the kernel capabilities (28 words) at #x370;
;;;;   * the ExeFS: ten entries of a name (8 bytes), an offset and a size,
;;;;     the files from #x200;
;;;;   * the RomFS: the IVFC header, its level 3 (the file system) at the
;;;;     master hash's end (#x60 + its size) rounded up to level 3's block.
;;;;
;;;; An NCCH is read through a view (crypt.lisp), which takes off its
;;;; layers when it is encrypted; then its ExHeader must read as the hash at
;;;; #x160 says, or the keys are not the console's. The .code is staged,
;;;; expanded (blz.lisp) and each segment copied to its address; the RomFS is
;;;; not read now: its level 3's place in the view is kept for fs:USER,
;;;; which reads it where it lies (ROMFS-READ).
;;;;
;;;; An update (--update, view 1: an NCCH, a CIA's content 0, or a cartridge's
;;;; partition that holds the game's update) is laid over the game as Azahar
;;;; and ScarletNX lay it [SCARLETNX src/3ds/loader/mapped.c, ncsd.c]: its
;;;; ExHeader and .code are the process's, its ExeFS files answer by name
;;;; before the game's, and its RomFS is SelfNCCH's update RomFS (file path
;;;; type 5); the title ID stays the game's. An update's title ID is the
;;;; game's low half under #x0004000E; another title is refused with both.

(in-package :sys.ctr)

;; the open image file and where the program's parts are in it
(declaim (type u32 *img-handle* *image-kind* *bss-size* *stack-size* *main-prio* *title-len*
               *kernel-version* *system-mode* *region-lockout* *has-update*)
         (type u64 *title-id* *code-name*)
         (type (simple-array u32 (3)) *seg-addr* *seg-pages* *seg-size*)
         (type (simple-array u32 (28)) *kernel-caps*)
         (type (simple-array u8 (64)) *title-text*))
(defparameter *img-handle* #xFFFFFFFF)
(defparameter *has-update* 0)                 ; 1: view 1 holds the game's update
(defparameter *image-kind* 0)                 ; 1 CIA, 2 NCSD, 3 NCCH, 4 3DSX
(defparameter *title-id* 0)
(defparameter *code-name* 0)
(defparameter *seg-addr* (make-array 3 :element-type 'u32 :initial-element 0))
(defparameter *seg-pages* (make-array 3 :element-type 'u32 :initial-element 0))
(defparameter *seg-size* (make-array 3 :element-type 'u32 :initial-element 0))
(defparameter *bss-size* 0)
(defparameter *stack-size* #x4000)
(defparameter *main-prio* #x30)
(defparameter *kernel-version* 0)
(defparameter *system-mode* 0)
(defparameter *region-lockout* 0)
(defparameter *kernel-caps* (make-array 28 :element-type 'u32 :initial-element #xFFFFFFFF))
(defparameter *title-text* (make-array 64 :element-type 'u8 :initial-element 0))
(defparameter *title-len* 0)

(defconstant +kind-cia+ 1)
(defconstant +kind-ncsd+ 2)
(defconstant +kind-ncch+ 3)
(defconstant +kind-3dsx+ 4)

(defun be16 (ea) (declare (type u32 ea)) (mem-read 16 ea :be))
(defun be32 (ea) (declare (type u32 ea)) (mem-read 32 ea :be))
(defun be64 (ea) (declare (type u32 ea)) (mem-read 64 ea :be))

(defun stage-read (off n)
  "N bytes of the image file from OFF, into the staging area -> their address, 0 when the file is short"
  (declare (type u64 off) (type u32 n))
  (let ((ea (stage-alloc (max n 64))))
    (if (or (= ea 0) (/= (src-read *img-handle* (+ *ld-base* off) ea n) n)) 0 ea)))

;;; ---- the SMDH: the title's name and regions ----------------------------------------------------------

(defun smdh-read (ea size)
  "the SMDH at EA (SIZE bytes): its English short title (as ASCII; another character as ?) and its region
   lockout"
  (declare (type u32 ea size))
  (when (and (>= size #x36C0) (bytes= ea "SMDH"))
    ;; the titles from 8, #x200 each, in language order (1 English): the short one #x80 bytes of UTF-16
    (let ((at (+ ea 8 #x200)) (n 0))
      (declare (type u32 n))
      (when (= (rd16 at) 0) (setq at (+ ea 8)))
      (loop while (and (< n 64) (/= (rd16 (+ at (* 2 n))) 0))
            do (let ((c (rd16 (+ at (* 2 n)))))
                 (setf (aref *title-text* n) (if (and (>= c 32) (< c 127)) c 63)))
               (setq n (+ n 1)))
      (setq *title-len* n *region-lockout* (rd32 (+ ea #x2018)))))
  nil)

(defun say-title ()
  "the title's name, staged to be written"
  (let ((ea (stage-alloc 64)))
    (when (and (> *title-len* 0) (/= ea 0))
      (dotimes (i *title-len*) (wr8 (+ ea i) (aref *title-text* i)))
      (say 1 "ctr: title " (text ea *title-len*))))
  nil)

;;; ---- the NCCH ---------------------------------------------------------------------------------------

;; each view's NCCH: its header and ExHeader staged, its ExeFS's and its RomFS level 3's place in the NCCH
(declaim (type (simple-array u32 (3)) *v-hdr* *v-exh*)
         (type (simple-array u64 (3)) *v-exefs-at* *v-lv3* *v-lv3-size*)
         (type u64 *ef-at*)
         (type u32 *ef-size*))
(defparameter *v-hdr* (make-array 3 :element-type 'u32 :initial-element 0))
(defparameter *v-exh* (make-array 3 :element-type 'u32 :initial-element 0))
(defparameter *v-exefs-at* (make-array 3 :element-type 'u64 :initial-element 0))
(defparameter *v-lv3* (make-array 3 :element-type 'u64 :initial-element 0))       ; 0 size: no RomFS
(defparameter *v-lv3-size* (make-array 3 :element-type 'u64 :initial-element 0))
(defparameter *ef-at* 0)              ; the ExeFS file EXEFS-FIND found: its offset in the NCCH, its size
(defparameter *ef-size* 0)

(defun view-stage (v off n)
  "N bytes of view V's NCCH from OFF, decrypted, into the staging area -> their address, 0 when the NCCH is short"
  (declare (type u32 v n) (type u64 off))
  (let ((ea (stage-alloc (max n 64))))
    (if (or (= ea 0) (/= (view-read v off ea n) n)) 0 ea)))

(defun romfs-read (v off ea n)
  "N bytes of view V's RomFS level 3 from OFF to EA -> how many"
  (declare (type u32 v ea n) (type u64 off))
  (if (>= off (aref *v-lv3-size* v))
      0
      (view-read v (+ (aref *v-lv3* v) off) ea (wrap 32 (min n (- (aref *v-lv3-size* v) off))))))

(defun romfs-size (v) (declare (type u32 v)) (aref *v-lv3-size* v))

(defun say-view (v)
  "what view V is, as the start of a line"
  (declare (type u32 v))
  (if (= v 0) (say-on 0 "ctr: the game's NCCH") (say-on 0 "ctr: the update's NCCH")))

(defun exheader-hashed-p (v)
  "T when view V's ExHeader, as read, has the SHA-256 its header holds at #x160"
  (declare (type u32 v))
  (let ((d (stage-alloc 32)) (h (aref *v-hdr* v)) (same t))
    (declare (type u32 d h))
    (sha256-message (aref *v-exh* v) #x400 d)
    (dotimes (i 32) (unless (= (rd8 (+ d i)) (rd8 (+ h #x160 i))) (setq same nil)))
    same))

(defun ncch-open (v)
  "view V's NCCH (its file and start set by VIEW-RESET, a CIA content's CBC layer by VIEW-CBC): its header read,
   its NCCH layer set when it has one, its ExHeader read (and, when it was decrypted, held to its hash), its ExeFS
   and its RomFS level 3 found -> FMT-OK or an error (said)"
  (declare (type u32 v))
  (let ((h (view-stage v 0 #x200)) (r fmt-ok))
    (declare (type u32 h) (type s32 r))
    (setf (aref *v-hdr* v) h (aref *v-exh* v) 0 (aref *v-lv3-size* v) 0 (aref *v-exefs-at* v) 0)
    (cond ((= h 0) (say-view v) (say 0 " is short of its header") fmt-e-format)
          ((not (bytes= (+ h #x100) "NCCH"))
           (if (= (aref *v-cbc* v) 1)
               (progn (say-on 0 "ctr: the CIA's content does not decrypt to an NCCH: are the 3DS keys ")
                      (say-keys-file) (say 0 " your console's?")
                      fmt-e-decrypt)
               (progn (say 0 "ctr: no NCCH at " (hex (aref *v-at* v) 1)) fmt-e-format)))
          ((and (not (logbitp 2 (rd8 (+ h #x18F)))) (/= (setq r (view-ncch v h)) fmt-ok)) r)
          ((not (logbitp 1 (rd8 (+ h #x18D))))
           (say-view v) (say 0 " is no executable (content type " (hex (rd8 (+ h #x18D)) 2) ")") fmt-e-unsupported)
          (t
           (let ((x (view-stage v #x200 #x400)))
             (setf (aref *v-exh* v) x)
             (cond ((= x 0) (say-view v) (say 0 " is short of its ExHeader") fmt-e-format)
                   ((and (or (= (aref *v-cbc* v) 1) (not (logbitp 2 (rd8 (+ h #x18F))))) (not (exheader-hashed-p v)))
                    (say-view v) (say-on 0 "'s ExHeader does not read as its hash says: are the 3DS keys ")
                    (say-keys-file) (say 0 " your console's?")
                    fmt-e-decrypt)
                   (t
                    (setf (aref *v-exefs-at* v) (* #x200 (rd32 (+ h #x1A0))))
                    (romfs-at v (* #x200 (rd32 (+ h #x1B0))) (* #x200 (rd32 (+ h #x1B4))))
                    fmt-ok)))))))

(defun ncch-params (v)
  "the process's parameters from view V's ExHeader"
  (declare (type u32 v))
  (let ((x (aref *v-exh* v)))
    (setq *code-name* (rd64 x) *stack-size* (rd32 (+ x #x1C)) *bss-size* (rd32 (+ x #x3C))
          *main-prio* (rd8 (+ x #x20F)) *system-mode* (ash (rd8 (+ x #x20E)) -4))
    (mem-set-mode *system-mode*)
    (dotimes (i 3)
      (setf (aref *seg-addr* i) (rd32 (+ x #x10 (* i #x10)))
            (aref *seg-pages* i) (rd32 (+ x #x14 (* i #x10)))
            (aref *seg-size* i) (rd32 (+ x #x18 (* i #x10)))))
    (setq *kernel-version* 0)
    (dotimes (i 28)
      (let ((d (rd32 (+ x #x370 (* 4 i)))))
        (setf (aref *kernel-caps* i) d)
        (when (= (logand (ash d -20) #xFE0) #xFC0) (setq *kernel-version* (logand d #xFFFF)))))
    (mem-set-linear *kernel-version*))
  nil)

(defmacro exefs-find (v name)
  "view V's ExeFS file NAME (a string of at most 8 bytes) -> 1 with its place in *EF-AT* and *EF-SIZE*, else 0"
  `(exefs-find-staged ,v (let ((n (stage-alloc 8))) (guest-zero n 8) (put-literal n ,name) n)))

(defun exefs-find-staged (v name)
  (declare (type u32 v name))
  (let ((e (if (= (aref *v-exefs-at* v) 0) 0 (view-stage v (aref *v-exefs-at* v) #x200))) (found 0))
    (declare (type u32 e found))
    (unless (= e 0)
      (dotimes (i 10)
        (let ((f (+ e (* i 16))) (same 1))
          (declare (type u32 f same))
          (dotimes (k 8) (unless (= (rd8 (+ f k)) (rd8 (+ name k))) (setq same 0)))
          (when (and (= same 1) (= found 0))
            (setq found 1 *ef-at* (+ (aref *v-exefs-at* v) #x200 (rd32 (+ f 8))) *ef-size* (rd32 (+ f 12)))))))
    found))

(defun place-code (code total)
  "the expanded .code at CODE (TOTAL bytes) copied to its segments, the BSS zeroed after the data, each
   segment mapped with its state and permissions and given FCRAM's pages"
  (declare (type u32 code total) (ignorable total))
  (let ((off 0))
    (declare (type u32 off))
    (dotimes (i 3)
      (let* ((a (aref *seg-addr* i)) (bytes (* (aref *seg-pages* i) +page+))
             (size (if (= i 2) (+ bytes (* (ceiling *bss-size* +page+) +page+)) bytes)))
        (declare (type u32 a bytes size))
        (when (> size 0)
          (guest-move a (+ code off) bytes)
          (when (> size bytes) (guest-zero (+ a bytes) (- size bytes)))
          (fc-alloc a size 1)
          (ctr-map a size (if (= i 2) +ms-private+ +ms-code+)
                   (case i (0 (logior +perm-r+ +perm-x+)) (1 +perm-r+) (t (logior +perm-r+ +perm-w+)))))
        (setq off (+ off bytes)))))
  nil)

(defun romfs-at (v off size)
  "view V's RomFS of SIZE bytes at OFF of its NCCH: its level 3 kept"
  (declare (type u32 v) (type u64 off size))
  (when (> size 0)
    (let ((h (view-stage v off #x60)))
      (when (and (/= h 0) (bytes= h "IVFC"))
        (let* ((master (rd32 (+ h 8))) (block (ash 1 (logand (rd32 (+ h #x4C)) 31)))
               (lv3 (* (ceiling (+ #x60 master) block) block)))
          (declare (type u64 master block lv3))
          (setf (aref *v-lv3* v) (+ off lv3) (aref *v-lv3-size* v) (rd64 (+ h #x44)))
          (case v (0 (say-on 1 "ctr: RomFS")) (1 (say-on 1 "ctr: the update's RomFS")) (t (say-on 1 "ctr: a DLC content's RomFS")))
          (say 1 " level 3 at " (hex (+ (aref *v-at* v) (aref *v-lv3* v)) 1) ", " (udec (aref *v-lv3-size* v))
               " bytes")))))
  nil)

(defun ncch-load (v)
  "the process from view V's NCCH, opened (NCCH-OPEN): its parameters from its ExHeader, its code placed, its
   icon's SMDH read; with an update in view 1, the update's ExHeader and code, its icon first -> FMT-OK or an
   error (said)"
  (declare (type u32 v))
  (let ((c (if (= *has-update* 1) 1 v)))
    (declare (type u32 c))
    (setq *title-id* (rd64 (+ (aref *v-exh* v) #x200)))
    (ncch-params c)
    ;; the icon by name: the update's first
    (let ((iv (cond ((= (exefs-find c "icon") 1) c) ((= (exefs-find v "icon") 1) v) (t 2))))
      (declare (type u32 iv))
      (when (< iv 2)
        (let ((s (view-stage iv *ef-at* *ef-size*)))
          (unless (= s 0) (smdh-read s *ef-size*)))))
    (exefs-load c (logand (rd8 (+ (aref *v-exh* c) #xD)) 1))))

(defun exefs-load (v compressed)
  "view V's ExeFS's .code (COMPRESSED: BLZ) placed"
  (declare (type u32 v compressed))
  (let ((total (* +page+ (+ (aref *seg-pages* 0) (aref *seg-pages* 1) (aref *seg-pages* 2)))))
    (declare (type u32 total))
    (if (= (exefs-find v ".code") 0)
        (progn (say-view v) (say 0 "'s ExeFS has no .code") fmt-e-format)
        (let* ((code-at *ef-at*) (code-size *ef-size*) (c (stage-alloc (max total code-size))))
          (declare (type u64 code-at) (type u32 code-size c))
          (cond ((or (= code-size 0) (= c 0) (> code-size total))
                 (say 0 "ctr: the ExeFS has no .code that fits its segments") fmt-e-format)
                ((/= (view-read v code-at c code-size) code-size) fmt-e-io)
                ((and (= compressed 1) (or (< code-size 8) (> (+ code-size (rd32 (+ c code-size -4))) total)
                                     (= (blz-expand c code-size (+ code-size (rd32 (+ c code-size -4)))) 0)))
                 (say 0 "ctr: the ExHeader marks .code compressed, and its " (udec code-size)
                      " bytes are no BLZ stream of its segments' size")
                 fmt-e-format)
                (t
                 (say 1 "ctr: .code " (udec code-size) " bytes (BLZ " (udec compressed) "), text "
                      (hex (aref *seg-addr* 0) 8) " " (udec (aref *seg-pages* 0)) " pages, rodata "
                      (hex (aref *seg-addr* 1) 8) " " (udec (aref *seg-pages* 1)) ", data "
                      (hex (aref *seg-addr* 2) 8) " " (udec (aref *seg-pages* 2)) ", bss " (hex *bss-size* 1))
                 (place-code c total)
                 fmt-ok))))))
