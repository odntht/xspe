;;;; krnl.lisp - xboxkrnl.exe and xam.xex ordinal HLE dispatch and thunk installation.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Ordinals follow public Xbox 360 kernel / XAM export tables ([XENIA], [FREE60]).
;;;; Calling convention: PowerPC64 big-endian (r3..r10 arguments, r3 return value).
;;;; Thunks live at +hle-thunk-base+ + slot*8 (8 bytes each: hletrap <slot>; blr).

(in-package :sys.x360)

(defconstant +lib-xboxkrnl+ 1)
(defconstant +lib-xam+      2)

;; NTSTATUS codes
(defconstant +status-success+           #x00000000)
(defconstant +status-unsuccessful+      #xC0000001)
(defconstant +status-not-implemented+   #xC0000002)
(defconstant +status-no-memory+         #xC0000017)
(defconstant +status-invalid-parameter+ #xC000000D)
(defconstant +error-device-not-conn+    1167)

;; xboxkrnl.exe ordinals ([XENIA], [FREE60])
(defconstant +ord-dbg-breakpoint+             1)
(defconstant +ord-dbg-breakpoint-status+      2)
(defconstant +ord-dbg-print+                  3)
(defconstant +ord-ex-console-game-region+     11)
(defconstant +ord-ex-create-thread+           12)
(defconstant +ord-ex-terminate-thread+        13)
(defconstant +ord-ex-get-xconfig-setting+     15)
(defconstant +ord-ke-delay-exec-thread+       98)
(defconstant +ord-ke-get-cur-proc-type+       102)
(defconstant +ord-ke-query-perf-freq+         114)
(defconstant +ord-ke-query-sys-time+          115)
(defconstant +ord-ke-set-base-prio-thread+    129)
(defconstant +ord-ke-set-affinity-thread+     131)
(defconstant +ord-ke-timestamp-bundle+        141)
(defconstant +ord-ke-tls-alloc+               154)
(defconstant +ord-ke-tls-free+                155)
(defconstant +ord-ke-tls-get-value+           156)
(defconstant +ord-ke-tls-set-value+           157)
(defconstant +ord-mm-alloc-phys+              177)
(defconstant +ord-mm-alloc-phys-ex+           178)
(defconstant +ord-mm-free-phys+               185)
(defconstant +ord-mm-get-phys-addr+           190)
(defconstant +ord-mm-query-alloc-size+        196)
(defconstant +ord-mm-query-statistics+        197)
(defconstant +ord-nt-alloc-virt+              204)
(defconstant +ord-nt-free-virt+               220)
(defconstant +ord-nt-yield-execution+         252)
(defconstant +ord-rtl-init-ansi-string+       299)
(defconstant +ord-rtl-init-unicode-string+    300)
(defconstant +ord-xbox-krnl-version+          342)
(defconstant +ord-xbox-hardware-info+         344)
(defconstant +ord-xex-check-priv+             402)
(defconstant +ord-xex-get-module-handle+      405)
(defconstant +ord-xex-get-proc-addr+          407)
(defconstant +ord-vd-global-device+           439)
(defconstant +ord-vd-global-xam-device+       440)
(defconstant +ord-vd-get-cur-display-info+    443)
(defconstant +ord-vd-init-engines+            445)
(defconstant +ord-vd-init-ring-buffer+        446)
(defconstant +ord-vd-init-scaler-cmd-buf+     447)
(defconstant +ord-vd-persist-display+         450)
(defconstant +ord-vd-query-video-flags+       451)
(defconstant +ord-vd-query-video-mode+        452)
(defconstant +ord-vd-set-display-mode+        456)
(defconstant +ord-vd-swap+                    461)
(defconstant +ord-vd-enable-clock-gating+     462)
(defconstant +ord-vd-set-gfx-irq-cb+          466)

;; xam.xex ordinals ([XENIA], [FREE60])
(defconstant +xam-input-get-caps+             400)
(defconstant +xam-input-get-state+            401)
(defconstant +xam-input-set-state+            402)
(defconstant +xam-get-system-version+         522)
(defconstant +xam-loader-terminate-title+     651)
(defconstant +xam-notify-create-listener+     656)

;; Exported kernel data offsets inside +kdata-base+
(defconstant +kdata-krnl-version+   #x0000)
(defconstant +kdata-hw-info+        #x0010)
(defconstant +kdata-ts-bundle+      #x0030)
(defconstant +kdata-game-region+    #x0050)
(defconstant +kdata-vd-device+      #x0060)
(defconstant +kdata-vd-xam-device+  #x0080)
(defconstant +kdata-unknown-export+ #x0100)

(defconstant +max-thunks+ 512)
(defconstant +max-tls+    64)
(defconstant +dbg-cap+    1024)

(declaim (type u32 *thunk-count* *next-thread-id* *next-handle* *dbg-len* *xinput-packet*)
         (type u64 *krnl-calls* *krnl-unknown-calls*)
         (type (simple-array (unsigned-byte 8) (512)) *thunk-lib*)
         (type (simple-array (unsigned-byte 16) (512)) *thunk-ord*)
         (type (simple-array (unsigned-byte 8) (64)) *tls-used*)
         (type (simple-array (unsigned-byte 32) (64)) *tls-val*)
         (type (simple-array (unsigned-byte 8) (1024)) *dbg-buf*))
(defparameter *thunk-count* 0)
(defparameter *next-thread-id* 1)
(defparameter *next-handle* #x80000100)
(defparameter *dbg-len* 0)
(defparameter *xinput-packet* 1)
(defparameter *krnl-calls* 0)
(defparameter *krnl-unknown-calls* 0)
(defparameter *thunk-lib* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thunk-ord* (make-array 512 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *tls-used* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *tls-val* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *dbg-buf* (make-array 1024 :element-type '(unsigned-byte 8) :initial-element 0))

(defun krnl-init-kdata ()
  "Populate kernel exported data structures in +kdata-base+."
  ;; XboxKrnlVersion: major=2, minor=0, build=17559, qfe=0
  (let ((va (+ +kdata-base+ +kdata-krnl-version+)))
    (declare (type u32 va))
    (mem-write 16 va 2)
    (mem-write 16 (+ va 2) 0)
    (mem-write 16 (+ va 4) 17559)
    (mem-write 16 (+ va 6) 0))
  ;; XboxHardwareInfo: flags=#x00000020, num_cpus=6, pcibridge/reserved=0
  (let ((va (+ +kdata-base+ +kdata-hw-info+)))
    (declare (type u32 va))
    (mem-write 32 va #x00000020)
    (mem-write 8 (+ va 4) 6)
    (mem-write 8 (+ va 5) 0)
    (mem-write 8 (+ va 6) 0)
    (mem-write 8 (+ va 7) 0))
  ;; KeTimeStampBundle: initial tick count and system time
  (let ((va (+ +kdata-base+ +kdata-ts-bundle+)))
    (declare (type u32 va))
    (mem-write 64 va #x01D0000000000000)
    (mem-write 64 (+ va 8) 0)
    (mem-write 32 (+ va 16) 0))
  ;; ExConsoleGameRegion: #x00FF (North America / region-free)
  (mem-write 32 (+ +kdata-base+ +kdata-game-region+) #x000000FF)
  ;; VdGlobalDevice / VdGlobalXamDevice placeholders
  (mem-write 32 (+ +kdata-base+ +kdata-vd-device+) (+ +kdata-base+ +kdata-vd-device+ 4))
  (mem-write 32 (+ +kdata-base+ +kdata-vd-xam-device+) (+ +kdata-base+ +kdata-vd-xam-device+ 4))
  nil)

(defun krnl-reset ()
  (setq *thunk-count* 0
        *next-thread-id* 1
        *next-handle* #x80000100
        *dbg-len* 0
        *xinput-packet* 1
        *krnl-calls* 0
        *krnl-unknown-calls* 0)
  (dotimes (i +max-thunks+)
    (setf (aref *thunk-lib* i) 0
          (aref *thunk-ord* i) 0))
  (dotimes (i +max-tls+)
    (setf (aref *tls-used* i) 0
          (aref *tls-val* i) 0))
  (krnl-init-kdata)
  nil)

(defun krnl-thunk-addr (lib-id ordinal)
  "Return (or install) an 8-byte HLE thunk (hletrap <slot>; blr) for LIB-ID and ORDINAL."
  (declare (type u8 lib-id) (type u16 ordinal))
  ;; Reuse an existing slot if already registered (slots are 1-based; 0 = empty)
  (let ((n *thunk-count*))
    (declare (type u32 n))
    (dotimes (i n)
      (let ((slot (+ i 1)))
        (declare (type u32 slot))
        (when (and (< slot +max-thunks+)
                   (= (aref *thunk-lib* slot) lib-id)
                   (= (aref *thunk-ord* slot) ordinal))
          (return-from krnl-thunk-addr (wrap 32 (+ +hle-thunk-base+ (* slot 8))))))))
  (when (>= (+ *thunk-count* 1) +max-thunks+)
    (return-from krnl-thunk-addr 0))
  (setq *thunk-count* (+ *thunk-count* 1))
  (let* ((slot *thunk-count*)
         (va (wrap 32 (+ +hle-thunk-base+ (* slot 8)))))
    (declare (type u32 slot va))
    (setf (aref *thunk-lib* slot) lib-id
          (aref *thunk-ord* slot) ordinal)
    ;; Primary opcode 1 (hletrap slot) followed by blr (#x4E800020)
    (mem-write 32 va (logior #x04000000 (logand slot #x03FFFFFF)))
    (mem-write 32 (wrap 32 (+ va 4)) #x4E800020)
    va))

(defun krnl-export-data-addr (lib-id ordinal)
  "Return guest VA of a kernel/XAM data export variable."
  (declare (type u8 lib-id) (type u16 ordinal))
  (cond ((and (= lib-id +lib-xboxkrnl+) (= ordinal +ord-xbox-krnl-version+))
         (+ +kdata-base+ +kdata-krnl-version+))
        ((and (= lib-id +lib-xboxkrnl+) (= ordinal +ord-xbox-hardware-info+))
         (+ +kdata-base+ +kdata-hw-info+))
        ((and (= lib-id +lib-xboxkrnl+) (= ordinal +ord-ke-timestamp-bundle+))
         (+ +kdata-base+ +kdata-ts-bundle+))
        ((and (= lib-id +lib-xboxkrnl+) (= ordinal +ord-ex-console-game-region+))
         (+ +kdata-base+ +kdata-game-region+))
        ((and (= lib-id +lib-xboxkrnl+) (= ordinal +ord-vd-global-device+))
         (+ +kdata-base+ +kdata-vd-device+))
        ((and (= lib-id +lib-xboxkrnl+) (= ordinal +ord-vd-global-xam-device+))
         (+ +kdata-base+ +kdata-vd-xam-device+))
        (t (+ +kdata-base+ +kdata-unknown-export+))))

(defun dbg-capture-cstr (va)
  "Copy a NUL-terminated guest string at VA into *dbg-buf*."
  (declare (type u32 va))
  (when (= va 0) (return-from dbg-capture-cstr 0))
  (let ((i 0))
    (declare (type u32 i))
    (loop
      (when (>= i 256) (return))
      (let ((ch (mem-read 8 (wrap 32 (+ va i)))))
        (declare (type u8 ch))
        (when (= ch 0) (return))
        (when (< *dbg-len* +dbg-cap+)
          (setf (aref *dbg-buf* *dbg-len*) ch)
          (setq *dbg-len* (+ *dbg-len* 1)))
        (setq i (+ i 1))))
    i))

(defun x360-cstr-len (va)
  (declare (type u32 va))
  (if (= va 0) 0 (cstr-len va 4096)))

(defun x360-wstr-len (va)
  (declare (type u32 va))
  (when (= va 0) (return-from x360-wstr-len 0))
  (let ((n 0))
    (declare (type u32 n))
    (loop
      (when (or (>= n 4096) (= (mem-read 16 (wrap 32 (+ va (* n 2)))) 0))
        (return n))
      (setq n (+ n 1)))))

(defun krnl-set-r3 (cpu val)
  (declare (type ppu cpu) (type u64 val))
  (setf (aref (ppu-gpr cpu) 3) val)
  nil)

;;; ---- Declarative :ppc64-elf ordinal HLE hooks (src/core/hook.lisp) -------------------------

(defconstant +xam-thunk-base+ (+ +hle-thunk-base+ #x10000))

(define-swi-hook-macro defx360-krnl
  :abi :ppc64-elf
  :at +hle-thunk-base+
  :selector "R11"
  :selector-mask #xFFFF
  :prefix "X360/KRNL-"
  :package :sys.x360
  :outcomes (:go :ended)
  :cpu-sym cpu
  :cpu-type ppu
  :arg-type u32
  :reg-form (lambda (idx) `(wrap 32 (aref (ppu-gpr cpu) ,(+ 3 idx))))
  :stack-form (lambda (off) `(mem-read 32 (wrap 32 (+ (wrap 32 (aref (ppu-gpr cpu) 1)) 48 ,off))))
  :ret-form (lambda (place val) (declare (ignore place)) `(krnl-set-r3 cpu ,val)))

(define-swi-hook-macro defx360-xam
  :abi :ppc64-elf
  :at +xam-thunk-base+
  :selector "R11"
  :selector-mask #xFFFF
  :prefix "X360/XAM-"
  :package :sys.x360
  :outcomes (:go :ended)
  :cpu-sym cpu
  :cpu-type ppu
  :arg-type u32
  :reg-form (lambda (idx) `(wrap 32 (aref (ppu-gpr cpu) ,(+ 3 idx))))
  :stack-form (lambda (off) `(mem-read 32 (wrap 32 (+ (wrap 32 (aref (ppu-gpr cpu) 1)) 48 ,off))))
  :ret-form (lambda (place val) (declare (ignore place)) `(krnl-set-r3 cpu ,val)))

;;; ---- xboxkrnl.exe ordinals -----------------------------------------------------------------

(defx360-krnl (+ord-dbg-breakpoint+ +ord-dbg-breakpoint-status+) "xboxkrnl::DbgBreakPoint" :ret :u32 :args ()
  0)

(defx360-krnl +ord-dbg-print+ "xboxkrnl::DbgPrint" :ret :u32 :args ((fmt :addr))
  (dbg-capture-cstr fmt)
  +status-success+)

(defx360-krnl +ord-ex-create-thread+ "xboxkrnl::ExCreateThread" :ret :u32
  :args ((p-hdl :addr) (stack-sz :u32) (p-tid :addr))
  (let ((tid *next-thread-id*)
        (hdl *next-handle*))
    (declare (type u32 tid hdl))
    (setq *next-thread-id* (+ *next-thread-id* 1)
          *next-handle* (+ *next-handle* 4))
    (when (/= p-hdl 0) (mem-write 32 p-hdl hdl))
    (when (/= p-tid 0) (mem-write 32 p-tid tid))
    +status-success+))

(defx360-krnl +ord-ex-terminate-thread+ "xboxkrnl::ExTerminateThread" :ret :u32
  :args ((code :u32)) :outcomes (:ended)
  (setq *exit-code* code
        *x360-stop* 2)
  +status-success+)

(defx360-krnl +ord-ex-get-xconfig-setting+ "xboxkrnl::ExGetXConfigSetting" :ret :u32
  :args ((category :u32) (setting :u32) (buf :addr) (buf-size :u32) (req-size :addr))
  (when (and (/= buf 0) (>= buf-size 4))
    (mem-write 32 buf 1))
  (when (/= req-size 0)
    (mem-write 32 req-size 4))
  +status-success+)

(defx360-krnl +ord-ke-delay-exec-thread+ "xboxkrnl::KeDelayExecutionThread" :ret :u32 :args ()
  (setq *now* (+ *now* 1000))
  +status-success+)

(defx360-krnl +ord-ke-get-cur-proc-type+ "xboxkrnl::KeGetCurrentProcessType" :ret :u32 :args ()
  1) ; title/user process

(defx360-krnl +ord-ke-query-perf-freq+ "xboxkrnl::KeQueryPerformanceFrequency" :ret :u64 :args ()
  +tb-hz+)

(defx360-krnl +ord-ke-query-sys-time+ "xboxkrnl::KeQuerySystemTime" :ret :u32 :args ((p-ft :addr))
  (when (/= p-ft 0)
    ;; 100-ns ticks since 1601-01-01 base + virtual microseconds * 10
    (let ((ft (+ #x01D0000000000000 (* (x360-clock-usec) 10))))
      (declare (type u64 ft))
      (mem-write 64 p-ft ft)
      (mem-write 64 (+ +kdata-base+ +kdata-ts-bundle+) ft)))
  +status-success+)

(defx360-krnl (+ord-ke-set-base-prio-thread+ +ord-ke-set-affinity-thread+)
  "xboxkrnl::KeSetThreadSched" :ret :u32 :args ()
  0)

(defx360-krnl +ord-ke-tls-alloc+ "xboxkrnl::KeTlsAlloc" :ret :u32 :args ()
  (let ((found #xFFFFFFFF))
    (declare (type u32 found))
    (dotimes (i +max-tls+)
      (when (= (aref *tls-used* i) 0)
        (setf (aref *tls-used* i) 1
              (aref *tls-val* i) 0)
        (setq found i)
        (return)))
    found))

(defx360-krnl +ord-ke-tls-free+ "xboxkrnl::KeTlsFree" :ret :u32 :args ((idx :u32))
  (if (< idx +max-tls+)
      (progn
        (setf (aref *tls-used* idx) 0
              (aref *tls-val* idx) 0)
        1)
      0))

(defx360-krnl +ord-ke-tls-get-value+ "xboxkrnl::KeTlsGetValue" :ret :u32 :args ((idx :u32))
  (if (and (< idx +max-tls+) (= (aref *tls-used* idx) 1))
      (aref *tls-val* idx)
      0))

(defx360-krnl +ord-ke-tls-set-value+ "xboxkrnl::KeTlsSetValue" :ret :u32 :args ((idx :u32) (val :u32))
  (if (and (< idx +max-tls+) (= (aref *tls-used* idx) 1))
      (progn
        (setf (aref *tls-val* idx) val)
        1)
      0))

(defx360-krnl +ord-mm-alloc-phys+ "xboxkrnl::MmAllocatePhysicalMemory" :ret :addr
  :args ((access :u32) (size :u32))
  (x360-phys-alloc size #x1000))

(defx360-krnl +ord-mm-alloc-phys-ex+ "xboxkrnl::MmAllocatePhysicalMemoryEx" :ret :addr
  :args ((flags :u32) (size :u32) (protect :u32) (min-addr :u32) (max-addr :u32) (align :u32))
  (let ((al (if (= align 0) #x1000 align)))
    (declare (type u32 al))
    (x360-phys-alloc size al)))

(defx360-krnl +ord-mm-free-phys+ "xboxkrnl::MmFreePhysicalMemory" :ret :u32
  :args ((kind :u32) (base :addr))
  (x360-phys-free base)
  0)

(defx360-krnl +ord-mm-get-phys-addr+ "xboxkrnl::MmGetPhysicalAddress" :ret :u32 :args ((va :addr))
  (x360-phys-translate va))

(defx360-krnl +ord-mm-query-alloc-size+ "xboxkrnl::MmQueryAllocationSize" :ret :u32 :args ((va :addr))
  (x360-alloc-size va))

(defx360-krnl +ord-mm-query-statistics+ "xboxkrnl::MmQueryStatistics" :ret :u32 :args ((p-stat :addr))
  ;; MM_STATISTICS: +0 length, +4 total_phys_pages (512 MiB / 4 KiB = 131072), +8 kernel_pages, +12 avail_pages
  (when (/= p-stat 0)
    (let* ((total (ash +phys-size+ -12))
           (used (ash *phys-used* -12))
           (avail (if (> total used) (- total used) 0)))
      (declare (type u32 total used avail))
      (mem-write 32 (+ p-stat 4) total)
      (mem-write 32 (+ p-stat 8) 4096)
      (mem-write 32 (+ p-stat 12) avail)))
  +status-success+)

(defx360-krnl +ord-nt-alloc-virt+ "xboxkrnl::NtAllocateVirtualMemory" :ret :u32
  :args ((p-base :addr) (p-size :addr))
  (if (or (= p-base 0) (= p-size 0))
      +status-invalid-parameter+
      (let* ((req (mem-read 32 p-size))
             (va (x360-virt-alloc req #x10000)))
        (declare (type u32 req va))
        (if (= va 0)
            +status-no-memory+
            (progn
              (mem-write 32 p-base va)
              (mem-write 32 p-size (x360-alloc-size va))
              +status-success+)))))

(defx360-krnl +ord-nt-free-virt+ "xboxkrnl::NtFreeVirtualMemory" :ret :u32 :args ((p-base :addr))
  (when (/= p-base 0)
    (x360-virt-free (mem-read 32 p-base)))
  +status-success+)

(defx360-krnl +ord-nt-yield-execution+ "xboxkrnl::NtYieldExecution" :ret :u32 :args ()
  +status-success+)

(defx360-krnl +ord-rtl-init-ansi-string+ "xboxkrnl::RtlInitAnsiString" :ret :u32
  :args ((p-str :addr) (cstr :addr))
  (when (/= p-str 0)
    (let ((len (x360-cstr-len cstr)))
      (declare (type u32 len))
      (mem-write 16 p-str (wrap 16 len))
      (mem-write 16 (+ p-str 2) (wrap 16 (if (= cstr 0) 0 (+ len 1))))
      (mem-write 32 (+ p-str 4) cstr)))
  0)

(defx360-krnl +ord-rtl-init-unicode-string+ "xboxkrnl::RtlInitUnicodeString" :ret :u32
  :args ((p-str :addr) (wstr :addr))
  (when (/= p-str 0)
    (let ((bytes (* (x360-wstr-len wstr) 2)))
      (declare (type u32 bytes))
      (mem-write 16 p-str (wrap 16 bytes))
      (mem-write 16 (+ p-str 2) (wrap 16 (if (= wstr 0) 0 (+ bytes 2))))
      (mem-write 32 (+ p-str 4) wstr)))
  0)

(defx360-krnl +ord-xex-check-priv+ "xboxkrnl::XexCheckExecutablePrivilege" :ret :u32 :args ()
  1)

(defx360-krnl +ord-xex-get-module-handle+ "xboxkrnl::XexGetModuleHandle" :ret :u32
  :args ((name :addr) (p-hdl :addr))
  (when (/= p-hdl 0) (mem-write 32 p-hdl +lib-xboxkrnl+))
  +status-success+)

(defx360-krnl +ord-xex-get-proc-addr+ "xboxkrnl::XexGetProcedureAddress" :ret :u32
  :args ((hdl :u32) (ordinal :u32) (p-out :addr))
  (let ((lib (if (= hdl +lib-xam+) +lib-xam+ +lib-xboxkrnl+)))
    (declare (type u8 lib))
    (when (/= p-out 0)
      (mem-write 32 p-out (krnl-thunk-addr lib (wrap 16 ordinal))))
    +status-success+))

(defx360-krnl +ord-vd-get-cur-display-info+ "xboxkrnl::VdGetCurrentDisplayInformation" :ret :u32
  :args ((p-info :addr))
  (when (/= p-info 0)
    (mem-write 32 (+ p-info 0) *fb-w*)
    (mem-write 32 (+ p-info 4) *fb-h*)
    (mem-write 32 (+ p-info 8) *fb-fmt*))
  0)

(defx360-krnl (+ord-vd-init-engines+ +ord-vd-init-ring-buffer+ +ord-vd-init-scaler-cmd-buf+
               +ord-vd-persist-display+ +ord-vd-enable-clock-gating+ +ord-vd-set-gfx-irq-cb+)
  "xboxkrnl::VdInitNoop" :ret :u32 :args ()
  0)

(defx360-krnl +ord-vd-query-video-flags+ "xboxkrnl::VdQueryVideoFlags" :ret :u32 :args ()
  #x00000003) ; widescreen + HD

(defx360-krnl +ord-vd-query-video-mode+ "xboxkrnl::VdQueryVideoMode" :ret :u32 :args ((p-mode :addr))
  ;; XVIDEO_MODE: +0 width, +4 height, +8 interlaced, +12 widescreen, +16 hidef, +20 refresh(f32=60.0), +24 std
  (when (/= p-mode 0)
    (mem-write 32 (+ p-mode 0) *fb-w*)
    (mem-write 32 (+ p-mode 4) *fb-h*)
    (mem-write 32 (+ p-mode 8) 0)
    (mem-write 32 (+ p-mode 12) 1)
    (mem-write 32 (+ p-mode 16) 1)
    (mem-write 32 (+ p-mode 20) #x42700000) ; IEEE float 60.0
    (mem-write 32 (+ p-mode 24) 1))         ; NTSC_M
  0)

(defx360-krnl +ord-vd-set-display-mode+ "xboxkrnl::VdSetDisplayMode" :ret :u32
  :args ((w :u32) (h :u32) (stride :u32) (fmt :u32))
  (when (and (> w 0) (<= w 1920) (> h 0) (<= h 1080))
    (setq *fb-w* w
          *fb-h* h
          *fb-stride* (if (> stride 0) stride w)
          *fb-fmt* (if (<= fmt 1) fmt +fb-fmt-xrgb8888+)))
  0)

(defx360-krnl +ord-vd-swap+ "xboxkrnl::VdSwap" :ret :u32 :args ((fb-va :addr))
  (when (/= fb-va 0)
    (setq *fb-addr* fb-va
          *fb-enabled* 1))
  (setq *vd-swap-count* (+ *vd-swap-count* 1)
        *frames* (+ *frames* 1)
        *frame-done* 1)
  (x360-frame)
  0)

;;; ---- xam.xex ordinals ----------------------------------------------------------------------

(defx360-xam +xam-input-get-caps+ "xam::XamInputGetCapabilities" :ret :u32 :args ((user :u32))
  (if (= user 0) 0 +error-device-not-conn+))

(defx360-xam +xam-input-get-state+ "xam::XamInputGetState" :ret :u32
  :args ((user :u32) (flags :u32) (p-state :addr))
  (if (/= user 0)
      +error-device-not-conn+
      (progn
        (when (/= p-state 0)
          (mem-write 32 p-state *xinput-packet*)
          (mem-write 16 (+ p-state 4) (wrap 16 *pad-buttons*))
          (mem-write 16 (+ p-state 6) 0)
          (mem-write 64 (+ p-state 8) 0))
        (setq *xinput-packet* (+ *xinput-packet* 1))
        0)))

(defx360-xam +xam-input-set-state+ "xam::XamInputSetState" :ret :u32 :args ((user :u32))
  (if (= user 0) 0 +error-device-not-conn+))

(defx360-xam +xam-get-system-version+ "xam::XamGetSystemVersion" :ret :u32 :args ()
  0)

(defx360-xam +xam-loader-terminate-title+ "xam::XamLoaderTerminateTitle" :ret :u32
  :args () :outcomes (:ended)
  (setq *exit-code* 0
        *x360-stop* 2)
  0)

(defx360-xam +xam-notify-create-listener+ "xam::XamNotifyCreateListener" :ret :u32 :args ()
  (let ((hdl *next-handle*))
    (declare (type u32 hdl))
    (setq *next-handle* (+ *next-handle* 4))
    hdl))

;;; ---- Generated dispatchers (DEFINE-SWI-DISPATCH) -------------------------------------------

(define-swi-dispatch krnl-dispatch-xboxkrnl
  :abi :ppc64-elf
  :at +hle-thunk-base+
  :mask #xFFFF
  :cpu-sym cpu
  :cpu-type ppu
  :num-sym ord
  :num-type u16
  :doc "Dispatch an xboxkrnl.exe ordinal call on CPU."
  :otherwise ((setq *krnl-unknown-calls* (+ *krnl-unknown-calls* 1))
              (when (>= *fmt-verbose* 1)
                (say 0 "x360: unimplemented xboxkrnl ordinal " (udec ord)))
              (krnl-set-r3 cpu +status-not-implemented+)))

(define-swi-dispatch krnl-dispatch-xam
  :abi :ppc64-elf
  :at +xam-thunk-base+
  :mask #xFFFF
  :cpu-sym cpu
  :cpu-type ppu
  :num-sym ord
  :num-type u16
  :doc "Dispatch an xam.xex ordinal call on CPU."
  :otherwise ((setq *krnl-unknown-calls* (+ *krnl-unknown-calls* 1))
              (when (>= *fmt-verbose* 1)
                (say 0 "x360: unimplemented xam ordinal " (udec ord)))
              (krnl-set-r3 cpu +status-not-implemented+)))

(defun krnl-dispatch (cpu lib-id ord)
  "Dispatch an ordinal HLE call for LIB-ID (+lib-xboxkrnl+ or +lib-xam+)."
  (declare (type ppu cpu) (type u8 lib-id) (type u16 ord))
  (setq *krnl-calls* (+ *krnl-calls* 1))
  (cond ((= lib-id +lib-xam+) (krnl-dispatch-xam cpu ord))
        (t (krnl-dispatch-xboxkrnl cpu ord)))
  nil)

;;; ---- ISA.PPC trap hooks (redefine ISA.PPC:HLE-TRAP and ISA.PPC:LV2-SYSCALL) ----------------

(defun hle-trap (cpu index)
  (declare (type ppu cpu) (type (unsigned-byte 26) index))
  (let ((slot (wrap 32 index)))
    (declare (type u32 slot))
    (if (and (> slot 0) (<= slot *thunk-count*) (< slot +max-thunks+))
        (krnl-dispatch cpu (aref *thunk-lib* slot) (aref *thunk-ord* slot))
        (progn
          (setq *krnl-unknown-calls* (+ *krnl-unknown-calls* 1))
          (krnl-set-r3 cpu +status-not-implemented+))))
  nil)

(defun lv2-syscall (cpu)
  "Direct PPC64 syscall dispatch: r11 low 16 bits = ordinal, bits 16..23 = lib-id (0/1=xboxkrnl, 2=xam)."
  (declare (type ppu cpu))
  (let* ((r11 (wrap 32 (aref (ppu-gpr cpu) 11)))
         (lib (ldb (byte 8 16) r11))
         (ord (ldb (byte 16 0) r11)))
    (declare (type u32 r11) (type u8 lib) (type u16 ord))
    (krnl-dispatch cpu (if (= lib +lib-xam+) +lib-xam+ +lib-xboxkrnl+) ord))
  nil)
