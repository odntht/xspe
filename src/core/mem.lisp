;;;; mem.lisp - the guest's main memory, as host interfaces.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Main memory (the PS3's 32-bit effective address space as the PPU and the
;;;; MFC see it) is provided by the platform: a resolute maps it so that loads
;;;; and stores are plain host memory accesses. The reference implementation
;;;; below is a sparse byte store, enough for ECL to run tests.
;;;; The n-bit host accesses assemble bytes in *MEM-LAYOUT*'s order
;;;; (big-endian); an access says its own order (MEM-READ's ORDER, DEFMEM).
;;;;
;;;; A second memory, the wide space, is for guests whose addresses do not
;;;; fit in 32 bits (A64 on the Switch: a 39-bit space). It is sparse: a
;;;; resolute reserves 2^bits bytes of address space (HOST-WMEM-RESERVE) and
;;;; the host system gives a page its memory when it is first touched; the
;;;; reference is a table of 4 KiB pages. Its accesses assemble bytes
;;;; little-endian, *WMEM-LAYOUT*. An ISA's memory is the wide space when
;;;; its DEFMEM says :space BITS; the flat 4 GiB stays every other ISA's, as
;;;; it was: nothing of the wide space is in their expansions.

(in-package :core)

(defvar *guest-memory* (make-hash-table)
  "Reference implementation only: page number -> 4 KiB byte vector")

(defun guest-page (ea)
  (let ((pn (ash ea -12)))
    (or (gethash pn *guest-memory*)
        (setf (gethash pn *guest-memory*)
              (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)))))

(defhost host-mem-read8 ((ea (unsigned-byte 32))) (unsigned-byte 8)
  (aref (guest-page ea) (logand ea 4095)))

(defhost host-mem-write8 ((ea (unsigned-byte 32)) (value (unsigned-byte 8))) nil
  (setf (aref (guest-page ea) (logand ea 4095)) value)
  nil)

(defhost host-mem-read16 ((ea (unsigned-byte 32))) (unsigned-byte 16)
  (logior (ash (host-mem-read8 ea) 8) (host-mem-read8 (ldb (byte 32 0) (+ ea 1)))))
(defhost host-mem-read32 ((ea (unsigned-byte 32))) (unsigned-byte 32)
  (logior (ash (host-mem-read16 ea) 16) (host-mem-read16 (ldb (byte 32 0) (+ ea 2)))))
(defhost host-mem-read64 ((ea (unsigned-byte 32))) (unsigned-byte 64)
  (logior (ash (host-mem-read32 ea) 32) (host-mem-read32 (ldb (byte 32 0) (+ ea 4)))))
(defhost host-mem-read128 ((ea (unsigned-byte 32))) (unsigned-byte 128)
  (logior (ash (host-mem-read64 ea) 64) (host-mem-read64 (ldb (byte 32 0) (+ ea 8)))))

(defhost host-mem-write16 ((ea (unsigned-byte 32)) (value (unsigned-byte 16))) nil
  (host-mem-write8 ea (ldb (byte 8 8) value))
  (host-mem-write8 (ldb (byte 32 0) (+ ea 1)) (ldb (byte 8 0) value)))
(defhost host-mem-write32 ((ea (unsigned-byte 32)) (value (unsigned-byte 32))) nil
  (host-mem-write16 ea (ldb (byte 16 16) value))
  (host-mem-write16 (ldb (byte 32 0) (+ ea 2)) (ldb (byte 16 0) value)))
(defhost host-mem-write64 ((ea (unsigned-byte 32)) (value (unsigned-byte 64))) nil
  (host-mem-write32 ea (ldb (byte 32 32) value))
  (host-mem-write32 (ldb (byte 32 0) (+ ea 4)) (ldb (byte 32 0) value)))
(defhost host-mem-write128 ((ea (unsigned-byte 32)) (value (unsigned-byte 128))) nil
  (host-mem-write64 ea (ldb (byte 64 64) value))
  (host-mem-write64 (ldb (byte 32 0) (+ ea 8)) (ldb (byte 64 0) value)))

;;; ---- the wide space ----------------------------------------------------------------
;;; Addresses of 64 bits, which the ISA's DEFMEM masks to its :space bits
;;; before the access (WMEM-READ's EA is in the space).

(defvar *guest-wide-memory* (make-hash-table)
  "Reference implementation only: page number -> 4 KiB byte vector, of the wide space")

(defun guest-wide-page (ea)
  (let ((pn (ash ea -12)))
    (or (gethash pn *guest-wide-memory*)
        (setf (gethash pn *guest-wide-memory*)
              (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)))))

;; reserve the wide space, 2^BITS bytes: once, before its first access. The
;; reference needs nothing
(defhost host-wmem-reserve ((bits (unsigned-byte 8))) nil nil)

(defhost host-wmem-read8 ((ea (unsigned-byte 64))) (unsigned-byte 8)
  (aref (guest-wide-page ea) (logand ea 4095)))
(defhost host-wmem-write8 ((ea (unsigned-byte 64)) (value (unsigned-byte 8))) nil
  (setf (aref (guest-wide-page ea) (logand ea 4095)) value)
  nil)
(defhost host-wmem-read16 ((ea (unsigned-byte 64))) (unsigned-byte 16)
  (logior (host-wmem-read8 ea) (ash (host-wmem-read8 (ldb (byte 64 0) (+ ea 1))) 8)))
(defhost host-wmem-read32 ((ea (unsigned-byte 64))) (unsigned-byte 32)
  (logior (host-wmem-read16 ea) (ash (host-wmem-read16 (ldb (byte 64 0) (+ ea 2))) 16)))
(defhost host-wmem-read64 ((ea (unsigned-byte 64))) (unsigned-byte 64)
  (logior (host-wmem-read32 ea) (ash (host-wmem-read32 (ldb (byte 64 0) (+ ea 4))) 32)))
(defhost host-wmem-read128 ((ea (unsigned-byte 64))) (unsigned-byte 128)
  (logior (host-wmem-read64 ea) (ash (host-wmem-read64 (ldb (byte 64 0) (+ ea 8))) 64)))
(defhost host-wmem-write16 ((ea (unsigned-byte 64)) (value (unsigned-byte 16))) nil
  (host-wmem-write8 ea (ldb (byte 8 0) value))
  (host-wmem-write8 (ldb (byte 64 0) (+ ea 1)) (ldb (byte 8 8) value)))
(defhost host-wmem-write32 ((ea (unsigned-byte 64)) (value (unsigned-byte 32))) nil
  (host-wmem-write16 ea (ldb (byte 16 0) value))
  (host-wmem-write16 (ldb (byte 64 0) (+ ea 2)) (ldb (byte 16 16) value)))
(defhost host-wmem-write64 ((ea (unsigned-byte 64)) (value (unsigned-byte 64))) nil
  (host-wmem-write32 ea (ldb (byte 32 0) value))
  (host-wmem-write32 (ldb (byte 64 0) (+ ea 4)) (ldb (byte 32 32) value)))
(defhost host-wmem-write128 ((ea (unsigned-byte 64)) (value (unsigned-byte 128))) nil
  (host-wmem-write64 ea (ldb (byte 64 0) value))
  (host-wmem-write64 (ldb (byte 64 0) (+ ea 8)) (ldb (byte 64 64) value)))

;;; ---- two views of the same pages: aliases -------------------------------------------
;;;
;;; A machine whose kernel maps one physical page at two virtual addresses
;;; (the 3DS's FCRAM: each page at its linear heap address and at the
;;; address of its mapping; Horizon's shared memory on the Switch) describes
;;; it with an alias. Each argument is on a 4 KiB page, the two ranges do not
;;; overlap, and a size of 0 does nothing.
;;;
;;; The wide space:
;;;
;;;   * (host-wmem-alias to from size): the SIZE bytes at TO are the pages
;;;     at FROM from now on: a write at either shows at both. What was at
;;;     TO goes. FROM has one alias at a time, and at most 16 ranges are
;;;     FROM of an alias in a run (the unix resolute's table,
;;;     CTIL_WMEM_ALIASES: one more stops the run, with a message). The
;;;     Switch's are its kernel's SHM-MAX backing blocks
;;;     (src/os/horizon/kernel/shmem.lisp, the shm-alias switch).
;;;   * (host-wmem-unalias to size): the SIZE bytes at TO are pages of their
;;;     own again, zeroed. FROM keeps its bytes.
;;;   * (host-wmem-zero to size): the SIZE bytes at TO become zero, as a
;;;     program's freed memory does (the Switch's heap that SetHeapSize
;;;     shrinks, src/os/horizon/kernel/vmem.lisp). The host gives the
;;;     whole pages back, and they come again as zeros when they are next
;;;     touched; it writes zeros in the parts of pages at the ends. No page
;;;     of the range is an alias's TO (HOST-WMEM-UNALIAS ends one first).
;;;
;;; The flat memory (the names say FMEM, flat: HOST-MEM-ALIAS is the {4:28}
;;; host map's report, below):
;;;
;;;   * (host-fmem-share from size): the SIZE bytes at FROM become one memory
;;;     that later aliases show in part. Their bytes stay. A machine shares
;;;     its physical memory once, before its first alias; a range that a
;;;     shared one holds is shared already.
;;;   * (host-fmem-alias to from size): the SIZE bytes at TO are the pages at
;;;     FROM from now on: a write at either shows at both. What was at TO
;;;     goes. FROM in a shared range is a part of it; else FROM becomes a
;;;     shared range of its own, as HOST-FMEM-SHARE makes one. At most 16
;;;     ranges are shared in a run (the unix resolute's table,
;;;     CTIL_FMEM_ALIASES: one more stops the run, with a message).
;;;   * (host-fmem-unalias to size): the SIZE bytes at TO are pages of their
;;;     own again, zeroed. FROM keeps its bytes.
;;;   * (host-fmem-display from size): the SIZE bytes at FROM are the
;;;     machine's display memory: the display buffers that it scans out are
;;;     in it (the PS3's RSX local memory). Where the build shows a display
;;;     buffer in place (a window that takes a dma-buf of guest memory, the
;;;     window host's `guest' choice), the host makes the range one shared
;;;     memory now, as HOST-FMEM-SHARE does, so that the window can show its
;;;     pages with no copy; elsewhere it does nothing. Their bytes stay. A
;;;     machine says it at its boot and again after a state load.
;;;
;;; A state load gives guest memory with no alias: the machine makes its
;;; aliases again from its own tables (MACHINE-LOADED).
;;;
;;; The reference shares the page vectors of *GUEST-WIDE-MEMORY* and of
;;; *GUEST-MEMORY*. On 4 KiB hosts the unix resolute maps one memory with no
;;; file behind it at both places; on hosts whose page is larger than 4 KiB
;;; it keeps a 4 KiB software page table of aliased pages. The dos resolute
;;; shows the frames twice in the loader's page tables (X_ALIAS,
;;; tools/dosload/README.md) for the flat memory; its wide space has none
;;; (a second view there stops the run, with a message).

(defhost host-wmem-alias ((to (unsigned-byte 64)) (from (unsigned-byte 64)) (size (unsigned-byte 64))) nil
  (dotimes (i (ash size -12))
    (setf (gethash (+ (ash to -12) i) *guest-wide-memory*) (guest-wide-page (+ from (* i 4096)))))
  nil)

(defhost host-wmem-unalias ((to (unsigned-byte 64)) (size (unsigned-byte 64))) nil
  (dotimes (i (ash size -12))
    (remhash (+ (ash to -12) i) *guest-wide-memory*))
  nil)

(defhost host-wmem-zero ((to (unsigned-byte 64)) (size (unsigned-byte 64))) nil
  (let ((i 0))
    (loop while (< i size)
          do (let ((a (+ to i)))
               (if (and (= (logand a 4095) 0) (<= (+ i 4096) size))
                   (progn (remhash (ash a -12) *guest-wide-memory*) (setq i (+ i 4096)))
                   (progn (host-wmem-write8 a 0) (setq i (+ i 1))))))
    nil))

(defhost host-fmem-share ((from (unsigned-byte 32)) (size (unsigned-byte 32))) nil nil)

(defhost host-fmem-display ((from (unsigned-byte 32)) (size (unsigned-byte 32))) nil nil)

(defhost host-fmem-alias ((to (unsigned-byte 32)) (from (unsigned-byte 32)) (size (unsigned-byte 32))) nil
  (dotimes (i (ash size -12))
    (setf (gethash (+ (ash to -12) i) *guest-memory*) (guest-page (+ from (* i 4096)))))
  nil)

(defhost host-fmem-unalias ((to (unsigned-byte 32)) (size (unsigned-byte 32))) nil
  (dotimes (i (ash size -12))
    (remhash (+ (ash to -12) i) *guest-memory*))
  nil)

;;; ---- byte order (docs/norm.md, topic 8) ----------------------------------------
;;;
;;; The order in which an n-bit HOST-MEM-READ assembles bytes is the core
;;; memory's layout, *MEM-LAYOUT*: the host's concern, a build constant
;;; (:be today). Every access says its own byte order, and the expansion
;;; swaps exactly when that order differs from the layout.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *mem-layout* :be "the byte order of the core memory's n-bit accesses: :be or :le")

  (defun mem-order-key (order env)
    "ORDER (:be, :le, :big, :little, or a form that expands to one in ENV) as :be or :le"
    (let ((o (if (keywordp order) order (static-value order env))))
      (ecase o ((:be :big) :be) ((:le :little) :le))))

  (defun mem-swap-p (n order env)
    (and (> n 8) (not (eq (mem-order-key order env) *mem-layout*))))

  (defvar *wmem-layout* :le "the byte order of the wide space's n-bit accesses")

  (defun wmem-swap-p (n order env)
    (and (> n 8) (not (eq (mem-order-key order env) *wmem-layout*)))))

;; (mem-read n ea [order]) / (mem-write n ea value [order]): an n-bit access
;; in byte order ORDER (:be or :le; a model form; default :be, the
;; pre-norm spelling), n one of 8 16 32 64 128; ea is taken modulo 2^32
(defmacro mem-read (n ea &optional (order :be) &environment env)
  (let ((read `(,(ecase n (8 'host-mem-read8) (16 'host-mem-read16) (32 'host-mem-read32)
                         (64 'host-mem-read64) (128 'host-mem-read128))
                (ldb (byte 32 0) ,ea))))
    (if (mem-swap-p n order env) `(bswap ,n ,read) read)))

(defmacro mem-write (n ea value &optional (order :be) &environment env)
  `(,(ecase n (8 'host-mem-write8) (16 'host-mem-write16) (32 'host-mem-write32)
              (64 'host-mem-write64) (128 'host-mem-write128))
    (ldb (byte 32 0) ,ea)
    ,(if (mem-swap-p n order env) `(bswap ,n (ldb (byte ,n 0) ,value)) `(ldb (byte ,n 0) ,value))))

;; (wmem-read n ea [order]) / (wmem-write n ea value [order]): an n-bit
;; access of the wide space at EA (64 bits, already in the space), in byte
;; order ORDER (default :le, the space's own)
(defmacro wmem-read (n ea &optional (order :le) &environment env)
  (let ((read `(,(ecase n (8 'host-wmem-read8) (16 'host-wmem-read16) (32 'host-wmem-read32)
                         (64 'host-wmem-read64) (128 'host-wmem-read128))
                ,ea)))
    (if (wmem-swap-p n order env) `(bswap ,n ,read) read)))

(defmacro wmem-write (n ea value &optional (order :le) hook &environment env)
  (let ((a (gensym "A"))
        (fn (ecase n (8 'host-wmem-write8) (16 'host-wmem-write16) (32 'host-wmem-write32)
                     (64 'host-wmem-write64) (128 'host-wmem-write128)))
        (val (if (wmem-swap-p n order env) `(bswap ,n (ldb (byte ,n 0) ,value)) `(ldb (byte ,n 0) ,value))))
    (if hook
        `(let ((,a ,ea))
           (,fn ,a ,val)
           (,hook ,a ,(floor n 8))
           nil)
        `(,fn ,ea ,val))))

;; (smem-read slot bits n ea [order]) / (smem-write slot bits n ea value [order] [hook]):
;; an n-bit access of a per-state byte-array secondary space (SLOT cpu) of
;; size 2^BITS (e.g. the SPU's 256 KiB local store), wrapping modulo 2^BITS
(defmacro smem-read (slot bits n ea &optional (order :le) &environment env)
  (let ((mask (1- (ash 1 bits)))
        (k (floor n 8))
        (be (eq (mem-order-key order env) :be))
        (a (gensym "A")))
    (if (= k 1)
        `(aref (,slot cpu) (logand ,ea ,mask))
        `(let ((,a ,ea))
           (the (unsigned-byte ,n)
                (logior ,@(loop for i below k
                                for shift = (* 8 (if be (- k 1 i) i))
                                collect `(ash (the (unsigned-byte ,n)
                                                   (aref (,slot cpu) (logand (+ ,a ,i) ,mask)))
                                              ,shift))))))))

