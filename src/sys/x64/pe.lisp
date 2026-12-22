;;;; pe.lisp - the PE32+ loader: images mapped and rebased, imports bound to the HLE or to a loaded DLL, TLS.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The loader of the machines whose programs are x86-64 PE32+ images: the
;;;; Xbox Series X|S (src/sys/xsx) and Windows (src/sys/win32). The
;;;; machine's parameters (its params.lisp) give the range the images go in
;;;; (+IMAGE-BASE+ to +IMAGE-END+), the loader's data (+KDATA-BASE+), the
;;;; most modules (+MAX-MODULES+), the HLE's thunks (+HLE-MAX+) and the
;;;; API-set prefixes (*API-SETS*); the HLE functions below are the
;;;; machine's hooks, which its HLE area defines again.
;;;;
;;;; A program is an x86-64 PE32+ image ([PECOFF]): the MS-DOS header's
;;;; e_lfanew at 3Ch, "PE\0\0", the COFF file header (machine 8664h), the
;;;; optional header (magic 20Bh) with its data directories, the section
;;;; table. (pe-load path len) reads the file whole into lib's staging area,
;;;; maps it at the next free 64 KiB of +IMAGE-BASE+'s range (its own
;;;; ImageBase is above 4 GiB as a rule), copies its headers and sections,
;;;; zeroes the rest of SizeOfImage, and applies its base relocations
;;;; (DIR64 10, HIGHLOW 3, ABSOLUTE 0 a pad) for the difference -> the
;;;; module's index, or a negative fmt code. An image with no relocations
;;;; is placed only at its own base, when that is in the range.
;;;;
;;;; (pe-link m) binds module M's imports: the import directory, and the
;;;; delay-load directory eagerly (as Blackwall does: [BLACKWALL]
;;;; docs/ARCHITECTURE.md, "a lazily bound import takes the same route as a
;;;; static one"). An import's DLL is first a loaded module of that name
;;;; (its export by name or by ordinal), then the HLE (HLE-RESOLVE: a
;;;; function of the console's DLLs, src/sys/xsx/hle), else an unknown
;;;; thunk that says the import's name at its first call and returns 0.
;;;; A forwarded export is followed by the machine's EXPORT-FORWARD (a hook:
;;;; by default none is).
;;;; An API-set name (api-ms-win-*, ext-ms-win-*) stands for its host DLL
;;;; by the prefix table of Blackwall's src/loader/pe_mapper.cpp
;;;; (ResolveApiSetDll's fallback for a host with no ApiSet namespace)
;;;; [BLACKWALL], the machine's *API-SETS*: the console's own namespace is
;;;; not read. DLL-HASH is a hook too: a machine with the API-set map
;;;; (src/sys/win32) defines it again.
;;;;
;;;; A (DLL, function) pair is known by a 64-bit key: FNV-1a 64 [FNV] of
;;;; the DLL's name in lower case, a 0 byte and the function's name, or a 1
;;;; byte and the ordinal's two bytes, low first. The HLE's table computes
;;;; the same keys at transpile time; two of its keys that collide stop the
;;;; build.
;;;;
;;;; TLS ([PECOFF] the TLS directory): a module with one gets the next TLS
;;;; index, written at its AddressOfIndex; each thread's slot array (its
;;;; TEB's ThreadLocalStoragePointer) holds a copy of the module's template
;;;; (StartAddressOfRawData to EndAddressOfRawData, then SizeOfZeroFill
;;;; zero bytes) at that index (boot.lisp). The exception directory (.pdata,
;;;; 12-byte RUNTIME_FUNCTION records) is kept, its address and size, for
;;;; an unwinder later.

(in-package :sys.x64)

;; the HLE's functions are thunks 0 .. +hle-max+ - 1 (params.lisp), the unknown imports' the next +unk-max+
(defconstant +unk-max+ 4096)

;;; ---- the keys -------------------------------------------------------------------------------

(defconstant +fnv-basis+ +gfx-fnv-offset+)
(defconstant +fnv-prime+ +gfx-fnv-prime+)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun fnv-of (h bytes)
    (dolist (b bytes h) (setq h (ldb (byte 64 0) (* (logxor h b) +fnv-prime+)))))

  (defun dll-key-of (dll)
    "the key of the DLL name DLL (a string), its API set resolved"
    (let* ((low (string-downcase dll))
           (set (find-if (lambda (e) (and (>= (length low) (length (first e)))
                                          (string= (first e) low :end2 (length (first e)))))
                         *api-sets*)))
      (fnv-of +fnv-basis+ (map 'list #'char-code (if set (second set) low)))))

  (defun import-key-of (dll name)
    (fnv-of (dll-key-of dll) (cons 0 (map 'list #'char-code name))))

  (defun ordinal-key-of (dll ordinal)
    (fnv-of (dll-key-of dll) (list 1 (logand ordinal 255) (ash ordinal -8)))))

