;;;; state.lisp - the RSX machine: registers, abstract state, memory windows, the FIFO's own state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The RSX's state is its method registers (the last value written to each
;;;; of the 16384 method addresses), the abstract graphics state the methods
;;;; derive from them (GFX, src/core/gfx.lisp), and what the registers cannot
;;;; hold: the transform program and constants, the call return address, the
;;;; draw being collected between SET_BEGIN_END methods.
;;;;
;;;; Memory. The RSX addresses memory by offset within a location:
;;;;   local (CELL_GCM_LOCATION_LOCAL 0, DMA object #xFEED0000)  RSX local
;;;;     memory, at LOCAL-BASE (#xC0000000) in the guest's address space
;;;;   main (CELL_GCM_LOCATION_MAIN 1, DMA object #xFEED0001)  main memory
;;;;     through the IO map; the HLE maps IO offset 0 at IO-BASE, linearly
;;;;   semaphores (#x66606660 read/write, #x66616661 read)  the label area
;;;;     at LABEL-BASE; reports (#x66626660) at LABEL-BASE + #x1400
;;;; The FIFO's GET and PUT are IO offsets. CONTROL is the effective address
;;;; of the CellGcmControl registers: PUT at +0, GET at +4, REF at +8.
;;;;
;;;; IO map. The HLE maps main memory into the IO space in 1 MiB pages
;;;; (cellGcmMapEaIoAddress, cellGcmMapMainMemory): IO-MAP holds the
;;;; effective page of each of the 512 IO pages (#xFFFF unmapped). Until
;;;; the first page is mapped, IO offset 0 is at IO-BASE and the space is
;;;; linear (what the tests set up by hand).
;;;;
;;;; Display. The HLE registers up to 8 display buffers (offsets in local
;;;; memory); a flip method selects one, marks the flip done (FLIP-STATUS 0,
;;;; CELL_GCM_DISPLAY_FLIP_STATUS_DONE) and counts a flip handler call for
;;;; the HLE to deliver. With FLIP-SYNC 1 (the HLE's VSYNC flip mode) the
;;;; FIFO waits at a flip method until the display's next vblank, which the
;;;; HLE says with RSX-VBLANK.
;;;;
;;;; Events. Each clear, draw and flip calls (RSX-EVENT rsx kind) after the
;;;; abstract state records it (gfx-clear, gfx-draw, gfx-flip). Here it
;;;; does nothing; the presenter (src/present) defines it again to turn each
;;;; event into Vulkan commands while the state is that of the event. A
;;;; build without a presenter (the HLE tests, the disc test) keeps this one.

(in-package :isa.rsx)

(defconstant +rsx-running+ 0)
(defconstant +rsx-idle+ 1)           ; GET reached PUT
(defconstant +rsx-spin+ 2)           ; a jump to itself: waiting for the PPU to patch it
(defconstant +rsx-blocked+ 3)        ; a semaphore acquire that does not hold yet
(defconstant +rsx-limit+ 4)          ; the command budget of RSX-RUN ran out
(defconstant +rsx-error+ 5)          ; an invalid command, a call within a call, a return without one, a GET that
                                     ; is not mapped, a semaphore in no memory (its context was never named)

(defmacro rsx-program-words () 2176)    ; 544 transform instructions of 4 words
(defmacro rsx-constant-words () 1872)   ; 468 transform constants of 4 words

(defconstant +rsx-q-3d+   0 "NV4097 3D graphics queue.")
(defconstant +rsx-q-sync+ 1 "NV406E channel semaphore / host sync queue.")
(defconstant +rsx-q-dma+  2 "NV0039 / NV3089 / NV308A async DMA & texture upload queue.")

(defstruct (rsx-stream-ctx (:conc-name rss-))
  "Zero-allocation live RSX -> core:stream-exec context and lifetime telemetry."
  (sx               (make-stream-exec) :type stream-exec)
  (tbl              (make-pp-rt-table) :type pp-rt-table)
  (enabled          1 :type u32)
  (flushed          0 :type u32)   ; 1 while SX holds the last resolved batch for inspection
  (next-tag         1 :type u32)
  (cpu-busy-pm      50       :type u64)
  (gpu-busy-pm      100      :type u64)
  (vram-free        67108864 :type u64)
  (wide-stall-ns    80000    :type u64)
  (split-overhead   1500     :type u64)
  (batches          0 :type u32)
  (cmds-in          0 :type u32)
  (cmds-live        0 :type u32)
  (elided-syncs     0 :type u32)
  (coalesced-syncs  0 :type u32)
  (hoisted-bubbles  0 :type u32)
  (cpu-dispatches   0 :type u32)
  (gpu-dispatches   0 :type u32)
  (split-dispatches 0 :type u32)
  (cpu-items        0 :type u64)
  (gpu-items        0 :type u64)
  (saved-cost-ns    0 :type u64))

(defun rsx-stream-init-table (tbl xfer-launch xfer-kib)
  "Populate a 2-domain (host CPU = 0, host GPU = 1) PP-RT-TABLE for RSX stream multiplexing."
  (declare (type pp-rt-table tbl) (type u64 xfer-launch xfer-kib))
  (let ((ops (logior (ash 1 +pp-op-draw+) (ash 1 +pp-op-clear+)
                     (ash 1 +pp-op-dispatch+) (ash 1 +pp-op-copy+))))
    (declare (type u32 ops))
    (pp-rt-table-reset tbl 2 2)
    (pp-rt-set-domain tbl 0 0 0 0 ops 100 1)
    (pp-rt-set-op-cost tbl 0 +pp-op-draw+     60 0)
    (pp-rt-set-op-cost tbl 0 +pp-op-clear+    20 0)
    (pp-rt-set-op-cost tbl 0 +pp-op-dispatch+ 40 0)
    (pp-rt-set-op-cost tbl 0 +pp-op-copy+     16 0)
    (pp-rt-set-domain tbl 1 1 0 0 ops 8000 1)
    (pp-rt-set-op-cost tbl 1 +pp-op-draw+      8 2000)
    (pp-rt-set-op-cost tbl 1 +pp-op-clear+     2 1000)
    (pp-rt-set-op-cost tbl 1 +pp-op-dispatch+ 12 2000)
    (pp-rt-set-op-cost tbl 1 +pp-op-copy+      4 1000)
    (pp-rt-set-xfer tbl 0 1 xfer-launch xfer-kib 1)
    (pp-rt-set-xfer tbl 1 0 (+ xfer-launch 500) (+ xfer-kib 2) 1))
  nil)

(defun rsx-stream-ctx-reset (st)
  (declare (type rsx-stream-ctx st))
  (sx-reset (rss-sx st))
  (rsx-stream-init-table (rss-tbl st) 2500 12)
  (setf (rss-enabled st) 1
        (rss-flushed st) 0
        (rss-next-tag st) 1
        (rss-cpu-busy-pm st) 50
        (rss-gpu-busy-pm st) 100
        (rss-vram-free st) 67108864
        (rss-wide-stall-ns st) 80000
        (rss-split-overhead st) 1500
        (rss-batches st) 0
        (rss-cmds-in st) 0
        (rss-cmds-live st) 0
        (rss-elided-syncs st) 0
        (rss-coalesced-syncs st) 0
        (rss-hoisted-bubbles st) 0
        (rss-cpu-dispatches st) 0
        (rss-gpu-dispatches st) 0
        (rss-split-dispatches st) 0
        (rss-cpu-items st) 0
        (rss-gpu-items st) 0
        (rss-saved-cost-ns st) 0)
  nil)

(defstruct (rsx (:conc-name rsx-))
  (gfx (make-gfx) :type gfx)
  (regs (make-array 16384 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16384)))
  ;; memory windows, set by the HLE (cellGcmSys)
  (io-base 0 :type u32)
  (io-size 0 :type u32)
  (local-base #xC0000000 :type u32)
  (control 0 :type u32)
  (label-base 0 :type u32)
  (driver-info 0 :type u32)             ; the driver's info area (per-head flip flags), 0 none
  (device-base 0 :type u32)             ; LV2 device area (sys_rsx_device_map), 0 none
  (display-waits 2 :type u8)            ; flips whose commands waited for the display, up to 2: below 2 it is dark
  ;; the command processor
  (status 0 :type u8)
  (call-return 3 :type u32)             ; 3: no call in progress
  (commands 0 :type u32)                ; commands processed
  (runs 0 :type u32)                    ; calls of RSX-RUN: no guest code runs inside one between two commands
  ;; the draw being collected between SET_BEGIN_END(primitive) and SET_BEGIN_END(0)
  (draw-open 0 :type u1)
  (draw-kind 0 :type u8)
  (draw-first 0 :type u32)
  (draw-count 0 :type u32)
  ;; the run of immediate vertices being collected (nv4097.lisp): each the 16 attributes' current
  ;; values, 4 float words each; those past the store are counted, and said at the run's draw
  (immediate (make-array 65536 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (65536)))
  (immediate-count 0 :type u32)
  (immediate-lost 0 :type u32)
  (immediate-gaps 0 :type u8)            ; said once: bit 0 an INLINE_ARRAY word with no array on, bit 1
                                        ; ARRAY_ELEMENT16/32 with no ELEMENT-BASE, bit 2 an array type no format has
  ;; the run of immediate indices being collected (ARRAY_ELEMENT16/32): the machine's guest memory for
  ;; RSX-ELEMENTS-MAX of them, big-endian u32, 0 none; those past it are counted, and said at the run's draw
  (element-base 0 :type u32)
  (element-count 0 :type u32)
  (element-lost 0 :type u32)
  ;; the INLINE_ARRAY bytes of the vertex not complete yet (a vertex takes 256 bytes at most)
  (inline-bytes (make-array 260 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (260)))
  (inline-fill 0 :type u32)
  ;; the transform (vertex) program engine
  (program (make-array 2176 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2176)))
  (program-uploads 0 :type u32)         ; words uploaded so far: part of the program's identity
  (constants (make-array 1872 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1872)))
  ;; the IO map: effective 1 MiB page of each IO page, #xFFFF unmapped
  (io-map (make-array 512 :element-type '(unsigned-byte 16) :initial-element #xFFFF)
   :type (simple-array (unsigned-byte 16) (512)))
  (io-mapped 0 :type u1)                ; 1 once a page is mapped: IO-BASE is no longer used
  (fifo-local 0 :type u1)               ; 1: command FIFO offsets address RSX local memory, not IO space
  ;; display buffers (cellGcmSetDisplayBuffer): offsets in local memory
  (display-offset (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (display-pitch (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (display-width (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (display-height (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (display-count 0 :type u8)
  ;; flips and transfers
  (flips 0 :type u32)
  (flip-buffer 0 :type u32)             ; the buffer of the last flip
  (shown-buffer 0 :type u32)            ; ... of the last flip that is done
  (flip-status 0 :type u8)              ; 0 done, 1 waiting (cellGcmResetFlipStatus)
  (flip-handlers 0 :type u32)           ; flip handler calls owed to the PPU
  ;; queue handler calls owed to the PPU, by head: a queue method of head 0 or 1 raises that head's queue interrupt
  (queue-handlers (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2)))
  (flip-sync 0 :type u1)                ; 1: a flip is done at the display's next vblank (the HLE's VSYNC mode)
  (flip-wait 0 :type u8)                ; 1: the last flip waits for that vblank; the FIFO goes on
  ;; 1: the display takes the last flip later (the machine's display device latches it at a later vblank): the flip
  ;; is done at RSX-FLIP-DONE, not at the flip
  (flip-latch 0 :type u8)
  ;; user interrupts (GCM_SET_USER_COMMAND) owed to the PPU: their causes,
  ;; the oldest at USER-HEAD
  (user-causes (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (user-head 0 :type u8)
  (user-count 0 :type u8)
  ;; what made the frames, presenter or not: copies, blits, draws, clears,
  ;; and the display buffers' bytes at each flip
  (transfers 0 :type u32)               ; NV0039 copies
  (blits 0 :type u32)                   ; NV308A uploads (a run of COLOR words), NV3089 scaled blits
  (draws 0 :type u32)
  (clears 0 :type u32)
  (first-draw 0 :type u32)              ; the frame (flips + 1) of the first draw, 0 none
  (texture-formats 0 :type u32)         ; bit F - #x80: a fragment texture unit was on with format F (its LN, UN aside)
  (first-content 0 :type u32)           ; the first flip (1 the first) showing more than one colour, 0 none
  (cpu-frames 0 :type u32)              ; flips showing bytes changed since that buffer's last flip, no RSX write into it
  (display-hash (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (display-written (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))  ; RSX writes into buffer i since its last flip
  (display-shown 0 :type u8)            ; bit i: buffer i was flipped, DISPLAY-HASH holds its bytes
  (display-hashed 0 :type u8)           ; bit i: DISPLAY-HASH i is of the memory as buffer i's last flip found it
  (sync-addr 0 :type u32)               ; guest address +rsx-event-sync+ needs in memory (0 = active colour target 0)
  (report-zpass 0 :type u32)            ; cleared by NV4097_CLEAR_REPORT_VALUE
  (report-zcull 0 :type u32)            ; cleared by NV4097_CLEAR_REPORT_VALUE
  (const-gen 0 :type u32)               ; bumped on every NV4097_SET_TRANSFORM_CONSTANT write
  (prog-serial 0 :type u32)             ; unique monotonic serial on every VP program write (0 = uncached)
  (const-serial 0 :type u32)            ; unique monotonic serial on every VP constant write (0 = uncached)
  (render-enabled 1 :type u1)           ; conditional rendering gate (NV4097_SET_RENDER_ENABLE)
  (stream (make-rsx-stream-ctx) :type rsx-stream-ctx)) ; live command-stream resolver bridge (stream.lisp)

(declaim (type u32 *rsx-prog-serial-seq* *rsx-const-serial-seq*))
(defparameter *rsx-prog-serial-seq* 0 "monotonic non-zero serial generator for RSX VP program uploads")
(defparameter *rsx-const-serial-seq* 0 "monotonic non-zero serial generator for RSX VP constant uploads")

(defun rsx-next-prog-serial ()
  (let ((n (wrap 32 (+ *rsx-prog-serial-seq* 1))))
    (declare (type u32 n))
    (when (= n 0) (setq n 1))
    (setq *rsx-prog-serial-seq* n)))

(defun rsx-next-const-serial ()
  (let ((n (wrap 32 (+ *rsx-const-serial-seq* 1))))
    (declare (type u32 n))
    (when (= n 0) (setq n 1))
    (setq *rsx-const-serial-seq* n)))

(defun rsx-state-loaded (rsx)
  "RSX comes from a saved state: its serials are another run's, and this run's counters may give them again to other
   words. 0, uncached, until the next upload"
  (declare (type rsx rsx))
  (setf (rsx-prog-serial rsx) 0 (rsx-const-serial rsx) 0)
  nil)

;; a machine as MAKE-RSX makes it, in place (the HLE's RSX is a global)
(defmacro rsx-fill (array n value)
  (let ((a (gensym "A")))
    `(let ((,a ,array)) (dotimes (i ,n) (setf (aref ,a i) ,value)))))

(defmacro define-rsx-reset ()
  `(defun rsx-reset (rsx)
     "RSX as it was made: registers, state, windows, FIFO, display"
     (declare (type rsx rsx))
     (let ((gfx (rsx-gfx rsx)))
       ,@(mapcar (lambda (f)
                   (let* ((acc (gfx-sym 'gfx (gff-slot f)))
                          (elt (gfx-lisp-type (gff-type f)))
                          (init (or (gff-default f) (if (eq elt 'single-float) 0.0 0))))
                     (if (and (gff-index f) (not (gff-count f)))
                         `(rsx-fill (,acc gfx) ,(gff-index f) ,init)
                         `(setf (,acc gfx) ,init))))
                 *gfx-fields*))
     (rsx-fill (rsx-regs rsx) 16384 0)
     (rsx-fill (rsx-program rsx) 2176 0)
     (rsx-fill (rsx-constants rsx) 1872 0)
     (rsx-fill (rsx-io-map rsx) 512 #xFFFF)
     (rsx-fill (rsx-display-offset rsx) 8 0)
     (rsx-fill (rsx-display-pitch rsx) 8 0)
     (rsx-fill (rsx-display-width rsx) 8 0)
     (rsx-fill (rsx-display-height rsx) 8 0)
     (rsx-fill (rsx-user-causes rsx) 16 0)
     (rsx-fill (rsx-queue-handlers rsx) 2 0)
     (rsx-fill (rsx-display-hash rsx) 8 0)
     (rsx-fill (rsx-display-written rsx) 8 0)
     (rsx-fill (rsx-immediate rsx) 65536 0)
     (rsx-fill (rsx-inline-bytes rsx) 260 0)
     (setf (rsx-io-base rsx) 0 (rsx-io-size rsx) 0 (rsx-local-base rsx) #xC0000000
           (rsx-control rsx) 0 (rsx-label-base rsx) 0 (rsx-driver-info rsx) 0 (rsx-device-base rsx) 0 (rsx-display-waits rsx) 2 (rsx-status rsx) 0 (rsx-call-return rsx) 3
           (rsx-commands rsx) 0 (rsx-runs rsx) 0 (rsx-draw-open rsx) 0 (rsx-draw-kind rsx) 0 (rsx-draw-first rsx) 0
           (rsx-draw-count rsx) 0 (rsx-immediate-count rsx) 0 (rsx-immediate-lost rsx) 0
           (rsx-immediate-gaps rsx) 0 (rsx-element-base rsx) 0 (rsx-element-count rsx) 0 (rsx-element-lost rsx) 0
           (rsx-inline-fill rsx) 0 (rsx-program-uploads rsx) 0 (rsx-io-mapped rsx) 0 (rsx-fifo-local rsx) 0
           (rsx-display-count rsx) 0 (rsx-flips rsx) 0 (rsx-flip-buffer rsx) 0 (rsx-shown-buffer rsx) 0 (rsx-flip-status rsx) 0
           (rsx-flip-handlers rsx) 0 (rsx-flip-sync rsx) 0 (rsx-flip-wait rsx) 0 (rsx-flip-latch rsx) 0 (rsx-user-head rsx) 0 (rsx-user-count rsx) 0 (rsx-transfers rsx) 0
           (rsx-blits rsx) 0 (rsx-draws rsx) 0 (rsx-clears rsx) 0 (rsx-first-draw rsx) 0 (rsx-first-content rsx) 0
           (rsx-texture-formats rsx) 0
           (rsx-cpu-frames rsx) 0 (rsx-display-shown rsx) 0 (rsx-display-hashed rsx) 0 (rsx-sync-addr rsx) 0
           (rsx-report-zpass rsx) 0 (rsx-report-zcull rsx) 0 (rsx-const-gen rsx) 0
           (rsx-prog-serial rsx) 0 (rsx-const-serial rsx) 0 (rsx-render-enabled rsx) 1)
     (rsx-reset-clip rsx)
     (rsx-stream-ctx-reset (rsx-stream rsx))
     nil))
(define-rsx-reset)

(defconstant +rsx-event-clear+ 1)    ; (gs clear ...) holds the clear
(defconstant +rsx-event-draw+ 2)     ; (gs draw ...) holds the draw, the state is the draw's
(defconstant +rsx-event-flip+ 3)     ; RSX-FLIP-BUFFER is shown
(defconstant +rsx-event-sync+ 4)     ; BACK_END_WRITE_SEMAPHORE_RELEASE: active colour target visible to CPU/SPU
(defconstant +rsx-event-vblank+ 5)   ; the display's vblank: a flip it took (RSX-FLIP-LATCH) is done there

;; a machine defines it again (src/sys/ps3/present.lisp): no direct calls
(declaim (notinline rsx-event))

(defun rsx-event (rsx kind)
  "the RSX's event sink: called after each clear, draw, flip and vblank (KIND
   +RSX-EVENT-...+). Nothing here; a machine defines it again for its presenter."
  (declare (type rsx rsx) (type u8 kind) (ignorable rsx kind))
  nil)

(defun rsx-display-wrote (rsx address length)
  "the RSX wrote LENGTH bytes at ADDRESS: each display buffer they touch is RSX-written until its next flip"
  (declare (type rsx rsx) (type u32 address) (type u64 length))
  (dotimes (i (min 8 (rsx-display-count rsx)))
    (let ((base (wrap 32 (+ (rsx-local-base rsx) (aref (rsx-display-offset rsx) i))))
          (size (* (aref (rsx-display-pitch rsx) i) (aref (rsx-display-height rsx) i))))
      (when (and (< address (+ base size)) (> (+ address length) base))
        (setf (aref (rsx-display-written rsx) i) (wrap 32 (+ (aref (rsx-display-written rsx) i) 1)))))))

(defmacro rsx-tell (address value)
  "VALUE at ADDRESS, a word the PPU looks at to know that what came before is done (GET, REF, a semaphore): what the RSX
   read and wrote before it keeps before it for the PPU's thread (core's order.lisp)"
  `(progn (order-accesses :ls :ss) (mem-write 32 ,address ,value)))

(defun rsx-io (rsx offset)
  "the effective address of IO offset OFFSET (0 if it is not mapped)"
  (declare (type rsx rsx) (type u32 offset))
  (if (= (rsx-io-mapped rsx) 0)
      (wrap 32 (+ (rsx-io-base rsx) offset))
      (let ((page (ash offset -20)))
        (if (or (>= page 512) (= (aref (rsx-io-map rsx) page) #xFFFF))
            0
            (logior (ash (aref (rsx-io-map rsx) page) 20) (ldb (byte 20 0) offset))))))

(defun rsx-fifo-address (rsx offset)
  "the effective address of FIFO offset OFFSET: local memory when RSX-FIFO-LOCAL is 1, else IO space"
  (declare (type rsx rsx) (type u32 offset))
  (if (/= (rsx-fifo-local rsx) 0)
      (wrap 32 (+ (rsx-local-base rsx) offset))
      (rsx-io rsx offset)))

(defun rsx-map-io (rsx ea io size)
  "map SIZE bytes of main memory at EA to IO offset IO (all multiples of 1 MiB)"
  (declare (type rsx rsx) (type u32 ea io size))
  (setf (rsx-io-mapped rsx) 1)
  (dotimes (i (ash size -20))
    (let ((page (+ (ash io -20) i)))
      (when (< page 512)
        (setf (aref (rsx-io-map rsx) page) (ldb (byte 16 0) (+ (ash ea -20) i))))))
  nil)

(defun rsx-unmap-io (rsx io size)
  "unmap SIZE bytes of IO space at IO (multiples of 1 MiB)"
  (declare (type rsx rsx) (type u32 io size))
  (dotimes (i (ash size -20))
    (let ((page (+ (ash io -20) i)))
      (when (< page 512)
        (setf (aref (rsx-io-map rsx) page) #xFFFF))))
  nil)

(defun rsx-address (rsx location offset)
  "the effective address of OFFSET in LOCATION (a CELL_GCM_LOCATION_ or a DMA object), 0 if unknown"
  (declare (type rsx rsx) (type u32 location offset))
  (case location
    ((0 #xFEED0000) (wrap 32 (+ (rsx-local-base rsx) offset)))
    ((1 #xFEED0001) (rsx-io rsx offset))
    ((#x66606660 #x66616661) (wrap 32 (+ (rsx-label-base rsx) offset)))
    ((#x56616660 #x56616661) (if (= (rsx-device-base rsx) 0) 0 (wrap 32 (+ (rsx-device-base rsx) offset))))
    (#x66626660 (wrap 32 (+ (rsx-label-base rsx) #x1400 offset)))
    ;; the reports in main memory: IO offset 0x0E000000 (RPCS3's CELL_GCM_CONTEXT_DMA_REPORT_LOCATION_MAIN, facts only)
    (#xBAD68000 (rsx-io rsx (wrap 32 (+ #x0E000000 offset))))
    (otherwise 0)))

;; the first label in memory that RSX-ADDRESS has none of: its DMA object (0: none yet) and its offset. LV2 says it
;; (GCM-SERVICE), and leaves FFFFFFFFh in the object
(declaim (type u32 *rsx-lost-object* *rsx-lost-offset*))
(defparameter *rsx-lost-object* 0)
(defparameter *rsx-lost-offset* 0)

(defun rsx-label-state (location offset addr)
  "may a label at OFFSET in the DMA object LOCATION, ADDR by RSX-ADDRESS, be used? 0: yes. 2: its object was never named
   (0, which is none for a label), and the RSX stops, as a console hung there. 1: RSX-ADDRESS does not know the object, or
   nothing is mapped at the offset: that is kept for LV2 to say, nothing is written, and nothing waits for it. The
   display's own label page (56616660h, 56616661h), which libgcm's flip names between two of the labels', is a memory
   where no device is mapped too"
  (declare (type u32 location offset addr))
  (cond ((= location 0) 2)
        ((or (/= addr 0) (= (logand location #xFFFFFFFE) #x56616660)) 0)
        (t (when (= *rsx-lost-object* 0) (setq *rsx-lost-object* location *rsx-lost-offset* offset))
           1)))

(defmacro rsx-with-label ((rsx location offset addr) &body body)
  "BODY uses the label at ADDR (RSX-LABEL-STATE), or the RSX goes on without it, or stops"
  `(case (rsx-label-state ,location ,offset ,addr)
     (0 ,@body)
     (1 nil)
     (t (rsx-fail ,rsx))))

(defun rsx-ea-to-io (rsx ea)
  "reverse of RSX-IO: IO offset of effective address EA, or #xFFFFFFFF when EA is not IO-mapped"
  (declare (type rsx rsx) (type u32 ea))
  (if (= (rsx-io-mapped rsx) 0)
      (let ((base (rsx-io-base rsx))
            (size (rsx-io-size rsx)))
        (if (and (>= ea base) (or (= size 0) (< (- ea base) size)))
            (wrap 32 (- ea base))
            #xFFFFFFFF))
      (let ((ea-page (ash ea -20)))
        (dotimes (p 512 #xFFFFFFFF)
          (when (= (aref (rsx-io-map rsx) p) ea-page)
            (return (logior (ash p 20) (ldb (byte 20 0) ea))))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rsx-address-space (rsx ea)
    "classify effective address EA on RSX as :gddr3, :label, :report, :xdr, or nil"
    (let ((lbase (rsx-local-base rsx))
          (lbl (rsx-label-base rsx)))
      (cond
        ((and (>= ea lbase) (< (- ea lbase) #x10000000)) :gddr3)
        ((and (/= lbl 0) (>= ea (+ lbl #x1400)) (< ea (+ lbl #x9400))) :report)
        ((and (/= lbl 0) (>= ea lbl) (< ea (+ lbl #x1000))) :label)
        ((/= (rsx-ea-to-io rsx ea) #xFFFFFFFF) :xdr)
        (t nil)))))

(defun rsx-bit (value bit)
  "1 when bit BIT of VALUE is set"
  (declare (type u32 value) (type u8 bit))
  (ldb (byte 1 bit) value))

(defun rsx-unorm8 (value shift)
  "the byte of VALUE at SHIFT as a float in [0, 1]"
  (declare (type u32 value) (type u8 shift))
  (/ (float (ldb (byte 8 shift) value) 1.0) 255.0))