(defmacro smem-write (slot bits n ea value &optional (order :le) hook wanted &environment env)
  (let ((mask (1- (ash 1 bits)))
        (k (floor n 8))
        (be (eq (mem-order-key order env) :be))
        (a (gensym "A"))
        (v (gensym "V")))
    (if (= k 1)
        `(let ((,a ,ea))
           (setf (aref (,slot cpu) (logand ,a ,mask)) (ldb (byte 8 0) ,value))
           ,@(when hook (if wanted `((unless (= (reg ,wanted) 0) (,hook cpu ,a 1))) `((,hook cpu ,a 1))))
           nil)
        `(let ((,a ,ea) (,v (ldb (byte ,n 0) ,value)))
           (declare (type (unsigned-byte ,n) ,v))
           ,@(loop for i below k
                   for shift = (* 8 (if be (- k 1 i) i))
                   collect `(setf (aref (,slot cpu) (logand (+ ,a ,i) ,mask)) (ldb (byte 8 ,shift) ,v)))
           ,@(when hook (if wanted `((unless (= (reg ,wanted) 0) (,hook cpu ,a ,k))) `((,hook cpu ,a ,k))))
           nil))))

;;; ---- the ISA's memory ---------------------------------------------------------------
;;;
;;;   (defmem mips :order :le :addr-width 32 [:bus mips-bus] [:space bits] [:slot acc]
;;;                [:instances n] [:write-hook fn]
;;;                [:write-filter (:pages file :written file :wanted file :page-shift s [:aligned t])])
;;;   (mem n a) (set-mem n a v)   an access in the ISA's order at (ea a)
;;;   (ea x)                      (wrap addr-width x): the effective address
;;;   (mem-order)                 the ISA's order, :be or :le
;;; With :bus PREFIX (a symbol, or a model form giving one or nil), (mem 32
;;; a) is (PREFIX-read32 (wrap 32 a)) and (set-mem 32 a v)
;;; (PREFIX-write32 (wrap 32 a) (wrap 32 v)), the address wrapped to
;;; :addr-width when it is wider than 32 (A64's 64): a machine's bus, whose
;;; functions read and write values in the ISA's order. With :space BITS,
;;; the accesses are in a declared secondary space of 2^BITS bytes: the
;;; global wide space (WMEM-READ / WMEM-WRITE) when :slot is absent, or a
;;; per-state wrapping byte array (SMEM-READ / SMEM-WRITE on (SLOT cpu))
;;; when :slot is given. A declared secondary space also defines a no-op
;;; write hook (<state>-mem-wrote cpu addr nbytes) that a recompiler may
;;; redefine to invalidate code pages, and optional :instances N declares
;;; per-instance local code memory (N instances of 2^BITS bytes).
;;; :write-filter, on a space held in the state, says which writes the hook
;;; hears of, in three of the state's one-register files (DEFREGS): each
;;; store first marks the pages (2^S bytes each) it writes in :written and
;;; sets :wanted to the pages of those that :pages holds (the recompiler's
;;; code pages, which it keeps there), and the hook is called only when
;;; :wanted is not 0 (:aligned: no store crosses a page, so its first byte's
;;; page is all it writes). The marks are written as the store's own state writes,
;;; so a recompiler plans them as it plans the instruction, and calls the
;;; hook after the instruction only when :wanted says so (space.lisp).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *mems* (make-hash-table :test 'eq) "state type -> its memory plist")

  (defun find-mem (key &optional (errorp t))
    (or (gethash (isa-key key) *mems*)
        (and errorp (error "no memory is declared for ~S (DEFMEM)" key))))

  (defun env-mem (env form) (find-mem (isa-in-scope env form)))

  (defun bus-fn (prefix dir n)
    (intern (format nil "~A-~A~D" (symbol-name prefix) dir n) (symbol-package prefix)))

  (defun mem-bus (m env)
    "the bus prefix of the memory plist M in ENV: its :bus, a symbol or a
     model form that expands to one (or to nil, no bus)"
    (let ((b (getf m :bus)))
      (if (consp b) (static-value b env) b)))

  (defun bus-order-form (order n)
    "the ORDER argument of an N-bit flat access: none for a byte"
    (if (= n 8) nil (list order)))

  (defun bus-flat-form (flat n a order &optional (v nil write-p))
    "the flat memory's N-bit read (or, with V, write) at A in ORDER, as FLAT, a DEFBUS's flat path
     (the memory's :busflat), says: the wide space at A's low :space bits, or the flat memory at A,
     or at (logand A :addr-mask)"
    (let ((space (getf flat :space)) (mask (getf flat :addr-mask)))
      (cond ((and space write-p) `(wmem-write ,n (ldb (byte ,space 0) ,a) ,v ,order nil))
            (space `(wmem-read ,n (ldb (byte ,space 0) ,a) ,order))
            (t (let ((addr (if mask `(logand ,a ,mask) a)))
                 (if write-p
                     `(mem-write ,n ,addr ,v ,@(bus-order-form order n))
                     `(mem-read ,n ,addr ,@(bus-order-form order n))))))))

  ;; the inline window (src/core/bus.lisp, "The window inline"): an access through a bus whose
  ;; machine declared its map (DEFBUSMAP) compares the map's window in place, RAM's path the flat
  ;; access with no call
  (defparameter *bus-inline-decode-max* 1
    "the most devices whose decode an access inlines whole; a larger map inlines the window's compare
     and calls the bus function inside it")

  (defun bus-ram-p (d) (getf (cdddr d) :ram))

  (defun bus-window (devices)
    "the window of DEVICES' own ((name base size ...) ...), the map's RAM aside: (values lo span),
     every device in [lo, lo+span)"
    (let* ((devs (remove-if #'bus-ram-p devices))
           (lo (reduce #'min devs :key #'second))
           (hi (reduce #'max devs :key (lambda (d) (+ (second d) (third d))))))
      (values lo (- hi lo))))

  (defun bus-in-range-form (a base size)
    "A (a 32-bit variable) in [BASE, BASE+SIZE): one subtract and an unsigned compare, or the compare
     alone from 0"
    (if (= base 0) `(< ,a ,size) `(< (wrap 32 (- ,a ,base)) ,size)))

  (defun bus-window-form (devices a)
    "A (a 32-bit variable) in the window of DEVICES and in no RAM of the map inside it (:ram, the flat
     memory: the VTCM between the DSPs' devices): one compare, and one a RAM inside"
    (multiple-value-bind (lo span) (bus-window devices)
      (let ((rams (remove-if-not (lambda (d) (and (bus-ram-p d) (< (second d) (+ lo span))
                                                   (> (+ (second d) (third d)) lo)))
                                 devices)))
        (if rams
            `(and ,(bus-in-range-form a lo span)
                  ,@(loop for r in rams collect `(not ,(bus-in-range-form a (second r) (third r)))))
            (bus-in-range-form a lo span)))))

  (defun bus-dispatch-form (devices a n otherwise write-p &optional v)
    "the decode of DEVICES for the N-bit access at A (a 32-bit variable): the window's compare, then
     each device's, its RFN (offset bytes) -> the value or (WRITE-P) WFN (offset bytes V); OTHERWISE
     outside them all and in the map's RAM"
    (let ((devs (remove-if #'bus-ram-p devices)))
      (flet ((access (base props)
               (let ((off `(wrap 32 (- ,a ,base))))
                 (if write-p
                     `(,(getf props :write) ,off ,(floor n 8) (wrap 64 ,v))
                     `(wrap ,n (,(getf props :read) ,off ,(floor n 8)))))))
        `(if ,(bus-window-form devices a)
             ,(if (rest devs)
                  `(cond ,@(loop for (nil base size . props) in devs
                                 collect `(,(bus-in-range-form a base size) ,(access base props)))
                         (t ,otherwise))
                  ;; one device: its range is the window
                  (access (second (first devs)) (cdddr (first devs))))
             ,otherwise))))

  (defun bus-access-form (m env prefix n a &optional (v nil write-p))
    "MEM's or (with V) SET-MEM's N-bit access at A through the bus PREFIX of memory M: the call of
     PREFIX-readN or PREFIX-writeN, or, when the machine declared PREFIX's map (DEFBUSMAP, known
     when the access expands), the map's window compared in place: the flat memory outside it with
     no call, the devices' decode inside it (whole when it has at most *BUS-INLINE-DECODE-MAX*
     devices, else the bus function's call); the map's RAM (:ram) is the flat memory"
    (let* ((aw (max 32 (getf m :addr-width)))
           (map (getf m :busmap))
           (devices (and map (eq (getf map :prefix) prefix) (getf map :devices))))
      (if (not devices)
          (if write-p
              `(,(bus-fn prefix "WRITE" n) (wrap ,aw ,a) (wrap ,n ,v))
              `(,(bus-fn prefix "READ" n) (wrap ,aw ,a)))
          (let* ((g (gensym "A")) (gv (gensym "V"))
                 (order (mem-order-key (getf m :order) env))
                 (flat (if write-p
                           `(progn ,(bus-flat-form (getf m :busflat) n g order gv) nil)
                           (bus-flat-form (getf m :busflat) n g order)))
                 (call (if write-p `(,(bus-fn prefix "WRITE" n) ,g ,gv) `(,(bus-fn prefix "READ" n) ,g))))
            (unless (= aw 32)
              (error "the bus ~S: a map (DEFBUSMAP) over a ~D-bit address" prefix aw))
            (when (and write-p (member n (getf (getf m :busflat) :lanes)))
              (error "the bus ~S: a map (DEFBUSMAP) under the ~D-bit writes' data lanes" prefix n))
            `(let ((,g (wrap 32 ,a)) ,@(when write-p `((,gv (wrap ,n ,v)))))
               ,(if (<= (count-if-not #'bus-ram-p devices) *bus-inline-decode-max*)
                    (bus-dispatch-form devices g n flat write-p gv)
                    `(if ,(bus-window-form devices g) ,call ,flat))))))))

(defmacro defmem (state &key (order :be) (addr-width 32) bus space slot instances write-hook write-filter host-map)
  "declare the memory of the ISA of state type STATE: its byte ORDER (a
   keyword or a model form), ADDR-WIDTH, and optionally a machine's BUS,
   or a secondary SPACE of 2^BITS bytes (global wide space, or per-state
   byte array SLOT, with optional per-instance count INSTANCES and
   WRITE-HOOK called on writes), and a machine's HOST-MAP (a macro: guest
   address -> 32-bit host offset) for a build whose host map is not :flat"
  (let* ((hook (when space
                 (or write-hook
                     (intern (format nil "~A-MEM-WROTE" (symbol-name state)) (symbol-package state)))))
         (atype (if (> addr-width 32) 'u64 'u32)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setf (gethash ',state *mems*)
               (list :order ',order :addr-width ,addr-width :bus ',bus :space ,space :slot ',slot
                     :instances ,instances :write-hook ',hook :write-filter ',write-filter
                     ;; a machine's DEFMEM-HOST-MAP may come first
                     :host-map (or ',host-map (getf (gethash ',state *mems*) :host-map))
                     ;; and a machine's DEFBUSMAP (src/core/bus.lisp)
                     :busmap (getf (gethash ',state *mems*) :busmap)
                     :busflat (getf (gethash ',state *mems*) :busflat))))
       ,@(when hook
           (if slot
               `((defun ,hook (cpu addr nbytes)
                   "the write hook of a space held in the state: NBYTES were written at ADDR -> true when
                    code was written over (recompiled code then leaves its block). Empty here; a
                    recompiler whose guest keeps code in the space redefines it"
                   (declare (type ,state cpu) (type ,atype addr) (type u32 nbytes) (ignore cpu addr nbytes))
                   (the boolean nil)))
               `((defun ,hook (addr nbytes)
                   "the write hook of the wide space, as the one of a space held in a state"
                   (declare (type ,atype addr) (type u32 nbytes) (ignore addr nbytes))
                   (the boolean nil)))))
       ',state)))

(defmacro ea (x &environment env)
  `(wrap ,(getf (env-mem env `(ea ,x)) :addr-width) ,x))

;;; ---- the host map: a guest address to an offset in the flat 4 GiB -------------------
;;;
;;; The flat memory's accesses (MEM-READ, MEM-WRITE, MEM-CAS) take a 32-bit
;;; offset. How a guest address becomes that offset is chosen at build time
;;; (the build model's :host-map, XSPE_HOST_MAP, cmake/switch.cmake) and is
;;; semantics: (host-ea a) expands in MEM, SET-MEM and CAS-MEM, so every
;;; tile that reads or writes memory computes it and every proof of a tile
;;; covers it (docs/design.md, "Guest addresses on a 32-bit host"):
;;;
;;;   :flat     the low 32 bits (every build before the i386 host; the PS3's
;;;             PPU, whose effective addresses are 32 bits, and every 32-bit
;;;             guest)
;;;   :r4o28    the generic map for a 64-bit guest with no translation of
;;;             its own on a 32-bit host, the user's {4:28}:
;;;               host = (guest >> 60) << 28 | (guest & #x0FFFFFFF)
;;;             16 regions of 256 MiB. Bits 59:28 are dropped: two addresses
;;;             that differ only there alias. A build with the switch
;;;             mem-alias-check (on in a Debug build) calls host-mem-alias for
;;;             such an address; a release build has no check and no cost.
;;;   (:xor K)  host = (guest XOR K) mod 2^32: relocation by one XOR, its own
;;;             inverse, no table; K a build-time constant
;;;
;;; A machine whose memory map is not the generic one gives its own: DEFMEM's
;;; :host-map NAME, a macro (NAME a) -> the 32-bit offset in core's
;;; vocabulary. It is used only in a build whose map is not :flat, so the
;;; machine's x86-64 builds are unchanged.

;; (defmem-host-map state name): the machine's own map for the memory of state type STATE (src/sys/<m>),
;; a macro NAME: (NAME a) -> the 32-bit offset; used in a build whose map is not :flat
(defmacro defmem-host-map (state name)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setf (getf (gethash ',state *mems*) :host-map) ',name)
     ',state))

(defhost host-mem-alias ((ea (unsigned-byte 64))) nil
  (error "guest address ~X: its bits 59:28 are dropped by the {4:28} host map (they alias)" ea))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun host-map-kind ()
    "the build's host map: :flat, :r4o28 or (:xor k)"
    (let ((v (getf (find-model 'build nil) :host-map :flat)))
      (cond ((member v '(:flat :r4o28)) v)
            ((and (consp v) (eq (car v) :xor) (integerp (second v))) v)
            (t (error "the build's :host-map ~S: :flat, :r4o28 or (:xor k)" v))))))

(defmacro host-ea-r4o28 (a)
  "the generic {4:28} map of a 64-bit guest address"
  `(logior (ash (ldb (byte 4 60) ,a) 28) (ldb (byte 28 0) ,a)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun host-ea-form (a env)
    "the offset form of MEM, SET-MEM and CAS-MEM: (ea A) as before in a :flat build, else (host-ea A)"
    (declare (ignore env))
    (if (eq (host-map-kind) :flat) `(ea ,a) `(host-ea ,a))))

(defmacro host-ea (a &environment env)
  "guest address A (wrapped to the ISA's address width) -> the 32-bit offset in the flat memory"
  (let* ((m (env-mem env '(host-ea))) (map (host-map-kind)) (aw (getf m :addr-width)))
    (cond ((eq map :flat) `(ea ,a))
          ((getf m :host-map) `(,(getf m :host-map) (wrap ,aw ,a)))
          ((consp map) `(ldb (byte 32 0) (logxor (wrap ,aw ,a) ,(second map))))
          ((<= aw 32) `(wrap 32 ,a))
          ((member :mem-alias-check (build-features))
           (let ((g (gensym "EA")))
             `(let ((,g (wrap ,aw ,a)))
                (unless (= (ldb (byte 32 28) ,g) 0) (host-mem-alias ,g))
                (host-ea-r4o28 ,g))))
          (t `(host-ea-r4o28 (wrap ,aw ,a))))))

(defmacro mem-order (&environment env)
  (mem-order-key (getf (env-mem env '(mem-order)) :order) env))

(defmacro mem (n a &environment env)
  (let* ((m (env-mem env `(mem ,n))) (bus (mem-bus m env)))
    (cond (bus (bus-access-form m env bus n a))
          ((and (getf m :space) (getf m :slot))
           `(smem-read ,(getf m :slot) ,(getf m :space) ,n (ldb (byte ,(getf m :space) 0) ,a)
                       ,(mem-order-key (getf m :order) env)))
          ((getf m :space)
           `(wmem-read ,n (ldb (byte ,(getf m :space) 0) ,a) ,(mem-order-key (getf m :order) env)))
          (t `(mem-read ,n ,(host-ea-form a env) ,(mem-order-key (getf m :order) env))))))

(defmacro set-mem (n a v &environment env)
  (let* ((m (env-mem env `(set-mem ,n))) (bus (mem-bus m env)))
    (cond (bus (bus-access-form m env bus n a v))
          ((and (getf m :space) (getf m :slot) (getf m :write-filter))
           (let* ((f (getf m :write-filter)) (bits (getf m :space)) (sh (getf f :page-shift))
                  (k (floor n 8)) (ad (gensym "A")) (pg (gensym "PAGES")))
             (unless (and (integerp sh) (< 0 sh bits) (<= (- bits sh) 6)
                          (getf f :pages) (getf f :written) (getf f :wanted))
               (error "DEFMEM ~S: :write-filter ~S needs :pages, :written, :wanted and a :page-shift that ~
                       makes at most 64 pages of the space's ~D bits" (isa-in-scope env '(set-mem)) f bits))
             ;; a page's bit as a 64-bit shift by a count masked to 6 bits, as the host's shift is
             `(let* ((,ad (ldb (byte ,bits 0) ,a))
                     (,pg ,(if (getf f :aligned)
                               `(wrap 64 (ash 1 (logand (ash ,ad ,(- sh)) 63)))
                               `(logior (wrap 64 (ash 1 (logand (ash ,ad ,(- sh)) 63)))
                                        (wrap 64 (ash 1 (logand (ash (ldb (byte ,bits 0) (+ ,ad ,(- k 1))) ,(- sh)) 63)))))))
                (set-reg ,(getf f :written) (logior (reg ,(getf f :written)) ,pg))
                (set-reg ,(getf f :wanted) (logand (reg ,(getf f :pages)) ,pg))
                (smem-write ,(getf m :slot) ,bits ,n ,ad ,v ,(mem-order-key (getf m :order) env)
                            ,(getf m :write-hook) ,(getf f :wanted)))))
          ((and (getf m :space) (getf m :slot))
           `(smem-write ,(getf m :slot) ,(getf m :space) ,n (ldb (byte ,(getf m :space) 0) ,a) ,v
                        ,(mem-order-key (getf m :order) env) ,(getf m :write-hook)))
          ((getf m :space)
           `(wmem-write ,n (ldb (byte ,(getf m :space) 0) ,a) ,v
                        ,(mem-order-key (getf m :order) env) ,(getf m :write-hook)))
          (t `(mem-write ,n ,(host-ea-form a env) ,v ,(mem-order-key (getf m :order) env))))))

;;; ---- compare-and-swap ------------------------------------------------------------
;;;
;;; (mem-cas n ea old new [order]), (wmem-cas n ea old new [order]): the
;;; n-bit word at EA (n one of 8 16 32 64), in byte order ORDER, is OLD:
;;; it becomes NEW -> 1; it is not -> 0, nothing written. One step that no
;;; other compare-and-swap or store of another host thread splits: the
;;; guest's exclusives and reservations in a build whose guest threads are
;;; host threads (XSPE_THREADS_HOST, src/core/sched/host.lisp, each ISA's CAS
;;; switch). (wmem-cas128 ea oldlo oldhi newlo newhi): the 16 bytes at EA,
;;; 16-aligned, the low doubleword first (A64's pair of doublewords).
;;; (cas-mem n a old new) and (cas-mem128 a oldlo oldhi newlo newhi) are
;;; the ISA's memory's, as MEM is (the 128-bit one the wide space's only).

(defhost host-mem-cas32 ((ea (unsigned-byte 32)) (old (unsigned-byte 32)) (new (unsigned-byte 32)))
    (unsigned-byte 8)
  (if (= (host-mem-read32 ea) old) (progn (host-mem-write32 ea new) 1) 0))
(defhost host-mem-cas64 ((ea (unsigned-byte 32)) (old (unsigned-byte 64)) (new (unsigned-byte 64)))
    (unsigned-byte 8)
  (if (= (host-mem-read64 ea) old) (progn (host-mem-write64 ea new) 1) 0))

(defhost host-wmem-cas8 ((ea (unsigned-byte 64)) (old (unsigned-byte 8)) (new (unsigned-byte 8)))
    (unsigned-byte 8)
  (if (= (host-wmem-read8 ea) old) (progn (host-wmem-write8 ea new) 1) 0))
(defhost host-wmem-cas16 ((ea (unsigned-byte 64)) (old (unsigned-byte 16)) (new (unsigned-byte 16)))
    (unsigned-byte 8)
  (if (= (host-wmem-read16 ea) old) (progn (host-wmem-write16 ea new) 1) 0))
(defhost host-wmem-cas32 ((ea (unsigned-byte 64)) (old (unsigned-byte 32)) (new (unsigned-byte 32)))
    (unsigned-byte 8)
  (if (= (host-wmem-read32 ea) old) (progn (host-wmem-write32 ea new) 1) 0))
(defhost host-wmem-cas64 ((ea (unsigned-byte 64)) (old (unsigned-byte 64)) (new (unsigned-byte 64)))
    (unsigned-byte 8)
  (if (= (host-wmem-read64 ea) old) (progn (host-wmem-write64 ea new) 1) 0))
(defhost host-wmem-cas128 ((ea (unsigned-byte 64)) (oldlo (unsigned-byte 64)) (oldhi (unsigned-byte 64))
                           (newlo (unsigned-byte 64)) (newhi (unsigned-byte 64)))
    (unsigned-byte 8)
  (if (and (= (host-wmem-read64 ea) oldlo) (= (host-wmem-read64 (ldb (byte 64 0) (+ ea 8))) oldhi))
      (progn (host-wmem-write64 ea newlo) (host-wmem-write64 (ldb (byte 64 0) (+ ea 8)) newhi) 1)
      0))

(defmacro mem-cas (n ea old new &optional (order :be) &environment env)
  (let ((swap (mem-swap-p n order env)))
    `(,(ecase n (32 'host-mem-cas32) (64 'host-mem-cas64))
      (ldb (byte 32 0) ,ea)
      ,(if swap `(bswap ,n (ldb (byte ,n 0) ,old)) `(ldb (byte ,n 0) ,old))
      ,(if swap `(bswap ,n (ldb (byte ,n 0) ,new)) `(ldb (byte ,n 0) ,new)))))

(defmacro wmem-cas (n ea old new &optional (order :le) &environment env)
  (let ((swap (wmem-swap-p n order env)))
    `(,(ecase n (8 'host-wmem-cas8) (16 'host-wmem-cas16) (32 'host-wmem-cas32) (64 'host-wmem-cas64))
      ,ea
      ,(if swap `(bswap ,n (ldb (byte ,n 0) ,old)) `(ldb (byte ,n 0) ,old))
      ,(if swap `(bswap ,n (ldb (byte ,n 0) ,new)) `(ldb (byte ,n 0) ,new)))))

(defmacro wmem-cas128 (ea oldlo oldhi newlo newhi)
  `(host-wmem-cas128 ,ea ,oldlo ,oldhi ,newlo ,newhi))

(defmacro cas-mem (n a old new &environment env)
  (let ((m (env-mem env `(cas-mem ,n))))
    (cond ((mem-bus m env) (error "CAS-MEM: no compare-and-swap through a machine's bus"))
          ((getf m :space)
           `(wmem-cas ,n (ldb (byte ,(getf m :space) 0) ,a) ,old ,new ,(mem-order-key (getf m :order) env)))
          (t `(mem-cas ,n ,(host-ea-form a env) ,old ,new ,(mem-order-key (getf m :order) env))))))

(defmacro cas-mem128 (a oldlo oldhi newlo newhi &environment env)
  (let ((m (env-mem env '(cas-mem128))))
    (unless (and (getf m :space) (eq (mem-order-key (getf m :order) env) *wmem-layout*))
      (error "CAS-MEM128: only in the wide space, in its order"))
    `(wmem-cas128 (ldb (byte ,(getf m :space) 0) ,a) ,oldlo ,oldhi ,newlo ,newhi)))

;;; ---- atomic read-modify-write ------------------------------------------------------
;;;
;;; (rmw-mem n a op v [:cmp c] [:atomic t]): the n-bit word at A (n one of
;;; 8 16 32 64, and 128 for :cas) becomes (rmw-op op n old v c), -> OLD, the
;;; word it held. OP, a constant: :add (the sum, wrapped), :and, :or, :xor,
;;; :smax, :smin (the words as n-bit signed), :umax, :umin, :swap (V), :cas
;;; (V when OLD is C, else nothing is written). With :atomic t (the
;;; default) it is one step that no compare-and-swap or atomic of another
;;; host thread splits: the ISA's atomics in a build whose guest threads are
;;; host threads (A64's LSE, LDADD .. LDUMIN, SWP, CAS, CASP: its a64-cas
;;; switch). With :atomic nil it is the plain read and write, which one
;;; guest thread at a time needs. One primitive, the operation an argument
;;; (docs/a64-from-sail.md); the atomic form only in the wide space, in its
;;; order, as CAS-MEM128 (a host atomic of a byte-swapped word adds wrong).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rmw-ops* '(:add :and :or :xor :smax :smin :umax :umin :swap :cas)
    "RMW-MEM's operations; an operation's code for the host is its position")
  (defun rmw-code (op)
    (or (position op *rmw-ops*) (error "RMW-MEM: no operation ~S (~{~S~^ ~})" op *rmw-ops*))))

;; the word an operation stores, from the OLD word, the operand V and (:cas) the compare value C
(defmacro rmw-op (op n old v &optional (c 0))
  (ecase op
    (:add `(wrap ,n (+ ,old ,v)))
    (:and `(logand ,old ,v))
    (:or `(logior ,old ,v))
    (:xor `(logxor ,old ,v))
    (:smax `(if (> (sext ,n ,old) (sext ,n ,v)) ,old ,v))
    (:smin `(if (< (sext ,n ,old) (sext ,n ,v)) ,old ,v))
    (:umax `(if (> ,old ,v) ,old ,v))
    (:umin `(if (< ,old ,v) ,old ,v))
    (:swap v)
    (:cas `(if (= ,old ,c) ,v ,old))))

;; the same, OP a code of *RMW-OPS* at run time: the host functions' references
(defmacro rmw-op-code (code n old v c)
  `(case ,code
     ,@(loop for op in *rmw-ops* for i from 0 collect `(,i (rmw-op ,op ,n ,old ,v ,c)))
     (t ,old)))

(defhost host-wmem-rmw8 ((ea (unsigned-byte 64)) (op (unsigned-byte 8)) (v (unsigned-byte 8))
                         (c (unsigned-byte 8)))
    (unsigned-byte 8)
  (let ((old (host-wmem-read8 ea)))
    (host-wmem-write8 ea (rmw-op-code op 8 old v c))
    old))
(defhost host-wmem-rmw16 ((ea (unsigned-byte 64)) (op (unsigned-byte 8)) (v (unsigned-byte 16))
                          (c (unsigned-byte 16)))
    (unsigned-byte 16)
  (let ((old (host-wmem-read16 ea)))
    (host-wmem-write16 ea (rmw-op-code op 16 old v c))
    old))
(defhost host-wmem-rmw32 ((ea (unsigned-byte 64)) (op (unsigned-byte 8)) (v (unsigned-byte 32))
                          (c (unsigned-byte 32)))
    (unsigned-byte 32)
  (let ((old (host-wmem-read32 ea)))
    (host-wmem-write32 ea (rmw-op-code op 32 old v c))
    old))
(defhost host-wmem-rmw64 ((ea (unsigned-byte 64)) (op (unsigned-byte 8)) (v (unsigned-byte 64))
                          (c (unsigned-byte 64)))
    (unsigned-byte 64)
  (let ((old (host-wmem-read64 ea)))
    (host-wmem-write64 ea (rmw-op-code op 64 old v c))
    old))
;; the 16 bytes at EA, 16-aligned, the low doubleword first: a compare-and-swap only (A64's pair of doublewords)
(defhost host-wmem-cmpxchg128 ((ea (unsigned-byte 64)) (v (unsigned-byte 128)) (c (unsigned-byte 128)))
    (unsigned-byte 128)
  (let ((old (host-wmem-read128 ea)))
    (when (= old c) (host-wmem-write128 ea v))
    old))

(defmacro rmw-mem (n a op v &key (cmp 0) (atomic t) &environment env)
  (let ((m (env-mem env `(rmw-mem ,n))))
    (unless (or (eq op :cas) (/= n 128))
      (error "RMW-MEM: a 128-bit word has only :cas, not ~S" op))
    (rmw-code op)
    (cond ((not atomic)
           (let ((ad (gensym "A")) (old (gensym "OLD")) (val (gensym "V")))
             `(let* ((,ad ,a) (,val (ldb (byte ,n 0) ,v)) (,old (mem ,n ,ad)))
                ,(if (eq op :cas)
                     `(when (= ,old (ldb (byte ,n 0) ,cmp)) (set-mem ,n ,ad ,val))
                     `(set-mem ,n ,ad (rmw-op ,op ,n ,old ,val)))
                ,old)))
          ((or (mem-bus m env) (not (getf m :space)) (getf m :slot)
               (not (eq (mem-order-key (getf m :order) env) *wmem-layout*)))
           (error "RMW-MEM: an atomic only in the wide space, in its order, with no slot"))
          (t
           ;; the space's write hook after the atomic, as WMEM-WRITE calls it after a store
           (let* ((ad (gensym "A")) (old (gensym "OLD")) (hook (getf m :write-hook))
                  (call (if (= n 128)
                            `(host-wmem-cmpxchg128 ,ad (ldb (byte 128 0) ,v) (ldb (byte 128 0) ,cmp))
                            `(,(ecase n (8 'host-wmem-rmw8) (16 'host-wmem-rmw16) (32 'host-wmem-rmw32)
                                        (64 'host-wmem-rmw64))
                              ,ad ,(rmw-code op) (ldb (byte ,n 0) ,v) (ldb (byte ,n 0) ,cmp)))))
             (if hook
                 `(let* ((,ad (ldb (byte ,(getf m :space) 0) ,a)) (,old ,call))
                    (,hook ,ad ,(floor n 8))
                    ,old)
                 `(let ((,ad (ldb (byte ,(getf m :space) 0) ,a))) ,call)))))))

;;; ---- the lock of a 128-byte line ---------------------------------------------------
;;;
;;; (line-locked ea body...): BODY with the stripe of the 128-byte line that
;;; holds EA (either space) taken, -> BODY's value. In a build whose guest
;;; threads are host threads, each reservation store takes its line's
;;; stripe: the SPU's putllc (compare and copy of the 128 bytes, more than a
;;; host compare-and-swap does), its getllar and putlluc, and the PPU's and
;;; A64's store-exclusives (their compare-and-swap inside). So they are
;;; atomic with each other. A plain store of another thread takes no stripe:
;;; it can still fall between a putllc's compare and its copy, and is lost
;;; when the putllc changes the same byte (it copies only the bytes its SPU
;;; changed; the limit of this lock, which a value-based monitor has too).
;;; One thread has no other to wait for: the references take nothing.

(defhost host-line-lock ((ea (unsigned-byte 64))) nil
  nil)
(defhost host-line-unlock ((ea (unsigned-byte 64))) nil
  nil)

(defmacro line-locked (ea &body body)
  (let ((a (gensym "EA")) (r (gensym "R")))
    `(let ((,a ,ea))
       (host-line-lock ,a)
       (let ((,r (progn ,@body)))
         (host-line-unlock ,a)
         ,r))))

;; A successful reservation store calls this hook inside the stripe.
;; The machine can record the loss before another load takes the line.
;; It must not take the scheduler lock here. LINE-STORED wakes sleepers
;; only after the stripe is free.
(declaim (notinline line-committed))
(defun line-committed (ea)
  (declare (type (unsigned-byte 64) ea) (ignorable ea))
  nil)

(defmacro line-cas (ea form)
  (let ((a (gensym "EA")) (ok (gensym "OK")))
    `(let ((,a ,ea))
       (line-locked ,a
         (let ((,ok ,form))
           (when (= ,ok 1) (line-committed ,a))
           ,ok)))))

;; (line-stored ea): a reservation store has changed the 128-byte line that
;; holds EA, and its stripe is let go. The stores that take a stripe call it
;; in a build whose guest threads are host threads; a system where something
;; sleeps until a line changes (the PS3's SPUs waiting for a lost
;; reservation, src/sys/ps3/lv2/spu.lisp) defines it again to wake the
;; sleeper at the store. A plain store calls nothing.
(declaim (notinline line-stored))
(defun line-stored (ea)
  (declare (type (unsigned-byte 64) ea) (ignorable ea))
  nil)

;; a 64-bit hash of BYTES of guest memory at EA: what a cache of data
;; derived from guest memory (textures) compares to see a change
(defhost host-mem-hash ((ea (unsigned-byte 32)) (bytes (unsigned-byte 32))) (unsigned-byte 64)
  ;; eight bytes a step, so a native one reads a word where it can: each group of eight (the first
  ;; byte lowest) is mixed in by a multiply and a fold; the bytes past the last group, FNV-1a
  (let ((h #xCBF29CE484222325) (i 0))
    (loop while (<= (+ i 8) bytes)
          do (let ((w 0))
               (dotimes (k 8)
                 (setq w (logior w (ash (host-mem-read8 (ldb (byte 32 0) (+ ea i k))) (* 8 k)))))
               (setq h (ldb (byte 64 0) (* (logxor h w) #x9E3779B97F4A7C15)))
               (setq h (logxor h (ash h -32)) i (+ i 8))))
    (loop while (< i bytes)
          do (setq h (ldb (byte 64 0) (* (logxor h (host-mem-read8 (ldb (byte 32 0) (+ ea i)))) #x100000001B3))
                   i (+ i 1)))
    h))
;; BYTES of guest memory at EA become zero: what a machine's power on (or a
;; clear) gives. The host chooses how: a write of zeros, or pages that it
;; gives back and that come again as zeros when they are next touched (the
;; DOS loader). The reference zeroes a whole page's vector in place, so a
;; page that an alias shows (HOST-FMEM-ALIAS) stays shared.
(defhost host-mem-zero ((ea (unsigned-byte 32)) (bytes (unsigned-byte 32))) nil
  (let ((i 0))
    (loop while (< i bytes)
          do (let ((a (ldb (byte 32 0) (+ ea i))))
               (if (and (= (logand a 4095) 0) (<= (+ i 4096) bytes))
                   (let ((p (gethash (ash a -12) *guest-memory*)))
                     (when p (dotimes (k 4096) (setf (aref p k) 0)))
                     (setq i (+ i 4096)))
                   (progn (host-mem-write8 a 0) (setq i (+ i 1))))))
    nil))

;; the reads of memory store nothing (a loop that only reads can have a paged function's scope, DEFINE-PAGED)
(storeless-hosts host-mem-read8 host-mem-read16 host-mem-read32 host-mem-read64 host-mem-read128
                 host-wmem-read8 host-wmem-read16 host-wmem-read32 host-wmem-read64 host-wmem-read128)

;;; ---- the code a recompiler read: lines of a memory, and the writes into them -----------------------------------
;;; A machine whose programs write code as data (docs/relaxations.md, "Code is read and execute only": not relaxed
;;; there) declares the memory its recompiled blocks read code from, once, in its own package:
;;;
;;;   (define-code-watch :base 0 :bytes #x200000 :views (0 #x80000000 #xA0000000))
;;;
;;; BASE and BYTES: the memory's physical range; LINE-SHIFT: its lines (256 bytes by default); QUEUE: how many
;;; written lines are kept before every block is dropped; VIEWS: the virtual windows through which the CPU fetches
;;; that memory one to one (an address of a view is the view OR the physical address), which the platform's memory
;;; map gives. It makes, in that package:
;;;
;;;   *code-lines*        1 for each line a block holds code of
;;;   *code-dirty* *code-ndirty* *code-overflow*
;;;                       the marked lines written since the recompiler looked; 1 when more than QUEUE were
;;;   (code-mark p)       the line of physical P holds a block's code (the recompiler's fetch)
;;;   (code-line-check p) physical P was written: a marked line there unmarked and queued
;;;   (code-range-check p n)
;;;                       the N bytes from physical P were written
;;;
;;; and records the declaration (*code-watches*), from which src/rec's DEFINE-REC-CODE-CHECK makes the drop of the
;;; blocks that may hold a written line under every view. A build whose CPU runs in its interpreter only calls
;;; none of it (the machine's CODE-WRITE is a BUILD-CASE).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *code-watches* nil "((package-name . (:base :bytes :line-shift :queue :views)) ...): DEFINE-CODE-WATCH's"))

(defmacro define-code-watch (&key (base 0) bytes (line-shift 8) (queue 64) views)
  "the memory a recompiler reads code from, in this package (above)"
  (unless (and (integerp base) (integerp bytes) (> bytes 0) (= 0 (mod base (ash 1 line-shift)))
               (= 0 (mod bytes (ash 1 line-shift))) views)
    (error "define-code-watch: :base ~S and :bytes ~S must be whole lines of ~D bytes, with :views ~S"
           base bytes (ash 1 line-shift) views))
  (flet ((s (n) (intern n *package*)))
    (let ((lines (ash bytes (- line-shift)))
          (end (+ base bytes))
          (lines* (s "*CODE-LINES*")) (dirty (s "*CODE-DIRTY*")) (ndirty (s "*CODE-NDIRTY*"))
          (over (s "*CODE-OVERFLOW*")) (check (s "CODE-LINE-CHECK")))
      (setq *code-watches* (acons (package-name *package*)
                                  (list :base base :bytes bytes :line-shift line-shift :queue queue :views views)
                                  *code-watches*))
      `(progn
         (declaim (type (simple-array (unsigned-byte 8) (,lines)) ,lines*)
                  (type (simple-array (unsigned-byte 32) (,queue)) ,dirty)
                  (type (unsigned-byte 8) ,ndirty ,over))
         (defparameter ,lines* (make-array ,lines :element-type '(unsigned-byte 8) :initial-element 0)
           "1 for each line of the code memory a recompiled block holds code of")
         (defparameter ,dirty (make-array ,queue :element-type '(unsigned-byte 32) :initial-element 0)
           "the marked lines written since the recompiler last looked")
         (defparameter ,ndirty 0)
         (defparameter ,over 0 "1: more lines were written than the queue holds")
         (defun ,(s "CODE-MARK") (p)
           "the line of physical P (in the code memory) holds a block's code"
           (declare (type (unsigned-byte 64) p))
           (setf (aref ,lines* (ash (- p ,base) ,(- line-shift))) 1)
           nil)
         (defun ,check (p)
           "physical P was written: a marked line of the code memory there is unmarked and queued"
           (declare (type (unsigned-byte 64) p))
           (when (and ,@(unless (= base 0) `((>= p ,base))) (< p ,end))
             (let ((ln (ash (- p ,base) ,(- line-shift))))
               (when (/= (aref ,lines* ln) 0)
                 (setf (aref ,lines* ln) 0)
                 (if (< ,ndirty ,queue)
                     (progn (setf (aref ,dirty ,ndirty) ln)
                            (setq ,ndirty (+ ,ndirty 1)))
                     (setq ,over 1)))))
           nil)
         (defun ,(s "CODE-RANGE-CHECK") (p n)
           "the N bytes from physical P were written (CODE-LINE-CHECK for each line they touch)"
           (declare (type (unsigned-byte 64) p n))
           (when (and (> n 0) (< p ,end) (> (+ p n) ,base))
             (let ((last (min (+ p n -1) ,(- end 1))))
               (loop for a of-type (unsigned-byte 64) from (logandc2 (max p ,base) ,(1- (ash 1 line-shift))) to last
                     by ,(ash 1 line-shift)
                     do (,check a))))
           nil)))))

;;; ---- guest address maps and RAM windows ----------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *guest-address-maps* nil
    "((isa function address-arg size-arg ranges when windows) ...): DEFINE-GUEST-ADDRESS-MAP's declarations")

  (defmacro define-guest-address-map (isa function &key (address 1) size ranges (when t) windows)
    "declare that a call (FUNCTION cpu ...) of ISA's, its argument ADDRESS (0 the CPU) a virtual address
     VA and its argument SIZE the access's bytes (a constant at each call), is in each of RANGES ((low
     high physical) ...: LOW <= VA <= HIGH) the expression PHYSICAL of VA (the symbol VA), with no effect,
     where VA is a multiple of the size and WHEN holds: a test of the state in the description's terms,
     part of the guard. WINDOWS, when given, declares RAM window descriptors ((:name :ram ...) ...) for bus
     readers, fast paths, and in-window miters."
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *guest-address-maps*
             (cons (list ',isa ',function ,address ,size ',ranges ',when ',windows)
                   (remove-if (lambda (m) (and (eq (first m) ',isa) (eq (second m) ',function)))
                              *guest-address-maps*)))
       ',function))

  (defun guest-address-maps (isa)
    "ISA's declared address maps"
    (remove-if-not (lambda (m) (eq (first m) isa)) *guest-address-maps*))

  (defun normalize-address-window (w map-ranges map-when)
    "normalize one RAM window descriptor W against its map's RANGES and WHEN"
    (let* ((out (copy-list w))
           (has-spec (some (lambda (k) (getf out k))
                           '(:below :clear :mask :in :range :ranges :window :lo :steps)))
           (order (or (getf out :order) (if (getf out :bswap) :be :le))))
      (unless (getf out :name) (setf (getf out :name) :ram))
      (setf (getf out :order) order)
      (unless (member :align out) (setf (getf out :align) t))
      (unless (getf out :sizes) (setf (getf out :sizes) '(8 16 32)))
      (unless (member :when out) (setf (getf out :when) map-when))
      (when (and (not has-spec) map-ranges) (setf (getf out :ranges) map-ranges))
      (when (and (getf out :lo) (not (getf out :ranges)) (not (getf out :range)) (not (getf out :in)))
        (let* ((lo (getf out :lo))
               (hi (or (getf out :hi) (+ lo (getf out :size) -1)))
               (phys (or (getf out :phys) 'va)))
          (setf (getf out :ranges) (list (list lo hi phys)))))
      out))

  (defun address-map-windows (isa &optional function)
    "the normalized RAM window descriptors declared on DEFINE-GUEST-ADDRESS-MAP for ISA (and FUNCTION when given)"
    (loop for m in (guest-address-maps isa)
          when (or (null function) (eq (second m) function))
            append (loop for w in (seventh m)
                         collect (normalize-address-window w (fifth m) (sixth m)))))

  (defun address-window-va32 (va bits)
    (if (> bits 32) `(wrap 32 ,va) va))

  (defun address-window-guard (window va &key bytes (bits 32) (align-p t) (include-when t) cpu)
    "guard predicate (in VA, a guest address form) for the in-window fast arm of WINDOW: checks :sext32,
     :window / :below / :clear / :in / :range / :ranges, optional BYTES alignment and :when"
    (let* ((va32 (address-window-va32 va bits))
           (clauses nil)
           (win (getf window :window))
           (below (getf window :below))
           (clear (getf window :clear))
           (mask (getf window :mask))
           (in (getf window :in))
           (range (getf window :range))
           (ranges (getf window :ranges))
           (when-g (getf window :when t)))
      (when below (push `(< ,va32 ,below) clauses))
      (when clear (push `(= (logand ,va32 ,clear) 0) clauses))
      (when in
        (let ((masked (if mask `(logand ,va32 ,mask) va32)))
          (push `(and (<= ,(first in) ,masked) (< ,masked ,(second in))) clauses)))
      (when range
        (push `(< (wrap 32 (- (logand ,va32 ,(first range)) ,(second range))) ,(third range)) clauses))
      (when ranges
        (push (if (null (cdr ranges))
                  `(and (<= ,(first (first ranges)) ,va) (<= ,va ,(second (first ranges))))
                  `(or ,@(loop for (lo hi) in ranges collect `(and (<= ,lo ,va) (<= ,va ,hi)))))
              clauses))
      (let ((main (nreverse clauses)))
        (when win
          (let ((wg `(and (<= ,(first win) ,va32) (< ,va32 ,(+ (first win) (second win))))))
            (setq main (list (if main
                                 `(or ,wg ,(if (cdr main) `(and ,@main) (car main)))
                                 wg)))))
        (when (and (getf window :sext32) (> bits 32))
          (push `(= ,va (wrap 64 (sext 32 ,va))) main))
        (when (and align-p (getf window :align t) (integerp bytes) (> bytes 1))
          (setq main (append main (list `(= (logand ,va ,(1- bytes)) 0)))))
        (when (and include-when (not (eq when-g t)))
          (push (if cpu (subst-named-sym when-g "CPU" cpu) when-g) main))
        (cond ((null main) t)
              ((null (cdr main)) (car main))
              (t `(and ,@main))))))

  (defun address-window-phys (window va &optional (bits 32))
    "physical memory offset expression (in VA) of an in-window access in WINDOW"
    (let* ((va32 (address-window-va32 va bits))
           (win (getf window :window))
           (phys (getf window :phys))
           (range (getf window :range))
           (mask (getf window :mask))
           (ranges (getf window :ranges))
           (main (cond (phys (subst-named-sym phys "VA" va))
                       (range `(wrap 32 (- (logand ,va32 ,(first range)) ,(second range))))
                       (mask `(logand ,va32 ,mask))
                       (ranges
                        (let ((x 0))
                          (dolist (r (reverse ranges) x)
                            (let ((p (subst-named-sym (third r) "VA" va)))
                              (setq x (if (eq x 0)
                                          p
                                          `(if (and (<= ,(first r) ,va) (<= ,va ,(second r))) ,p ,x)))))))
                       (t va32))))
      (if win
          `(if (and (<= ,(first win) ,va32) (< ,va32 ,(+ (first win) (second win)))) ,va32 ,main)
          main)))

  (defun address-window-read-expr (window n va &optional (bits 32))
    "canonical guest memory read expression of N bits in WINDOW at address VA"
    `(mem-read ,n ,(address-window-phys window va bits) ,(getf window :order)))

  (defun address-window-host-read-expr (window n step-phys)
    "host little-endian memory read expression (with byte-swap when :be and N > 8) at STEP-PHYS"
    (if (and (eq (getf window :order) :be) (> n 8))
        `(wrap ,n (bswap ,n (mem-read ,n ,step-phys :le)))
        `(mem-read ,n ,step-phys :le)))

  (defun address-window-steps (window)
    "ordered recompiler step list derived from normalized address WINDOW"
    (or (getf window :steps)
        (let ((steps nil)
              (ranges (getf window :ranges)))
          (when (getf window :sext32) (push :sext32 steps))
          (when (getf window :window) (push (cons :window (getf window :window)) steps))
          (when (getf window :below) (push (list :below (getf window :below)) steps))
          (when (getf window :clear) (push (list :clear (getf window :clear)) steps))
          (when (getf window :align t) (push :align steps))
          (when (getf window :range) (push (cons :range (getf window :range)) steps))
          (when (getf window :mask) (push (list :mask (getf window :mask)) steps))
          (when (getf window :in) (push (cons :in (getf window :in)) steps))
          (when (and ranges (not (or (getf window :range) (getf window :mask) (getf window :in)
                                     (getf window :below) (getf window :clear))))
            (when (cdr ranges)
              (error "address-window-steps: multiple :ranges (~S) need explicit :range/:mask/:steps" ranges))
            (destructuring-bind (lo hi phys) (first ranges)
              (let ((size (+ 1 (- hi lo))))
                (cond ((and (consp phys) (eq (car phys) '-) (= (length phys) 3)
                            (symbolp (second phys)) (string= (symbol-name (second phys)) "VA")
                            (eql (third phys) lo))
                       (push `(:range #xFFFFFFFF ,lo ,size) steps))
                      (t
                       (push `(:mask #xFFFFFFFF) steps)
                       (push `(:in ,lo ,(+ hi 1)) steps))))))
          (when (eq (getf window :order) :be) (push :bswap steps))
          (nreverse steps))))

  (defun address-window-step-phys (window va &optional (bits 32))
    "physical offset expression computed by the ordered steps of WINDOW"
    (let* ((va32 (address-window-va32 va bits))
           (cur va32))
      (dolist (st (address-window-steps window) cur)
        (cond ((and (consp st) (eq (car st) :window)) nil)
              ((and (consp st) (eq (car st) :range))
               (setq cur `(wrap 32 (- (logand ,va32 ,(second st)) ,(third st)))))
              ((and (consp st) (eq (car st) :mask))
               (setq cur `(logand ,va32 ,(second st))))))
      (let ((win (find-if (lambda (st) (and (consp st) (eq (car st) :window))) (address-window-steps window))))
        (if win
            `(if (< (wrap 32 (- ,va32 ,(second win))) ,(third win)) ,va32 ,cur)
            cur))))

  (defun address-window-miter-pairs (window n va &key (bits 32) traps high)
    "((guest-expr . host-expr) ...) to prove equal on the in-window fast arm of WINDOW for an N-bit read at VA"
    (let* ((phys (address-window-phys window va bits))
           (step-phys (address-window-step-phys window va bits))
           (g-read (address-window-read-expr window n va bits))
           (h-read (address-window-host-read-expr window n step-phys)))
      (append (list (cons phys step-phys))
              (loop for tr in traps collect (cons `(b2i ,tr) 0))
              (list (cons g-read h-read))
              (when high
                (list (cons `(wrap 64 (ash ,g-read -64)) `(wrap 64 (ash ,h-read -64))))))))

  (defun guest-accesses (x)
    "the (mem-read/write ...), (wmem-read/write ...) and (smem-read/write ...) forms in X"
    (cond ((atom x) nil)
          ((and (member (car x) '(mem-read mem-write wmem-read wmem-write smem-read smem-write))
                (consp (cdr x)) (consp (cddr x)))
           (list x))
          (t (append (guest-accesses (car x)) (guest-accesses (cdr x)))))))