(defmacro fnv-step (h b) `(gfx-mix ,h ,b))

(defmacro lower-byte (ea)
  `(let ((c (mem-read 8 ,ea))) (if (and (>= c 65) (<= c 90)) (+ c 32) c)))

(defmacro lower-prefix-p (ea len s)
  "the LEN bytes at EA begin with the lower-case literal S, case ignored"
  `(and (>= ,len ,(length s))
        ,@(loop for c across s for i from 0 collect `(= (lower-byte (+ ,ea ,i)) ,(char-code c)))))

(defmacro define-dll-hash ()
  `(defun dll-hash (ea len)
     "the key of the DLL name of LEN bytes at EA: its API set's host DLL, or its own name in lower case"
     (declare (type u64 ea) (type u32 len))
     (cond ,@(mapcar (lambda (e) `((lower-prefix-p ea len ,(first e)) ,(dll-key-of (second e)))) *api-sets*)
           (t (let ((h +fnv-basis+))
                (declare (type u64 h))
                (dotimes (i len) (setq h (fnv-step h (lower-byte (+ ea i)))))
                h)))))
(declaim (notinline dll-hash))
(define-dll-hash)

(defmacro define-api-set-p ()
  `(defun api-set-p (ea len)
     "the DLL name of LEN bytes at EA: 0 not an API set's (api-ms-, ext-ms-), 1 one of the table's, 2 one it lacks"
     (declare (type u64 ea) (type u32 len))
     (cond ,@(mapcar (lambda (e) `((lower-prefix-p ea len ,(first e)) 1)) *api-sets*)
           ((or (lower-prefix-p ea len "api-ms-") (lower-prefix-p ea len "ext-ms-")) 2)
           (t 0))))
(define-api-set-p)

(defun name-hash (dllh ea len)
  "the key of the function named by the LEN bytes at EA in the DLL of key DLLH"
  (declare (type u64 dllh ea) (type u32 len))
  (let ((h (fnv-step dllh 0)))
    (declare (type u64 h))
    (dotimes (i len) (setq h (fnv-step h (mem-read 8 (+ ea i)))))
    h))

(defun ordinal-hash (dllh ordinal)
  (declare (type u64 dllh) (type u32 ordinal))
  (fnv-step (fnv-step (fnv-step dllh 1) (logand ordinal 255)) (logand (ash ordinal -8) 255)))

;;; ---- the HLE's hooks (src/sys/xsx/hle defines them again) -----------------------------------

(declaim (type u32 *hle-todo-calls* *hle-unknown-calls*))
(defparameter *hle-todo-calls* 0)
(defparameter *hle-unknown-calls* 0)
(declaim (notinline hle-resolve hle-dll-p hle-call hle-name hle-boot hle-loaded hle-slice hle-bound export-forward))
(defun hle-resolve (key)
  "the HLE function's index for the import KEY, -1 when the HLE has none"
  (declare (type u64 key) (ignorable key))
  -1)
(defun hle-dll-p (dllh)
  "the HLE provides the DLL of key DLLH: the loader does not look for its file"
  (declare (type u64 dllh) (ignorable dllh))
  nil)
(defun hle-call (index)
  (declare (type u32 index) (ignorable index))
  nil)
(defun hle-name (index)
  (declare (type u32 index) (ignorable index))
  nil)
(defun hle-boot ()
  "the HLE's state made fresh for a boot"
  nil)
(defun hle-loaded ()
  "a save state was loaded: what the HLE keeps outside guest memory's bytes made again (XMem's aliases)"
  nil)
(defun hle-slice ()
  "between two slices of the run: the HLE's own work that is due (the task queues' thread-pool callbacks)"
  nil)
(defun hle-bound (index dll name ordinal)
  "an import was bound to the HLE function INDEX: its DLL's name at DLL, its name at NAME (0: by ORDINAL)"
  (declare (type u32 index ordinal) (type u64 dll name) (ignorable index dll name ordinal))
  nil)
