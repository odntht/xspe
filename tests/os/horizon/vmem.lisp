;; The process's memory map and its SVCs (src/os/horizon/kernel/vmem.lisp) on thread 0's registers, as the
;; A64 code calls them: a module of 0x7000 bytes and 0x1000 of BSS (text 0x3000, read-only data 0x2000, data
;; 0x2000), the NPDM's default stack of 1 MiB below the code base, the TLS blocks; then QueryMemory,
;; SetMemoryPermission, SetMemoryAttribute and SetHeapSize with their refusals. Each answer is checked
;; against a value worked out by hand from [SCARLETNX], not taken from xspe's output:
;;  - the blocks: src/nx/runtime/loader.c's protect (text Code RX, read-only data Code R, data and BSS
;;    CodeData RW), the main stack Stack RW; the types are the low bytes of mem.h's MS_ states (Code 3,
;;    CodeData 4, Normal 5, Stack 0xB, ThreadLocal 0xC, Inaccessible 0x10), the permissions mem.h's PERM_;
;;    from the end of the 39-bit space up one Inaccessible block (mem.c, mem_query);
;;  - the results: Switchbrew "Error codes", module 1 (InvalidSize 101 = CA01, InvalidAddress 102 = CC01,
;;    InvalidCurrentMemory 106 = D401, InvalidNewMemoryPermission 108 = D801, InvalidPointer 115 = E601,
;;    InvalidCombination 116 = E801, LimitReached 132 = 10801), in svc_mem.c's order;
;;  - the account: svc_mem.c's used_memory (the module 0x8000, the stack 0x100000, the heap, the NPDM's
;;    16 MiB of system resource) against the 3285 MiB pool (pool_of).
;; Then the SVCs of the physical memory, the GPU's attributes, an IPC user buffer, the views of the process's memory,
;; code memory, a thread's pause and context, and the resource limit, each against svc.c's, svc_mem.c's, mem.c's
;; and ipc.c's answer.
;; Each line: the call, its answer, and WRONG with the wanted answer when they differ.
(in-package :os.horizon.kernel)

