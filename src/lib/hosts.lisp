;;;; hosts.lisp - the host interfaces of file loading: host files, arguments.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine's loader reads the user's disc images and executables, which
;;;; live on the host, not in the guest's file system: these are host paths,
;;;; given as LEN guest bytes at EA (a loader stages every string it handles
;;;; in guest memory). Files are read straight into guest memory. Handles are
;;;; host numbers >= 0; a negative result is one of the HOST-FILE- codes.
;;;;
;;;; The references below keep files in memory (tests register them with
;;;; REF-HOST-FILE-PUT); a resolute opens real files (unix: unix.c).

(in-package :lib)

(defconstant host-file-enoent -1)
(defconstant host-file-ebadf -4)
(defconstant host-file-eio -5)
(defconstant host-file-emfile -6)

;;; ---- the reference store -------------------------------------------------------

(defvar *ref-host-files* (make-hash-table :test 'equal)
  "Reference only: host path -> octet vector")
(defvar *ref-host-handles* (make-array 16 :initial-element nil))
(defvar *ref-host-handle-paths* (make-array 16 :initial-element nil)
  "Reference only: the path of each handle HOST-FILE-CREATE opened (writable), NIL for HOST-FILE-OPEN's")
;; *REF-HOST-ARGS*, the reference's command line, is core's (src/core/setting.lisp)

(defun ref-octets (seq)
  (let ((v (make-array (length seq) :element-type '(unsigned-byte 8))))
    (if (listp seq)
        (loop for b in seq for i from 0 do (setf (aref v i) b))
        (dotimes (i (length seq)) (setf (aref v i) (aref seq i))))
    v))

(defvar *ref-host-dir-cache* nil "Reference only: the last folder listed, (folder . entries)")

(defun ref-host-file-put (path octets)
  "Reference only (tests): the host file PATH holds OCTETS (a sequence)."
  (setq *ref-host-dir-cache* nil)
  (setf (gethash path *ref-host-files*) (ref-octets octets)))

(defun ref-host-file-slurp (path)
  "Reference only (tests): register the real host file PATH (a small one)."
  (with-open-file (s path :element-type '(unsigned-byte 8))
    (let ((bytes nil))
      (loop for b = (read-byte s nil nil) while b do (push b bytes))
      (ref-host-file-put path (nreverse bytes)))))

(defun ref-host-string (ea len)
  (let ((s (make-string len)))
    (dotimes (i len s) (setf (char s i) (code-char (mem-read 8 (+ ea i)))))))

(defun ref-host-file (h)
  (and (< h (length *ref-host-handles*)) (aref *ref-host-handles* h)))

;;; ---- files ---------------------------------------------------------------------

;; open the host file named by the LEN bytes at EA for reading -> a handle
(defhost host-file-open ((path u32) (len u32)) s32
  (let ((data (gethash (ref-host-string path len) *ref-host-files*))
        (h (position nil *ref-host-handles*)))
    (cond ((null data) host-file-enoent)
          ((null h) host-file-emfile)
          (t (setf (aref *ref-host-handles* h) data (aref *ref-host-handle-paths* h) nil) h))))

;; resolve the relative asset path named by RLEN bytes at REL beside the
;; running binary, in ScarletNX's data folder or in the current folder -> its
;; length written at EA (at most MAX bytes), or -1 when no candidate exists
(defhost host-asset-path ((rel u32) (rlen u32) (ea u32) (max u32)) s32
  (let ((name (ref-host-string rel rlen)))
    (if (and (> rlen 0) (<= rlen max) (gethash name *ref-host-files*))
        (progn (dotimes (i rlen) (mem-write 8 (+ ea i) (char-code (char name i))))
               rlen)
        -1)))

;; -> the size of the open file H in bytes
(defhost host-file-size ((h u32)) s64
  (let ((data (ref-host-file h)))
    (if data (length data) host-file-ebadf)))

;; read N bytes at byte offset OFF of file H into guest memory at EA
;; -> the bytes read (fewer at the end of the file)
(defhost host-file-read ((h u32) (off u64) (ea u32) (n u32)) s64
  (let ((data (ref-host-file h)))
    (if (null data)
        host-file-ebadf
        (let ((k (max 0 (min n (- (length data) off)))))
          (dotimes (i k) (mem-write 8 (+ ea i) (aref data (+ off i))))
          k))))

(defhost host-file-close ((h u32)) s32
  (cond ((ref-host-file h) (setf (aref *ref-host-handles* h) nil (aref *ref-host-handle-paths* h) nil) 0)
        (t host-file-ebadf)))

;; make the host file named by the LEN bytes at PATH, or empty the one there, and open it for reading and
;; writing (HOST-FILE-WRITE) -> a handle, HOST-FILE-ENOENT when it cannot be made. HOST-FILE-OPEN stays read
;; only: its callers (a disc, a ROM, a key file) never write
(defhost host-file-create ((path u32) (len u32)) s32
  (let ((name (ref-host-string path len))
        (h (position nil *ref-host-handles*)))
    (cond ((or (= len 0) (char= (char name (- len 1)) #\/)) host-file-enoent)
          ((null h) host-file-emfile)
          (t (let ((data (make-array 0 :element-type '(unsigned-byte 8))))
               (setq *ref-host-dir-cache* nil)
               (setf (gethash name *ref-host-files*) data
                     (aref *ref-host-handles* h) data
                     (aref *ref-host-handle-paths* h) name)
               h)))))

;; write N bytes of guest memory at EA at byte offset OFF of file H (opened by HOST-FILE-CREATE), the file
;; grown as needed (a gap before OFF reads as zeros) -> the bytes written, HOST-FILE-EBADF for a handle that is
;; not open for writing, HOST-FILE-EIO when it cannot be written
(defhost host-file-write ((h u32) (off u64) (ea u32) (n u32)) s64
  (let ((data (ref-host-file h))
        (name (and (< h (length *ref-host-handle-paths*)) (aref *ref-host-handle-paths* h))))
    (if (or (null data) (null name))
        host-file-ebadf
        (progn
          (when (> (+ off n) (length data))
            (let ((v (make-array (+ off n) :element-type '(unsigned-byte 8) :initial-element 0)))
              (dotimes (i (length data)) (setf (aref v i) (aref data i)))
              (setq data v)
              (setf (aref *ref-host-handles* h) v (gethash name *ref-host-files*) v)))
          (dotimes (i n) (setf (aref data (+ off i)) (mem-read 8 (+ ea i))))
          n))))

;; open the existing host file named by the LEN bytes at PATH for reading and writing (HOST-FILE-WRITE), its bytes
;; kept -> a handle, HOST-FILE-ENOENT when there is none or it cannot be written. A medium written in place
;; (src/dev/storage/blk: --hda-rw, an overlay's file, a commit) opens its file so
(defhost host-file-open-rw ((path u32) (len u32)) s32
  (let* ((name (ref-host-string path len))
         (data (gethash name *ref-host-files*))
         (h (position nil *ref-host-handles*)))
    (cond ((null data) host-file-enoent)
          ((null h) host-file-emfile)
          (t (setf (aref *ref-host-handles* h) data (aref *ref-host-handle-paths* h) name) h))))

;; remove the host file named by the LEN bytes at PATH -> 0, HOST-FILE-ENOENT when there is none or it cannot be
;; removed (an overlay after its commit, src/dev/storage/blk)
(defhost host-file-remove ((path u32) (len u32)) s32
  (let ((name (ref-host-string path len)))
    (if (gethash name *ref-host-files*)
        (progn (remhash name *ref-host-files*) (setq *ref-host-dir-cache* nil) 0)
        host-file-enoent)))

;; the N bytes at EA as all that the host file named by the LEN bytes at PATH has, in one step for whoever reads it: they are
;; written beside it, PATH.new, which then takes its name, so that a stop or a full disk leaves the old file. A link to the file
;; stays a link, and its mode stays -> 0, or the old file is as it was: -1 no file can be made beside it, -2 it may not be
;; changed, -3 this system has no such step (a console's), -5 there is no room
(defhost host-file-replace ((path u32) (len u32) (ea u32) (n u32)) s32
  (let* ((v (make-array n :element-type '(unsigned-byte 8) :initial-element 0)) (name (ref-host-string path len))
         (slash (position #\/ name :from-end t)))
    (cond ((and slash (null (ref-host-dir-list (subseq name 0 slash)))) -1) ; its folder is not there
          (t (dotimes (i n) (setf (aref v i) (mem-read 8 (+ ea i))))
             (setf (gethash name *ref-host-files*) v)
             (remhash (concatenate 'string name ".new") *ref-host-files*)
             (setq *ref-host-dir-cache* nil)
             0))))

;; when the host file named by the LEN bytes at PATH was last changed, in seconds since 1970 -> it, or HOST-FILE-ENOENT
;; when it is not there. The reference's files were all changed at one time
(defhost host-file-time ((path u32) (len u32)) s64
  (if (gethash (ref-host-string path len) *ref-host-files*) 1700000000 host-file-enoent))

;; make the host directory named by the LEN bytes at PATH (0 when made or already a directory, HOST-FILE-ENOENT
;; when it cannot be made or names an existing file)
(defhost host-file-mkdir ((path u32) (len u32)) s32
  (let ((name (ref-host-string path len)))
    (if (or (= len 0) (gethash name *ref-host-files*))
        host-file-enoent
        0)))

(defun ref-host-dir-entries (dir)
  "Reference only: the names directly in the host directory DIR that the
   registered files make, in byte order, each (name . directory-p); the
   last folder's list is kept, as a folder is listed entry by entry"
  (if (and *ref-host-dir-cache* (string= (car *ref-host-dir-cache*) dir))
      (cdr *ref-host-dir-cache*)
      (cdr (setq *ref-host-dir-cache* (cons dir (ref-host-dir-list dir))))))

(defun ref-host-dir-list (dir)
  ;; (a stroke at its end, as of a drive's root, C:/, is the one before the names)
  (let ((pre (if (and (> (length dir) 0) (char= #\/ (char dir (- (length dir) 1)))) dir (concatenate 'string dir "/"))) (names nil))
    (maphash (lambda (k v)
               (declare (ignore v))
               (when (and (> (length k) (length pre)) (string= pre k :end2 (length pre)))
                 (let* ((rest (subseq k (length pre))) (slash (position #\/ rest))
                        (n (subseq rest 0 slash)) (old (assoc n names :test #'string=)))
                   (cond ((null old) (push (cons n (and slash t)) names))
                         (slash (setf (cdr old) t))))))
             *ref-host-files*)
    (sort names #'string< :key #'car)))

;; entry INDEX of the host directory named by the LEN bytes at PATH, by name
;; in byte order: its name (at most MAX bytes, no NUL) at guest NAME -> its
;; length, plus #x10000 for a directory; HOST-FILE-ENOENT past the last
;; (unix: as host-fs-dirent lists the platform's file system). Reference: the
;; directories that the registered files' paths make (REF-HOST-FILE-PUT); a
;; directory with no file in it is not there.
(defhost host-file-dirent ((path u32) (len u32) (index u32) (name u32) (max u32)) s32
  (let ((e (nth index (ref-host-dir-entries (ref-host-string path len)))))
    (if (null e)
        host-file-enoent
        (let ((k (min max (length (car e)))))
          (dotimes (i k) (mem-write 8 (+ name i) (char-code (char (car e) i))))
          (+ k (if (cdr e) #x10000 0))))))

;; byte size of entry INDEX of the host directory named by the LEN bytes at
;; PATH (listed in the same order as HOST-FILE-DIRENT) -> size in bytes,
;; or a negative code when past the end or a directory
(defhost host-file-dirent-size ((path u32) (len u32) (index u32)) s64
  (let* ((dir (ref-host-string path len))
         (e (nth index (ref-host-dir-entries dir))))
    (cond ((null e) host-file-enoent)
          ((cdr e) -3)
          (t (let ((data (gethash (concatenate 'string dir "/" (car e)) *ref-host-files*)))
               (if data (length data) host-file-enoent))))))

;;; ---- the host's CPU ------------------------------------------------------------------

;; 1 where the resolute reads the host's CPUID (an x86 host, its C compiler with <cpuid.h>), 0 elsewhere
;; (tools/ctil/resolute/common/cpuidrt.h). For a tool that says what CPU it runs on (xcc's -march=native)
(defhost host-cpuid-ok () u32
  0)

;; register REG (0 EAX, 1 EBX, 2 ECX, 3 EDX) of CPUID leaf LEAF, subleaf SUB ([SDM] Vol. 2A, CPUID); 0 where
;; host-cpuid-ok is 0
(defhost host-cpuid ((leaf u32) (sub u32) (reg u32)) u32
  (progn leaf sub reg 0))

;; XCR0, the state the OS saves (XGETBV with ECX 0); ask only where CPUID.1:ECX.OSXSAVE[27] is 1
(defhost host-xgetbv0 () u64
  0)

;; 1 where the resolute reads Linux/Android AArch64 AT_HWCAP/AT_HWCAP2 via getauxval, 0 elsewhere
;; (tools/ctil/resolute/common/cpuidrt.h)
(defhost host-auxv-ok () u32
  0)

;; WHICH: 0 AT_HWCAP, 1 AT_HWCAP2, 2 SVE vector length in bytes (PR_SVE_GET_VL), 3 tagged-addr ctrl
(defhost host-auxv-hwcap ((which u32)) u64
  (progn which 0))

;; normalized 17-bit A64 feature bitmask decoded from AT_HWCAP (H1) and AT_HWCAP2 (H2)
(defhost host-a64-features-from-hwcap ((h1 u64) (h2 u64)) u64
  (progn h1 h2 0))

;; normalized 17-bit A64 feature bitmask of the running CPU (0 outside Linux/Android AArch64)
(defhost host-a64-features () u64
  0)

;; probe runtime host CPU clusters from sysfs (tools/ctil/resolute/common/cputoport.h) -> cluster count
(defhost host-cputopo-probe () u32
  0)

;; number of runtime-probed CPU clusters (after host-cputopo-probe)
(defhost host-cputopo-count () u32
  0)

;; field FIELD of runtime-probed cluster IDX (0 mask-lo, 1 mask-hi, 2 cores, 3 smt, 4 clock-mhz,
;; 5 l3-kib, 6 capacity, 7 kind-key)
(defhost host-cputopo-field ((idx u32) (field u32)) u64
  (progn idx field 0))

;; commit LEN bytes of a compiled native kernel into the host code region -> entry offset, or #xFFFFFFFF
(defhost host-code-commit-kern ((buf (simple-array u8 (4096))) (len u32)) u32
  (progn buf len #xFFFFFFFF))

;; code-cache reset epoch so callers re-commit when the code cache resets
(defhost host-code-epoch-kern () u32
  0)

;; run a committed native kernel on contiguous guest memory [EA, EA + 16*BLOCKS) -> 1 if ran, 0 to fall back
(defhost host-code-run-mem ((entry u32) (ea u32) (blocks u32)
                            (rk (simple-array u8 (240)))
                            (iv (simple-array u8 (16)))) u32
  (progn entry ea blocks rk iv 0))

;; run a committed native kernel on up to 3 contiguous guest-memory spans:
;;   src [src-ea, src-ea + src-len), dst [dst-ea, dst-ea + dst-len),
;;   and optional aux [aux-ea, aux-ea + aux-len) (skipped when aux-len = 0),
;; with an 8192-byte read-only table TBL and 16 x u64 STATE array.
;; ABI: void fn(const uint8_t *src, uint8_t *dst, const uint8_t *aux,
;;              const uint8_t *tbl, uint64_t *state)
;; -> 1 if spans were contiguous and fn ran, 0 to fall back to pure Lisp.
(defhost host-code-run-spans ((entry u32)
                              (src-ea u32) (src-len u32)
                              (dst-ea u32) (dst-len u32)
                              (aux-ea u32) (aux-len u32)
                              (tbl (simple-array u8 (8192)))
                              (state (simple-array u64 (16)))) u32
  (progn entry src-ea src-len dst-ea dst-len aux-ea aux-len tbl state 0))

;; startup-cached crypto feature bitmask for KIND (1 x86-64, 2 AArch64), probed once at startup
;; in tools/ctil/resolute/common/cpuidrt.h; 0 in reference Lisp
(defhost host-crypto-mask ((kind u32)) u64
  (progn kind 0))

(defun host-crypto-features-ok-p (kind req)
  "true when the startup-cached host crypto feature bitmask satisfies every required bit in REQ for KIND:
   KIND 1 (x86-64):
     bit 0 (#x01): AES       CPUID.1:ECX[25]
     bit 1 (#x02): AVX       CPUID.1:ECX[28] + OSXSAVE + XCR0[2:1]=11b
     bit 2 (#x04): AVX2      CPUID.7.0:EBX[5] + OSXSAVE + XCR0[2:1]=11b
     bit 3 (#x08): VAES      CPUID.7.0:ECX[9] + OSXSAVE + XCR0[2:1]=11b
     bit 4 (#x10): AVX512F   CPUID.7.0:EBX[16] + OSXSAVE + XCR0[7:5,2:1]=111xx110b (#xE6)
     bit 5 (#x20): AVX512BW  CPUID.7.0:EBX[30] + OSXSAVE + XCR0[7:5,2:1]=111xx110b (#xE6)
     bit 6 (#x40): AVX512VL  CPUID.7.0:EBX[31] + OSXSAVE + XCR0[7:5,2:1]=111xx110b (#xE6)
     bit 7 (#x80): VPCLMULQDQ CPUID.7.0:ECX[10] + OSXSAVE + XCR0[2:1]=11b
   KIND 2 (AArch64): Linux/Android AT_HWCAP[3] AES.
   Uses a single cached bit-test (zero runtime CPUID/XGETBV). Returns nil in reference Lisp."
  (declare (type u32 kind req))
  (let ((mask (host-crypto-mask kind)))
    (declare (type u64 mask))
    (and (/= mask 0)
         (= (logand mask (the u64 req)) (the u64 req)))))

;;; ---- console -----------------------------------------------------------------------

;; write the LEN guest bytes at EA to the console as text (a title, a path)
(defhost host-write-bytes ((ea u32) (len u32)) nil
  (dotimes (i len) (write-char (code-char (mem-read 8 (+ ea i)))))
  nil)

;;; ---- command line ------------------------------------------------------------------

;; copy command-line argument I (0 = the first after the program name) to
;; guest memory at EA, at most MAX bytes, no NUL -> its length, or -1
(defhost host-arg ((i u32) (ea u32) (max u32)) s32
  (let ((a (nth i *ref-host-args*)))
    (if (null a)
        -1
        (let ((n (min max (length a))))
          (dotimes (k n) (mem-write 8 (+ ea k) (char-code (char a k))))
          n))))

;; the program's own name as the host gave it (C's argv[0]), at most MAX bytes to guest memory at EA
;; -> its length, or -1 for none; the reference has none
(defhost host-program ((ea u32) (max u32)) s32
  (progn ea max -1))

;; the directory of the running binary (through /proc/self/exe on Linux, GetModuleFileNameA on Windows,
;; else argv[0] or PATH), no trailing slash unless "/", at most MAX bytes to guest memory at EA -> its
;; length, or -1 for none; the reference has none
(defhost host-self-dir ((ea u32) (max u32)) s32
  (progn ea max -1))

;; a folder of the user's by WHICH into the MAX guest bytes at EA, with / between its names and no NUL -> its length, or -1:
;; this system has none. USER-HOME: their own. USER-SETTINGS: where xspe's menus keep their settings, made when it is not there:
;; $XDG_CONFIG_HOME/xspe, else ~/.config/xspe, else on Windows %APPDATA%/xspe. The reference has none
(defconstant user-home 0)
(defconstant user-settings 1)
(defhost host-user-dir ((which u32) (ea u32) (max u32)) s32
  (progn which ea max -1))

;; 1 when the host path of LEN bytes at PATH is an existing executable regular file (POSIX: stat + S_ISREG +
;; 0111; Windows: an existing non-directory file), 0 otherwise
(defhost host-file-exec-p ((path u32) (len u32)) u32
  (progn path len 0))

;; run a child program whose NUL-terminated argv[0], argv[1], ... are packed consecutively in the LEN guest
;; bytes at EA (argv[0] is the executable path) -> child exit status (>= 0, or 128 + signal), -1 when starting
;; or waiting fails, -2 on Windows, -3 on MS-DOS
(defhost host-exec-run ((ea u32) (len u32)) s32
  (progn ea len -1))

;; children that run beside this program, CHILD-SLOTS at a time, each in a SLOT of its own. HOST-CHILD-START takes the
;; command as HOST-EXEC-RUN does -> 0; -1 when it does not start, -2 when the slot has a child, -3 where a system has
;; no children (MS-DOS, a console). What it prints, its errors too, comes in its order from HOST-CHILD-READ: at most
;; MAX bytes at EA -> their number, 0 when there is nothing now, -1 when it will print no more. HOST-CHILD-END waits for
;; its end and frees the slot -> its status as HOST-EXEC-RUN's, or -1 for a slot with none. HOST-CHILD-STOP asks it,
;; and what it started, to end. The reference has none
(defconstant child-slots 4)
(defhost host-child-start ((slot u32) (ea u32) (len u32)) s32
  (progn slot ea len -3))
(defhost host-child-read ((slot u32) (ea u32) (max u32)) s32
  (progn slot ea max -1))
(defhost host-child-end ((slot u32)) s32
  (progn slot -1))
(defhost host-child-stop ((slot u32)) nil
  (progn slot nil))

;; make the host file of LEN bytes at PATH executable (POSIX: 0777 & ~umask) -> 0, or -1 on error
(defhost host-file-chmod-exec ((path u32) (len u32)) s32
  (progn path len 0))

;; C's strtod of the LEN bytes at EA (strtof, widened, for SINGLE 1) -> the double's IEEE bits: the nearest
;; double (or float) to a decimal or hexadecimal number, which needs big integers. The reference converts the
;; number's exact value, as a rational, by FLOAT.
(defhost host-strtod ((ea u32) (len u32) (single u32)) u64
  (let* ((s (let ((b (make-string len))) (dotimes (k len b) (setf (char b k) (code-char (mem-read 8 (+ ea k)))))))
         (hex (and (> len 1) (char= (char s 0) #\0) (char-equal (char s 1) #\x)))
         (k (if hex 2 0)) (m 0) (scale 0) (seen 0) (base (if hex 16 10)))
    (loop while (and (< k len) (digit-char-p (char s k) base))
          do (setq m (+ (* m base) (digit-char-p (char s k) base)) k (+ k 1) seen 1))
    (when (and (< k len) (char= (char s k) #\.))
      (setq k (+ k 1))
      (loop while (and (< k len) (digit-char-p (char s k) base))
            do (setq m (+ (* m base) (digit-char-p (char s k) base)) scale (- scale 1) k (+ k 1) seen 1)))
    (let ((e 0))
      (when (and (= seen 1) (< k len) (char-equal (char s k) (if hex #\p #\e)))
        (let ((j (+ k 1)) (neg nil) (v 0) (any nil))
          (when (and (< j len) (member (char s j) '(#\+ #\-))) (setq neg (char= (char s j) #\-) j (+ j 1)))
          (loop while (and (< j len) (digit-char-p (char s j))) do (setq v (+ (* v 10) (digit-char-p (char s j))) j (+ j 1) any t))
          (when any (setq e (if neg (- v) v)))))
      (let ((r (if hex (* m (expt 2 (+ (* 4 scale) e))) (* m (expt 10 (+ scale e))))))
        (f64-bits (if (= single 1) (float (float r 1.0) 1d0) (float r 1d0)))))))

;; (arg-file-load (SIZE I EA MIN MAX &key NAME LEN) PREFIX WHAT BODY...): the host file
;; command-line argument I names, read whole into guest memory at EA, then BODY with SIZE (and NAME
;; and LEN, the file's name in staging memory and its length, when given) bound -> BODY's value, or
;; SIZE without a body; or a negative FMT-E- code, said on the log as PREFIX ": " WHAT with the file's
;; name and the value that failed: no argument, a file that does not open, a size the host cannot
;; give, a size outside MIN to MAX bytes (FMT-E-FORMAT), a short read. EA is evaluated once the size
;; passed, so it may name SIZE (a buffer of that size). PREFIX and WHAT are string literals. Every
;; machine's image, ROM or boot file is read this way.
(defmacro arg-file-load ((size i ea min max &key name len) prefix what &body body)
  (let ((name (or name (gensym "NAME"))) (len (or len (gensym "LEN"))) (h (gensym "H"))
        (exact (equal min max)))
    `(let* ((,name (stage-alloc 4096)) (,len (host-arg ,i ,name 4000))
            (,h (if (< ,len 0) -1 (host-file-open ,name ,len))))
       (declare (type s32 ,len ,h))
       (cond ((< ,len 0) (say 0 ,prefix ": no " ,what " was named (argument " (udec ,i) ")") fmt-e-io)
             ((< ,h 0) (say 0 ,prefix ": cannot open " ,what " " (text ,name ,len)) fmt-e-io)
             (t
              (let ((,size (host-file-size ,h)))
                (declare (type s64 ,size))
                (cond ((< ,size 0)
                       (host-file-close ,h)
                       (say 0 ,prefix ": cannot read the size of " ,what " " (text ,name ,len))
                       fmt-e-io)
                      ((or (< ,size ,min) (> ,size ,max))
                       (host-file-close ,h)
                       ,(if exact
                            `(say 0 ,prefix ": " ,what " " (text ,name ,len) " is " (dec ,size) " bytes, not "
                                  (udec ,min))
                            `(say 0 ,prefix ": " ,what " " (text ,name ,len) " is " (dec ,size) " bytes, outside "
                                  (udec ,min) " to " (udec ,max)))
                       fmt-e-format)
                      ((< (host-file-read ,h 0 ,ea ,size) ,size)
                       (host-file-close ,h)
                       (say 0 ,prefix ": " ,what " " (text ,name ,len) " could not be read whole (" (dec ,size)
                            " bytes)")
                       fmt-e-io)
                      (t (host-file-close ,h) ,@(or body (list size))))))))))

;; (arg-path I EA MAX DEFAULT...): the host path of an option's argument I (a :path option's index, #xFFFFFFFF when
;; it was not given) at EA, at most MAX bytes; when it was not given, the first of the DEFAULT paths (string
;; literals: where packages install a firmware file, say) that a host file opens at -> its length, or -1 when the
;; option was not given and no default opens. A firmware or option ROM the user may name (--vgabios) is found so.
(defmacro arg-path (i ea max &rest defaults)
  (let ((n (gensym "N")) (h (gensym "H")) (iv (gensym "I")) (at (gensym "EA")))
    `(let* ((,iv ,i) (,at ,ea) (,n (if (= ,iv #xFFFFFFFF) -1 (host-arg ,iv ,at ,max))))
       (declare (type u32 ,iv ,at) (type s32 ,n))
       (when (= ,iv #xFFFFFFFF)
         ,@(loop for d in defaults
                 collect `(when (and (< ,n 0) (<= ,(length d) ,max))
                            ,@(loop for c across d for k from 0 collect `(mem-write 8 (+ ,at ,k) ,(char-code c)))
                            (let ((,h (host-file-open ,at ,(length d))))
                              (declare (type s32 ,h))
                              (when (>= ,h 0)
                                (host-file-close ,h)
                                (setq ,n ,(length d)))))))
       ,n)))

;;; ---- pads and the audio sink: every machine's (declared here once) -------------------

;; pad PORT: bit 32 set when connected, bits 0..15 its digital buttons, active
;; high, in the DualShock's order (the PS3's CELL_PAD digital1 byte, then
;; digital2: the PS1 and PS2 pads' switch halfword is the same order:
;; [PSXSPX] "Controllers - Standard Digital/Analog Controllers"). The unix
;; resolute: a pad script, the control mode, else SDL 3. Reference: port 0
;; connected, nothing pressed.
(declaim (notinline host-pad-state host-pad-axes)) ; a test gives its own pads (tests/os/horizon/hidsvc.lisp, amhid.lisp)
(defhost host-pad-state ((port u32)) u64
  (if (= port 0) (ash 1 32) 0))

;; (pad-map DIGITAL (BUTTON BIT) ...): a machine's buttons from HOST-PAD-STATE's digital bits, each host BUTTON
;; named as above (select l3 r3 start up right down left l2 r2 l1 r1 triangle circle cross square) going to the
;; machine's bit BIT
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun pad-host-bit (button)
    (or (position (string button) '("SELECT" "L3" "R3" "START" "UP" "RIGHT" "DOWN" "LEFT" "L2" "R2" "L1" "R1"
                                    "TRIANGLE" "CIRCLE" "CROSS" "SQUARE") :test #'string=)
        (error "pad-map: ~S is no button of the host pad" button))))
(defmacro pad-map (digital &rest pairs)
  (let ((d (gensym "D")))
    `(let ((,d ,(if (fboundp 'kit-touch-pad-bits)
                    `(logior ,digital (logand #xFFFF (kit-touch-pad-bits)))
                    digital)))
       (logior ,@(mapcar (lambda (p) `(if (logbitp ,(pad-host-bit (first p)) ,d) ,(ash 1 (second p)) 0)) pairs)))))

;; the sticks of pad PORT: right x, right y, left x, left y, a byte each
;; from the top, 0..255 centred at #x80. Reference: centred.
(defhost host-pad-axes ((port u32)) u32
  #x80808080)

;; touch PANEL (0 the front, 1 the rear): bit 32 set while it is touched,
;; then where, x in bits 16..31 and y in bits 0..15, each 0..65535 across
;; the window from its top left. The unix resolute: a pad script's touch
;; commands, else SDL 3 (the mouse's left button touches the front, its
;; right button the rear). Reference: not touched.
(defhost host-pointer ((panel u32)) u64
  0)

;; the host's keyboard, at the level of its keys, for a machine with a keyboard (a PC's PS/2, a Sun's, an ADB
;; one: each turns the keys into its own codes): the next key event, oldest first -> 0 when none waits, else the
;; key's USB HID usage ([HID-UT] page 7, Keyboard/Keypad: 4 A .. 27h 0, 28h Enter .. E0h-E7h the modifiers, which
;; are keys too) in bits 0..15, bit 16 set for a press and clear for a release (a key held repeats as presses, at
;; the host's rate), and the modifiers held after it in bits 24..31 (the HID boot report's byte 0: left Ctrl,
;; Shift, Alt, GUI, then the right ones). A machine takes an event only when its keyboard has room for it, so
;; that typed text is not dropped. The unix resolute: a script's or the control mode's key commands (key NAME,
;; keydown NAME, keyup NAME, type TEXT: docs/run.md, "Scripted input"), then SDL 3's window keyboard; the other
;; hosts none yet. Reference: none.
(declaim (notinline host-key-event))
(defhost host-key-event () u32
  0)

(defvar *ref-audio-blocks* 0 "Reference only: port blocks the host received")
(defvar *ref-audio-periods* 0 "Reference only: periods the host played")
(defvar *ref-audio-sum* 0 "Reference only: the sum of the received samples' bit patterns, mod 2^32")

;; one port's share of the current period: 256 frames of CHANNELS
;; interleaved big-endian f32 samples at guest EA, to be scaled by LEVEL
;; (the bits of an f32) and mixed into the period's output (unix:
;; --audio-out, raw 48 kHz stereo s16le, else SDL 3)
(declaim (notinline host-audio-block host-audio-period)) ; a machine may give its own reference (gba/apu.lisp)
(defhost host-audio-block ((port u32) (ea u32) (channels u32) (level u32)) nil
  (setq *ref-audio-blocks* (+ *ref-audio-blocks* 1))
  (dotimes (i (* 256 channels))
    (setq *ref-audio-sum* (ldb (byte 32 0) (+ *ref-audio-sum* (mem-read 32 (+ ea (* 4 i)))))))
  nil)

;; the period COUNTER ends: its mix is played (or dropped)
(defhost host-audio-period ((counter u64)) nil
  (setq *ref-audio-periods* (+ *ref-audio-periods* 1))
  nil)

;; AUDIO-PUT, one 48 kHz stereo f32 stream, is the audio state's simplest stream: src/lib/audout.lisp.