(defun export-forward (m at)
  "the address the forwarder string at AT (\"DLL.name\" or \"DLL.#ordinal\") of module M's exports names, 0 when none"
  (declare (type u32 m) (type u64 at) (ignorable at))
  (say 1 "pe: a forwarded export of " (text (aref *mod-name* m) (aref *mod-namelen* m)) " is not followed")
  0)

;;; ---- the headers ([PECOFF]) -----------------------------------------------------------------

(define-guest-struct coff-header (:order :le)
  (machine u16) (nsections u16) (timestamp u32) (symtab u32) (nsymbols u32) (optsize u16) (flags u16))

(define-guest-struct pe64-opt (:order :le)
  (magic u16) (linker u16) (code-size u32) (data-size u32) (bss-size u32) (entry u32) (code-base u32)
  (image-base u64) (section-align u32) (file-align u32) (os-version u32) (image-version u32)
  (subsys-version u32) (win32-version u32) (image-size u32) (headers-size u32) (checksum u32)
  (subsystem u16) (dll-flags u16) (stack-reserve u64) (stack-commit u64) (heap-reserve u64)
  (heap-commit u64) (loader-flags u32) (ndirs u32))

(define-guest-struct pe-section (:order :le)
  (name u8 8) (vsize u32) (vaddr u32) (raw-size u32) (raw-ptr u32) (relocs u32) (lines u32)
  (nrelocs u16) (nlines u16) (flags u32))

(define-guest-struct pe-import (:order :le)
  (lookup u32) (timestamp u32) (forwarder u32) (name u32) (iat u32))

(define-guest-struct pe-delay (:order :le)
  (attributes u32) (name u32) (module u32) (iat u32) (int u32) (bound u32) (unload u32) (timestamp u32))

(define-guest-struct pe-export (:order :le)
  (flags u32) (timestamp u32) (version u32) (name u32) (base u32) (nfuncs u32) (nnames u32)
  (funcs u32) (names u32) (ordinals u32))

(define-guest-struct pe-tls (:order :le)
  (start u64) (end u64) (index u64) (callbacks u64) (zero-fill u32) (flags u32))

(defconstant +pe-opt-dirs+ 112)             ; the data directories' offset in the optional header
(defconstant +dir-export+ 0)
(defconstant +dir-import+ 1)
(defconstant +dir-exception+ 3)
(defconstant +dir-reloc+ 5)
(defconstant +dir-tls+ 9)
(defconstant +dir-delay+ 13)

;;; ---- the modules ----------------------------------------------------------------------------