(defvar *fails* 0)
(defconstant +info+ #x07FFF000)      ; QueryMemory's MemoryInfo: in the main stack
;; the end of the space: the console's 39 bits, fewer in horizon_vmem_space (space37.lisp), and a place in it that no
;; region has, for the views of code memory
(defconstant +t-end+ (ash 1 (build-value :guest-space-bits 39)))
(defconstant +t-free+ (if (= +t-end+ #x8000000000) #x4000000000 #x1400000000))
(defun cpu0 () (aref *k-cpu* 0))
(defun x (i) (aref (a64-x (cpu0)) i))
(defun call (fn &rest args)
  "run the SVC FN with ARGS in X0.. -> X0, the result"
  (loop for a in args for i from 0 do (setf (aref (a64-x (cpu0)) i) a))
  (funcall fn (cpu0))
  (x 0))
(defun hexes (v) (if (listp v) (format nil "~{~X~^ ~}" v) (format nil "~X" v)))
(defun check (what got want)
  (format t "~A: ~A~:[  WRONG, want ~A~;~]~%" what (hexes got) (equal got want) (hexes want))
  (unless (equal got want) (incf *fails*)))
(defun query (a)
  "QueryMemory of A -> (result base size type attr perm)"
  (let ((r (call #'svc-query-memory +info+ 0 a)))
    (list r (wr64 +info+) (wr64 (+ +info+ 8)) (wr32 (+ +info+ 16)) (wr32 (+ +info+ 20)) (wr32 (+ +info+ 24)))))

(kernel-reset)
(setq *thr-current* 0)
(npdm-default)
(setq *npdm-sysres* #x1000000)
(setq *mod-count* 1)
(setf (aref *mod-base* 0) +code-base+ (aref *mod-size* 0) #x8000
      (aref *mod-text* 0) 0 (aref *mod-text-size* 0) #x3000 (aref *mod-ro* 0) #x3000
      (aref *mod-ro-size* 0) #x2000 (aref *mod-data* 0) #x5000 (aref *mod-data-size* 0) #x2000)
(vm-boot +code-base+)

(format t "---- the map at the boot~%")
(check "the text" (query #x08000010) '(0 #x08000000 #x3000 3 0 5))
(check "the read-only data" (query #x08003000) '(0 #x08003000 #x2000 3 0 1))
(check "the data and BSS" (query #x08007FFF) '(0 #x08005000 #x3000 4 0 3))
(check "the main stack" (query #x07F00000) '(0 #x07F00000 #x100000 #xB 0 3))
(check "the TLS blocks" (query #x06000200) '(0 #x06000000 #x20000 #xC 0 3))
(check "free after the module" (query #x08008000) (list 0 #x08008000 (- +t-end+ #x08008000) 0 0 0))
(check "past the space" (query +t-end+) (list 0 +t-end+ (- (ash 1 64) +t-end+) #x10 0 0))
(check "QueryMemory into free memory" (call #'svc-query-memory #x10000000 0 #x08000000) #xE601)
(check "QueryMemory into the text (read and execute)" (call #'svc-query-memory #x08000000 0 #x08000000) #xE601)

(format t "---- SetMemoryPermission~%")
(check "the data, R" (call #'svc-set-memory-permission #x08005000 #x1000 1) 0)
(check "  then" (query #x08005000) '(0 #x08005000 #x1000 4 0 1))
(check "  and the rest of the data" (query #x08006000) '(0 #x08006000 #x2000 4 0 3))
(check "the data, RW again: the blocks merge" (progn (call #'svc-set-memory-permission #x08005000 #x1000 3)
                                                     (query #x08005000))
       '(0 #x08005000 #x3000 4 0 3))
(check "the read-only data (Code: no reprotect)" (call #'svc-set-memory-permission #x08003000 #x1000 3) #xD401)
(check "free memory" (call #'svc-set-memory-permission #x10000000 #x1000 1) #xD401)
(check "RX" (call #'svc-set-memory-permission #x08005000 #x1000 5) #xD801)
(check "an address off a page" (call #'svc-set-memory-permission #x08005010 #x1000 1) #xCC01)
(check "a size of 0" (call #'svc-set-memory-permission #x08005000 0 1) #xCA01)
(check "a size off a page" (call #'svc-set-memory-permission #x08005000 #x800 1) #xCA01)
(check "a range that wraps" (call #'svc-set-memory-permission #xFFFFFFFFFFFFF000 #x2000 1) #xD401)

(format t "---- SetMemoryAttribute~%")
(check "the data, PermissionLocked" (call #'svc-set-memory-attribute #x08005000 #x1000 #x10 #x10) 0)
(check "  then" (query #x08005000) '(0 #x08005000 #x1000 4 #x10 3))
(check "  SetMemoryPermission on it" (call #'svc-set-memory-permission #x08005000 #x1000 1) #xD401)
(check "  PermissionLocked off" (progn (call #'svc-set-memory-attribute #x08005000 #x1000 #x10 0)
                                       (query #x08005000))
       '(0 #x08005000 #x3000 4 0 3))
(check "Locked (not Uncached or PermissionLocked)" (call #'svc-set-memory-attribute #x08005000 #x1000 1 1) #xE801)
(check "an attribute out of the mask" (call #'svc-set-memory-attribute #x08005000 #x1000 #x8 #x18) #xE801)
(check "the text (Code: no attribute change)" (call #'svc-set-memory-attribute #x08000000 #x1000 #x8 #x8) #xD401)

(format t "---- SetHeapSize and the account~%")
(defun heap (size)
  "SetHeapSize SIZE -> (result address)"
  (setf (aref (a64-x (cpu0)) 1) 0)
  (list (call #'svc-set-heap-size 0 size) (x 1)))
(defun used () (setf (aref (a64-x (cpu0)) 1) 7 (aref (a64-x (cpu0)) 2) #xFFFF8001 (aref (a64-x (cpu0)) 3) 0)
  (svc-get-info (cpu0)) (x 1))
(check "the memory used: the module, the stack, the system resource" (used) #x1108000)
(check "4 MiB" (heap #x400000) '(0 #x1100000000))
(check "  the heap" (query #x1100001000) '(0 #x1100000000 #x400000 5 0 3))
(check "  the memory used" (used) #x1508000)
(check "  GetInfo 22, less the system resource" (progn (setf (aref (a64-x (cpu0)) 1) 22) (svc-get-info (cpu0)) (x 1))
       #x508000)
(check "2 MiB: it shrinks" (heap #x200000) '(0 #x1100000000))
(check "  the pages that went" (query #x1100200000) (list 0 #x1100200000 (- +t-end+ #x1100200000) 0 0 0))
(check "1 MiB (off the 2 MiB step)" (heap #x100000) '(#xCA01 0))
(check "8 GiB (the limit)" (heap (ash 8 30)) '(#xCA01 0))
(check "3284 MiB (more than the pool leaves)" (heap (* 3284 (ash 1 20))) '(#x10801 0))
(check "the most the pool leaves, 3266 MiB" (heap (* 3266 (ash 1 20))) '(0 #x1100000000))
(check "  the memory used, within the pool" (used) (+ (* 3266 (ash 1 20)) #x1108000))
(check "a heap page locked: the heap may not shrink" (progn (call #'svc-set-memory-permission #x1100000000 #x1000 1)
                                                            (heap 0))
       '(#xD401 0))
(check "0, the page RW again" (progn (call #'svc-set-memory-permission #x1100000000 #x1000 3) (heap 0))
       '(0 #x1100000000))
(check "  the heap region free" (query #x1100000000) (list 0 #x08008000 (- +t-end+ #x08008000) 0 0 0))
;; more than 256 blocks (#828): 200 alternating guard pages in a 4 MiB heap (>400 blocks) and an nn allocator
;; mapping past +alloc-lo+ with an attribute split must all succeed without OutOfResource
(heap #x400000)
(let ((ok 0))
  (loop for p from 0 below 400 by 2
        while (= ok 0)
        do (setq ok (call #'svc-set-memory-permission (+ #x1100000000 (* p #x1000)) #x1000 0)))
  (check "200 alternating guard pages (>400 blocks): all succeed" ok 0)
  (check "  more than 256 blocks active" (> *vm-count* 256) t))
(check "  nn alloc window map at +alloc-lo+ (past 256 blocks)" (vm-alloc-map +alloc-lo+ #x20000) 1)
(check "  SetMemoryAttribute inside the alloc window"
       (call #'svc-set-memory-attribute (+ +alloc-lo+ #x4000) #x1000 8 8) 0)
(check "  nn alloc window growth map (#828 pattern)" (vm-alloc-map (+ +alloc-lo+ #x20000) #x1000) 1)
(check "  alloc window attribute cleared"
       (call #'svc-set-memory-attribute (+ +alloc-lo+ #x4000) #x1000 8 0) 0)
(vm-change +alloc-lo+ #x21000 7 ms-free perm-none ma-all 0)
(loop for p from 398 downto 0 by 2 do (call #'svc-set-memory-permission (+ #x1100000000 (* p #x1000)) #x1000 3))
(check "  restored to one heap block" (query #x1100001000) '(0 #x1100000000 #x400000 5 0 3))
(check "  heap freed" (heap 0) '(0 #x1100000000))
;; the blocks a process may have (vmem.lisp's VM-LIMIT): with no system resource, the application slab's 20000;
;; every other page of a heap read-only, each change 2 blocks more, until one does not fit: OutOfResource, the
;; table unchanged, and the log names the limit. Then with a system resource, past 20000: the table's VM-MAX
(defun fill-blocks (pages)
  "every other page of a heap of PAGES pages read-only until a change fails -> its result and the changes made"
  (heap (* pages #x1000))
  (let ((n 0) (r 0))
    (loop for p from 0 below pages by 2
          do (setq r (call #'svc-set-memory-permission (+ #x1100000000 (* p #x1000)) #x1000 1))
          until (/= r 0) do (incf n))
    (list r n)))
(defun unfill-blocks (pages)
  (loop for p from (- pages 2) downto 0 by 2 do (call #'svc-set-memory-permission (+ #x1100000000 (* p #x1000)) #x1000 3))
  (check "  the pages RW again: the heap one block" (query #x1100001000) (list 0 #x1100000000 (* pages #x1000) 5 0 3))
  (check "  the heap freed" (heap 0) '(0 #x1100000000)))
(setq *npdm-sysres* 0)
(check "no system resource: the limit, the application slab's 20000" (vm-limit) 20000)
(destructuring-bind (r n) (fill-blocks 40960)
  (check "every other heap page R until the slab is full: the refusal, OutOfResource" r #xCE01)
  (check "  the table then: no more than 20000 blocks, and no room for 2 more"
         (list (<= *vm-count* 20000) (> (+ *vm-count* 2) 20000)) '(t t))
  (check "  the changes that fitted, 2 blocks each" (<= (- 20000 (* 2 n)) *vm-count*) t))
(unfill-blocks 40960)
(setq os.horizon.kernel::*vm-said-full* 0 *npdm-sysres* #x400000)
(destructuring-bind (r n) (fill-blocks 40960)
  (check "a system resource: past the slab's 20000, every change fits (VM-MAX, 65536)"
         (list r n (> *vm-count* 20000)) '(0 20480 t)))
(unfill-blocks 40960)
(setq *npdm-sysres* #x1000000)
;; OutputDebugString ([SCARLETNX] svc.c, output_debug_string): Success, and the text in the log up to its NUL, with
;; no newline at its end; a string past the mapped memory is cut where the memory ends
(defconstant +str+ #x07FFE000)       ; in the main stack
(defun put-bytes (a s) (loop for c across s for i from 0 do (ww8 (+ a i) (char-code c))))
(put-bytes +str+ "a line")
(ww8 (+ +str+ 6) 10) (ww8 (+ +str+ 7) 0) (put-bytes (+ +str+ 8) "not this")
(check "OutputDebugString of a buffer of 16 bytes: \"a line\", a newline, a NUL, then more"
       (call #'svc-output-debug-string +str+ 16) 0)
(put-bytes #x08007FFC "tail")
(check "OutputDebugString of 16 bytes at 4 before the BSS ends: \"tail\""
       (call #'svc-output-debug-string #x08007FFC 16) 0)
(check "OutputDebugString of free memory: an empty line" (call #'svc-output-debug-string #x09000000 16) 0)
;; vm-mapped and vm-mapped-run ([SCARLETNX] mem.c, mem_user_mapped and mem_mapped_run): across adjacent blocks
;; up to the first free page, past the space, and size 0
(check "vm-mapped across stack and module" (vm-mapped #x07FFF000 #x9000) t)
(check "vm-mapped straddling into free memory" (if (vm-mapped #x08007000 #x2000) 1 0) 0)
(check "vm-mapped-run across stack and module" (vm-mapped-run #x07FFF000 #x20000) #x9000)
(check "vm-mapped-run on free memory and past space"
       (list (vm-mapped-run #x08008000 16) (vm-mapped-run +as-end+ 16) (vm-mapped-run #x07FFF000 0)) '(0 0 0))
;; MapMemory and UnmapMemory ([SCARLETNX] svc_mem.c, check_map_memory and svc_map_memory): a view in the stack region
;; is Stack, in the alias region Normal; the source has no permission and is Locked (attribute 1) meanwhile; the
;; unmap gives the view's bytes back to the source, and the view reads as zero; InvalidMemoryRegion 110 = DC01
(defconstant +h+ #x1100000000)
(defconstant +s+ #x1300000000)       ; the stack region
(check "a heap of 2 MiB" (heap #x200000) (list 0 +h+))
(ww32 +h+ #x12345678)
(check "MapMemory to an address off a page" (call #'svc-map-memory (+ +s+ 4) +h+ #x2000) #xCC01)
(check "MapMemory of size 0" (call #'svc-map-memory +s+ +h+ 0) #xCA01)
(check "MapMemory into the heap region" (call #'svc-map-memory (+ +h+ #x100000) +h+ #x2000) #xDC01)
(check "MapMemory of free memory" (call #'svc-map-memory +s+ (+ +h+ #x400000) #x2000) #xD401)
(check "MapMemory of 2 heap pages into the stack region" (call #'svc-map-memory +s+ +h+ #x2000) 0)
(check "  the view: Stack RW" (query +s+) (list 0 +s+ #x2000 #xB 0 3))
(check "  the source: Normal, Locked, no permission" (query +h+) (list 0 +h+ #x2000 5 1 0))
(check "  the view's first word" (wr32 +s+) #x12345678)
(check "MapMemory of the source again" (call #'svc-map-memory (+ +s+ #x10000) +h+ #x2000) #xD401)
(ww32 +s+ #xABCD1234)
(check "UnmapMemory with another source" (call #'svc-unmap-memory +s+ (+ +h+ #x2000) #x2000) #xD401)
(check "UnmapMemory" (call #'svc-unmap-memory +s+ +h+ #x2000) 0)
(check "  the source's first word, written through the view" (wr32 +h+) #xABCD1234)
(check "  the view's first word" (wr32 +s+) 0)
(check "  the view's type and permission" (subseq (query +s+) 3) (list 0 0 0))
(check "  the heap one block again" (query +h+) (list 0 +h+ #x200000 5 0 3))
(check "MapMemory into the alias region" (call #'svc-map-memory #x100000000 +h+ #x1000) 0)
(check "  the view: Normal RW" (query #x100000000) (list 0 #x100000000 #x1000 5 0 3))
(check "UnmapMemory from the alias region" (call #'svc-unmap-memory #x100000000 +h+ #x1000) 0)
;; CreateTransferMemory ([SCARLETNX] svc_mem.c, svc_tmem_new_impl and tmem_destroy): the range takes the permission
;; and is Locked until the last handle closes
(check "CreateTransferMemory with permission W" (call #'svc-create-transfer-memory 0 +h+ #x1000 2) #xD801)
(check "CreateTransferMemory at an address off a page" (call #'svc-create-transfer-memory 0 (+ +h+ 4) #x1000 0) #xCC01)
(check "CreateTransferMemory of free memory" (call #'svc-create-transfer-memory 0 (+ +h+ #x400000) #x1000 0) #xD401)
(check "CreateTransferMemory of a heap page, no permission" (call #'svc-create-transfer-memory 0 +h+ #x1000 0) 0)
(let ((h (x 1)))
  (check "  the page: Normal, Locked, no permission" (query +h+) (list 0 +h+ #x1000 5 1 0))
  (check "  another of the same page" (call #'svc-create-transfer-memory 0 +h+ #x1000 0) #xD401)
  (check "  its handle closed" (handle-close h) 0)
  (check "  the heap one block again" (query +h+) (list 0 +h+ #x200000 5 0 3)))
(check "CreateTransferMemory, permission R" (call #'svc-create-transfer-memory 0 +h+ #x2000 1) 0)
(let ((h (x 1)))
  (check "  the pages: R, Locked" (query +h+) (list 0 +h+ #x2000 5 1 1))
  (handle-close h))
(let ((ts (loop for i below 25
                collect (list (call #'svc-create-transfer-memory 0 (+ +h+ (* i #x1000)) #x1000 0) (x 1)))))
  (check "25 CreateTransferMemory handles open simultaneously"
         (every (lambda (p) (and (= (first p) 0) (/= (second p) 0))) ts) t)
  (dolist (p ts) (handle-close (second p)))
  (check "  the heap one block after closing all 25" (query +h+) (list 0 +h+ #x200000 5 0 3)))
(check "the heap freed" (heap 0) (list 0 +h+))
;; UnmapTransferMemory: NotImplemented 33 = 4201, as ScarletNX's stub answers
(check "UnmapTransferMemory" (call #'svc-unmap-transfer-memory 0 +h+ #x1000) #x4201)
;; MapPhysicalMemory and UnmapPhysicalMemory ([SCARLETNX] svc_mem.c, check_physical; mem.c, mem_map_physical and
;; mem_unmap_physical): in the alias region, with a system resource; the free pages become Normal RW and count in
;; the account (used_memory); the heap and the physical pages share the budget (heap_budget, mem_heap_set);
;; InvalidMemoryRegion 110 = DC01, InvalidState 125 = FA01
(defconstant +t-alias+ #x100000000)
(defun mib (n) (* n (ash 1 20)))
(check "MapPhysicalMemory at an address off a page" (call #'svc-map-physical-memory (+ +t-alias+ 4) #x1000) #xCC01)
(check "MapPhysicalMemory of size 0" (call #'svc-map-physical-memory +t-alias+ 0) #xCA01)
(check "MapPhysicalMemory of a range that wraps" (call #'svc-map-physical-memory #xFFFFFFFFFFFFF000 #x2000) #xDC01)
(check "MapPhysicalMemory in the heap region" (call #'svc-map-physical-memory +h+ #x1000) #xDC01)
(setq *npdm-sysres* 0)
(check "MapPhysicalMemory with no system resource" (call #'svc-map-physical-memory +t-alias+ #x1000) #xFA01)
(setq *npdm-sysres* #x1000000)
(check "MapPhysicalMemory of 2 MiB" (call #'svc-map-physical-memory +t-alias+ #x200000) 0)
(check "  the pages: Normal RW" (query +t-alias+) (list 0 +t-alias+ #x200000 5 0 3))
(check "  the memory used" (used) #x1308000)
(check "the same 2 MiB again: nothing more to map" (call #'svc-map-physical-memory +t-alias+ #x200000) 0)
(check "  the memory used" (used) #x1308000)
(check "2 MiB from 1 MiB in: the free half mapped" (call #'svc-map-physical-memory (+ +t-alias+ #x100000) #x200000) 0)
(check "  the memory used" (used) #x1408000)
(check "3300 MiB more: past the budget" (call #'svc-map-physical-memory (+ +t-alias+ (mib 16)) (mib 3300)) #x10801)
(check "a heap of 3266 MiB beside the 3 MiB mapped: past the budget" (heap (mib 3266)) '(#x10801 0))
(ww32 (+ +t-alias+ #x1000) #x5A5A5A5A)
(check "a page Uncached" (call #'svc-set-memory-attribute (+ +t-alias+ #x1000) #x1000 8 8) 0)
(check "UnmapPhysicalMemory over the Uncached page" (call #'svc-unmap-physical-memory +t-alias+ #x300000) #xD401)
(call #'svc-set-memory-attribute (+ +t-alias+ #x1000) #x1000 8 0)
(check "UnmapPhysicalMemory of the 3 MiB and 1 MiB free after them"
       (call #'svc-unmap-physical-memory +t-alias+ #x400000) 0)
(check "  the pages read as zero" (wr32 (+ +t-alias+ #x1000)) 0)
(check "  the memory used" (used) #x1108000)
(check "  the pages free" (query +t-alias+) (list 0 #x08008000 (- +t-end+ #x08008000) 0 0 0))
;; SetGpuMemoryAttribute (svc_mem.c, svc_set_gpu_mem_attr): only GpuSharable (0x20) and GpuShared (0x40)
(check "a heap of 2 MiB" (heap #x200000) (list 0 +h+))
(check "SetGpuMemoryAttribute GpuSharable" (call #'svc-set-gpu-memory-attribute +h+ #x1000 #x20 #x20) 0)
(check "  the page" (query +h+) (list 0 +h+ #x1000 5 #x20 3))
(check "SetGpuMemoryAttribute GpuShared, GpuSharable off" (call #'svc-set-gpu-memory-attribute +h+ #x1000 #x60 #x40) 0)
(check "  the page" (query +h+) (list 0 +h+ #x1000 5 #x40 3))
(check "SetGpuMemoryAttribute Uncached" (call #'svc-set-gpu-memory-attribute +h+ #x1000 8 8) #xE801)
(check "SetGpuMemoryAttribute, an attribute out of the mask" (call #'svc-set-gpu-memory-attribute +h+ #x1000 #x20 #x40)
       #xE801)
(check "SetGpuMemoryAttribute on the text" (call #'svc-set-gpu-memory-attribute #x08000000 #x1000 #x20 #x20) #xD401)
(check "SetGpuMemoryAttribute, both off" (progn (call #'svc-set-gpu-memory-attribute +h+ #x1000 #x60 0) (query +h+))
       (list 0 +h+ #x200000 5 0 3))
;; SendSyncRequestWithUserBuffer's buffer ([SCARLETNX] ipc.c, ipc_user_buffer): whole pages of one state that allows
;; IPC user buffers (Normal does, Stack does not), RW, with no attribute
(defun ubuf (a size) (call #'os.horizon.ipc::svc-send-sync-request-with-user-buffer a size 0))
(check "SendSyncRequestWithUserBuffer at an address off a page" (ubuf (+ +h+ 8) #x1000) #xCC01)
(check "SendSyncRequestWithUserBuffer of 0x800 bytes" (ubuf +h+ #x800) #xCA01)
(check "SendSyncRequestWithUserBuffer in the main stack" (ubuf #x07F00000 #x1000) #xD401)
(call #'svc-set-memory-permission (+ +h+ #x1000) #x1000 1)
(check "SendSyncRequestWithUserBuffer over a page made R" (ubuf +h+ #x2000) #xD401)
(call #'svc-set-memory-permission (+ +h+ #x1000) #x1000 3)
(check "the buffer of 2 heap pages: the check passes" (vm-ipc-user-buffer +h+ #x2000) 0)
(check "  and the request on handle 0 is the session's refusal" (ubuf +h+ #x2000) #xE401)
;; MapProcessMemory and UnmapProcessMemory (svc_mem.c, check_process_memory and svc_map_process_memory): a view of
;; the process's own memory, SharedCode RW (type 0xF), the source as it was; the bytes written through the view go
;; to the source at the unmap. The process is the pseudo-handle 0xFFFF8001; InvalidHandle 114 = E401
(defconstant +t-view+ +t-free+)
(defconstant +t-self+ #xFFFF8001)
(let ((word (wr32 #x08000000)))
  (ww32 #x08000000 #x14000001)
  (check "MapProcessMemory with a thread's pseudo-handle"
         (call #'svc-map-process-memory +t-view+ #xFFFF8000 #x08000000 #x2000) #xE401)
  (check "MapProcessMemory into the heap region" (call #'svc-map-process-memory +h+ +t-self+ #x08000000 #x2000) #xDC01)
  (check "MapProcessMemory of free memory" (call #'svc-map-process-memory +t-view+ +t-self+ #x10000000 #x2000) #xD401)
  (check "MapProcessMemory at an address off a page"
         (call #'svc-map-process-memory (+ +t-view+ 4) +t-self+ #x08000000 #x2000) #xCC01)
  (check "MapProcessMemory of the text" (call #'svc-map-process-memory +t-view+ +t-self+ #x08000000 #x2000) 0)
  (check "  the view: SharedCode RW" (query +t-view+) (list 0 +t-view+ #x2000 #xF 0 3))
  (check "  the text as it was" (query #x08000000) '(0 #x08000000 #x3000 3 0 5))
  (check "  the view's first word, the text's" (wr32 +t-view+) #x14000001)
  (check "MapProcessMemory to the view again" (call #'svc-map-process-memory +t-view+ +t-self+ #x08000000 #x2000)
         #xD401)
  (ww32 +t-view+ #xD503201F)
  (check "UnmapProcessMemory of free memory"
         (call #'svc-unmap-process-memory (+ +t-view+ #x10000) +t-self+ #x08000000 #x2000) #xD401)
  (check "UnmapProcessMemory" (call #'svc-unmap-process-memory +t-view+ +t-self+ #x08000000 #x2000) 0)
  (check "  the text's first word, written through the view" (wr32 #x08000000) #xD503201F)
  (check "  the view's place free" (subseq (query +t-view+) 3) (list 0 0 0))
  (ww32 #x08000000 word))
;; MapProcessCodeMemory, SetProcessMemoryPermission and UnmapProcessCodeMemory (svc_mem.c,
;; svc_map_process_code_memory, svc_set_process_mem_perm, svc_unmap_process_code_memory): the view AliasCode (8) with
;; no permission, the source Locked with none; RW makes AliasCode AliasCodeData (9), which the call no longer takes;
;; an unmap of a part of the view keeps the rest
(ww32 +h+ #x11111111) (ww32 (+ +h+ #x2000) #x22222222)
(check "MapProcessCodeMemory into the kernel's region"
       (call #'svc-map-process-code-memory +t-self+ #x1380000000 +h+ #x4000) #xD401)
(check "MapProcessCodeMemory into the heap region"
       (call #'svc-map-process-code-memory +t-self+ (+ +h+ #x100000) +h+ #x4000) #xD401)
(check "MapProcessCodeMemory with handle 0" (call #'svc-map-process-code-memory 0 +t-view+ +h+ #x4000) #xE401)
(check "MapProcessCodeMemory of the text (not Normal)"
       (call #'svc-map-process-code-memory +t-self+ +t-view+ #x08000000 #x2000) #xD401)
(check "MapProcessCodeMemory of 4 heap pages" (call #'svc-map-process-code-memory +t-self+ +t-view+ +h+ #x4000) 0)
(check "  the view: AliasCode, no permission" (query +t-view+) (list 0 +t-view+ #x4000 8 0 0))
(check "  the source: Normal, Locked, no permission" (query +h+) (list 0 +h+ #x4000 5 1 0))
(check "  the view's first word" (wr32 +t-view+) #x11111111)
(check "MapProcessCodeMemory of the source again"
       (call #'svc-map-process-code-memory +t-self+ (+ +t-view+ #x100000) +h+ #x4000) #xD401)
(check "SetProcessMemoryPermission RX on the view" (call #'svc-set-process-memory-permission +t-self+ +t-view+ #x4000 5)
       0)
(check "  then" (query +t-view+) (list 0 +t-view+ #x4000 8 0 5))
(check "SetProcessMemoryPermission W" (call #'svc-set-process-memory-permission +t-self+ +t-view+ #x1000 2) #xD801)
(check "SetProcessMemoryPermission on the heap (no FlagCode)"
       (call #'svc-set-process-memory-permission +t-self+ (+ +h+ #x10000) #x1000 1) #xD401)
(check "SetProcessMemoryPermission with handle 0" (call #'svc-set-process-memory-permission 0 +t-view+ #x1000 1)
       #xE401)
(check "SetProcessMemoryPermission RW on the view's first page"
       (call #'svc-set-process-memory-permission +t-self+ +t-view+ #x1000 3) 0)
(check "  then: AliasCodeData RW" (query +t-view+) (list 0 +t-view+ #x1000 9 0 3))
(check "  RX on it again" (call #'svc-set-process-memory-permission +t-self+ +t-view+ #x1000 5) #xD401)
(check "UnmapProcessCodeMemory of the view's second page"
       (call #'svc-unmap-process-code-memory +t-self+ (+ +t-view+ #x1000) (+ +h+ #x1000) #x1000) 0)
(check "  its place free" (subseq (query (+ +t-view+ #x1000)) 3) (list 0 0 0))
(check "  its source: Normal RW" (query (+ +h+ #x1000)) (list 0 (+ +h+ #x1000) #x1000 5 0 3))
(check "UnmapProcessCodeMemory of the third page with the fourth's source"
       (call #'svc-unmap-process-code-memory +t-self+ (+ +t-view+ #x2000) (+ +h+ #x3000) #x1000) #xDC01)
(check "UnmapProcessCodeMemory of the freed page"
       (call #'svc-unmap-process-code-memory +t-self+ (+ +t-view+ #x1000) (+ +h+ #x1000) #x1000) #xD401)
(ww32 (+ +t-view+ #x2000) #x33333333)
(check "UnmapProcessCodeMemory of the last two pages"
       (call #'svc-unmap-process-code-memory +t-self+ (+ +t-view+ #x2000) (+ +h+ #x2000) #x2000) 0)
(check "  the word written through the view, in the source" (wr32 (+ +h+ #x2000)) #x33333333)
(check "UnmapProcessCodeMemory of the first page"
       (call #'svc-unmap-process-code-memory +t-self+ +t-view+ +h+ #x1000) 0)
(check "  the heap one block again" (query +h+) (list 0 +h+ #x200000 5 0 3))
(check "  the table of code views empty" (loop for i below cv-max always (= (aref *cv-size* i) 0)) t)
;; CreateCodeMemory and ControlCodeMemory (svc_mem.c, svc_codemem_new_impl and svc_codemem_control): the source
;; Locked with no permission; the owner GeneratedCode (0x14) RW, the slave CodeOut (0x15) R or RX; the owner's bytes
;; go back to the source at its unmap; the last handle's close frees both and the source
(defconstant +t-owner+ +t-free+)
(defconstant +t-slave+ (+ +t-free+ #x100000))
(ww32 +h+ #x44444444)
(check "CreateCodeMemory at an address off a page" (call #'svc-create-code-memory 0 (+ +h+ 4) #x2000) #xCC01)
(check "CreateCodeMemory of free memory" (call #'svc-create-code-memory 0 (+ +h+ #x400000) #x2000) #xD401)
(check "CreateCodeMemory of 2 heap pages" (call #'svc-create-code-memory 0 +h+ #x2000) 0)
(let ((h (x 1)))
  (flet ((ctl (op a size perm) (call #'svc-control-code-memory h op a size perm)))
    (check "  the source: Normal, Locked, no permission" (query +h+) (list 0 +h+ #x2000 5 1 0))
    (check "  another of the same pages" (call #'svc-create-code-memory 0 +h+ #x2000) #xD401)
    (check "ControlCodeMemory with handle 0" (call #'svc-control-code-memory 0 0 +t-owner+ #x2000 3) #xE401)
    (check "MapOwner with R" (ctl 0 +t-owner+ #x2000 1) #xD801)
    (check "MapSlave with RW" (ctl 1 +t-slave+ #x2000 3) #xD801)
    (check "operation 4" (ctl 4 +t-owner+ #x2000 3) #xF001)
    (check "MapOwner into the heap region" (ctl 0 (+ +h+ #x100000) #x2000 3) #xDC01)
    (check "MapOwner of another size" (ctl 0 +t-owner+ #x1000 3) #xCA01)
    (check "MapOwner" (ctl 0 +t-owner+ #x2000 3) 0)
    (check "  the owner: GeneratedCode RW" (query +t-owner+) (list 0 +t-owner+ #x2000 #x14 0 3))
    (check "  its first word" (wr32 +t-owner+) #x44444444)
    (check "MapOwner again" (ctl 0 (+ +t-owner+ #x10000) #x2000 3) #xFA01)
    (ww32 +t-owner+ #x55555555)
    (check "MapSlave RX" (ctl 1 +t-slave+ #x2000 5) 0)
    (check "  the slave: CodeOut RX" (query +t-slave+) (list 0 +t-slave+ #x2000 #x15 0 5))
    (check "  its first word, the owner's" (wr32 +t-slave+) #x55555555)
    (check "UnmapOwner at another address" (ctl 2 (+ +t-owner+ #x10000) #x2000 0) #xD401)
    (check "UnmapOwner" (ctl 2 +t-owner+ #x2000 0) 0)
    (check "  the source's first word, written through the owner" (wr32 +h+) #x55555555)
    (check "  the owner's place free" (subseq (query +t-owner+) 3) (list 0 0 0))
    (check "the handle closed" (handle-close h) 0)
    (check "  the slave's place free" (subseq (query +t-slave+) 3) (list 0 0 0))
    (check "  the heap one block again" (query +h+) (list 0 +h+ #x200000 5 0 3))))
(check "the heap freed" (heap 0) (list 0 +h+))
;; the process's data cache, KernelDebug and ChangeKernelTraceState: Success or nothing, as ScarletNX's
(check "FlushProcessDataCache" (call #'svc-flush-process-data-cache +t-self+ +h+ #x1000) 0)
(check "StoreProcessDataCache" (call #'svc-store-process-data-cache 0 0 0) 0)
(check "InvalidateProcessDataCache" (call #'svc-invalidate-process-data-cache 0 0 0) 0)
(check "KernelDebug: X0 as it was" (call #'svc-kernel-debug 7 1 2 3) 7)
(check "ChangeKernelTraceState: X0 as it was" (call #'svc-change-kernel-trace-state 1) 1)
;; SetThreadActivity and GetThreadContext3 ([SCARLETNX] svc.c, set_thread_activity and get_thread_context) in the
;; deterministic mode: a paused thread is not picked; its context at 0x320 bytes, x0-x30 and sp at 0, pc at 0x100,
;; pstate at 0x108, V0-V31 at 0x110, fpcr and fpsr at 0x310, tpidr at 0x318; one that waits inside an SVC has only
;; x19-x30, sp and V8-V15, and the SVC as its pc. Busy 122 = F401, InvalidEnumValue 120 = F001
(defconstant +t-ctx+ #x07FF0000)     ; in the main stack
(defun ctx (off) (wr64 (+ +t-ctx+ off)))
(defun gtc (h) (call #'svc-get-thread-context3 +t-ctx+ h))
(defun sta (h a) (call #'svc-set-thread-activity h a))
(let* ((me (thread-new 0 0 0 44 0)) (it (thread-new #x08000000 7 #x07F00000 44 1)) (h (aref *k-handle* it)))
  (thread-start me)
  (setq *thr-current* me)
  (check "the caller in slot 0, the other in slot 1" (list me it) '(0 1))
  (check "SetThreadActivity of a thread not started" (sta h 1) #xFA01)
  (thread-start it)
  (check "SetThreadActivity 2" (sta h 2) #xF001)
  (check "SetThreadActivity of the caller" (sta #xFFFF8000 1) #xF401)
  (check "SetThreadActivity of handle 0" (sta 0 1) #xE401)
  (check "SetThreadActivity 0 of a thread not paused" (sta h 0) #xFA01)
  (check "GetThreadContext3 of a thread not paused" (gtc h) #xFA01)
  (check "GetThreadContext3 of the caller" (gtc #xFFFF8000) #xF401)
  (check "GetThreadContext3 into free memory" (call #'svc-get-thread-context3 #x10000000 h) #xE601)
  (check "SetThreadActivity 1" (sta h 1) 0)
  (check "  again" (sta h 1) #xFA01)
  (setf (aref *thr-state* me) thread-waiting)
  (check "  the pick, with the caller waiting: none" (os-pick) thread-max)
  (setf (aref *thr-state* me) thread-ready)
  (check "GetThreadContext3 of the paused thread, not run yet" (gtc h) 0)
  (check "  x0, its argument; x1; sp; pc, its entry" (list (ctx 0) (ctx 8) (ctx #xF8) (ctx #x100))
         '(7 0 #x07F00000 #x08000000))
  ;; the thread as if it ran to an SVC and waits inside it (os-call moved its pc past the SVC)
  (let ((c (aref *k-cpu* it)))
    (setf (aref (a64-x c) 0) #xAAAA (aref (a64-x c) 19) #x1919 (aref (a64-x c) 30) #x3030
          (aref (a64-v c) 0) 9 (aref (a64-v c) 8) (+ (ash 5 64) 6)
          (a64-pc c) #x08000104 (a64-nzcv c) #b1010 (a64-fpcr c) #x03000000 (a64-fpsr c) #x10 (a64-tpidr c) #x7777))
  (sched-block it wait-addr #x07FFE000 0)
  (check "GetThreadContext3 of the thread inside an SVC" (gtc h) 0)
  (check "  x0 (not kept), x19, lr" (list (ctx 0) (ctx #x98) (ctx #xF0)) '(0 #x1919 #x3030))
  (check "  pc, the SVC; pstate" (list (ctx #x100) (wr32 (+ +t-ctx+ #x108))) '(#x08000100 #xA0000000))
  (check "  V0 (not kept), V8's two halves" (list (ctx #x110) (ctx #x190) (ctx #x198)) '(0 6 5))
  (check "  fpcr, fpsr, tpidr" (list (wr32 (+ +t-ctx+ #x310)) (wr32 (+ +t-ctx+ #x314)) (ctx #x318))
         '(#x03000000 #x10 #x7777))
  (sched-wake it #x1234)
  (check "GetThreadContext3 after its SVC returned" (gtc h) 0)
  (check "  x0 (the SVC's result), V0, pc past the SVC" (list (ctx 0) (ctx #x110) (ctx #x100)) '(#x1234 9 #x08000104))
  (check "SetThreadActivity 0" (sta h 0) 0)
  (setf (aref *thr-state* me) thread-waiting)
  (check "  the pick, with the caller waiting: the thread" (os-pick) it)
  (setf (aref *thr-state* me) thread-ready)
  (check "GetThreadContext3, the thread not paused" (gtc h) #xFA01)
  (thread-exit it)
  (check "SetThreadActivity of a thread that exited" (sta h 1) #xFA01)
  (ww64 +t-ctx+ #xFFFF)
  (check "GetThreadContext3 of a thread that exited: zeros" (list (gtc h) (ctx 0) (ctx #x100)) '(0 0 0))
  ;; SynchronizePreemptionState (thread.c, core_synchronize): the halfword at 0x102 of the caller's TLS
  (ww32 (+ (aref *k-tls* me) #x100) #x12340101)
  (call #'svc-synchronize-preemption-state)
  (check "SynchronizePreemptionState: the TLS's flag at 0x102 cleared" (wr32 (+ (aref *k-tls* me) #x100)) #x101)
  ;; GetResourceLimit{Limit,Current,Peak}Value (svc.c, resource_limit) on GetInfo 9's handle
  (setf (aref (a64-x (cpu0)) 1) 9 (aref (a64-x (cpu0)) 2) 0 (aref (a64-x (cpu0)) 3) 0)
  (svc-get-info (cpu0))
  (let ((rh (x 1)))
    (flet ((lim (fn which) (list (call fn 0 rh which) (x 1))))
      (check "the limits: memory, threads, events, transfer memories, sessions"
             (loop for w below 5 collect (second (lim #'svc-get-resource-limit-limit-value w)))
             (list (mib 3285) 96 800 256 64))
      (check "the limit of resource 5" (first (lim #'svc-get-resource-limit-limit-value 5)) #xF001)
      (check "the limit on a thread's handle" (call #'svc-get-resource-limit-limit-value 0 h 0) #xE401)
      (check "the limit on the process's pseudo-handle" (call #'svc-get-resource-limit-limit-value 0 +t-self+ 0)
             #xE401)
      (check "the current values: memory, threads (the caller), events"
             (loop for w below 3 collect (second (lim #'svc-get-resource-limit-current-value w)))
             (list #x1108000 1 0))
      (check "the peak values, the same"
             (loop for w below 3 collect (second (lim #'svc-get-resource-limit-peak-value w)))
             (list #x1108000 1 0)))))
;; GetSystemTick: the system counter, which does not go back
(let* ((a (call #'svc-get-system-tick)) (b (call #'svc-get-system-tick)))
  (check "GetSystemTick twice: the second not less" (>= b a) t))
;; Break and ReturnFromException ([SCARLETNX] svc.c, svc_break): a reason with bit 31 is a notice; another ends
;; the process (the log names the reason and the info's text)
(put-bytes #x07FFE100 "an assert's text")
(call #'svc-break #x80000000 #x07FFE100 16)
(check "Break with bit 31: the process goes on" *k-exit* 0)
(call #'svc-break 0 #x07FFE100 16)
(check "Break with reason 0: the process ends" *k-exit* 1)
(setq *k-exit* 0)
(call #'svc-return-from-exception #xCAFE)
(check "ReturnFromException: the process ends" *k-exit* 1)
;; More than 96 threads (thread-max 256, handle-max 512) while GetInfo 24 keeps the 96 limit
(kernel-reset)
(setq *thr-current* 0)
(vm-boot +code-base+)
(let* ((me (thread-new 0 0 0 44 0))
       (hs (loop repeat 100
                 collect (let ((s (thread-new 0 0 0 44 0)))
                           (if (< s thread-max) (aref *k-handle* s) 0)))))
  (check "more than 96 threads fit in thread-max" (length hs) 100)
  (check "all 100 handles name thread slots below thread-max"
         (and (notany #'zerop hs) (every (lambda (h) (< (handle-object h handle-thread) thread-max)) hs)) t)
  (check "GetInfo 24 saturates at 0 when live threads pass 96"
         (list (call #'svc-get-info 0 24 +t-self+ 0) (x 1)) '(0 0))
  (mapc #'handle-close hs)
  (handle-close (aref *k-handle* me)))
;; Exception delivery and svcReturnFromException(0) context restoration (UNVERIFIED)
(setf (aref *k-entry* 0) +code-base+)
(let* ((c (cpu0))
       (sp0 #x07FF1008)
       (ctx #x07FF0F80))
  (setf (aref (a64-x c) 0) #x11 (aref (a64-x c) 8) #x88
        (aref (a64-x c) 30) #x08001234 (aref (a64-x c) 31) sp0
        (a64-pc c) #x08000400 (a64-npc c) #x08000404
        (a64-nzcv c) #xA (a64-exc c) +exc-illegal+)
  (let ((ok (horizon-deliver-exception 0 c)))
    (check "exception delivery returns 1" ok 1)
    (check "exception delivery state"
           (list (a64-exc c) (x 0) (x 1) (x 31) (a64-pc c) (aref *k-in-exc* 0))
           (list 0 #x101 ctx ctx +code-base+ 1))
    (check "exception context slots"
           (list (wr64 ctx) (wr64 (+ ctx #x40)) (wr64 (+ ctx #x48))
                 (wr64 (+ ctx #x50)) (wr64 (+ ctx #x58)) (wr32 (+ ctx #x60)))
           (list #x11 #x88 #x08001234 sp0 #x08000400 #xA0000000)))
  (setf (a64-exc c) +exc-illegal+)
  (check "recursive exception delivery refused"
         (list (horizon-deliver-exception 0 c) (a64-exc c))
         (list 0 +exc-illegal+))
  (setf (a64-exc c) 0)
  (ww64 ctx #x22)
  (ww64 (+ ctx #x58) #x08000404)
  (call #'svc-return-from-exception 0)
  (check "ReturnFromException(0) restores context"
         (list (x 0) (x 8) (x 31) (a64-pc c) (a64-nzcv c) (aref *k-in-exc* 0) *k-exit*)
         (list #x22 #x88 sp0 #x08000404 #xA 0 0))
  ;; Emulator refusals ("not described yet") must NOT be delivered as guest exceptions
  (setf (a64-pc c) #x08000408 (a64-npc c) #x0800040C (a64-exc c) +exc-refused+)
  (check "emulator refusal not delivered directly"
         (list (horizon-deliver-exception 0 c) (a64-exc c) (a64-pc c) (x 31) (aref *k-in-exc* 0))
         (list 0 +exc-refused+ #x08000408 sp0 0))
  (os-step 0 4)
  (check "os-step preserves emulator refusal as fault"
         (list (a64-exc c) (os-fault-p 0) (a64-pc c) (x 31) (aref *k-in-exc* 0))
         (list +exc-refused+ t #x08000408 sp0 0))
  ;; BRK #0 executes as +exc-breakpoint+ and delivers ExceptionInstruction (#x105), not BadSVC (#x301)
  (ww32 #x08000410 #xD4200000)
  (setf (aref (a64-x c) 0) #x33 (a64-pc c) #x08000410 (a64-npc c) #x08000414 (a64-exc c) 0)
  (os-step 0 1)
  (check "BRK exception delivery via os-step"
         (list (a64-exc c) (os-fault-p 0) (x 0) (x 1) (x 31) (a64-pc c) (aref *k-in-exc* 0) (wr64 (+ ctx #x58)))
         (list 0 nil #x105 ctx ctx +code-base+ 1 #x08000410))
  (call #'svc-return-from-exception 0)
  (check "ReturnFromException(0) restores after BRK"
         (list (x 0) (x 31) (a64-pc c) (aref *k-in-exc* 0) *k-exit*)
         (list #x33 sp0 #x08000410 0 0)))
(let* ((rcp (call #'svc-create-io-pool 0 0))
       (ph (wrap 32 (x 1)))
       (rcw (call #'svc-create-io-region 0 ph #xFFFFFFFFFFFFF000 #x2000 0 perm-rw)))
  (check "CreateIoRegion rejects physical-address+size wrap" (list rcp rcw) (list rc-ok rc-invalid-memory-region))
  (handle-close ph))
(format t "~D wrong~%" *fails*)
