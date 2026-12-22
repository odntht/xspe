;;;; link.lisp - the store of WebAssembly instances: modules instantiated, their imports resolved by name, rolled back on a failure.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The store ([WASM3] 4.2.3) as arrays, an index 0 none: its functions, tables, memories and globals, each
;;;; owned by the instance that defined it. An instance ([WASM3] 4.2.6) keeps four index spaces, one a kind, as
;;;; runs of *WL-SPACE*: its function index I is the store function (aref *wl-space* (+ base I)), the base its
;;;; own, so every immediate of its code resolves as base + index. The imports come first in each space, then the
;;;; module's own definitions ([WASM3] 2.5.1).
;;;;
;;;; A module is read with the module reader (src/lib/wasmmod.lisp), in guest memory, its index beside it.
;;;; WASM-INSTANTIATE resolves each import by its module name, registered beforehand (WASM-REGISTER: a name, and
;;;; the instance it stands for), and its field name, among that instance's exports, then matches its kind and
;;;; its type ([WASM3] 4.5.4: a function's type the same; a table's reference type the same and its limits
;;;; within the import's; a memory's limits the same way and its sharing the same; a global's value type and
;;;; mutability the same). It then allocates the module's own functions, tables, memories and globals (a global
;;;; its initializer's value: a constant, global.get of a global before it, ref.null, ref.func). A failure there
;;;; takes back everything the instantiation allocated (the instances, the store's arrays, the index spaces, the
;;;; tables' elements and the memories' region return to their sizes before it) and says why in *WL-WHY* and
;;;; *WL-ARG*.
;;;;
;;;; A memory's bytes are a run of guest memory in the memories' region (*WL-MEM-REGION* .. *WL-MEM-REGION-END*,
;;;; by default #x20000000 up to the staging area, src/lib/util.lisp's STAGE-BASE),
;;;; its room reserved whole when it is allocated: its maximum, or *WL-MEM-CAP* pages when it has none or a larger
;;;; one, so WASM-MEM-GROW grows it in place up to that room (#2223). A table's elements (store functions, 0 null)
;;;; are a run of *WL-ELEMS*, its room the same way (*WL-TABLE-CAP*). Guest memory starts zero, and the bytes past
;;;; the highest ever given a memory (*WL-MEM-HIGH*) are still zero: only those below it are zeroed again in bulk
;;;; (HOST-MEM-ZERO), so a new memory or a grown one costs nothing to clear on a fresh region and clears fast when
;;;; reused.
;;;;
;;;; Then the module is initialized ([WASM3] 4.5.4): its active element segments in their order write their
;;;; tables, then its active data segments write their memories. A segment past its table's or memory's size
;;;; traps: the instantiation fails (*WL-WHY* +WL-ELEM-BOUNDS+ or +WL-DATA-BOUNDS+, the segment in *WL-ARG*) but
;;;; nothing is taken back, as the specification has it: the instance's items stay in the store, and what the
;;;; segments before wrote stays written, in its own tables and memories and in those it imported.
;;;;
;;;; Each segment is kept in the store too, an instance's in its order (*WL-I-EX*, *WL-I-DX*): a passive one with
;;;; its references (evaluated at instantiation) or its bytes (in the module), for table.init and memory.init
;;;; (run.lisp); an active or declarative one dropped (count 0), as instantiation leaves it.
;;;;
;;;; Not done here yet (#2032): a validator before instantiation.

(in-package :sys.wasm)

;;; the store's room
(defconstant +wl-instances+ 64)
(defconstant +wl-funcs+ 4096)
(defconstant +wl-tables+ 256)
(defconstant +wl-mems+ 256)
(defconstant +wl-globals+ 1024)
(defconstant +wl-spaces+ 8192)
(defconstant +wl-names+ 64)

;;; why an instantiation failed (*WL-ARG* says which)
(defconstant +wl-ok+ 0)
(defconstant +wl-format+ 1)       ; the module reader's failure: its FMT-E code, as 32 bits
(defconstant +wl-no-module+ 2)    ; no instance registered under an import's module name: the import's index
(defconstant +wl-no-export+ 3)    ; the instance exports no such field: the import's index
(defconstant +wl-kind+ 4)         ; the export is of another kind: the import's index
(defconstant +wl-type+ 5)         ; its type does not match the import's: the import's index
(defconstant +wl-full+ 6)         ; the store is full: 1 instances, 2 functions, 3 tables, 4 memories, 5 globals,
                                  ; 6 index spaces, 7 names, 8 the tables' elements, 9 the memories' region,
                                  ; 10 the element segments, 11 the data segments
(defconstant +wl-table-room+ 7)   ; a table's minimum past its room (*WL-TABLE-CAP*): the module's table
(defconstant +wl-mem-room+ 8)     ; a memory's minimum past its room (*WL-MEM-CAP*): the module's memory
(defconstant +wl-elem-bounds+ 9)  ; an active element segment past its table's size: the segment (nothing taken back)
(defconstant +wl-data-bounds+ 10) ; an active data segment past its memory's size: the segment (nothing taken back)
(defconstant +wl-elems+ 65536)    ; the tables' elements, every table's
(defconstant +wl-segs+ 4096)      ; the element segments and the data segments, each, every instance's
(defconstant +wl-seg-refs+ 65536) ; the passive element segments' references
(defconstant +wl-page+ 65536)

(declaim (type u32 *wl-why* *wl-arg* *wl-ninst* *wl-nfunc* *wl-ntable* *wl-nmem* *wl-nglobal* *wl-nspace* *wl-nnames*))
(defparameter *wl-why* 0)
(defparameter *wl-arg* 0)
(defparameter *wl-ninst* 0 "the instances: 1 .. *WL-NINST*")
(defparameter *wl-nfunc* 0 "the store's functions: 1 .. *WL-NFUNC*")
(defparameter *wl-ntable* 0)
(defparameter *wl-nmem* 0)
(defparameter *wl-nglobal* 0)
(defparameter *wl-nspace* 0 "the words of *WL-SPACE* the instances use")
(defparameter *wl-nnames* 0)

;;; the memories' region and the rooms (settings a host may change before instantiating)
(declaim (type u32 *wl-mem-cap* *wl-table-cap* *wl-elem-next*)
         (type u64 *wl-mem-region* *wl-mem-region-end* *wl-mem-next* *wl-mem-high*))
(defparameter *wl-mem-cap* 1024 "the pages a memory may reach (its room) when it has no maximum or a larger one")
(defparameter *wl-table-cap* 4096 "the elements a table may reach the same way")
(defparameter *wl-mem-region* #x20000000 "the guest memory the memories' bytes are in: its first byte")
(defparameter *wl-mem-region-end* (min #x80000000 stage-base) "and its end, below the staging area (src/lib/util.lisp)")
(defparameter *wl-mem-next* #x20000000 "the region's first byte no memory has")
(defparameter *wl-mem-high* #x20000000 "the region's bytes from here on were never a memory's: still zero")
(defparameter *wl-elem-next* 0 "the first of *WL-ELEMS* no table has")
(declaim (type u32 *wl-nes* *wl-nds* *wl-es-next*))
(defparameter *wl-nes* 0 "the element segments: 1 .. *WL-NES*")
(defparameter *wl-nds* 0 "the data segments: 1 .. *WL-NDS*")
(defparameter *wl-es-next* 0 "the first of *WL-ES-REFS* no segment has")

(defmacro define-wl-arrays (&rest specs)
  `(progn
     ,@(loop for (name room type) in specs
             collect `(declaim (type (simple-array ,type (,room)) ,name))
             collect `(defvar ,name (make-array ,room :element-type ',type :initial-element 0)))))

(define-wl-arrays
  ;; an instance: its module and index in guest memory, and its four index spaces (base, count)
  (*wl-i-mod* 65 u32) (*wl-i-ix* 65 u32)
  (*wl-i-fx* 65 u32) (*wl-i-nf* 65 u32) (*wl-i-tx* 65 u32) (*wl-i-nt* 65 u32)
  (*wl-i-mx* 65 u32) (*wl-i-nm* 65 u32) (*wl-i-gx* 65 u32) (*wl-i-ng* 65 u32)
  ;; a function: the instance that defined it, its type index and its code's index there
  (*wl-f-inst* 4097 u32) (*wl-f-type* 4097 u32) (*wl-f-code* 4097 u32)
  ;; a table: its reference type and limits, its elements in *WL-ELEMS* (base, size, room); a memory: its limits
  ;; and their flags, its bytes in the region (base), its pages and its room in pages
  (*wl-t-type* 257 u32) (*wl-t-min* 257 u32) (*wl-t-max* 257 u32)
  (*wl-t-base* 257 u32) (*wl-t-size* 257 u32) (*wl-t-room* 257 u32)
  (*wl-m-min* 257 u32) (*wl-m-max* 257 u32) (*wl-m-flags* 257 u32)
  (*wl-m-base* 257 u64) (*wl-m-pages* 257 u32) (*wl-m-room* 257 u32)
  ;; the tables' elements: store functions, 0 null
  (*wl-elems* 65536 u32)
  ;; an instance's element and data segments (base - 1 in the store's, count); an element segment: its
  ;; references in *WL-ES-REFS* (base, count: 0 once dropped); a data segment: its bytes (guest address, count)
  (*wl-i-ex* 65 u32) (*wl-i-ne* 65 u32) (*wl-i-dx* 65 u32) (*wl-i-nd* 65 u32)
  (*wl-es-base* 4097 u32) (*wl-es-len* 4097 u32) (*wl-ds-addr* 4097 u32) (*wl-ds-len* 4097 u32)
  (*wl-es-refs* 65536 u32)
  ;; a global: its value type, its mutability, its value's bits
  (*wl-g-type* 1025 u32) (*wl-g-mut* 1025 u32) (*wl-g-val* 1025 u64)
  ;; the index spaces: store addresses
  (*wl-space* 8192 u32)
  ;; the registry: a name's bytes in guest memory, the instance it stands for
  (*wl-n-addr* 64 u32) (*wl-n-len* 64 u32) (*wl-n-inst* 64 u32)
  ;; an instantiation's imports of each kind so far
  (*wl-cursor* 4 u32))

(defun wasm-store-reset ()
  "an empty store and registry (the region's bytes once a memory's stay below *WL-MEM-HIGH*, zeroed when given
   again)"
  (setq *wl-why* +wl-ok+ *wl-arg* 0 *wl-ninst* 0 *wl-nfunc* 0 *wl-ntable* 0 *wl-nmem* 0 *wl-nglobal* 0
        *wl-nspace* 0 *wl-nnames* 0 *wl-mem-next* *wl-mem-region* *wl-elem-next* 0 *wl-nes* 0 *wl-nds* 0
        *wl-es-next* 0)
  (when (< *wl-mem-high* *wl-mem-region*) (setq *wl-mem-high* *wl-mem-region*))
  nil)

(defun wl-zero (from to)
  "the region's bytes FROM .. TO (64 KiB aligned) zero for a memory: those below *WL-MEM-HIGH* cleared in bulk
   (HOST-MEM-ZERO); past it they are zero still. *WL-MEM-HIGH* then past TO"
  (declare (type u64 from to))
  (let ((a from) (e (min to *wl-mem-high*)))
    (declare (type u64 a e))
    (loop while (< a e) do
      (let ((chunk (min (- e a) #x80000000)))
        (declare (type u64 chunk))
        (guest-zero (wrap 32 a) (wrap 32 chunk))
        (setq a (+ a chunk)))))
  (when (> to *wl-mem-high*) (setq *wl-mem-high* to))
  nil)

(defun wasm-mem-grow (mem delta)
  "store memory MEM grown by DELTA pages in place ([WASM3] 4.5.3.9) -> its pages before, or #xFFFFFFFF when past
   its room (its maximum, or *WL-MEM-CAP*, at most 65536)"
  (declare (type u32 mem delta))
  (let* ((old (aref *wl-m-pages* mem)) (room (min (aref *wl-m-room* mem) 65536))
         (base (aref *wl-m-base* mem)))
    (declare (type u32 old room) (type u64 base))
    (if (or (> old room) (> delta (- room old)))
        #xFFFFFFFF
        (let ((new (+ old delta)) (old64 old) (new64 (+ old delta)))
          (declare (type u32 new) (type u64 old64 new64))
          (wl-zero (+ base (* old64 +wl-page+)) (+ base (* new64 +wl-page+)))
          (setf (aref *wl-m-pages* mem) new)
          old))))

(defun wasm-register (addr len inst)
  "the LEN bytes at guest ADDR a module name the imports find instance INST under -> 1, or 0 (full)"
  (declare (type u32 addr len inst))
  (if (>= *wl-nnames* +wl-names+)
      (progn (setq *wl-why* +wl-full+ *wl-arg* 7) 0)
      (progn (setf (aref *wl-n-addr* *wl-nnames*) addr (aref *wl-n-len* *wl-nnames*) len
                   (aref *wl-n-inst* *wl-nnames*) inst)
             (setq *wl-nnames* (+ *wl-nnames* 1))
             1)))

(defun wl-module-named (addr len)
  "the instance registered last under the LEN bytes at guest ADDR, or 0"
  (declare (type u32 addr len))
  (let ((found 0))
    (declare (type u32 found))
    (dotimes (k *wl-nnames*)
      (when (= (wmod-bytes= (aref *wl-n-addr* k) (aref *wl-n-len* k) addr len) 1)
        (setq found (aref *wl-n-inst* k))))
    found))

(defun wl-export (inst addr len)
  "the export entry of instance INST named by the LEN bytes at guest ADDR (its index's table), or 0"
  (declare (type u32 inst addr len))
  (let* ((m (aref *wl-i-mod* inst)) (ix (aref *wl-i-ix* inst))
         (n (mem-read 32 (+ ix wmod-ix-nexports))) (et (mem-read 32 (+ ix wmod-ix-exports))) (found 0))
    (declare (type u32 m ix n et found))
    (dotimes (k n)
      (let ((e (+ et (* wmod-export-size k))))
        (declare (type u32 e))
        (when (and (= found 0)
                   (= (wmod-bytes= (+ m (mem-read 32 e)) (mem-read 32 (+ e 4)) addr len) 1))
          (setq found e))))
    found))

(defun wasm-export-index (inst addr len kind)
  "the index in instance INST's KIND space of its export named by the LEN bytes at guest ADDR, or #xFFFFFFFF"
  (declare (type u32 inst addr len kind))
  (let ((e (wl-export inst addr len)))
    (declare (type u32 e))
    (if (and (/= e 0) (= (mem-read 32 (+ e 8)) kind)) (mem-read 32 (+ e 12)) #xFFFFFFFF)))

(defun wasm-func-addr (inst i)
  "the store function of instance INST's function index I"
  (declare (type u32 inst i))
  (aref *wl-space* (+ (aref *wl-i-fx* inst) i)))
(defun wasm-table-addr (inst i) (declare (type u32 inst i)) (aref *wl-space* (+ (aref *wl-i-tx* inst) i)))
(defun wasm-mem-addr (inst i) (declare (type u32 inst i)) (aref *wl-space* (+ (aref *wl-i-mx* inst) i)))
(defun wasm-global-addr (inst i) (declare (type u32 inst i)) (aref *wl-space* (+ (aref *wl-i-gx* inst) i)))

(defun wl-space-addr (inst kind i)
  "the store address of instance INST's index I of KIND"
  (declare (type u32 inst kind i))
  (case kind
    (0 (wasm-func-addr inst i))
    (1 (wasm-table-addr inst i))
    (2 (wasm-mem-addr inst i))
    (t (wasm-global-addr inst i))))

(defun wl-type= (m1 ix1 t1 m2 ix2 t2)
  "1 when type T1 of the module at M1 (index IX1) is type T2 of the one at M2: the same parameters and results"
  (declare (type u32 m1 ix1 t1 m2 ix2 t2))
  (if (or (>= t1 (mem-read 32 (+ ix1 wmod-ix-ntypes))) (>= t2 (mem-read 32 (+ ix2 wmod-ix-ntypes))))
      0
      (let ((a (+ (mem-read 32 (+ ix1 wmod-ix-types)) (* wmod-type-size t1)))
            (b (+ (mem-read 32 (+ ix2 wmod-ix-types)) (* wmod-type-size t2))))
        (declare (type u32 a b))
        (if (and (= (wmod-bytes= (+ m1 (mem-read 32 (+ a 4))) (mem-read 32 a)
                                 (+ m2 (mem-read 32 (+ b 4))) (mem-read 32 b)) 1)
                 (= (wmod-bytes= (+ m1 (mem-read 32 (+ a 12))) (mem-read 32 (+ a 8))
                                 (+ m2 (mem-read 32 (+ b 12))) (mem-read 32 (+ b 8))) 1))
            1 0))))

(defun wl-limits-in (min max imin imax)
  "1 when limits MIN .. MAX lie within an import's IMIN .. IMAX ([WASM3] 4.5.4: at least its minimum, and a
   maximum within its maximum when it has one)"
  (declare (type u32 min max imin imax))
  (if (and (>= min imin) (or (= imax wmod-no-max) (and (/= max wmod-no-max) (<= max imax)))) 1 0))

(defun wl-import-matches (inst kind addr m ix e)
  "1 when the store's KIND item at ADDR matches the import entry E of the module at M (index IX) that instance
   INST instantiates"
  (declare (type u32 inst kind addr m ix e) (ignorable inst))
  (let ((d0 (mem-read 32 (+ e wmod-i-d0))) (d1 (mem-read 32 (+ e wmod-i-d1))) (d2 (mem-read 32 (+ e wmod-i-d2))))
    (declare (type u32 d0 d1 d2))
    (case kind
      (0 (let ((owner (aref *wl-f-inst* addr)))
           (declare (type u32 owner))
           (wl-type= m ix d0 (aref *wl-i-mod* owner) (aref *wl-i-ix* owner) (aref *wl-f-type* addr))))
      (1 (if (= (aref *wl-t-type* addr) d0) (wl-limits-in (aref *wl-t-size* addr) (aref *wl-t-max* addr) d1 d2) 0))
      (2 (if (= (logand (aref *wl-m-flags* addr) 2) (logand d2 2))
             (wl-limits-in (aref *wl-m-pages* addr) (aref *wl-m-max* addr) d0 d1)
             0))
      (t (if (and (= (aref *wl-g-type* addr) d0) (= (aref *wl-g-mut* addr) d1)) 1 0)))))

(defun wl-expr (inst m end)
  "the value of the constant expression at the reader's position in the module at M (before END), in instance
   INST, the position after its end: a constant's bits, a global's value (global.get), a function's store address
   (ref.func), 0 (ref.null); another instruction or no end: *WMOD-BAD* 1"
  (declare (type u32 inst m) (type u64 end))
  (let ((op (wmod-u8 m end)) (v 0))
    (declare (type u32 op) (type u64 v))
    (case op
      (#x41 (setq v (wrap 32 (wmod-leb m end 32 1))))
      (#x42 (setq v (wmod-leb m end 64 1)))
      (#x43 (setq v (wmod-le (+ m *wmod-p*) 4) *wmod-p* (+ *wmod-p* 4)))
      (#x44 (setq v (wmod-le (+ m *wmod-p*) 8) *wmod-p* (+ *wmod-p* 8)))
      (#x23 (let ((g (wrap 32 (wmod-leb m end 32 0))))
              (if (< g (aref *wl-i-ng* inst))
                  (setq v (aref *wl-g-val* (wasm-global-addr inst g)))
                  (setq *wmod-bad* 1))))
      (#xD2 (let ((f (wrap 32 (wmod-leb m end 32 0))))
              (if (< f (aref *wl-i-nf* inst)) (setq v (wasm-func-addr inst f)) (setq *wmod-bad* 1))))
      (#xD0 (wmod-u8 m end))
      (t (setq *wmod-bad* 1)))
    (unless (= (wmod-u8 m end) #x0B) (setq *wmod-bad* 1))
    v))

(defun wl-const (inst m off)
  "the value of the constant expression at offset OFF of the module at M (read: WL-EXPR), in instance INST"
  (declare (type u32 inst m off))
  (setq *wmod-p* off *wmod-bad* 0)
  (wl-expr inst m #xFFFFFFFF))

(defmacro wl-seg-fail (why arg) `(progn (setq *wl-why* ,why *wl-arg* ,arg) (return-from segments nil)))

(defun wl-elements (inst m size ix)
  "instance INST's element segments (its module at M, SIZE bytes, index IX) read in their order, the active ones
   ([WASM3] 5.5.12: flags 0, 2, 4, 6) written into their tables; one past its table's size: *WL-WHY*
   +WL-ELEM-BOUNDS+, the segment in *WL-ARG*, the rest not written; a malformed one +WL-FORMAT+"
  (declare (type u32 inst m size ix))
  (block segments
    (let ((n (mem-read 32 (+ ix wmod-ix-nelems))))
      (declare (type u32 n))
      (setf (aref *wl-i-ex* inst) *wl-nes* (aref *wl-i-ne* inst) n)
      (when (= n 0) (return-from segments nil))
      (when (> (+ *wl-nes* n) +wl-segs+) (wl-seg-fail +wl-full+ 10))
      ;; every segment's place, dropped (count 0) until a passive one is read whole
      (dotimes (k n) (setf (aref *wl-es-base* (+ *wl-nes* 1 k)) 0 (aref *wl-es-len* (+ *wl-nes* 1 k)) 0))
      (setq *wl-nes* (+ *wl-nes* n))
      (setq *wmod-p* (mem-read 32 (+ ix wmod-ix-elems)) *wmod-bad* 0)
      (wmod-leb m size 32 0)
      (dotimes (k n)
        (let ((flags (wrap 32 (wmod-leb m size 32 0))) (table 0) (offset 0) (active 0)
              (s (+ (aref *wl-i-ex* inst) 1 k)))
          (declare (type u32 flags table offset active s))
          (setf (aref *wl-es-base* s) *wl-es-next*)
          (when (> flags 7) (wl-seg-fail +wl-format+ (wrap 32 fmt-e-format)))
          (when (or (= flags 0) (= flags 2) (= flags 4) (= flags 6)) (setq active 1))
          (when (or (= flags 2) (= flags 6)) (setq table (wrap 32 (wmod-leb m size 32 0))))
          (when (= active 1) (setq offset (wrap 32 (wl-expr inst m size))))
          ;; the element kind (flags 1 to 3) or the reference type (5 to 7)
          (unless (or (= flags 0) (= flags 4)) (wmod-u8 m size))
          (when (or (= *wmod-bad* 1) (and (= active 1) (>= table (aref *wl-i-nt* inst))))
            (wl-seg-fail +wl-format+ (wrap 32 fmt-e-format)))
          (let* ((count (wrap 32 (wmod-leb m size 32 0)))
                 (t-addr (if (= active 1) (wasm-table-addr inst table) 0))
                 (end (+ (logand offset #xFFFFFFFF) count)))
            (declare (type u32 count t-addr) (type u64 end))
            (when (and (= active 1) (> end (aref *wl-t-size* t-addr))) (wl-seg-fail +wl-elem-bounds+ k))
            ;; a passive segment (flags 1, 5) keeps its references for table.init; an active one is dropped once
            ;; written, a declarative one (3, 7) at once ([WASM3] 4.5.4)
            (when (or (= flags 1) (= flags 5))
              (when (> (+ *wl-es-next* count) +wl-seg-refs+) (wl-seg-fail +wl-full+ 10))
              (setf (aref *wl-es-len* s) count))
            (dotimes (j count)
              ;; a function's index (flags 0 to 3), or a constant expression (4 to 7: ref.func, ref.null)
              (let ((ref (if (>= flags 4)
                             (wrap 32 (wl-expr inst m size))
                             (let ((f (wrap 32 (wmod-leb m size 32 0))))
                               (if (< f (aref *wl-i-nf* inst))
                                   (wasm-func-addr inst f)
                                   (progn (setq *wmod-bad* 1) 0))))))
                (declare (type u32 ref))
                (when (= *wmod-bad* 1) (wl-seg-fail +wl-format+ (wrap 32 fmt-e-format)))
                (when (= active 1)
                  (setf (aref *wl-elems* (+ (aref *wl-t-base* t-addr) offset j)) ref))
                (when (/= (aref *wl-es-len* s) 0)
                  (setf (aref *wl-es-refs* (+ *wl-es-next* j)) ref))))
            (setq *wl-es-next* (+ *wl-es-next* (aref *wl-es-len* s))))))))
  nil)

(defun wl-data (inst m size ix)
  "instance INST's data segments (its module at M, SIZE bytes, index IX) read in their order, the active ones
   ([WASM3] 5.5.14: flags 0, 2) copied into their memories; one past its memory's size: *WL-WHY*
   +WL-DATA-BOUNDS+, the segment in *WL-ARG*, the rest not copied; a malformed one +WL-FORMAT+"
  (declare (type u32 inst m size ix))
  (block segments
    (let ((n (mem-read 32 (+ ix wmod-ix-ndata))))
      (declare (type u32 n))
      (setf (aref *wl-i-dx* inst) *wl-nds* (aref *wl-i-nd* inst) n)
      (when (= n 0) (return-from segments nil))
      (when (> (+ *wl-nds* n) +wl-segs+) (wl-seg-fail +wl-full+ 11))
      ;; every segment's place, dropped (count 0) unless a passive one
      (dotimes (k n) (setf (aref *wl-ds-addr* (+ *wl-nds* 1 k)) 0 (aref *wl-ds-len* (+ *wl-nds* 1 k)) 0))
      (setq *wl-nds* (+ *wl-nds* n))
      (setq *wmod-p* (mem-read 32 (+ ix wmod-ix-data)) *wmod-bad* 0)
      (wmod-leb m size 32 0)
      (dotimes (k n)
        (let ((flags (wrap 32 (wmod-leb m size 32 0))) (mem 0) (offset 0) (s (+ (aref *wl-i-dx* inst) 1 k)))
          (declare (type u32 flags mem offset s))
          (when (> flags 2) (wl-seg-fail +wl-format+ (wrap 32 fmt-e-format)))
          (when (= flags 2) (setq mem (wrap 32 (wmod-leb m size 32 0))))
          (when (/= flags 1) (setq offset (wrap 32 (wl-expr inst m size))))
          (let* ((len (wrap 32 (wmod-leb m size 32 0))) (at *wmod-p*))
            (declare (type u32 len) (type u64 at))
            (when (or (= *wmod-bad* 1) (> (+ at len) size) (and (/= flags 1) (>= mem (aref *wl-i-nm* inst))))
              (wl-seg-fail +wl-format+ (wrap 32 fmt-e-format)))
            (setq *wmod-p* (+ at len))
            ;; a passive segment keeps its bytes, in the module, for memory.init
            (when (= flags 1) (setf (aref *wl-ds-addr* s) (wrap 32 (+ m at)) (aref *wl-ds-len* s) len))
            (when (/= flags 1)
              (let* ((maddr (wasm-mem-addr inst mem))
                     (end (+ (logand offset #xFFFFFFFF) len)))
                (declare (type u32 maddr) (type u64 end))
                (when (> end (* (aref *wl-m-pages* maddr) +wl-page+)) (wl-seg-fail +wl-data-bounds+ k))
                (guest-move (+ (aref *wl-m-base* maddr) offset) (+ m at) len))))))))
  nil)

(defmacro wl-fail (why arg) `(progn (setq *wl-why* ,why *wl-arg* ,arg) (return-from instantiate 0)))

(defun wasm-instantiate (m size ix room)
  "the module of SIZE bytes at guest M, its index at IX (ROOM bytes), instantiated -> its instance, or 0 (why in
   *WL-WHY* and *WL-ARG*): nothing of it kept, but after a segment past its table or memory what it allocated
   and what the segments before wrote stay (the file's header)"
  (declare (type u32 m size ix room))
  (let ((ninst *wl-ninst*) (nfunc *wl-nfunc*) (ntable *wl-ntable*) (nmem *wl-nmem*) (nglobal *wl-nglobal*)
        (nspace *wl-nspace*) (nelem *wl-elem-next*) (memnext *wl-mem-next*) (inst 0) (kept 0))
    (declare (type u32 ninst nfunc ntable nmem nglobal nspace nelem inst kept) (type u64 memnext))
    (setq *wl-why* +wl-ok+ *wl-arg* 0)
    (setq inst
          (block instantiate
            (let ((r (wasm-mod-parse m size ix room)))
              (unless (= r fmt-ok) (wl-fail +wl-format+ (wrap 32 r))))
            (when (>= *wl-ninst* +wl-instances+) (wl-fail +wl-full+ 1))
            (let* ((i (+ *wl-ninst* 1))
                   (nf (+ (mem-read 32 (+ ix wmod-ix-ifuncs)) (mem-read 32 (+ ix wmod-ix-nfuncs))))
                   (nt (+ (mem-read 32 (+ ix wmod-ix-itables)) (mem-read 32 (+ ix wmod-ix-ntables))))
                   (nm (+ (mem-read 32 (+ ix wmod-ix-imems)) (mem-read 32 (+ ix wmod-ix-nmems))))
                   (ng (+ (mem-read 32 (+ ix wmod-ix-iglobals)) (mem-read 32 (+ ix wmod-ix-nglobals))))
                   (cursor *wl-cursor*))
              (declare (type u32 i nf nt nm ng) (type (simple-array u32 (4)) cursor))
              (dotimes (k 4) (setf (aref cursor k) 0))
              (when (> (+ *wl-nspace* nf nt nm ng) +wl-spaces+) (wl-fail +wl-full+ 6))
              (setq *wl-ninst* i)
              (setf (aref *wl-i-mod* i) m (aref *wl-i-ix* i) ix
                    (aref *wl-i-fx* i) *wl-nspace* (aref *wl-i-nf* i) nf
                    (aref *wl-i-tx* i) (+ *wl-nspace* nf) (aref *wl-i-nt* i) nt
                    (aref *wl-i-mx* i) (+ *wl-nspace* nf nt) (aref *wl-i-nm* i) nm
                    (aref *wl-i-gx* i) (+ *wl-nspace* nf nt nm) (aref *wl-i-ng* i) ng)
              (setq *wl-nspace* (+ *wl-nspace* nf nt nm ng))
              ;; the imports, in their order: each kind's at the front of its space
              (let ((n (mem-read 32 (+ ix wmod-ix-nimports))) (it (mem-read 32 (+ ix wmod-ix-imports))))
                (declare (type u32 n it))
                (dotimes (k n)
                  (let* ((e (+ it (* wmod-import-size k)))
                         (kind (mem-read 32 (+ e wmod-i-kind)))
                         (from (wl-module-named (+ m (mem-read 32 (+ e wmod-i-module)))
                                                (mem-read 32 (+ e wmod-i-module-len)))))
                    (declare (type u32 e kind from))
                    (when (= from 0) (wl-fail +wl-no-module+ k))
                    (let ((x (wl-export from (+ m (mem-read 32 (+ e wmod-i-name))) (mem-read 32 (+ e wmod-i-name-len)))))
                      (declare (type u32 x))
                      (when (= x 0) (wl-fail +wl-no-export+ k))
                      (unless (= (mem-read 32 (+ x 8)) kind) (wl-fail +wl-kind+ k))
                      (let ((addr (wl-space-addr from kind (mem-read 32 (+ x 12)))))
                        (declare (type u32 addr))
                        (unless (= (wl-import-matches i kind addr m ix e) 1) (wl-fail +wl-type+ k))
                        (setf (aref *wl-space* (+ (case kind (0 (aref *wl-i-fx* i)) (1 (aref *wl-i-tx* i))
                                                    (2 (aref *wl-i-mx* i)) (t (aref *wl-i-gx* i)))
                                                  (aref cursor kind)))
                              addr
                              (aref cursor kind) (+ (aref cursor kind) 1)))))))
              ;; the module's own functions, tables, memories and globals, after its imports
              (let ((n (mem-read 32 (+ ix wmod-ix-nfuncs))) (ft (mem-read 32 (+ ix wmod-ix-funcs))))
                (declare (type u32 n ft))
                (dotimes (k n)
                  (when (>= *wl-nfunc* +wl-funcs+) (wl-fail +wl-full+ 2))
                  (setq *wl-nfunc* (+ *wl-nfunc* 1))
                  (setf (aref *wl-f-inst* *wl-nfunc*) i (aref *wl-f-type* *wl-nfunc*) (mem-read 32 (+ ft (* 4 k)))
                        (aref *wl-f-code* *wl-nfunc*) k
                        (aref *wl-space* (+ (aref *wl-i-fx* i) (aref cursor 0) k)) *wl-nfunc*)))
              (let ((n (mem-read 32 (+ ix wmod-ix-ntables))) (tt (mem-read 32 (+ ix wmod-ix-tables))))
                (declare (type u32 n tt))
                (dotimes (k n)
                  (when (>= *wl-ntable* +wl-tables+) (wl-fail +wl-full+ 3))
                  (let* ((e (+ tt (* wmod-table-size k))) (min (mem-read 32 (+ e 4))) (max (mem-read 32 (+ e 8)))
                         (room (if (or (= max wmod-no-max) (> max *wl-table-cap*)) *wl-table-cap* max)))
                    (declare (type u32 e min max room))
                    (when (> min room) (wl-fail +wl-table-room+ k))
                    (when (> (+ *wl-elem-next* room) +wl-elems+) (wl-fail +wl-full+ 8))
                    (setq *wl-ntable* (+ *wl-ntable* 1))
                    (setf (aref *wl-t-type* *wl-ntable*) (mem-read 32 e) (aref *wl-t-min* *wl-ntable*) min
                          (aref *wl-t-max* *wl-ntable*) max
                          (aref *wl-t-base* *wl-ntable*) *wl-elem-next* (aref *wl-t-size* *wl-ntable*) min
                          (aref *wl-t-room* *wl-ntable*) room
                          (aref *wl-space* (+ (aref *wl-i-tx* i) (aref cursor 1) k)) *wl-ntable*)
                    ;; its elements null (a run taken back before may hold some)
                    (dotimes (j room) (setf (aref *wl-elems* (+ *wl-elem-next* j)) 0))
                    (setq *wl-elem-next* (+ *wl-elem-next* room)))))
              (let ((n (mem-read 32 (+ ix wmod-ix-nmems))) (mt (mem-read 32 (+ ix wmod-ix-mems))))
                (declare (type u32 n mt))
                (dotimes (k n)
                  (when (>= *wl-nmem* +wl-mems+) (wl-fail +wl-full+ 4))
                  (let* ((e (+ mt (* wmod-mem-size k))) (min (mem-read 32 e)) (max (mem-read 32 (+ e 4)))
                         (cap (min *wl-mem-cap* 65536))
                         (room (if (or (= max wmod-no-max) (> max cap)) cap max))
                         (min64 min) (room64 room)
                         (base (logand (+ *wl-mem-next* (- +wl-page+ 1)) (lognot (- +wl-page+ 1)))))
                    (declare (type u32 e min max cap room) (type u64 min64 room64 base))
                    (when (> min room) (wl-fail +wl-mem-room+ k))
                    (when (> (+ base (* room64 +wl-page+)) *wl-mem-region-end*) (wl-fail +wl-full+ 9))
                    (setq *wl-nmem* (+ *wl-nmem* 1))
                    (setf (aref *wl-m-min* *wl-nmem*) min (aref *wl-m-max* *wl-nmem*) max
                          (aref *wl-m-flags* *wl-nmem*) (mem-read 32 (+ e 8))
                          (aref *wl-m-base* *wl-nmem*) base (aref *wl-m-pages* *wl-nmem*) min
                          (aref *wl-m-room* *wl-nmem*) room
                          (aref *wl-space* (+ (aref *wl-i-mx* i) (aref cursor 2) k)) *wl-nmem*)
                    (wl-zero base (+ base (* min64 +wl-page+)))
                    (setq *wl-mem-next* (+ base (* room64 +wl-page+))))))
              (let ((n (mem-read 32 (+ ix wmod-ix-nglobals))) (gt (mem-read 32 (+ ix wmod-ix-globals))))
                (declare (type u32 n gt))
                (dotimes (k n)
                  (when (>= *wl-nglobal* +wl-globals+) (wl-fail +wl-full+ 5))
                  (let ((e (+ gt (* wmod-global-size k))))
                    (declare (type u32 e))
                    (setq *wl-nglobal* (+ *wl-nglobal* 1))
                    (setf (aref *wl-g-type* *wl-nglobal*) (mem-read 32 e) (aref *wl-g-mut* *wl-nglobal*) (mem-read 32 (+ e 4))
                          (aref *wl-space* (+ (aref *wl-i-gx* i) (aref cursor 3) k)) *wl-nglobal*)
                    ;; after its space's slot: a global.get reads only the globals before it
                    (setf (aref *wl-g-val* *wl-nglobal*) (wl-const i m (mem-read 32 (+ e 8))))
                    (when (= *wmod-bad* 1) (wl-fail +wl-format+ (wrap 32 fmt-e-format))))))
              ;; allocated: from here on a failure takes nothing back ([WASM3] 4.5.4)
              (setq kept 1)
              (wl-elements i m size ix)
              (when (/= *wl-why* +wl-ok+) (return-from instantiate 0))
              (wl-data i m size ix)
              (when (/= *wl-why* +wl-ok+) (return-from instantiate 0))
              i)))
    ;; a failure before the instance was allocated: the instances, the store, the index spaces, the tables'
    ;; elements and the memories' region back to their sizes before
    (when (and (= inst 0) (= kept 0))
      (setq *wl-ninst* ninst *wl-nfunc* nfunc *wl-ntable* ntable *wl-nmem* nmem *wl-nglobal* nglobal
            *wl-nspace* nspace *wl-elem-next* nelem *wl-mem-next* memnext))
    inst))