(declaim (type (simple-array u64 (#.+max-modules+)) *mod-base* *mod-size* *mod-entry* *mod-opt* *mod-exc* *mod-key*
               *mod-tls-start* *mod-tls-end* *mod-tls-callbacks*)
         (type (simple-array u32 (#.+max-modules+)) *mod-exc-size* *mod-tls-index* *mod-tls-zero* *mod-name* *mod-namelen*
               *mod-flags*)
         (type u32 *mod-count* *tls-count*) (type u64 *mod-next*))
(defparameter *mod-base* (make-array +max-modules+ :element-type 'u64 :initial-element 0))
(defparameter *mod-size* (make-array +max-modules+ :element-type 'u64 :initial-element 0))
(defparameter *mod-entry* (make-array +max-modules+ :element-type 'u64 :initial-element 0))   ; 0: none
(defparameter *mod-opt* (make-array +max-modules+ :element-type 'u64 :initial-element 0))     ; the optional header (mapped)
(defparameter *mod-exc* (make-array +max-modules+ :element-type 'u64 :initial-element 0))     ; .pdata, its address
(defparameter *mod-exc-size* (make-array +max-modules+ :element-type 'u32 :initial-element 0))
(defparameter *mod-key* (make-array +max-modules+ :element-type 'u64 :initial-element 0))     ; its file name's DLL key
(defparameter *mod-name* (make-array +max-modules+ :element-type 'u32 :initial-element 0))
(defparameter *mod-namelen* (make-array +max-modules+ :element-type 'u32 :initial-element 0))
(defparameter *mod-flags* (make-array +max-modules+ :element-type 'u32 :initial-element 0))   ; the COFF characteristics
(defparameter *mod-tls-index* (make-array +max-modules+ :element-type 'u32 :initial-element #xFFFFFFFF))
(defparameter *mod-tls-start* (make-array +max-modules+ :element-type 'u64 :initial-element 0))
(defparameter *mod-tls-end* (make-array +max-modules+ :element-type 'u64 :initial-element 0))
(defparameter *mod-tls-zero* (make-array +max-modules+ :element-type 'u32 :initial-element 0))
(defparameter *mod-tls-callbacks* (make-array +max-modules+ :element-type 'u64 :initial-element 0))
(defparameter *mod-count* 0)
(defparameter *tls-count* 0)
(defparameter *mod-next* +image-base+)

;; the unknown imports: each (DLL, function) once, its thunk +hle-max+ + its index
(declaim (type (simple-array u64 (4096)) *unk-key* *unk-calls*)
         (type (simple-array u64 (4096)) *unk-dll* *unk-name*)
         (type (simple-array u32 (4096)) *unk-ordinal*)
         (type u32 *unk-count* *link-hle* *link-module* *link-unknown* *link-api-sets* *link-api-sets-lacking*))
(defparameter *unk-key* (make-array 4096 :element-type 'u64 :initial-element 0))
(defparameter *unk-calls* (make-array 4096 :element-type 'u64 :initial-element 0))
(defparameter *unk-dll* (make-array 4096 :element-type 'u64 :initial-element 0))      ; its DLL's name (NUL-ended)
(defparameter *unk-name* (make-array 4096 :element-type 'u64 :initial-element 0))     ; its name, 0: by ordinal
(defparameter *unk-ordinal* (make-array 4096 :element-type 'u32 :initial-element 0))
(defparameter *unk-count* 0)
(defparameter *link-hle* 0)
(defparameter *link-module* 0)
(defparameter *link-unknown* 0)
(defparameter *link-api-sets* 0)            ; the import descriptors that name an API set of the table
(defparameter *link-api-sets-lacking* 0)    ; that name one the table lacks

(defun pe-reset ()
  (setq *mod-count* 0 *tls-count* 0 *mod-next* +image-base+ *unk-count* 0 *link-hle* 0 *link-module* 0
        *link-unknown* 0 *link-api-sets* 0 *link-api-sets-lacking* 0 *hle-todo-calls* 0 *hle-unknown-calls* 0)
  (dotimes (m +max-modules+)
    (setf (aref *mod-tls-index* m) #xFFFFFFFF (aref *mod-entry* m) 0 (aref *mod-exc-size* m) 0))
  nil)

(defmacro opt-dir (m d) `(+ (aref *mod-opt* ,m) +pe-opt-dirs+ (* 8 ,d)))
(defmacro dir-rva (m d) `(mem-read 32 (opt-dir ,m ,d) :le))
(defmacro dir-size (m d) `(mem-read 32 (+ (opt-dir ,m ,d) 4) :le))

(defun align-up (x a)
  (declare (type u64 x a))
  (logand (+ x a -1) (lognot (- a 1))))

(defun pe-check (f size)
  "the offset of the COFF header of the SIZE bytes at F, an x86-64 PE32+ image -> it, or a negative fmt code"
  (declare (type u32 f) (type u64 size))
  (if (or (< size #x40) (/= (mem-read 16 f :le) #x5A4D))
      fmt-e-format
      (let ((pe (mem-read 32 (+ f #x3C) :le)))
        (cond ((> (+ pe 24 (guest-sizeof pe64-opt)) size) fmt-e-format)
              ((/= (mem-read 32 (+ f pe) :le) #x00004550) fmt-e-format)
              ((/= (guest-ref coff-header machine (+ f pe 4)) #x8664) fmt-e-unsupported)
              ((/= (guest-ref pe64-opt magic (+ f pe 24)) #x20B) fmt-e-unsupported)
              (t (+ pe 4))))))

(defun pe-relocate (base delta rva size)
  "apply the base relocation blocks of SIZE bytes at BASE + RVA for DELTA -> FMT-OK, or a code for a type not
   described"
  (declare (type u64 base delta) (type u32 rva size))
  (let ((p 0) (r fmt-ok))
    (declare (type u32 p) (type (signed-byte 32) r))
    (loop while (and (< (+ p 8) size) (= r fmt-ok))
          do (let* ((blk (+ base rva p)) (page (mem-read 32 blk :le)) (n (mem-read 32 (+ blk 4) :le)))
               (if (< n 8)
                   (setq p size)
                   (progn
                     (loop for e from 8 below n by 2
                           do (let* ((w (mem-read 16 (+ blk e) :le)) (ty (ash w -12)) (at (+ base page (logand w #xFFF))))
                                (cond ((= ty 0) nil)
                                      ((= ty 10) (mem-write 64 at (wrap 64 (+ (mem-read 64 at :le) delta)) :le))
                                      ((= ty 3) (mem-write 32 at (wrap 32 (+ (mem-read 32 at :le) delta)) :le))
                                      (t (say 0 "pe: base relocation type " (udec ty) " is not described")
                                         (setq r fmt-e-unsupported)))))
                     (setq p (+ p n))))))
    r))

(defun pe-load (path len)
  "load the PE32+ image in the host file named by the LEN bytes at PATH -> its module index, or a negative code"
  (declare (type u32 path len))
  (let ((h (host-file-open path len)))
    (if (< h 0)
        fmt-e-io
        (let* ((size (host-file-size h))
               (f (if (and (> size 0) (<= (+ (- *stage-top* stage-base) size) +stage-limit+))
                      (stage-alloc (wrap 32 size))
                      0)))
          (if (= f 0)
              (progn (say 0 "pe: a file of " (udec size) " bytes does not fit the staging area's "
                          (udec +stage-limit+) " (the machine's +stage-limit+)")
                     (host-file-close h) fmt-e-space)
              (let ((got (host-file-read h 0 f (wrap 32 size))))
                (host-file-close h)
                (cond ((/= got size) fmt-e-io)
                      ((>= *mod-count* +max-modules+) fmt-e-space)
                      (t (pe-map f size path len)))))))))

(defun pe-map (f size path len)
  (declare (type u32 f path len) (type u64 size))
  (let ((coff (pe-check f size)))
    (if (< coff 0)
        coff
        (let* ((c (+ f coff)) (opt (+ c (guest-sizeof coff-header))) (m *mod-count*)
               (own (guest-ref pe64-opt image-base opt)) (isize (align-up (guest-ref pe64-opt image-size opt) #x10000))
               (stripped (or (/= (logand (guest-ref coff-header flags c) 1) 0)
                             (<= (guest-ref pe64-opt ndirs opt) +dir-reloc+)
                             (= (mem-read 32 (+ opt +pe-opt-dirs+ (* 8 +dir-reloc+) 4) :le) 0)))
               (base (if stripped own *mod-next*)))
          (declare (type u64 own isize base))
          (cond ((or (< base *mod-next*) (> (+ base isize) +image-end+))
                 (say 0 "pe: the image's base " (hex own 16) " (" (hex isize 1) " bytes) is not free below "
                      (hex +image-end+ 8) ", relocations " (udec (if stripped 0 1)))
                 fmt-e-unsupported)
                (t
                 (guest-zero base isize)
                 (guest-move base f (min (guest-ref pe64-opt headers-size opt) size))
                 (let ((sec (+ opt (guest-ref coff-header optsize c))))
                   (dotimes (i (guest-ref coff-header nsections c))
                     (let* ((s (+ sec (* i (guest-sizeof pe-section))))
                            (raw (min (guest-ref pe-section raw-size s)
                                      (if (= (guest-ref pe-section vsize s) 0) #xFFFFFFFF (guest-ref pe-section vsize s)))))
                       (when (and (> raw 0) (<= (+ (guest-ref pe-section raw-ptr s) raw) size)
                                  (<= (+ (guest-ref pe-section vaddr s) raw) isize))
                         (guest-move (+ base (guest-ref pe-section vaddr s))
                                     (+ f (guest-ref pe-section raw-ptr s)) raw)))))
                 (setf (aref *mod-base* m) base (aref *mod-size* m) isize
                       (aref *mod-opt* m) (+ base (- opt f))
                       (aref *mod-flags* m) (guest-ref coff-header flags c)
                       (aref *mod-entry* m) (if (= (guest-ref pe64-opt entry opt) 0) 0 (+ base (guest-ref pe64-opt entry opt))))
                 (let ((r (if (or stripped (= base own))
                              fmt-ok
                              (pe-relocate base (wrap 64 (- base own)) (dir-rva m +dir-reloc+) (dir-size m +dir-reloc+)))))
                   ;; a relocated view's header names its own base ([WINESRC] dlls/ntdll/unix/virtual.c,
                   ;; map_image_into_view: OptionalHeader.ImageBase = map_addr), so a loader that reads it (Wine's
                   ;; perform_relocations) does not relocate it again; ImageBase is at 18h of the PE32+ header
                   (when (and (= r fmt-ok) (/= base own))
                     (mem-write 64 (+ (aref *mod-opt* m) #x18) base :le))
                   (when (= r fmt-ok)
                     (pe-name m path len)
                     (pe-keep m)
                     (setq *mod-count* (+ m 1) *mod-next* (align-up (+ base isize) #x10000))
                     (say 1 "pe: module " (udec m) " " (text (aref *mod-name* m) (aref *mod-namelen* m)) " at "
                          (hex base 8) "-" (hex (+ base isize) 8) " entry " (hex (aref *mod-entry* m) 8)
                          " own base " (hex own 1)))
                   (if (= r fmt-ok) m r))))))))

(defun pe-name (m path len)
  "module M's name: the file's, after the last slash, kept in the loader's data (256 bytes a module)"
  (declare (type u32 m path len))
  (let ((s 0) (dst (+ +kdata-base+ (* m 256))))
    (declare (type u32 s))
    (dotimes (i len) (when (= (mem-read 8 (+ path i)) 47) (setq s (+ i 1))))
    (let ((n (min (- len s) 255)))
      (guest-move dst (+ path s) n)
      (mem-write 8 (+ dst n) 0)
      (setf (aref *mod-name* m) dst (aref *mod-namelen* m) n (aref *mod-key* m) (dll-hash dst n)))))

(defun pe-keep (m)
  "module M's exception directory and TLS directory, kept"
  (declare (type u32 m))
  (let ((base (aref *mod-base* m)))
    (when (/= (dir-size m +dir-exception+) 0)
      (setf (aref *mod-exc* m) (+ base (dir-rva m +dir-exception+)) (aref *mod-exc-size* m) (dir-size m +dir-exception+)))
    (when (/= (dir-size m +dir-tls+) 0)
      (let ((d (+ base (dir-rva m +dir-tls+))) (k *tls-count*))
        (setq *tls-count* (+ k 1))
        (setf (aref *mod-tls-index* m) k
              (aref *mod-tls-start* m) (guest-ref pe-tls start d) (aref *mod-tls-end* m) (guest-ref pe-tls end d)
              (aref *mod-tls-zero* m) (guest-ref pe-tls zero-fill d)
              (aref *mod-tls-callbacks* m) (guest-ref pe-tls callbacks d))
        (when (/= (guest-ref pe-tls index d) 0) (mem-write 32 (guest-ref pe-tls index d) k :le))))
    nil))

;;; ---- linking --------------------------------------------------------------------------------

(defun module-of-key (dllh)
  "the loaded module whose name has the key DLLH, -1 when none"
  (declare (type u64 dllh))
  (let ((r -1))
    (declare (type (signed-byte 32) r))
    (dotimes (m *mod-count*) (when (and (< r 0) (= (aref *mod-key* m) dllh)) (setq r m)))
    r))

(defun export-find (m name ordinal)
  "the address module M exports for the NUL-ended NAME (when NAME is not 0) or ORDINAL, 0 when none (a
   forwarder is none: said)"
  (declare (type u32 m ordinal) (type u64 name))
  (let* ((base (aref *mod-base* m)) (rva (dir-rva m +dir-export+)) (dsize (dir-size m +dir-export+))
         (d (+ base rva)) (index #xFFFFFFFF))
    (declare (type u32 index))
    (when (/= dsize 0)
      (if (= name 0)
          (setq index (wrap 32 (- ordinal (guest-ref pe-export base d))))
          (let ((n (cstr-len name 4096)))
            (dotimes (i (guest-ref pe-export nnames d))
              (let ((s (+ base (mem-read 32 (+ base (guest-ref pe-export names d) (* 4 i)) :le))))
                (when (and (= index #xFFFFFFFF) (= (cstr-len s 4097) n) (bytes-same-p s name n))
                  (setq index (mem-read 16 (+ base (guest-ref pe-export ordinals d) (* 2 i)) :le))))))))
    (if (or (= dsize 0) (>= index (guest-ref pe-export nfuncs d)))
        0
        (let ((f (mem-read 32 (+ base (guest-ref pe-export funcs d) (* 4 index)) :le)))
          (cond ((= f 0) 0)
                ((and (>= f rva) (< f (+ rva dsize))) (export-forward m (+ base f)))
                (t (+ base f)))))))

(defun bytes-same-p (a b n)
  "the N bytes at A are those at B"
  (declare (type u64 a b) (type u32 n))
  (let ((d 0))
    (declare (type u32 d))
    (dotimes (k n) (when (/= (mem-read 8 (+ a k)) (mem-read 8 (+ b k))) (setq d 1)))
    (= d 0)))

(defun unknown-thunk (key dll name ordinal)
  "the thunk of the unknown import KEY (its DLL's name at DLL, its name at NAME or its ORDINAL)"
  (declare (type u64 key dll name) (type u32 ordinal))
  (let ((j #xFFFFFFFF))
    (declare (type u32 j))
    (dotimes (i *unk-count*) (when (and (= j #xFFFFFFFF) (= (aref *unk-key* i) key)) (setq j i)))
    (when (and (= j #xFFFFFFFF) (< *unk-count* +unk-max+))
      (setq j *unk-count* *unk-count* (+ j 1))
      (setf (aref *unk-key* j) key (aref *unk-dll* j) dll (aref *unk-name* j) name (aref *unk-ordinal* j) ordinal
            (aref *unk-calls* j) 0))
    (if (= j #xFFFFFFFF) +exit-thunk+ (+ +thunk-base+ (* 16 (+ +hle-max+ j))))))

(defun bind-import (m dll dllh entry)
  "the address an import lookup ENTRY of module M from the DLL (its name at DLL, its key DLLH) binds to"
  (declare (type u32 m) (type u64 dll dllh entry))
  (let* ((by-ord (= (ash entry -63) 1)) (ordinal (if by-ord (logand entry #xFFFF) 0))
         (name (if by-ord 0 (+ (aref *mod-base* m) (logand entry #x7FFFFFFF) 2)))
         (key (if by-ord (ordinal-hash dllh ordinal) (name-hash dllh name (cstr-len name 4096))))
         (owner (module-of-key dllh)) (a 0))
    (declare (type u64 a))
    (when (>= owner 0) (setq a (export-find owner name ordinal)))
    (cond ((/= a 0) (setq *link-module* (+ *link-module* 1)) a)
          ((>= (hle-resolve key) 0)
           (setq *link-hle* (+ *link-hle* 1))
           (hle-bound (wrap 32 (hle-resolve key)) dll name ordinal)
           (+ +thunk-base+ (* 16 (hle-resolve key))))
          (t (setq *link-unknown* (+ *link-unknown* 1))
             (unknown-thunk key dll name ordinal)))))

(defun bind-table (m dll lookup iat)
  "bind the lookup table at LOOKUP of module M's DLL (its name at DLL) into its IAT at IAT"
  (declare (type u32 m) (type u64 dll lookup iat))
  (let ((dllh (dll-hash dll (cstr-len dll 256))) (i 0) (set (api-set-p dll (cstr-len dll 256))))
    (declare (type u32 i))
    (cond ((= set 1) (setq *link-api-sets* (+ *link-api-sets* 1)))
          ((= set 2) (setq *link-api-sets-lacking* (+ *link-api-sets-lacking* 1))
           (say 1 "pe: the API set " (text dll (cstr-len dll 256)) " has no host DLL in the table: its own name")))
    (loop while (/= (mem-read 64 (+ lookup (* 8 i)) :le) 0)
          do (mem-write 64 (+ iat (* 8 i)) (bind-import m dll dllh (mem-read 64 (+ lookup (* 8 i)) :le)) :le)
             (setq i (+ i 1)))))

(defmacro do-imports ((m dll lookup iat) &body body)
  "BODY for each import descriptor and each delay-load descriptor of module M: DLL its name's address,
   LOOKUP and IAT its tables' addresses"
  `(let ((base (aref *mod-base* ,m)))
     (when (/= (dir-size ,m +dir-import+) 0)
       (let ((d (+ base (dir-rva ,m +dir-import+))))
         (loop while (/= (guest-ref pe-import name d) 0)
               do (let* ((,dll (+ base (guest-ref pe-import name d)))
                         (,iat (+ base (guest-ref pe-import iat d)))
                         (,lookup (if (= (guest-ref pe-import lookup d) 0) ,iat (+ base (guest-ref pe-import lookup d)))))
                    (declare (ignorable ,dll ,lookup ,iat))
                    ,@body)
                  (setq d (+ d (guest-sizeof pe-import))))))
     (when (/= (dir-size ,m +dir-delay+) 0)
       (let ((d (+ base (dir-rva ,m +dir-delay+))))
         (loop while (/= (guest-ref pe-delay name d) 0)
               do (let ((,dll (+ base (guest-ref pe-delay name d)))
                        (,iat (+ base (guest-ref pe-delay iat d)))
                        (,lookup (+ base (guest-ref pe-delay int d))))
                    (declare (ignorable ,dll ,lookup ,iat))
                    ,@body)
                  (setq d (+ d (guest-sizeof pe-delay))))))))

(defun load-deps (m dir dir-len)
  "load the DLLs module M imports that the HLE does not provide and that are not loaded, from the title's
   directory (the LEN bytes at DIR), when it has them"
  (declare (type u32 m dir dir-len))
  (do-imports (m dll lookup iat)
    (let* ((n (cstr-len dll 256)) (dllh (dll-hash dll n)))
      (when (and (not (hle-dll-p dllh)) (< (module-of-key dllh) 0) (< *mod-count* +max-modules+))
        (let ((p (stage-alloc 512)))
          (guest-move p dir dir-len)
          (mem-write 8 (+ p dir-len) 47)
          (guest-move (+ p dir-len 1) dll n)
          (let ((r (pe-load p (+ dir-len 1 n))))
            (when (>= r 0) (load-deps (wrap 32 r) dir dir-len))))))))

(defun pe-link (m)
  "bind module M's imports and delay-load imports"
  (declare (type u32 m))
  (do-imports (m dll lookup iat) (bind-table m dll lookup iat)))

;;; ---- a module's start: its TLS block, its TLS callbacks and DllMain -------------------------------

(declaim (type u64 *tls-next*))
(defparameter *tls-next* 0)                 ; where the next TLS block goes (the machine sets it)

(defun tls-block (m)
  "a fresh copy of module M's TLS template in the TEB's range -> its address"
  (declare (type u32 m))
  (let* ((start (aref *mod-tls-start* m)) (n (wrap 32 (- (aref *mod-tls-end* m) start)))
         (size (+ n (aref *mod-tls-zero* m))) (a *tls-next*))
    (setq *tls-next* (align-up (+ a size 16) 16))
    (guest-move a start n)
    (guest-zero (+ a n) (aref *mod-tls-zero* m))
    a))

(defun module-attach (m)
  "module M's TLS callbacks, then its entry when it is a DLL, with DLL_PROCESS_ATTACH"
  (declare (type u32 m))
  (let ((cbs (aref *mod-tls-callbacks* m)) (base (aref *mod-base* m)))
    (when (/= cbs 0)
      (loop while (/= (mem-read 64 cbs :le) 0)
            do (guest-call (mem-read 64 cbs :le) base 1 0 0)
               (setq cbs (+ cbs 8))))
    (when (and (/= (logand (aref *mod-flags* m) #x2000) 0) (/= (aref *mod-entry* m) 0))
      (say 1 "pe: DllMain of " (text (aref *mod-name* m) (aref *mod-namelen* m)))
      (guest-call (aref *mod-entry* m) base 1 0 0))))


(defun unknown-call (j)
  "the guest called the unknown import J's thunk: said at its first call (every call at --log 3) with the
   four register arguments; RAX 0"
  (declare (type u32 j))
  (setq *hle-unknown-calls* (+ *hle-unknown-calls* 1))
  (setf (aref *unk-calls* j) (wrap 64 (+ (aref *unk-calls* j) 1)))
  (when (or (= (aref *unk-calls* j) 1) (>= *fmt-verbose* 3))
    (let ((dll (aref *unk-dll* j)) (name (aref *unk-name* j)))
      (if (= name 0)
          (say 1 "hle: unknown " (text dll (cstr-len dll 256)) " #" (udec (aref *unk-ordinal* j))
               " from " (hex (mem-read 64 (gpr 4) :le) 8)
               " (" (hex (gpr 1) 1) ", " (hex (gpr 2) 1) ", " (hex (gpr 8) 1) ", " (hex (gpr 9) 1) ")")
          (say 1 "hle: unknown " (text dll (cstr-len dll 256)) "!" (text name (cstr-len name 256))
               " from " (hex (mem-read 64 (gpr 4) :le) 8)
               " (" (hex (gpr 1) 1) ", " (hex (gpr 2) 1) ", " (hex (gpr 8) 1) ", " (hex (gpr 9) 1) ")"))))
  (setf (gpr 0) 0)
  nil)
