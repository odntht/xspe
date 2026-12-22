;;;; gcmsys.lisp - cellGcmSys: the RSX's driver: initialisation, IO map, labels, display, flips.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The HLE owns one RSX machine (*GCM-RSX*, src/isa/rsx) and drives it:
;;;;
;;;;   memory   RSX local memory is at #xC0000000. _cellGcmInitBody maps the
;;;;            game's IO region (ioAddress, ioSize) at IO offset 0; more main
;;;;            memory is mapped in 1 MiB pages (cellGcmMapMainMemory,
;;;;            cellGcmMapEaIoAddress). The RSX keeps IO page -> EA page
;;;;            (rsx-io-map); the HLE keeps EA page -> IO page (*GCM-EA-IO*)
;;;;            and mirrors both into the guest's offset table
;;;;            (cellGcmGetOffsetTable).
;;;;   FIFO     the default command buffer is the start of the IO region:
;;;;            segments of 32 KiB, the first 4 KiB reserved. The game writes
;;;;            commands at context->current and moves PUT in the control
;;;;            registers (put, get, ref). When a segment is full it calls
;;;;            context->callback, cellGcmCallback here: flush, jump to the
;;;;            next segment.
;;;;   service  the RSX runs synchronously when something calls GCM-SERVICE:
;;;;            the flip functions, cellGcmGetFlipStatus, the callback, and
;;;;            the PPU scheduler (when a thread yields, sleeps or the PPU is
;;;;            idle: see src/isa/rsx/README.md).
;;;;   LV2      the areas LV2's RSX context gives the driver are where LV2
;;;;            puts them (some programs use the addresses directly): the
;;;;            DMA control at #x40100000 (put, get, ref at +#x40), the
;;;;            driver info at #x40200000 (per-head flip flags), the reports
;;;;            at #x40300000: the label area (256 labels of 16 bytes, then
;;;;            the reports at +#x1400, 2048 of 16 bytes). A label holds
;;;;            LV2's four words until the program writes it, label 1
;;;;            (the flip's) 0: GCM-INITIAL-LABELS. At #x40400000 is an area
;;;;            of ours, no program's: 256 KiB for the immediate indices of
;;;;            a batch (LV2-RSX-ELEMENTS, src/isa/rsx/nv4097.lisp).
;;;;   display  up to 8 display buffers; a flip method (GCM_FLIP_COMMAND)
;;;;            marks the flip done and owes the flip handler a call, which
;;;;            the scheduler delivers (GCM-NEXT-HANDLER). In the VSYNC flip
;;;;            mode (cellGcmSetFlipMode, the default) a flip shows at the
;;;;            display's next vblank, as the mode's name says (lv1's
;;;;            display sync, L1GPU_DISPLAY_SYNC_VSYNC in Linux's ps3gpu.h;
;;;;            PSL1GHT's GCM_FLIP_VSYNC "flip on vertical sync"): the FIFO
;;;;            goes on past it, and GCM-VBLANK ends it, label 1, the
;;;;            status and the handler's call; the flip's time
;;;;            (cellGcmGetLastFlipTime) is the vblank's. HSYNC flips are
;;;;            done at once (an hsync is microseconds away).
;;;;   queue    cellGcmSetPrepareFlip shows nothing: it queues a display
;;;;            buffer under a flip index (8 indices in a ring) and puts the
;;;;            queue method in the FIFO; cellGcmSetFlipImmediate flips the
;;;;            buffer queued under an index, without the FIFO, as the
;;;;            system library does [PS3GCMSYS].
;;;;
;;;; *GCM-TRACE* 1 prints each call that configures the RSX, with its
;;;; arguments (through the console host interfaces).

(in-package :sys.ps3.lv2)

(defconstant cell_gcm_error_failure #x802100FF)
(defconstant cell_gcm_error_no_io_page_table #x80210001)
(defconstant cell_gcm_error_invalid_enum #x80210002)
(defconstant cell_gcm_error_invalid_value #x80210003)
(defconstant cell_gcm_error_invalid_alignment #x80210004)
(defconstant cell_gcm_error_address_overwrap #x80210005)

(defconstant cell_gcm_location_local 0)
(defconstant cell_gcm_location_main 1)
(defconstant cell_gcm_display_flip_status_done 0)
(defconstant cell_gcm_display_flip_status_waiting 1)
(defconstant cell_gcm_display_hsync 1)
(defconstant cell_gcm_display_vsync 2)
(defconstant cell_gcm_display_hsync_with_noise 3)
;; what drives the vblank interrupt, and so the vblank and second-V handlers'
;; calls (cellGcmSetVBlankFrequency, cellGcmSetSecondVFrequency): the
;; values of rpcs3/Emu/RSX/gcm_enums.h [RPCS3] (facts only)
(defconstant cell_gcm_display_frequency_59_94hz 1)
(defconstant cell_gcm_display_frequency_scanout 2)
(defconstant cell_gcm_display_frequency_disable 3)

(defconstant rsx-local-base #xC0000000)
(defconstant rsx-local-size #x0F900000)
(defconstant gcm-segment #x8000)          ; the default command buffer's segments: 32 KiB
(defconstant cell_gcm_system_mode_iomap_512mb 1)
(defconstant gcm-label-area #x9400)       ; 256 labels, then 2048 reports at +#x1400
(defconstant gcm-report-main #x0E000000)  ; IO offset of the main-memory reports
(defconstant lv2-rsx-control #x40100040)  ; put, get, ref in LV2's DMA control area
(defconstant lv2-rsx-driver-info #x40200000)
(defconstant lv2-rsx-driver-info-size #x4000)
(defconstant lv2-rsx-reports #x40300000)  ; the label area
(defconstant lv2-rsx-elements #x40400000) ; the immediate indices of a batch (src/isa/rsx/nv4097.lisp)

(define-guest-struct cell-gcm-config
  (local-address u32) (io-address u32) (local-size u32) (io-size u32)
  (memory-frequency u32) (core-frequency u32))

(define-guest-struct cell-gcm-context-data
  (begin u32) (end u32) (current u32) (callback u32))

(define-guest-struct cell-gcm-control
  (put u32) (get u32) (ref u32))

(define-guest-struct cell-gcm-offset-table
  (io-address u32) (ea-address u32))

(define-guest-struct cell-gcm-display-info
  (offset u32) (pitch u32) (width u32) (height u32))

(define-guest-struct cell-gcm-tile-info
  (tile u32) (limit u32) (pitch u32) (format u32))

(define-guest-struct cell-gcm-zcull-info
  (region u32) (size u32) (start u32) (offset u32) (status0 u32) (status1 u32))

(defconstant gcm-cb-depth 4)             ; nested context->callback calls per thread
(defconstant gcm-cb-slots (* ppu-thread-max gcm-cb-depth))
(defconstant gcm-op-prepare-flip 1)
(defconstant gcm-op-flip 2)
(defconstant gcm-op-flip-cmd 3)
(defconstant gcm-op-flip-wait-label 4)
(defconstant gcm-op-wait-flip 5)
(defconstant gcm-op-user-cmd 6)
(defconstant gcm-op-resc-flip 7)
(defconstant gcm-room-ready 0)
(defconstant gcm-room-deferred 1)
(defconstant gcm-room-failed 2)

(defconstant rsx-lv2-ctx-id #x55555555)
(defconstant rsx-lv2-mem-handle #x5A5A5A5B)
(defconstant rsx-lv2-dev-addr #x40000000)
(defconstant rsx-lv2-dma-control #x40100000)
(defconstant rsx-event-vblank 2)
(defconstant rsx-event-flip-base 8)
(defconstant rsx-event-queue-base 32)
(defconstant rsx-event-user-cmd 128)
(defconstant rsx-event-second-vblank-base 1024)

(declaim (type rsx *gcm-rsx*)
         (type (unsigned-byte 32) *gcm-io-address* *gcm-io-size* *gcm-context* *gcm-control*
               *gcm-context-pointer* *gcm-segments* *gcm-labels* *gcm-offset-table* *gcm-display-info*
               *gcm-tile-info* *gcm-zcull-info* *gcm-flip-handler* *gcm-vblank-handler* *gcm-second-v-handler* *gcm-user-handler*
               *gcm-queue-handler* *gcm-graphics-handler* *gcm-flip-mode* *gcm-vblank-count*
               *gcm-vblank-handlers* *gcm-second-v-handlers* *gcm-vblank-frequency*
               *gcm-second-v-frequency* *gcm-reserved* *gcm-command-size* *gcm-segment-size* *gcm-handler-arg*
               *rsx-ctx-id* *rsx-ctx-eq-slot* *rsx-local-alloc-size* *rsx-mem-handle*)
         (type (unsigned-byte 64) *gcm-last-flip-time* *gcm-last-vblank-time*)
         (type (unsigned-byte 8) *gcm-trace* *gcm-fifo-local* *gcm-imm-flip-pending* *gcm-imm-flip-id* *gcm-flip-queue-read*
               *gcm-flip-queue-write* *rsx-dev-mapped* *rsx-second-v-en*)
         (type (simple-array (unsigned-byte 8) (8)) *gcm-flip-queue*)
         (type (simple-array (unsigned-byte 8) (128)) *gcm-cb-sp*)
         (type (simple-array (unsigned-byte 8) (512)) *gcm-cb-op*)
         (type (simple-array (unsigned-byte 32) (512)) *gcm-cb-lr* *gcm-cb-ctx* *gcm-cb-a0* *gcm-cb-a1* *gcm-cb-a2*)
         (type (simple-array (unsigned-byte 16) (4096)) *gcm-ea-io*)
         (type (simple-array (unsigned-byte 16) (512)) *gcm-io-map-size*))
(defparameter *gcm-rsx* (make-rsx))
(defparameter *gcm-io-address* 0)
(defparameter *gcm-io-size* 0)
(defparameter *gcm-context* 0)          ; the default CellGcmContextData, 0 before init
(defparameter *gcm-context-pointer* 0)  ; where the game keeps its context pointer
(defparameter *gcm-control* 0)          ; the control registers (put, get, ref)
(defparameter *gcm-segments* 0)         ; 32 KiB segments in the default command buffer
(defparameter *gcm-labels* 0)           ; the label area
(defparameter *gcm-offset-table* 0)     ; u16 ioAddress[3072] then eaAddress[512], #xFFFF unmapped
(defparameter *gcm-display-info* 0)     ; CellGcmDisplayInfo[8]
(defparameter *gcm-tile-info* 0)        ; CellGcmTileInfo[15]
(defparameter *gcm-zcull-info* 0)       ; CellGcmZcullInfo[8]
(defparameter *gcm-ea-io* (make-array 4096 :element-type '(unsigned-byte 16) :initial-element #xFFFF))
(defparameter *gcm-io-map-size* (make-array 512 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *gcm-flip-handler* 0)     ; OPDs of the handlers, 0 for none
(defparameter *gcm-vblank-handler* 0)
(defparameter *gcm-second-v-handler* 0)
(defparameter *gcm-user-handler* 0)
(defparameter *gcm-queue-handler* 0)
(defparameter *gcm-graphics-handler* 0)
(defparameter *gcm-flip-mode* cell_gcm_display_vsync)
(defparameter *gcm-vblank-count* 0)
(defparameter *gcm-vblank-handlers* 0)  ; vblank handler calls owed
(defparameter *gcm-second-v-handlers* 0)  ; second-V handler calls owed
(defparameter *gcm-vblank-frequency* cell_gcm_display_frequency_59_94hz)
(defparameter *gcm-second-v-frequency* cell_gcm_display_frequency_59_94hz)
(defparameter *gcm-handler-arg* 0)      ; the argument of the handler GCM-NEXT-HANDLER returned
(defparameter *gcm-reserved* 0)         ; IO space reserved by cellGcmReserveIoMapSize
(defparameter *gcm-command-size* #x400)
(defparameter *gcm-segment-size* #x100)
(defparameter *gcm-last-flip-time* 0)
(defparameter *gcm-last-vblank-time* 0)  ; the clock at the last vblank (cellGcmGetLastSecondVTime)
(defparameter *gcm-trace* 0)
(defparameter *gcm-fifo-local* 0)        ; 1: command buffer is in RSX local memory (cellGcmInit2_xB70B4AD3)
(defparameter *gcm-imm-flip-pending* 0)  ; 1: a cellGcmSetFlipImmediate waits for the next vblank (VSYNC)
(defparameter *gcm-imm-flip-id* 0)       ; display buffer ID of that pending immediate flip
(defparameter *rsx-ctx-id* 0)
(defparameter *rsx-ctx-eq-slot* obj-max)
(defparameter *rsx-local-alloc-size* rsx-local-size)
(defparameter *rsx-mem-handle* 0)
(defparameter *rsx-dev-mapped* 0)
(defparameter *rsx-second-v-en* 1)
;; the flip queue: the display buffer cellGcmSetPrepareFlip queued under each flip index; the indices after the one
;; cellGcmSetFlipImmediate took last, up to the one cellGcmSetPrepareFlip gave last, are queued [PS3GCMSYS]
(defparameter *gcm-flip-queue* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *gcm-flip-queue-read* 0)   ; the flip index taken last
(defparameter *gcm-flip-queue-write* 0)  ; the flip index given last
;; per-thread resume stack for guest context->callback invocations
(defparameter *gcm-cb-sp* (make-array ppu-thread-max :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *gcm-cb-op* (make-array gcm-cb-slots :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *gcm-cb-lr* (make-array gcm-cb-slots :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *gcm-cb-ctx* (make-array gcm-cb-slots :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *gcm-cb-a0* (make-array gcm-cb-slots :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *gcm-cb-a1* (make-array gcm-cb-slots :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *gcm-cb-a2* (make-array gcm-cb-slots :element-type '(unsigned-byte 32) :initial-element 0))

;; cellGcmInitSystemMode's mode, which a game sets before cellGcmInit and
;; which a new cellGcmInit keeps. RPCS3's Modules/cellGcmSys.cpp keeps it
;; and names the IO space it stands for: 256 MiB, or 512 MiB with
;; CELL_GCM_SYSTEM_MODE_IOMAP_512MB (rpcs3/Emu/RSX/gcm_enums.h) [RPCS3]
;; (facts only). Here it is the limit of every check of the IO space.
(declaim (type (unsigned-byte 64) *gcm-system-mode*))
(defparameter *gcm-system-mode* 0)

(defun gcm-io-pages ()
  "the IO space for main memory, in MiB"
  (if (logtest *gcm-system-mode* cell_gcm_system_mode_iomap_512mb) 512 256))

(defun gcm-reset ()
  (rsx-reset *gcm-rsx*)
  (setq *gcm-io-address* 0 *gcm-io-size* 0 *gcm-context* 0 *gcm-context-pointer* 0 *gcm-control* 0
        *gcm-segments* 0 *gcm-labels* 0 *gcm-offset-table* 0 *gcm-display-info* 0 *gcm-tile-info* 0
        *gcm-zcull-info* 0 *gcm-flip-handler* 0 *gcm-vblank-handler* 0 *gcm-second-v-handler* 0
        *gcm-user-handler* 0
        *gcm-queue-handler* 0 *gcm-graphics-handler* 0 *gcm-flip-mode* cell_gcm_display_vsync
        *gcm-vblank-count* 0 *gcm-vblank-handlers* 0 *gcm-second-v-handlers* 0
        *gcm-vblank-frequency* cell_gcm_display_frequency_59_94hz
        *gcm-second-v-frequency* cell_gcm_display_frequency_59_94hz *gcm-handler-arg* 0 *gcm-reserved* 0
        *gcm-command-size* #x400 *gcm-segment-size* #x100 *gcm-last-flip-time* 0
        *gcm-last-vblank-time* 0 *gcm-fifo-local* 0
        *gcm-imm-flip-pending* 0 *gcm-imm-flip-id* 0
        *gcm-flip-queue-read* 0 *gcm-flip-queue-write* 0
        *rsx-ctx-id* 0 *rsx-ctx-eq-slot* obj-max *rsx-local-alloc-size* rsx-local-size
        *rsx-mem-handle* 0 *rsx-dev-mapped* 0 *rsx-second-v-en* 1)
  (dotimes (i 8) (setf (aref *gcm-flip-queue* i) 0))
  (dotimes (i ppu-thread-max) (setf (aref *gcm-cb-sp* i) 0))
  (dotimes (i gcm-cb-slots)
    (setf (aref *gcm-cb-op* i) 0 (aref *gcm-cb-lr* i) 0 (aref *gcm-cb-ctx* i) 0
          (aref *gcm-cb-a0* i) 0 (aref *gcm-cb-a1* i) 0 (aref *gcm-cb-a2* i) 0))
  (setf (rsx-flip-sync *gcm-rsx*) 1)    ; the VSYNC mode's
  (dotimes (i 4096) (setf (aref *gcm-ea-io* i) #xFFFF))
  (dotimes (i 512) (setf (aref *gcm-io-map-size* i) 0)))

;;; ---- tracing -------------------------------------------------------------------------------------

(defun gcm-trace-word (x)
  (declare (type (unsigned-byte 32) x))
  (host-write-string " ")
  (host-write-hex x 1))

;; (gcm-trace "name" a b ...): one line when *GCM-TRACE* is 1
(defmacro gcm-trace (name &rest values)
  `(when (= *gcm-trace* 1)
     (host-write-string "gcm: ")
     (host-write-string ,name)
     ,@(mapcar (lambda (v) `(gcm-trace-word (ldb (byte 32 0) ,v))) values)
     (host-newline)))

;;; ---- the IO map ----------------------------------------------------------------------------------

(defun gcm-map (ea io size)
  "map SIZE bytes at EA to IO offset IO (multiples of 1 MiB), in the RSX, the
   reverse table and the guest's offset table"
  (declare (type (unsigned-byte 32) ea io size))
  (let ((pages (ash size -20)) (base-o (ash io -20)))
    (rsx-map-io *gcm-rsx* ea io size)
    (dotimes (i pages)
      (let ((e (+ (ash ea -20) i)) (o (+ base-o i)))
        (setf (aref *gcm-ea-io* e) o)
        (when (< o 512) (setf (aref *gcm-io-map-size* o) 0))
        (unless (= *gcm-offset-table* 0)
          (when (< e 3072) (mem-write 16 (+ *gcm-offset-table* (* 2 e)) o))
          (when (< o 512) (mem-write 16 (+ *gcm-offset-table* 6144 (* 2 o)) e)))))
    (when (< base-o 512)
      (setf (aref *gcm-io-map-size* base-o) (ldb (byte 16 0) pages)))))

(defun gcm-unmap (io size)
  "unmap SIZE bytes of IO space at IO"
  (declare (type (unsigned-byte 32) io size))
  (dotimes (i (ash size -20))
    (let ((o (+ (ash io -20) i)))
      (when (< o 512)
        (setf (aref *gcm-io-map-size* o) 0)
        (let ((ea (aref (rsx-io-map *gcm-rsx*) o)))
          (unless (= ea #xFFFF)
            (setf (aref *gcm-ea-io* ea) #xFFFF)
            (unless (= *gcm-offset-table* 0)
              (when (< ea 3072) (mem-write 16 (+ *gcm-offset-table* (* 2 ea)) #xFFFF))
              (mem-write 16 (+ *gcm-offset-table* 6144 (* 2 o)) #xFFFF)))))))
  (rsx-unmap-io *gcm-rsx* io size))

(defun gcm-io-offset (ea)
  "the IO offset of main memory at EA, or #xFFFFFFFF when it is not mapped"
  (declare (type (unsigned-byte 32) ea))
  (let ((o (aref *gcm-ea-io* (ash ea -20))))
    (if (= o #xFFFF) #xFFFFFFFF (logior (ash o 20) (ldb (byte 20 0) ea)))))

(defun gcm-io-free-p (io pages)
  "are PAGES IO pages from page IO all unmapped?"
  (declare (type (unsigned-byte 32) io pages))
  (dotimes (i pages t)
    (unless (= (aref (rsx-io-map *gcm-rsx*) (+ io i)) #xFFFF)
      (return nil))))

;;; ---- the service: run the RSX --------------------------------------------------------------------

(defconstant gcm-service-budget #x100000)  ; commands per call

(defun rsx-lv2-send-event (event-flags)
  "deliver RSX LV2 interrupt EVENT-FLAGS to the active context's handler event queue"
  (declare (type (unsigned-byte 64) event-flags))
  (when (< *rsx-ctx-eq-slot* obj-max)
    (let* ((mask (mem-read 32 (+ lv2-rsx-driver-info #x12C0)))
           (bits (logand event-flags (logior mask #xFFFFFFFF00000000))))
      (when (/= bits 0)
        (eq-send *rsx-ctx-eq-slot* (logior (ash 1 32) rsx-lv2-ctx-id) 0 bits 0))))
  nil)

(defun rsx-lv2-on-flip (at buffer-id)
  "record a completed flip in RsxDriverInfo and notify the LV2 RSX event queue"
  (declare (type (unsigned-byte 64) at) (type (unsigned-byte 32) buffer-id))
  (when (and (= (rsx-flips *gcm-rsx*) 3) (< (rsx-display-waits *gcm-rsx*) 2))
    (lib:say 0 "rsx: three flips, and the display is dark: a PS3 shows none before the second flip whose commands wait for"
             " the display (label 30h of the device area, 56616661h, given 0 and waited for as 1)"))
  (when (< *rsx-ctx-eq-slot* obj-max)
    (let ((head (+ lv2-rsx-driver-info #x10B8 #x40)))
      (mem-write 64 head at)
      (mem-write 32 (+ head 8) (logior (mem-read 32 (+ head 8)) #x80000000))
      (mem-write 32 (+ head 16) buffer-id))
    (mem-write 64 (+ lv2-rsx-reports #x10) 0)
    (mem-write 64 (+ lv2-rsx-reports #x18) 0)
    (rsx-lv2-send-event (ash rsx-event-flip-base 1)))
  nil)

(defun rsx-lv2-drain-events ()
  "forward FIFO queue and user-command events to the LV2 RSX event queue"
  (when (< *rsx-ctx-eq-slot* obj-max)
    (let ((r *gcm-rsx*) (q (rsx-queue-handlers *gcm-rsx*)))
      (dotimes (h 2)
        (loop while (> (aref q h) 0) do
          (setf (aref q h) (- (aref q h) 1))
          (rsx-lv2-send-event (ash rsx-event-queue-base h))))
      (loop while (> (rsx-user-count r) 0) do
        (mem-write 32 (+ lv2-rsx-driver-info #x12CC) (rsx-take-user-cause r))
        (rsx-lv2-send-event rsx-event-user-cmd))))
  nil)

(defun rsx-lv2-on-vblank (at)
  "update RsxDriverInfo vblank counters/timestamps and send vblank events"
  (declare (type (unsigned-byte 64) at))
  (when (< *rsx-ctx-eq-slot* obj-max)
    (let ((tb (ppu-timebase)))
      (declare (type (unsigned-byte 64) tb))
      (dotimes (h 2)
        (let* ((head (+ lv2-rsx-driver-info #x10B8 (* h #x40)))
               (prev (mem-read 64 (+ head #x20)))
               (next-t (if (> at prev) at (+ prev 1))))
          (mem-write 64 (+ head #x20) next-t)
          (mem-write 32 (+ head #x1C) (ldb (byte 32 0) tb))
          (mem-write 32 (+ head #x3C) (ldb (byte 32 32) tb))
          (mem-write 64 (+ head #x30) (+ (mem-read 64 (+ head #x30)) 1)))))
    (let ((flags rsx-event-vblank))
      (declare (type (unsigned-byte 64) flags))
      (when (/= *rsx-second-v-en* 0)
        (setq flags (logior flags rsx-event-second-vblank-base (ash rsx-event-second-vblank-base 1))))
      (rsx-lv2-send-event flags)))
  nil)

(defun gcm-vblank-needed-p ()
  "T when a handler, a waiting flip, or an LV2 RSX context needs the next vblank deadline"
  (or (/= *gcm-vblank-handler* 0)
      (/= *gcm-second-v-handler* 0)
      (gcm-flip-waits-p)
      (and (< *rsx-ctx-eq-slot* obj-max)
           (/= (logand (mem-read 32 (+ lv2-rsx-driver-info #x12C0)) #xC02) 0))))

(defun gcm-service ()
  "Run the RSX's FIFO from GET towards PUT -> its status (+RSX-IDLE+ when it
   caught up). Cheap when there is nothing to do. The PPU scheduler calls it
   whenever a thread yields, sleeps or waits and when every thread waits;
   the GCM functions that wait for the RSX call it themselves."
  (if (= *gcm-control* 0)
      +rsx-idle+
      (let ((flips (rsx-flips *gcm-rsx*)) (before (rsx-status *gcm-rsx*)))
        (rsx-run *gcm-rsx* gcm-service-budget)
        (when (and (= (rsx-status *gcm-rsx*) +rsx-error+) (/= before +rsx-error+))
          (lib:say 0 "rsx: the command at GET cannot run, and nothing after it does: no such command, a GET that is not "
                   "mapped, or a label whose memory was never named (method 0060h or 01A4h names it). A console may hang here")
          (gcm-report))
        (unless (or (= *rsx-lost-object* 0) (= *rsx-lost-object* #xFFFFFFFF))
          (lib:say 0 "rsx: a label in memory that is not described: DMA object " (hex *rsx-lost-object* 8) ", offset "
                   (hex *rsx-lost-offset* 8) " (said once). Nothing is written there, and no wait for one waits")
          (setq *rsx-lost-object* #xFFFFFFFF))
        ;; a flip of the FIFO after an immediate one that still waits takes its place, as after another of the FIFO's
        (unless (= flips (rsx-flips *gcm-rsx*)) (setq *gcm-imm-flip-pending* 0))
        ;; a flip done at once; one that waits for the vblank is done there (gcm-vblank)
        (unless (or (= flips (rsx-flips *gcm-rsx*)) (= (rsx-flip-wait *gcm-rsx*) 1))
          (let ((now (clock-now)))
            (setq *gcm-last-flip-time* now)
            (rsx-lv2-on-flip now (rsx-flip-buffer *gcm-rsx*))))
        (rsx-lv2-drain-events)
        (rsx-status *gcm-rsx*))))

(defun gcm-flip-immediate-vsync (id)
  "an immediate flip to display buffer ID in the VSYNC mode: at the next vblank, in the place of an immediate one that
   waits. A flip of the FIFO that waits for it stands: this one is then lost, without an error, as on a console
   (src/isa/rsx/README.md, \"Flips on a console\")"
  (declare (type (unsigned-byte 8) id))
  (gcm-service)                          ; what the game flushed before this call runs before it, a flip too
  (unless (= (rsx-flip-wait *gcm-rsx*) 1)
    (setq *gcm-imm-flip-pending* 1 *gcm-imm-flip-id* id))
  nil)

(defun gcm-vblank (at)
  "A vertical blank at virtual time AT (60 times a second, from the
   platform's timer): count it, owe the vblank handler a call, and end the
   flip that waits for it (VSYNC), at AT"
  (declare (type (unsigned-byte 64) at))
  (setq *gcm-vblank-count* (wrap 32 (+ *gcm-vblank-count* 1))
        *gcm-last-vblank-time* at)
  ;; the display's vblank: a flip it took is done here (its flip handler then owed below, in order)
  (rsx-event *gcm-rsx* +rsx-event-vblank+)
  (rsx-lv2-on-vblank at)
  ;; one call per vblank, the late ones too: the system library's interrupt thread takes the RSX's events one
  ;; sys_event_queue_receive at a time and calls the handler for each event with the vblank bit [PS3GCMSYS]
  (unless (or (= *gcm-vblank-handler* 0) (= *gcm-vblank-frequency* cell_gcm_display_frequency_disable))
    (setq *gcm-vblank-handlers* (wrap 32 (+ *gcm-vblank-handlers* 1))))
  ;; a progressive output has one field: its second V is this vblank
  (unless (or (= *gcm-second-v-handler* 0) (= *gcm-second-v-frequency* cell_gcm_display_frequency_disable))
    (setq *gcm-second-v-handlers* (wrap 32 (+ *gcm-second-v-handlers* 1))))
  ;; the FIFO's flip that waited is over before an immediate one shows, and the FIFO goes on after both
  (let ((waited (rsx-vblank *gcm-rsx*)))
    (when (= waited 1)
      (setq *gcm-last-flip-time* at)
      (rsx-lv2-on-flip at (rsx-flip-buffer *gcm-rsx*)))
    (when (= *gcm-imm-flip-pending* 1)
      (setq *gcm-imm-flip-pending* 0)
      (rsx-flip *gcm-rsx* *gcm-imm-flip-id*)
      (setq *gcm-last-flip-time* at)
      (rsx-lv2-on-flip at *gcm-imm-flip-id*))
    (when (and (= waited 1) (/= *gcm-control* 0))
      (gcm-service)                      ; the FIFO, where it waited for label 1
      (hle-retry-wake *gcm-control*)))   ; a full command buffer waits for the FIFO
  nil)

(defun gcm-flip-waits-p ()
  "does a VSYNC flip (the FIFO's or an immediate one) wait for the next vblank, or a flip for the display to take it?"
  (or (= (rsx-flip-wait *gcm-rsx*) 1) (= *gcm-imm-flip-pending* 1) (= (rsx-flip-latch *gcm-rsx*) 1)))

(defun gcm-next-handler ()
  "The next handler call the RSX owes the PPU -> the OPD of the handler (0
   for none); its argument is then *GCM-HANDLER-ARG*. Queue handlers first
   (a queue method comes before its flip; the argument is the head), flip
   handlers, then user handlers (the cause of each user command, in order),
   then vblank handlers. The scheduler runs it as an interrupt thread would:
   handler(arg), on a stack of its own."
  (let ((r *gcm-rsx*) (q (rsx-queue-handlers *gcm-rsx*)))
    (when (and (> (rsx-user-count r) 0) (= *gcm-user-handler* 0))
      (loop while (> (rsx-user-count r) 0) do (rsx-take-user-cause r)))   ; nobody to tell
    (when (= *gcm-queue-handler* 0)
      (setf (aref q 0) 0 (aref q 1) 0))                                     ; nobody to tell
    (cond ((> (aref q 0) 0)
           (setf (aref q 0) (- (aref q 0) 1))
           (setq *gcm-handler-arg* 0)
           *gcm-queue-handler*)
          ((> (aref q 1) 0)
           (setf (aref q 1) (- (aref q 1) 1))
           (setq *gcm-handler-arg* 1)
           *gcm-queue-handler*)
          ((and (> (rsx-flip-handlers r) 0) (/= *gcm-flip-handler* 0))
           (setf (rsx-flip-handlers r) (- (rsx-flip-handlers r) 1))
           (setq *gcm-handler-arg* 1)            ; the head
           *gcm-flip-handler*)
          ((> (rsx-user-count r) 0)
           (setq *gcm-handler-arg* (rsx-take-user-cause r))
           *gcm-user-handler*)
          ((> *gcm-vblank-handlers* 0)
           (setq *gcm-vblank-handlers* (- *gcm-vblank-handlers* 1) *gcm-handler-arg* 1)
           *gcm-vblank-handler*)
          ((> *gcm-second-v-handlers* 0)
           (setq *gcm-second-v-handlers* (- *gcm-second-v-handlers* 1) *gcm-handler-arg* 1)
           *gcm-second-v-handler*)
          (t
           (setf (rsx-flip-handlers r) 0)        ; nobody to tell
           0))))

;;; ---- the command buffer --------------------------------------------------------------------------

(defun gcm-next-segment (current)
  "the begin of the default command buffer's segment after the one CURRENT is in"
  (declare (type (unsigned-byte 32) current))
  (let ((k (floor (- current *gcm-io-address*) gcm-segment)))
    (if (>= (+ k 1) *gcm-segments*)
        (+ *gcm-io-address* #x1000)
        (+ *gcm-io-address* (* (+ k 1) gcm-segment)))))

(defun gcm-fifo-offset (ea)
  "the FIFO offset of EA: a local offset when the FIFO is in local memory, else its IO offset (#xFFFFFFFF if none)"
  (declare (type (unsigned-byte 32) ea))
  (if (= *gcm-fifo-local* 1)
      (if (and (>= ea rsx-local-base) (< (- ea rsx-local-base) rsx-local-size))
          (- ea rsx-local-base)
          #xFFFFFFFF)
      (gcm-io-offset ea)))

(defun gcm-flush (context)
  "PUT to CONTEXT's current position (when it is the default context), then run the RSX"
  (declare (type (unsigned-byte 32) context))
  (when (= context *gcm-context*)
    (let ((o (gcm-fifo-offset (guest-ref cell-gcm-context-data current context))))
      (unless (= o #xFFFFFFFF)
        (guest-set cell-gcm-control put *gcm-control* o))))
  (gcm-service))

(defun gcm-wrap (context)
  "the default context's segment is full: flush it, end it with a jump to the
   next segment and continue there once the RSX has left it"
  (declare (type (unsigned-byte 32) context))
  (let* ((current (guest-ref cell-gcm-context-data current context))
         (next (gcm-next-segment current)))
    (gcm-flush context)
    (mem-write 32 current (logior #x20000000 (gcm-fifo-offset next)))    ; the old jump
    (guest-set cell-gcm-context-data begin context next)
    (guest-set cell-gcm-context-data current context next)
    (guest-set cell-gcm-context-data end context (- (+ (logand next (lognot (- gcm-segment 1))) gcm-segment) 4))
    (gcm-trace "wrap" current next (rsx-status *gcm-rsx*))
    cell_ok))

(defun gcm-next-free-p (context)
  "has the RSX left the segment after the default context's current one? It
   may not have when the FIFO waits (a semaphore, label 1's too): the next
   segment then still holds commands it has to run"
  (declare (type (unsigned-byte 32) context))
  (gcm-flush context)
  (let* ((next (gcm-next-segment (guest-ref cell-gcm-context-data current context)))
         (from (gcm-fifo-offset next))
         (to (gcm-fifo-offset (+ (logand next (lognot (- gcm-segment 1))) gcm-segment)))
         (get (guest-ref cell-gcm-control get *gcm-control*)))
    (not (and (/= (rsx-status *gcm-rsx*) +rsx-idle+) (>= get from) (< get to)))))

(defhle "cellGcmSys" "cellGcmCallback" ((context u32) (count u32))
  ;; context->callback of the default context: the next segment once the RSX
  ;; has left it; until then the game waits, as the console's callback does
  (if (gcm-next-free-p context)
      (gcm-wrap context)
      (hle-retry cpu *gcm-control*)))

(defun gcm-command (context method count a b)
  "write a command of COUNT (1 or 2) arguments A, B to METHOD at CONTEXT's
   current position, which GCM-ROOM-P made room at"
  (declare (type (unsigned-byte 32) context method count a b))
  (let ((at (guest-ref cell-gcm-context-data current context)))
    (mem-write 32 at (logior (ash count 18) method))
    (mem-write 32 (+ at 4) a)
    (when (= count 2) (mem-write 32 (+ at 8) b))
    (guest-set cell-gcm-context-data current context (+ at 4 (* 4 count)))))

;; method addresses by name, at expansion time
(defmacro gcm-method (name) (rmi-base (rsx-find-method name)))

;;; ---- initialisation ------------------------------------------------------------------------------

;; the registers the real cellGcmInit leaves set: DMA objects and default surfaces
(defmacro gcm-initial-registers ()
  `(progn
     ,@(mapcar (lambda (p)
                 `(rsx-method *gcm-rsx* ,(rmi-base (rsx-find-method (first p))) ,(second p)))
               '((NV406E_SET_CONTEXT_DMA_SEMAPHORE #x66616661)
                 (NV4097_SET_CONTEXT_DMA_SEMAPHORE #x66606660)
                 (NV4097_SET_CONTEXT_DMA_REPORT #x66626660)
                 (NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000) (NV4097_SET_CONTEXT_DMA_COLOR_B #xFEED0000)
                 (NV4097_SET_CONTEXT_DMA_COLOR_C #xFEED0000) (NV4097_SET_CONTEXT_DMA_COLOR_D #xFEED0000)
                 (NV4097_SET_CONTEXT_DMA_ZETA #xFEED0000)
                 (NV4097_SET_SURFACE_FORMAT #x121) (NV4097_SET_SURFACE_COLOR_TARGET 1)
                 (NV4097_SET_SURFACE_PITCH_A #x40) (NV4097_SET_SURFACE_PITCH_B #x40)
                 (NV4097_SET_SURFACE_PITCH_C #x40) (NV4097_SET_SURFACE_PITCH_D #x40)
                 (NV4097_SET_SURFACE_PITCH_Z #x40) (NV4097_SET_CONTROL0 #x100000)))))

(defun gcm-init-body (context cmd-size io-size io-address is-main-memory)
  "initialise GCM with its command buffer in main memory (IS-MAIN-MEMORY /= 0) or RSX local memory (0)"
  (declare (type (unsigned-byte 32) context cmd-size io-size io-address is-main-memory))
  (let ((local (= is-main-memory 0)))
    (cond ((or (= context 0) (and (not local) (= io-address 0))) cell_gcm_error_failure)
          ((or (< cmd-size gcm-segment)
               (and (or (not local) (/= io-size 0))
                    (or (/= (logand io-address #xFFFFF) 0) (/= (logand io-size #xFFFFF) 0))))
           cell_gcm_error_invalid_alignment)
          ((if local
               (or (> cmd-size rsx-local-size) (> io-size (ash (gcm-io-pages) 20)))
               (> io-size (ash (gcm-io-pages) 20)))
           cell_gcm_error_invalid_value)
          (t
           (gcm-reset)
           (let ((r *gcm-rsx*)
                 (base (if local rsx-local-base io-address)))
             (declare (type (unsigned-byte 32) base))
             (setq *gcm-fifo-local* (if local 1 0)
                   *gcm-io-address* base *gcm-io-size* io-size
                   *gcm-segments* (floor cmd-size gcm-segment)
                   *gcm-context* (hle-alloc (guest-sizeof cell-gcm-context-data) 16)
                   *gcm-context-pointer* context
                   *gcm-control* lv2-rsx-control
                   *gcm-labels* lv2-rsx-reports
                   *gcm-offset-table* (hle-alloc (* 2 (+ 3072 512)) 16)
                   *gcm-display-info* (hle-alloc (* 8 (guest-sizeof cell-gcm-display-info)) 16)
                   *gcm-tile-info* (hle-alloc (* 15 (guest-sizeof cell-gcm-tile-info)) 16)
                   *gcm-zcull-info* (hle-alloc (* 8 (guest-sizeof cell-gcm-zcull-info)) 16))
             (when (or (= *gcm-context* 0) (= *gcm-control* 0) (= *gcm-labels* 0) (= *gcm-offset-table* 0)
                       (= *gcm-display-info* 0) (= *gcm-tile-info* 0) (= *gcm-zcull-info* 0))
               (return-from gcm-init-body cell_gcm_error_failure))
             (guest-fill *gcm-labels* gcm-label-area 0)
             (gcm-initial-labels)
             (guest-fill lv2-rsx-driver-info lv2-rsx-driver-info-size 0)
             (guest-fill *gcm-offset-table* (* 2 (+ 3072 512)) #xFF)
             (guest-fill *gcm-display-info* (* 8 (guest-sizeof cell-gcm-display-info)) 0)
             (guest-fill *gcm-tile-info* (* 15 (guest-sizeof cell-gcm-tile-info)) 0)
             (guest-fill *gcm-zcull-info* (* 8 (guest-sizeof cell-gcm-zcull-info)) 0)
             ;; the RSX: its windows, the IO region at IO offset 0 (or the local command buffer),
             ;; the FIFO at the first segment
             (setf (rsx-io-base r) base (rsx-io-size r) io-size (rsx-control r) *gcm-control*
                   (rsx-label-base r) *gcm-labels* (rsx-driver-info r) lv2-rsx-driver-info
                   (rsx-element-base r) lv2-rsx-elements
                   (rsx-flip-status r) cell_gcm_display_flip_status_done
                   (rsx-fifo-local r) (if local 1 0)
                   (rsx-io-mapped r) 1)
             (when (and (/= io-size 0) (/= io-address 0))
               (gcm-map io-address 0 io-size))
             (gcm-initial-registers)
             (guest-set cell-gcm-control put *gcm-control* #x1000)
             (guest-set cell-gcm-control get *gcm-control* #x1000)
             (guest-set cell-gcm-control ref *gcm-control* #xFFFFFFFF)
             ;; the default context: the first segment after the 4 KiB reserved at the start
             (guest-set cell-gcm-context-data begin *gcm-context* (+ base #x1000))
             (guest-set cell-gcm-context-data end *gcm-context* (- (+ base gcm-segment) 4))
             (guest-set cell-gcm-context-data current *gcm-context* (+ base #x1000))
             (guest-set cell-gcm-context-data callback *gcm-context*
                        (hle-opd-address (hle-index "cellGcmSys" "cellGcmCallback")))
             (mem-write 32 context *gcm-context*)
             cell_ok)))))

(defhle "cellGcmSys" "_cellGcmInitBody" ((context u32) (cmd-size u32) (io-size u32) (io-address u32))
  (gcm-trace "_cellGcmInitBody" context cmd-size io-size io-address)
  (gcm-init-body context cmd-size io-size io-address 1))

;; cellGcmSys 0xB70B4AD3 (RPCS3 cellGcmSys.cpp cellGcmInit2_xB70B4AD3 [RPCS3], facts only):
;; same as _cellGcmInitBody, with IS-MAIN-MEMORY (0 puts the default command buffer in RSX local memory)
(defhle "cellGcmSys" "cellGcmInit2_xB70B4AD3"
    ((context u32) (cmd-size u32) (io-size u32) (io-address u32) (is-main-memory u32))
  (:nid #xB70B4AD3)
  (gcm-trace "cellGcmInit2_xB70B4AD3" context cmd-size io-size io-address is-main-memory)
  (gcm-init-body context cmd-size io-size io-address is-main-memory))

(defhle "cellGcmSys" "cellGcmGetConfiguration" ((config u32))
  (:returns void)
  (guest-set cell-gcm-config local-address config rsx-local-base)
  (guest-set cell-gcm-config io-address config *gcm-io-address*)
  (guest-set cell-gcm-config local-size config rsx-local-size)
  (guest-set cell-gcm-config io-size config *gcm-io-size*)
  (guest-set cell-gcm-config memory-frequency config 650000000)
  (guest-set cell-gcm-config core-frequency config 500000000))

(defhle "cellGcmSys" "cellGcmGetControlRegister" ()
  (:returns u32)
  *gcm-control*)

(defhle "cellGcmSys" "cellGcmGetDefaultCommandWordSize" ()
  (:returns u32)
  *gcm-command-size*)

(defhle "cellGcmSys" "cellGcmGetDefaultSegmentWordSize" ()
  (:returns u32)
  *gcm-segment-size*)

(defhle "cellGcmSys" "cellGcmInitDefaultFifoMode" ((mode s32)) cell_ok)
(defhle "cellGcmSys" "cellGcmSetDefaultFifoSize" ((buffer-size u32) (segment-size u32)) cell_ok)

(defhle "cellGcmSys" "cellGcmSetDefaultCommandBuffer" ()
  (:returns void)
  (unless (= *gcm-context-pointer* 0)
    (mem-write 32 *gcm-context-pointer* *gcm-context*)))

(defhle "cellGcmSys" "cellGcmSetDefaultCommandBufferAndSegmentWordSize" ((buffer-size u32) (segment-size u32))
  (if (or (/= (guest-ref cell-gcm-control put *gcm-control*) #x1000)
          (/= (guest-ref cell-gcm-control get *gcm-control*) #x1000)
          (< buffer-size (* 2 segment-size)) (>= segment-size #x80000000))
      cell_gcm_error_failure
      (progn (setq *gcm-command-size* buffer-size *gcm-segment-size* segment-size)
             cell_ok)))

;;; ---- labels and reports --------------------------------------------------------------------------

;; what LV2's RSX context leaves in each label's four words (rpcs3/Emu/Cell/lv2/sys_rsx.cpp, sys_rsx_context_allocate
;; [RPCS3], facts only): no label reads 0 before the program writes it, and a program that waits for a label to
;; pass a count before its first write there goes on at once
(defconstant gcm-label-word-0 #x1337C0D3)
(defconstant gcm-label-word-1 #x1337BABE)
(defconstant gcm-label-word-2 #x1337BEEF)
(defconstant gcm-label-word-3 #x1337F001)

(defun gcm-initial-labels ()
  "the label area as the program first finds it: every label LV2's four words, but label 1, the flip's, which
   holds 0 while no flip is owed (rsx-flip clears its 16 bytes; cellGcmSetWaitFlip waits for that 0)"
  (dotimes (i 256)
    (unless (= i 1)
      (let ((a (+ *gcm-labels* (* 16 i))))
        (mem-write 32 a gcm-label-word-0)
        (mem-write 32 (+ a 4) gcm-label-word-1)
        (mem-write 32 (+ a 8) gcm-label-word-2)
        (mem-write 32 (+ a 12) gcm-label-word-3)))))

(defhle "cellGcmSys" "cellGcmGetLabelAddress" ((index u8))
  (:returns u32)
  (+ *gcm-labels* (* 16 index)))

;; notify data in IO page 241 (0x0F100000), 64 bytes per entry (RPCS3 cellGcmSys.cpp [RPCS3], facts only)
(defhle "cellGcmSys" "cellGcmGetNotifyDataAddress" ((index u32))
  (:returns u32)
  (let ((entry (aref (rsx-io-map *gcm-rsx*) 241)))
    (if (= entry #xFFFF)
        0
        (wrap 32 (+ (ash entry 20) (* index #x40))))))

;; base address of the local report area (RPCS3 cellGcmSys.cpp _cellGcmFunc12 [RPCS3], facts only)
(defhle "cellGcmSys" "_cellGcmFunc12" ()
  (:returns u32)
  (if (= *gcm-labels* 0) 0 (+ *gcm-labels* #x1400)))

(defun gcm-report-address (index location)
  (declare (type (unsigned-byte 32) index location))
  (if (= location cell_gcm_location_main)
      (rsx-io *gcm-rsx* (wrap 32 (+ gcm-report-main (* 16 (ldb (byte 20 0) index)))))
      (+ *gcm-labels* #x1400 (* 16 (ldb (byte 11 0) index)))))

(defhle "cellGcmSys" "cellGcmGetReportDataAddressLocation" ((index u32) (location u32))
  (:returns u32)
  (gcm-report-address index location))

(defhle "cellGcmSys" "cellGcmGetReportDataAddress" ((index u32))
  (:returns u32)
  (gcm-report-address index cell_gcm_location_local))

(defhle "cellGcmSys" "cellGcmGetReportDataLocation" ((index u32) (location u32))
  (:returns u32)
  (gcm-service)
  (mem-read 32 (+ (gcm-report-address index location) 8)))

(defhle "cellGcmSys" "cellGcmGetReport" ((type u32) (index u32))
  (:returns u32)
  (gcm-service)
  (if (or (< type 1) (> type 5))
      #xFFFFFFFF
      (mem-read 32 (+ (gcm-report-address index cell_gcm_location_local) 8))))

(defhle "cellGcmSys" "cellGcmGetTimeStamp" ((index u32))
  (:returns u64)
  (gcm-service)
  (mem-read 64 (gcm-report-address index cell_gcm_location_local)))

(defhle "cellGcmSys" "cellGcmGetTimeStampLocation" ((index u32) (location u32))
  (:returns u64)
  (gcm-service)
  (mem-read 64 (gcm-report-address index location)))

;;; ---- the IO map ----------------------------------------------------------------------------------

(defhle "cellGcmSys" "cellGcmAddressToOffset" ((address u32) (offset u32))
  (cond ((= offset 0) cell_gcm_error_failure)
        ((and (>= address rsx-local-base) (< (- address rsx-local-base) rsx-local-size))
         (mem-write 32 offset (- address rsx-local-base))
         cell_ok)
        ((= (gcm-io-offset address) #xFFFFFFFF) cell_gcm_error_failure)
        (t (mem-write 32 offset (gcm-io-offset address))
           cell_ok)))

(defhle "cellGcmSys" "cellGcmIoOffsetToAddress" ((io u32) (address u32))
  (let ((ea (rsx-io *gcm-rsx* io)))
    (if (or (= ea 0) (= address 0))
        cell_gcm_error_failure
        (progn (mem-write 32 address ea) cell_ok))))

(defhle "cellGcmSys" "cellGcmGetOffsetTable" ((table u32))
  (:returns void)
  (guest-set cell-gcm-offset-table io-address table *gcm-offset-table*)
  (guest-set cell-gcm-offset-table ea-address table (+ *gcm-offset-table* 6144)))

(defhle "cellGcmSys" "cellGcmGetMaxIoMapSize" ()
  (:returns u32)
  (- (ash (gcm-io-pages) 20) *gcm-reserved*))

(defhle "cellGcmSys" "cellGcmReserveIoMapSize" ((size u32))
  (cond ((/= (logand size #xFFFFF) 0) cell_gcm_error_invalid_alignment)
        ((> (+ size *gcm-reserved*) (ash (gcm-io-pages) 20)) cell_gcm_error_invalid_value)
        (t (setq *gcm-reserved* (+ *gcm-reserved* size)) cell_ok)))

(defhle "cellGcmSys" "cellGcmUnreserveIoMapSize" ((size u32))
  (cond ((/= (logand size #xFFFFF) 0) cell_gcm_error_invalid_alignment)
        ((> size *gcm-reserved*) cell_gcm_error_invalid_value)
        (t (setq *gcm-reserved* (- *gcm-reserved* size)) cell_ok)))

(defun gcm-map-checked (ea io size)
  (declare (type (unsigned-byte 32) ea io size))
  (cond ((or (= size 0) (/= (logand ea #xFFFFF) 0) (/= (logand io #xFFFFF) 0) (/= (logand size #xFFFFF) 0))
         cell_gcm_error_failure)
        ((or (= *gcm-control* 0) (> (+ (ash io -20) (ash size -20)) (gcm-io-pages))) cell_gcm_error_failure)
        (t (gcm-map ea io size)
           cell_ok)))

(defhle "cellGcmSys" "cellGcmMapEaIoAddress" ((ea u32) (io u32) (size u32))
  (gcm-trace "cellGcmMapEaIoAddress" ea io size)
  (gcm-map-checked ea io size))

(defhle "cellGcmSys" "cellGcmMapEaIoAddressWithFlags" ((ea u32) (io u32) (size u32) (flags u32))
  (gcm-trace "cellGcmMapEaIoAddressWithFlags" ea io size flags)
  (gcm-map-checked ea io size))

(defhle "cellGcmSys" "cellGcmMapMainMemory" ((ea u32) (size u32) (offset u32))
  (gcm-trace "cellGcmMapMainMemory" ea size)
  (if (or (= size 0) (/= (logand ea #xFFFFF) 0) (/= (logand size #xFFFFF) 0) (= *gcm-control* 0))
      cell_gcm_error_failure
      (let ((pages (ash size -20)) (limit (- (gcm-io-pages) (ash *gcm-reserved* -20))))
        (dotimes (io limit cell_gcm_error_no_io_page_table)
          (when (and (<= (+ io pages) limit) (gcm-io-free-p io pages))
            (gcm-map ea (ash io 20) size)
            (mem-write 32 offset (ash io 20))
            (gcm-trace "  -> io" (ash io 20))
            (return cell_ok))))))

(defhle "cellGcmSys" "cellGcmMapLocalMemory" ((address u32) (size u32))
  (mem-write 32 address rsx-local-base)
  (mem-write 32 size rsx-local-size)
  cell_ok)

(defhle "cellGcmSys" "cellGcmUnmapIoAddress" ((io u32))
  ;; unmaps only the block mapped starting at IO, leaving adjacent mappings intact
  (let ((base-o (ash io -20)))
    (if (or (/= (logand io #xFFFFF) 0) (>= base-o 512)
            (= (aref (rsx-io-map *gcm-rsx*) base-o) #xFFFF)
            (= (aref *gcm-io-map-size* base-o) 0))
        cell_gcm_error_failure
        (progn
          (gcm-unmap io (ash (aref *gcm-io-map-size* base-o) 20))
          cell_ok))))

(defhle "cellGcmSys" "cellGcmUnmapEaIoAddress" ((ea u32))
  (let ((io (gcm-io-offset ea)))
    (if (= io #xFFFFFFFF)
        cell_gcm_error_failure
        (call-hle "cellGcmSys" "cellGcmUnmapIoAddress" cpu (logand io #xFFF00000)))))

;;; ---- display buffers and flips -------------------------------------------------------------------

(defun time-flip-check ()
  "the flip log's line (timeline.lisp) when the RSX flipped since the last one"
  (unless (= (rsx-flips *gcm-rsx*) *time-flips*)
    (time-flip-line *gcm-rsx* (sched-usec) (clock-now))))

(defun gcm-set-display-buffer (id offset pitch width height)
  "register RSX display buffer ID (0..7); the table of cellGcmGetDisplayInfo is cellGcmSetDisplayBuffer's to write"
  (declare (type u8 id) (type u32 offset pitch width height))
  (let ((r *gcm-rsx*))
    (setf (aref (rsx-display-offset r) id) offset (aref (rsx-display-pitch r) id) pitch
          (aref (rsx-display-width r) id) width (aref (rsx-display-height r) id) height)
    (when (> (+ id 1) (rsx-display-count r)) (setf (rsx-display-count r) (+ id 1))))
  nil)

(defhle "cellGcmSys" "cellGcmSetDisplayBuffer"
    ((id u8) (offset u32) (pitch u32) (width u32) (height u32))
  (gcm-trace "cellGcmSetDisplayBuffer" id offset pitch width height)
  (if (> id 7)
      cell_gcm_error_failure
      (let ((info (+ *gcm-display-info* (* id (guest-sizeof cell-gcm-display-info)))))
        (gcm-set-display-buffer id offset pitch width height)
        (unless (= *gcm-display-info* 0)
          (guest-set cell-gcm-display-info offset info offset)
          (guest-set cell-gcm-display-info pitch info pitch)
          (guest-set cell-gcm-display-info width info width)
          (guest-set cell-gcm-display-info height info height))
        cell_ok)))

(defhle "cellGcmSys" "cellGcmGetDisplayInfo" ()
  (:returns u32)
  *gcm-display-info*)

(defhle "cellGcmSys" "cellGcmGetCurrentDisplayBufferId" ((id u32))
  ;; the buffer on the screen: a flip that waits for the vblank has not changed it yet
  (mem-write 8 id (rsx-shown-buffer *gcm-rsx*))
  cell_ok)

(defhle "cellGcmSys" "cellGcmGetFlipStatus" ()
  (:returns u32)
  (gcm-service)
  (rsx-flip-status *gcm-rsx*))

(defhle "cellGcmSys" "cellGcmResetFlipStatus" ()
  (:returns void)
  (setf (rsx-flip-status *gcm-rsx*) cell_gcm_display_flip_status_waiting))

(defhle "cellGcmSys" "cellGcmSetFlipStatus" ()
  (:returns void)
  (setf (rsx-flip-status *gcm-rsx*) cell_gcm_display_flip_status_done))

(defhle "cellGcmSys" "cellGcmSetFlipMode" ((mode u32))
  (:returns void)
  (gcm-trace "cellGcmSetFlipMode" mode)
  (unless (or (= mode cell_gcm_display_hsync) (= mode cell_gcm_display_vsync)
              (= mode cell_gcm_display_hsync_with_noise))
    (lib:say 0 "gcm: cellGcmSetFlipMode: mode " (udec mode) " is none of 1 (HSYNC), 2 (VSYNC) and 3"
             " (HSYNC_WITH_NOISE); flips show at once, as in HSYNC"))
  (setq *gcm-flip-mode* mode)
  (setf (rsx-flip-sync *gcm-rsx*) (if (= mode cell_gcm_display_vsync) 1 0)))

(defhle "cellGcmSys" "cellGcmSetFlipHandler" ((handler u32))
  (:returns void)
  (gcm-trace "cellGcmSetFlipHandler" handler)
  (setq *gcm-flip-handler* handler))

(defhle "cellGcmSys" "cellGcmSetVBlankHandler" ((handler u32))
  (:returns void)
  (gcm-trace "cellGcmSetVBlankHandler" handler)
  (setq *gcm-vblank-handler* handler))

(defhle "cellGcmSys" "cellGcmSetSecondVHandler" ((handler u32))
  (:returns void)
  (gcm-trace "cellGcmSetSecondVHandler" handler)
  (setq *gcm-second-v-handler* handler))

(defhle "cellGcmSys" "cellGcmSetUserHandler" ((handler u32))
  (:returns void)
  (gcm-trace "cellGcmSetUserHandler" handler)
  (setq *gcm-user-handler* handler))

(defhle "cellGcmSys" "cellGcmSetQueueHandler" ((handler u32))
  (:returns void)
  (gcm-trace "cellGcmSetQueueHandler" handler)
  (setq *gcm-queue-handler* handler))

(defhle "cellGcmSys" "cellGcmSetGraphicsHandler" ((handler u32))
  (:returns void)
  (setq *gcm-graphics-handler* handler))

(defun gcm-flip-command (context id)
  "write the flip of display buffer ID at CONTEXT's current position, where
   GCM-ROOM-P made room for 2 words -> ID, or an error"
  (declare (type (unsigned-byte 32) context id))
  (gcm-trace "flip" context id)
  (if (> id 7)
      cell_gcm_error_failure
      (progn (gcm-command context (gcm-method GCM_FLIP_COMMAND) 1 id 0)
             id)))

;; the head the system library queues and flips in each of these calls
(defconstant gcm-flip-head 1)

(defun gcm-flip-queue-find (index take)
  "the display buffer queued under flip INDEX, looked for from the index taken
   last to the one given last as the system library does -> the buffer, or
   #xFF when INDEX is not queued; with TAKE 1 the queue is taken up to INDEX"
  (declare (type (unsigned-byte 32) index) (type (unsigned-byte 8) take))
  (let ((i *gcm-flip-queue-read*) (buffer #xFF))
    (declare (type (unsigned-byte 32) i buffer))
    (loop while (and (= buffer #xFF) (/= i *gcm-flip-queue-write*)) do
      (setq i (logand (+ i 1) 7))
      (when (= i index) (setq buffer (aref *gcm-flip-queue* i))))
    (when (and (/= buffer #xFF) (= take 1)) (setq *gcm-flip-queue-read* (logand index 7)))
    buffer))

(defun gcm-finish-op (cpu op context a0 a1 a2)
  "finish a GCM command-writing HLE call once CONTEXT has room (directly or after
   a guest context->callback returned CELL_OK)"
  (declare (type ppu cpu) (type (unsigned-byte 8) op) (type (unsigned-byte 32) context a0 a1 a2))
  (cond ((= op gcm-op-prepare-flip)
         (let ((index (logand (+ *gcm-flip-queue-write* 1) 7)))
           (if (= index *gcm-flip-queue-read*)
               (progn
                 (lib:say 0 "gcm: cellGcmSetPrepareFlip: the flip queue is full (7 buffers not flipped yet, under the"
                          " flip indices after " (udec *gcm-flip-queue-read*) " up to " (udec *gcm-flip-queue-write*)
                          "): display buffer " (udec a0) " is not queued: CELL_GCM_ERROR_FAILURE")
                 (hle-set-result cpu s32 cell_gcm_error_failure))
               (progn
                 (setf (aref *gcm-flip-queue* index) a0)
                 (setq *gcm-flip-queue-write* index)
                 (gcm-command context (+ (gcm-method GCM_DRIVER_QUEUE) (* 4 gcm-flip-head)) 1 a0 0)
                 (hle-set-result cpu s32 index)))))
        ((= op gcm-op-flip)
         (if (= (gcm-flip-command context a0) cell_gcm_error_failure)
             (hle-set-result cpu s32 cell_gcm_error_failure)
             (progn (gcm-flush context) (hle-set-result cpu s32 cell_ok))))
        ((= op gcm-op-flip-cmd)
         (gcm-flip-command context a0))
        ((= op gcm-op-flip-wait-label)
         (gcm-command context (gcm-method NV406E_SEMAPHORE_OFFSET) 2 (* 16 (ldb (byte 8 0) a1)) a2)
         (gcm-flip-command context a0))
        ((= op gcm-op-wait-flip)
         (gcm-command context (gcm-method NV406E_SEMAPHORE_OFFSET) 2 #x10 0))
        ((= op gcm-op-user-cmd)
         (gcm-command context (gcm-method GCM_SET_USER_COMMAND) 1 a0 0))
        ((= op gcm-op-resc-flip)
         (gcm-flip-command context a0)
         (hle-set-result cpu s32 cell_ok)))
  nil)

(defun gcm-cb-resume-p (cpu thunk)
  "is this entry into THUNK the return of a guest context->callback on *THR-CURRENT*?
   If so, pop the saved call, finish or abort it, restore caller LR, and return T."
  (declare (type ppu cpu) (type (unsigned-byte 32) thunk))
  (let* ((th *thr-current*) (sp (aref *gcm-cb-sp* th)))
    (if (and (> sp 0) (= (wrap 32 (ppu-lr cpu)) thunk))
        (let* ((s (+ (* th gcm-cb-depth) (- sp 1)))
               (op (aref *gcm-cb-op* s))
               (lr (aref *gcm-cb-lr* s))
               (context (aref *gcm-cb-ctx* s))
               (a0 (aref *gcm-cb-a0* s))
               (a1 (aref *gcm-cb-a1* s))
               (a2 (aref *gcm-cb-a2* s))
               (cb-res (wrap 32 (hle-gpr cpu 3))))
          (setf (aref *gcm-cb-sp* th) (- sp 1)
                (aref *gcm-cb-op* s) 0
                (ppu-npc cpu) lr)
          (if (/= cb-res cell_ok)
              (when (or (= op gcm-op-prepare-flip) (= op gcm-op-flip) (= op gcm-op-resc-flip))
                (hle-set-result cpu s32 cb-res))
              (gcm-finish-op cpu op context a0 a1 a2))
          t)
        nil)))

(defun gcm-room-reserve (cpu thunk context words op a0 a1 a2)
  "ensure WORDS words fit at CONTEXT->current: GCM-ROOM-READY when ready now,
   GCM-ROOM-DEFERRED when waiting (HLE-RETRY) or tail-calling a guest
   context->callback (which returns to THUNK), or GCM-ROOM-FAILED when no
   callback can make room"
  (declare (type ppu cpu) (type (unsigned-byte 32) thunk context words a0 a1 a2) (type (unsigned-byte 8) op))
  (when (= context 0)
    (return-from gcm-room-reserve gcm-room-failed))
  (let ((cur (guest-ref cell-gcm-context-data current context))
        (end (guest-ref cell-gcm-context-data end context)))
    (when (and (<= cur end) (>= (- end cur) (* 4 words)))
      (return-from gcm-room-reserve gcm-room-ready))
    (let ((cb (guest-ref cell-gcm-context-data callback context)))
      (cond ((= cb (hle-opd-address (hle-index "cellGcmSys" "cellGcmCallback")))
             (cond ((/= context *gcm-context*) gcm-room-failed)
                   ((gcm-next-free-p context) (gcm-wrap context) gcm-room-ready)
                   (t (hle-retry cpu *gcm-control*) gcm-room-deferred)))
            ((= cb 0) gcm-room-failed)
            (t
             (let* ((th *thr-current*) (sp (aref *gcm-cb-sp* th)))
               (when (>= sp gcm-cb-depth)
                 (lib:say 0 "gcm: nested context->callback depth exceeded on thread " (udec th))
                 (return-from gcm-room-reserve gcm-room-failed))
               (let ((s (+ (* th gcm-cb-depth) sp)))
                 (setf (aref *gcm-cb-op* s) op
                       (aref *gcm-cb-lr* s) (wrap 32 (ppu-lr cpu))
                       (aref *gcm-cb-ctx* s) context
                       (aref *gcm-cb-a0* s) a0
                       (aref *gcm-cb-a1* s) a1
                       (aref *gcm-cb-a2* s) a2
                       (aref *gcm-cb-sp* th) (+ sp 1)))
               (hle-tail-call cpu cb thunk context words)
               gcm-room-deferred))))))

(defhle "cellGcmSys" "cellGcmSetPrepareFlip" ((context u32) (id u32))
  (:returns void)
  ;; the console's: display buffer ID is queued under the flip index after the last given, the FIFO gets the
  ;; queue method and no flip (cellGcmSetFlipImmediate flips it), and the result is that index [PS3GCMSYS]. The
  ;; commands the library adds after the queue method by its mode are not modelled
  (let ((thunk (hle-thunk-address (hle-index "cellGcmSys" "cellGcmSetPrepareFlip"))))
    (when (gcm-cb-resume-p cpu thunk) (return-from hle nil))
    (let ((index (logand (+ *gcm-flip-queue-write* 1) 7)))
      (gcm-trace "prepare flip" context id index)
      (cond ((> id 7)
             (lib:say 0 "gcm: cellGcmSetPrepareFlip: display buffer " (udec id) " is none of 0 to 7:"
                      " CELL_GCM_ERROR_FAILURE")
             (hle-set-result cpu s32 cell_gcm_error_failure))
            ((= index *gcm-flip-queue-read*)
             (lib:say 0 "gcm: cellGcmSetPrepareFlip: the flip queue is full (7 buffers not flipped yet, under the"
                      " flip indices after " (udec *gcm-flip-queue-read*) " up to " (udec *gcm-flip-queue-write*)
                      "): display buffer " (udec id) " is not queued: CELL_GCM_ERROR_FAILURE")
             (hle-set-result cpu s32 cell_gcm_error_failure))
            (t
             (let ((r (gcm-room-reserve cpu thunk context 2 gcm-op-prepare-flip id 0 0)))
               (cond ((= r gcm-room-ready) (gcm-finish-op cpu gcm-op-prepare-flip context id 0 0))
                     ((= r gcm-room-failed) (hle-set-result cpu s32 cell_gcm_error_failure)))))))))

(defhle "cellGcmSys" "cellGcmSetFlip" ((context u32) (id u32))
  (:returns void)
  ;; the flip and the commands before it go to the RSX now; the flip's time is
  ;; when it shows (gcm-service, gcm-vblank)
  (let ((thunk (hle-thunk-address (hle-index "cellGcmSys" "cellGcmSetFlip"))))
    (when (gcm-cb-resume-p cpu thunk) (return-from hle nil))
    (if (> id 7)
        (hle-set-result cpu s32 cell_gcm_error_failure)
        (let ((r (gcm-room-reserve cpu thunk context 2 gcm-op-flip id 0 0)))
          (cond ((= r gcm-room-ready) (gcm-finish-op cpu gcm-op-flip context id 0 0))
                ((= r gcm-room-failed) (hle-set-result cpu s32 cell_gcm_error_failure)))))))

(defhle "cellGcmSys" "_cellGcmSetFlipCommand" ((context u32) (id u32))
  (:returns void)
  (let ((thunk (hle-thunk-address (hle-index "cellGcmSys" "_cellGcmSetFlipCommand"))))
    (when (gcm-cb-resume-p cpu thunk) (return-from hle nil))
    (when (and (<= id 7) (= (gcm-room-reserve cpu thunk context 2 gcm-op-flip-cmd id 0 0) gcm-room-ready))
      (gcm-finish-op cpu gcm-op-flip-cmd context id 0 0))))

(defhle "cellGcmSys" "_cellGcmSetFlipCommandWithWaitLabel" ((context u32) (id u32) (label u32) (value u32))
  (:returns void)
  ;; wait for the label to hold VALUE, then flip: both in one segment
  (let ((thunk (hle-thunk-address (hle-index "cellGcmSys" "_cellGcmSetFlipCommandWithWaitLabel"))))
    (when (gcm-cb-resume-p cpu thunk) (return-from hle nil))
    (when (= (gcm-room-reserve cpu thunk context 5 gcm-op-flip-wait-label id label value) gcm-room-ready)
      (gcm-finish-op cpu gcm-op-flip-wait-label context id label value))))

(defhle "cellGcmSys" "cellGcmSetFlipImmediate" ((index u8))
  ;; the flip of the display buffer cellGcmSetPrepareFlip queued under flip INDEX, the queue taken up to it, without
  ;; the FIFO [PS3GCMSYS]: at once in HSYNC, or held until the next vblank in VSYNC mode (RPCS3's
  ;; RSXDisplayEngine.cpp [RPCS3], facts only); an index not queued is CELL_GCM_ERROR_FAILURE
  (gcm-trace "flip immediate" index)
  (let ((id (gcm-flip-queue-find index 1)))
    (cond ((= id #xFF)
           (if (= *gcm-flip-queue-read* *gcm-flip-queue-write*)
               (lib:say 0 "gcm: cellGcmSetFlipImmediate: flip index " (udec index) " is not queued (the queue is"
                        " empty: flip index " (udec *gcm-flip-queue-read*) " was given and taken last):"
                        " CELL_GCM_ERROR_FAILURE")
               (lib:say 0 "gcm: cellGcmSetFlipImmediate: flip index " (udec index) " is not queued (the queued"
                        " ones are the flip indices after " (udec *gcm-flip-queue-read*) " up to "
                        (udec *gcm-flip-queue-write*) "): CELL_GCM_ERROR_FAILURE"))
           cell_gcm_error_failure)
          ((= *gcm-flip-mode* cell_gcm_display_vsync)
           (gcm-flip-immediate-vsync id)
           cell_ok)
          (t (rsx-flip *gcm-rsx* id)
             (setq *gcm-last-flip-time* (clock-now))
             cell_ok))))

(defhle "cellGcmSys" "cellGcmGetDisplayBufferByFlipIndex" ((index u32))
  ;; the display buffer queued under flip INDEX, the queue left as it is; -1 when the index is not queued
  ;; [PS3GCMSYS]
  (let ((id (gcm-flip-queue-find index 0)))
    (if (= id #xFF) #xFFFFFFFF id)))

(defhle "cellGcmSys" "cellGcmSetWaitFlip" ((context u32))
  (:returns void)
  ;; the FIFO waits until the last flip is done: label 1 is 0 (rsx-flip clears it)
  (let ((thunk (hle-thunk-address (hle-index "cellGcmSys" "cellGcmSetWaitFlip"))))
    (when (gcm-cb-resume-p cpu thunk) (return-from hle nil))
    (when (= (gcm-room-reserve cpu thunk context 3 gcm-op-wait-flip 0 0 0) gcm-room-ready)
      (gcm-finish-op cpu gcm-op-wait-flip context 0 0 0))))

(defhle "cellGcmSys" "cellGcmSetWaitFlipUnsafe" ((context u32))
  (:returns void)
  ;; caller guarantees 3 words of space at context->current
  (gcm-command context (gcm-method NV406E_SEMAPHORE_OFFSET) 2 #x10 0))

(defhle "cellGcmSys" "cellGcmSetUserCommand" ((context u32) (cause u32))
  (:returns void)
  (let ((thunk (hle-thunk-address (hle-index "cellGcmSys" "cellGcmSetUserCommand"))))
    (when (gcm-cb-resume-p cpu thunk) (return-from hle nil))
    (when (= (gcm-room-reserve cpu thunk context 2 gcm-op-user-cmd cause 0 0) gcm-room-ready)
      (gcm-finish-op cpu gcm-op-user-cmd context cause 0 0))))

(defhle "cellGcmSys" "cellGcmGetLastFlipTime" ()
  (:returns u64)
  *gcm-last-flip-time*)

;; the time (system time, microseconds) of the last vblank of the second
;; field; the output is progressive, so of the last vblank
(defhle "cellGcmSys" "cellGcmGetLastSecondVTime" ()
  (:returns u64)
  *gcm-last-vblank-time*)

(defhle "cellGcmSys" "cellGcmGetVBlankCount" ()
  (:returns u64)
  *gcm-vblank-count*)

(defhle "cellGcmSys" "cellGcmGetCurrentField" ()
  (:returns u32)
  0)

(defun gcm-frequency-name (second)
  "say which call: cellGcmSetSecondVFrequency when SECOND is 1, else cellGcmSetVBlankFrequency"
  (declare (type (unsigned-byte 8) second))
  (if (= second 1)
      (lib:say-on 0 "gcm: cellGcmSetSecondVFrequency")
      (lib:say-on 0 "gcm: cellGcmSetVBlankFrequency")))

(defun gcm-frequency (second frequency current)
  "FREQUENCY when it is one of the three CELL_GCM_DISPLAY_FREQUENCY_ values,
   else CURRENT, after saying both; at 59.94 Hz with a 50 Hz output, the
   handler follows the output's vblank, which is said (SECOND: 1 for the
   second-V call, 0 for the vblank one)"
  (declare (type (unsigned-byte 8) second) (type (unsigned-byte 32) frequency current))
  (cond ((not (<= cell_gcm_display_frequency_59_94hz frequency cell_gcm_display_frequency_disable))
         (gcm-frequency-name second)
         (lib:say 0 ": frequency " (udec frequency) " is none of 1 (59.94 Hz), 2 (the scanout's) and 3"
                  " (disabled): it keeps " (udec current))
         current)
        (t
         (when (and (= frequency cell_gcm_display_frequency_59_94hz)
                    (= (video-refresh-rate) cell_video_out_refresh_rate_50hz))
           (gcm-frequency-name second)
           (lib:say 0 ": frequency 1 (59.94 Hz) with a 50 Hz output: its handler is called at the output's"
                    " 50 Hz vblank"))
         frequency)))

(defhle "cellGcmSys" "cellGcmSetVBlankFrequency" ((frequency u32))
  (:returns void)
  (gcm-trace "cellGcmSetVBlankFrequency" frequency)
  (setq *gcm-vblank-frequency* (gcm-frequency 0 frequency *gcm-vblank-frequency*)))

(defhle "cellGcmSys" "cellGcmSetSecondVFrequency" ((frequency u32))
  (:returns void)
  (gcm-trace "cellGcmSetSecondVFrequency" frequency)
  (setq *gcm-second-v-frequency* (gcm-frequency 1 frequency *gcm-second-v-frequency*)))
(defhle "cellGcmSys" "cellGcmSetDebugOutputLevel" ((level s32)) (:returns void) nil)

;;; ---- tiles and z-cull ----------------------------------------------------------------------------

(defun gcm-set-tile (index location offset size pitch comp base bank)
  "check a tile region and record it in the guest's tile info -> CELL_OK or an error"
  (declare (type (unsigned-byte 32) index location offset size pitch comp base bank))
  (cond ((or (>= index 15) (>= base 2048) (>= bank 4)) cell_gcm_error_invalid_value)
        ((or (/= (logand offset #xFFFF) 0) (/= (logand size #xFFFF) 0) (/= (logand pitch #xFF) 0))
         cell_gcm_error_invalid_alignment)
        ((or (>= location 2) (and (/= comp 0) (or (< comp 7) (> comp 12)))) cell_gcm_error_invalid_enum)
        (t
         ;; TODO: the RSX does not untile; the tile region is recorded for the game
         (let ((t0 (+ *gcm-tile-info* (* index (guest-sizeof cell-gcm-tile-info))))
               (last (if (= size 0) 0 (- size 1))))
           (guest-set cell-gcm-tile-info tile t0
                      (logior (+ location 1) (ash bank 4) (ash (ash offset -16) 16) (ash location 31)))
           (guest-set cell-gcm-tile-info limit t0
                      (logior (ash (ash (wrap 32 (+ offset last)) -16) 16) (ash location 31)))
           (guest-set cell-gcm-tile-info pitch t0 (ash (ash pitch -8) 8))
           (guest-set cell-gcm-tile-info format t0
                      (wrap 32 (logior base (ash (+ base (ash last -16)) 13) (ash comp 26) (ash 1 30)))))
         cell_ok)))

(defhle "cellGcmSys" "cellGcmSetTile"
    ((index u8) (location u8) (offset u32) (size u32) (pitch u32) (comp u8) (base u16) (bank u8))
  (gcm-trace "cellGcmSetTile" index location offset size pitch comp base bank)
  (gcm-set-tile index location offset size pitch comp base bank))

;; the same region without binding it (RPCS3's cellGcmSys.cpp [RPCS3]): the
;; tile is in effect from cellGcmBindTile on
(defhle "cellGcmSys" "cellGcmSetTileInfo"
    ((index u8) (location u8) (offset u32) (size u32) (pitch u32) (comp u8) (base u16) (bank u8))
  (gcm-trace "cellGcmSetTileInfo" index location offset size pitch comp base bank)
  (gcm-set-tile index location offset size pitch comp base bank))

(defhle "cellGcmSys" "cellGcmBindTile" ((index u8))
  (if (>= index 15) cell_gcm_error_invalid_value cell_ok))

(defhle "cellGcmSys" "cellGcmUnbindTile" ((index u8))
  (if (>= index 15) cell_gcm_error_invalid_value cell_ok))

(defhle "cellGcmSys" "cellGcmSetInvalidateTile" ((index u8)) (:returns void) nil)

(defhle "cellGcmSys" "cellGcmGetTileInfo" ()
  (:returns u32)
  *gcm-tile-info*)

(defun gcm-zcull (index offset width height start z-format aa-format direction format s-func s-ref s-mask)
  (declare (type (unsigned-byte 32) index offset width height start z-format aa-format direction format
                 s-func s-ref s-mask))
  (if (>= index 8)
      cell_gcm_error_invalid_value
      (let ((z (+ *gcm-zcull-info* (* index (guest-sizeof cell-gcm-zcull-info)))))
        (guest-set cell-gcm-zcull-info region z
                   (logior 1 (ash (ldb (byte 4 0) z-format) 4) (ash (ldb (byte 4 0) aa-format) 8)))
        (guest-set cell-gcm-zcull-info size z
                   (wrap 32 (logior (ash (ash width -6) 22) (ash (ash height -6) 6))))
        (guest-set cell-gcm-zcull-info start z (logand start (lognot #xFFF)))
        (guest-set cell-gcm-zcull-info offset z offset)
        (guest-set cell-gcm-zcull-info status0 z
                   (wrap 32 (logior (ash (ldb (byte 1 0) direction) 1) (ash (ldb (byte 1 0) format) 2)
                                    (ash (ldb (byte 4 0) s-func) 12) (ash (ldb (byte 8 0) s-ref) 16)
                                    (ash (ldb (byte 8 0) s-mask) 24))))
        (guest-set cell-gcm-zcull-info status1 z (logior #x2000 (ash #x20 16)))
        cell_ok)))

(defhle "cellGcmSys" "cellGcmBindZcull"
    ((index u8) (offset u32) (width u32) (height u32) (start u32) (z-format u32) (aa-format u32)
     (direction u32) (format u32) (s-func u32) (s-ref u32) (s-mask u32))
  (gcm-trace "cellGcmBindZcull" index offset width height)
  (gcm-zcull index offset width height start z-format aa-format direction format s-func s-ref s-mask))

(defhle "cellGcmSys" "cellGcmSetZcull"
    ((index u8) (offset u32) (width u32) (height u32) (start u32) (z-format u32) (aa-format u32)
     (direction u32) (format u32) (s-func u32) (s-ref u32) (s-mask u32))
  (:returns void)
  (gcm-zcull index offset width height start z-format aa-format direction format s-func s-ref s-mask))

(defhle "cellGcmSys" "cellGcmUnbindZcull" ((index u8))
  (if (>= index 8) cell_gcm_error_invalid_value cell_ok))

(defhle "cellGcmSys" "cellGcmGetZcullInfo" ()
  (:returns u32)
  *gcm-zcull-info*)

;; the pitches a tile takes
(declaim (type (simple-array (unsigned-byte 32) (33)) *gcm-tiled-pitches*))
(defparameter *gcm-tiled-pitches*
  (make-array 33 :element-type '(unsigned-byte 32)
                 :initial-contents '(#x0000 #x0200 #x0300 #x0400 #x0500 #x0600 #x0700 #x0800
                                     #x0A00 #x0C00 #x0D00 #x0E00 #x1000 #x1400 #x1800 #x1A00
                                     #x1C00 #x2000 #x2800 #x3000 #x3400 #x3800 #x4000 #x5000
                                     #x6000 #x6800 #x7000 #x8000 #xA000 #xC000 #xD000 #xE000
                                     #x10000)))

(defun gcm-tiled-pitch (size)
  "the smallest tile pitch that holds SIZE bytes (0 for 0 or above #x10000)"
  (declare (type (unsigned-byte 32) size))
  (dotimes (i 32 0)
    (when (and (< (aref *gcm-tiled-pitches* i) size) (<= size (aref *gcm-tiled-pitches* (+ i 1))))
      (return (aref *gcm-tiled-pitches* (+ i 1))))))

(defhle "cellGcmSys" "cellGcmGetTiledPitchSize" ((size u32))
  (:returns u32)
  (gcm-tiled-pitch size))

;; the bits past CELL_GCM_SYSTEM_MODE_MASK (1) have no meaning here: said
(defhle "cellGcmSys" "cellGcmInitSystemMode" ((mode u64))
  (gcm-trace "cellGcmInitSystemMode" mode)
  (setq *gcm-system-mode* mode)
  (when (/= (logand mode #xFFFFFFFFFFFFFFFE) 0)
    (lib:say 0 "gcm: cellGcmInitSystemMode: mode " (hex mode 16) " has bits past CELL_GCM_SYSTEM_MODE_IOMAP_512MB"
             " (1), which are not modelled; the IO space is " (udec (gcm-io-pages)) " MiB"))
  cell_ok)

;; the firmware returns CELL_OK (RPCS3 cellGcmSys.cpp cellGcmTerminate [RPCS3], facts only)
(defhle "cellGcmSys" "cellGcmTerminate" ()
  cell_ok)

(defhle-todo "cellGcmSys"
  "cellGcmDumpGraphicsError" "cellGcmSortRemapEaIoAddress" "cellGcmInitCursor"
  "cellGcmSetCursorPosition" "cellGcmSetCursorDisable" "cellGcmSetCursorEnable" "cellGcmUpdateCursor"
  "cellGcmSetCursorImageOffset")

(defun gcm-report ()
  "a line on the RSX's FIFO: GET, PUT, why it stopped, and the words around GET"
  (let* ((rsx *gcm-rsx*) (control (rsx-control rsx)))
    (unless (= control 0)
      (let* ((get (mem-read 32 (+ control 4))) (ea (rsx-fifo-address rsx (wrap 32 (- get 8)))))
        (lib:say 0 "  rsx get " (hex get 8) " put " (hex (mem-read 32 control) 8) " status " (udec (rsx-status rsx))
                 " commands " (udec (rsx-commands rsx)) " words from get-8 " (hex (mem-read 32 ea) 8) " "
                 (hex (mem-read 32 (+ ea 4)) 8) " " (hex (mem-read 32 (+ ea 8)) 8) " " (hex (mem-read 32 (+ ea 12)) 8) " "
                 (hex (mem-read 32 (+ ea 16)) 8) " " (hex (mem-read 32 (+ ea 20)) 8))))))

;;; ---- LV2 RSX syscalls (666..677) ----------------------------------------------------------------
;;;; Direct LV2 RSX driver interface used by system software and libgcm_sys.
;;;; Maps directly onto *GCM-RSX*, LV2-RSX-CONTROL (#x40100040),
;;;; LV2-RSX-DRIVER-INFO (#x40200000), LV2-RSX-REPORTS (#x40300000),
;;;; RSX-LOCAL-BASE (#xC0000000), and LV2-RSX-ELEMENTS (#x40400000: the immediate
;;;; indices, not LV2's). Layouts follow [RPCS3] lv2/sys_rsx.cpp (facts only).

(deflv2 666 "sys_rsx_device_open" ()
  cell_ok)

(deflv2 667 "sys_rsx_device_close" ()
  cell_ok)

(deflv2 668 "sys_rsx_memory_allocate"
    ((mem-handle u32) (mem-addr u32) (size u64) (flags u64) (a5 u64) (a6 u64) (a7 u64))
  (cond ((or (= mem-handle 0) (= mem-addr 0)) cell_efault)
        ((or (= size 0) (/= (logand size #xFFFFF) 0) (> size #x10000000)) -17)
        (t (setq *rsx-local-alloc-size* (ldb (byte 32 0) size)
                 *rsx-mem-handle* rsx-lv2-mem-handle)
           (when (/= *rsx-ctx-id* 0)
             (mem-write 32 (+ lv2-rsx-driver-info 8) *rsx-local-alloc-size*))
           (mem-write 32 mem-handle rsx-lv2-mem-handle)
           (mem-write 64 mem-addr rsx-local-base)
           cell_ok)))

(deflv2 669 "sys_rsx_memory_free" ((mem-handle u32))
  (cond ((= *rsx-mem-handle* 0) cell_enomem)
        (t (setq *rsx-mem-handle* 0)
           cell_ok)))

(deflv2 670 "sys_rsx_context_allocate"
    ((context-id u32) (lpar-dma-control u32) (lpar-driver-info u32) (lpar-reports u32) (mem-ctx u64) (system-mode u64))
  (cond ((or (= context-id 0) (= lpar-dma-control 0) (= lpar-driver-info 0) (= lpar-reports 0)) cell_efault)
        ((= *rsx-mem-handle* 0) cell_einval)
        (t
         (let ((local-sz *rsx-local-alloc-size*)
               (mem-hdl *rsx-mem-handle*)
               (dev-mapped *rsx-dev-mapped*))
           (declare (type (unsigned-byte 32) local-sz mem-hdl) (type (unsigned-byte 8) dev-mapped))
           (gcm-reset)
           (setq *rsx-local-alloc-size* local-sz
                 *rsx-mem-handle* mem-hdl
                 *rsx-dev-mapped* dev-mapped
                 *rsx-ctx-id* rsx-lv2-ctx-id
                 *gcm-control* lv2-rsx-control
                 *gcm-labels* lv2-rsx-reports
                 *gcm-system-mode* (if (logtest system-mode #x20) cell_gcm_system_mode_iomap_512mb 0))
           ;; initialize reports: 256 labels, 64 notify entries, 2048 report entries
           (guest-fill lv2-rsx-reports gcm-label-area 0)
           (gcm-initial-labels)
           (dotimes (i 64)
             (mem-write 64 (+ lv2-rsx-reports #x1000 (* i 16)) #xFFFFFFFFFFFFFFFF))
           (dotimes (i 2048)
             (let ((a (+ lv2-rsx-reports #x1400 (* i 16))))
               (mem-write 64 a #xFFFFFFFFFFFFFFFF)
               (mem-write 32 (+ a 8) 0)
               (mem-write 32 (+ a 12) #xFFFFFFFF)))
           ;; initialize RsxDriverInfo
           (guest-fill lv2-rsx-driver-info lv2-rsx-driver-info-size 0)
           (mem-write 32 (+ lv2-rsx-driver-info #x00) #x211)
           (mem-write 32 (+ lv2-rsx-driver-info #x04) #x5C)
           (mem-write 32 (+ lv2-rsx-driver-info #x08) local-sz)
           (mem-write 32 (+ lv2-rsx-driver-info #x0C) 1)
           (mem-write 32 (+ lv2-rsx-driver-info #x10) 500000000)
           (mem-write 32 (+ lv2-rsx-driver-info #x14) 650000000)
           (mem-write 32 (+ lv2-rsx-driver-info #x2C) #x1000)
           (mem-write 32 (+ lv2-rsx-driver-info #x30) 0)
           (mem-write 32 (+ lv2-rsx-driver-info #x34) #x1400)
           (mem-write 32 (+ lv2-rsx-driver-info #x54) (ldb (byte 32 0) system-mode))
           ;; create LV2 event queue for RSX interrupts (handler_queue at +0x12D0)
           (let ((ring (hle-alloc (* 32 (guest-sizeof sys-event)) 16)))
             (when (= ring 0) (return-from hle cell_enomem))
             (obj-create obj-equeue sys_sync_priority (+ lv2-rsx-driver-info #x12D0)
               (setf (aref *obj-attr* slot) sys_ppu_queue
                     (eq-size slot) 32 (eq-ring slot) ring)
               (setq *rsx-ctx-eq-slot* slot)))
           ;; initialize DMA control and RSX machine
           (guest-fill rsx-lv2-dma-control #x80 0)
           (let ((r *gcm-rsx*))
             (setf (rsx-control r) lv2-rsx-control
                   (rsx-label-base r) lv2-rsx-reports
                   (rsx-driver-info r) lv2-rsx-driver-info
                   (rsx-element-base r) lv2-rsx-elements
                   (rsx-device-base r) rsx-lv2-dev-addr
                   (rsx-flip-status r) cell_gcm_display_flip_status_done
                   (rsx-display-waits r) 0)
             (when (logtest system-mode #x10)
               (setq *gcm-fifo-local* 1)
               (setf (rsx-fifo-local r) 1 (rsx-io-mapped r) 1)))
           ;; the registers are bare: what a program finds after cellGcmInit is the work of libgcm's own first commands
           ;; (GCM-INITIAL-REGISTERS); one that opens the RSX without it names the labels' memory itself
           (mem-write 32 context-id rsx-lv2-ctx-id)
           (mem-write 64 lpar-dma-control rsx-lv2-dma-control)
           (mem-write 64 lpar-driver-info lv2-rsx-driver-info)
           (mem-write 64 lpar-reports lv2-rsx-reports)
           cell_ok))))

(deflv2 671 "sys_rsx_context_free" ((context-id u32))
  (cond ((or (= *rsx-ctx-id* 0) (/= context-id *rsx-ctx-id*)) cell_einval)
        (t (when (< *rsx-ctx-eq-slot* obj-max)
             (let ((s *rsx-ctx-eq-slot*))
               (loop
                 (let ((w (sched-waiter wait-equeue s sys_sync_fifo)))
                   (when (>= w ppu-thread-max) (return))
                   (sched-wake w cell_ecanceled)))
               (arena-free *sys-arena* (ldb (byte 32 0) (eq-ring s)))
               (obj-delete s)))
           (setq *rsx-ctx-id* 0 *rsx-ctx-eq-slot* obj-max *gcm-control* 0)
           cell_ok)))

(deflv2 672 "sys_rsx_context_iomap" ((context-id u32) (io u64) (ea u64) (size u64) (flags u64))
  (let ((max-io (ash (gcm-io-pages) 20)))
    (declare (type (unsigned-byte 64) max-io))
    (cond ((or (= *rsx-ctx-id* 0) (/= context-id *rsx-ctx-id*)) cell_einval)
          ((or (= size 0) (/= (logand io #xFFFFF) 0) (/= (logand ea #xFFFFF) 0)
               (/= (logand size #xFFFFF) 0) (> (+ io size) max-io))
           cell_einval)
          (t (gcm-map (ldb (byte 32 0) ea) (ldb (byte 32 0) io) (ldb (byte 32 0) size))
             cell_ok))))

(deflv2 673 "sys_rsx_context_iounmap" ((context-id u32) (io u64) (size u64))
  (let ((max-io (ash (gcm-io-pages) 20)))
    (declare (type (unsigned-byte 64) max-io))
    (cond ((or (= *rsx-ctx-id* 0) (/= context-id *rsx-ctx-id*)) cell_einval)
          ((or (= size 0) (/= (logand io #xFFFFF) 0) (/= (logand size #xFFFFF) 0) (> (+ io size) max-io))
           cell_einval)
          (t (gcm-unmap (ldb (byte 32 0) io) (ldb (byte 32 0) size))
             cell_ok))))

(deflv2 674 "sys_rsx_context_attribute"
    ((context-id u32) (package-id u32) (a3 u64) (a4 u64) (a5 u64) (a6 u64))
  (when (or (= *rsx-ctx-id* 0) (/= context-id *rsx-ctx-id*))
    (return-from hle cell_einval))
  (case package-id
    (#x001  ; FIFO_RESET: a3 = get, a4 = put
     (guest-set cell-gcm-control get *gcm-control* (ldb (byte 32 0) a3))
     (guest-set cell-gcm-control put *gcm-control* (ldb (byte 32 0) a4))
     (gcm-service)
     cell_ok)
    (#x100 cell_ok)  ; DISPLAY_MODE
    (#x101           ; DISPLAY_VSYNC: a4 == 2 vsync, 1 hsync
     (setq *gcm-flip-mode* (ldb (byte 32 0) a4))
     (setf (rsx-flip-sync *gcm-rsx*) (if (= a4 2) 1 0))
     cell_ok)
    (#x102           ; DISPLAY_FLIP
     (let ((flip-idx 0) (r *gcm-rsx*))
       (declare (type (unsigned-byte 32) flip-idx))
       (if (logtest a4 #x80000000)
           (let ((h (if (< a3 2) (ldb (byte 32 0) a3) 1))
                 (idx (logand a4 #xF)))
             (setq flip-idx (if (> idx 7)
                                (mem-read 32 (+ lv2-rsx-driver-info #x10B8 (* h #x40) #x14))
                                (ldb (byte 32 0) idx))))
           (let ((off (ldb (byte 32 0) a4)) (cnt (rsx-display-count r)))
             (dotimes (i cnt)
               (when (= (aref (rsx-display-offset r) i) off)
                 (setq flip-idx i)
                 (return)))))
       (when (> flip-idx 7) (setq flip-idx 0))
       (if (= *gcm-flip-mode* cell_gcm_display_vsync)
           (gcm-flip-immediate-vsync (ldb (byte 8 0) flip-idx))
           (progn
             (rsx-flip r flip-idx)
             (let ((now (clock-now)))
               (setq *gcm-last-flip-time* now)
               (rsx-lv2-on-flip now flip-idx))))
       cell_ok))
    (#x103           ; DISPLAY_QUEUE: a3 = head, a4 = buffer id
     (let ((h (if (< a3 2) (ldb (byte 32 0) a3) 1))
           (buf (ldb (byte 32 0) a4)))
       (let ((head (+ lv2-rsx-driver-info #x10B8 (* h #x40))))
         (mem-write 32 (+ head #x14) buf)
         (mem-write 32 (+ head 8) (logior (mem-read 32 (+ head 8)) #x40000000 (if (< buf 32) (ash 1 buf) 0))))
       (rsx-lv2-send-event (ash rsx-event-queue-base h))
       cell_ok))
    (#x104           ; DISPLAY_BUFFER: a3 = id, a4 = (width<<32)|height, a5 = (pitch<<32)|offset
     (let ((id (logand a3 #xFF)))
       (if (> id 7)
           -17
           (progn
             (gcm-set-display-buffer id (ldb (byte 32 0) a5) (ldb (byte 32 32) a5)
                                     (ldb (byte 32 32) a4) (ldb (byte 32 0) a4))
             cell_ok))))
    (#x105 cell_ok)  ; DISPLAY_BUFFER_RESET
    (#x106 cell_ok)  ; perfmon
    (#x108           ; DISPLAY_VBLANK
     (cond ((= a5 1) (setq *gcm-flip-mode* cell_gcm_display_vsync) (setf (rsx-flip-sync *gcm-rsx*) 1))
           ((= a5 2) (setq *rsx-second-v-en* (if (= a4 4) 0 1))))
     cell_ok)
    (#x10A           ; FLIP_STATUS: a3 = head, a4 = and-mask, a5 = or-mask
     (if (> a3 7)
         -17
         (let* ((h (if (< a3 2) (ldb (byte 32 0) a3) 1))
                (addr (+ lv2-rsx-driver-info #x10B8 (* h #x40) 8))
                (cur (mem-read 32 addr)))
           (mem-write 32 addr (logior (logand cur (ldb (byte 32 0) a4)) (ldb (byte 32 0) a5)))
           cell_ok)))
    ((#x10B #x10C #x10D #x300 #x301 #x302 #x600 #x601 #x602 #x603) cell_ok)
    (otherwise cell_einval)))

(deflv2 675 "sys_rsx_device_map" ((dev-addr u32) (a2 u32) (dev-id u32))
  (cond ((= dev-addr 0) cell_efault)
        (t (setq *rsx-dev-mapped* 1)
           (guest-fill rsx-lv2-dev-addr #x1000 0)
           (setf (rsx-device-base *gcm-rsx*) rsx-lv2-dev-addr)
           (mem-write 32 (+ rsx-lv2-dev-addr rsx-display-label) 1)
           (mem-write 64 dev-addr rsx-lv2-dev-addr)
           cell_ok)))

(deflv2 676 "sys_rsx_device_unmap" ((dev-id u32))
  (setq *rsx-dev-mapped* 0)
  cell_ok)

(deflv2 677 "sys_rsx_attribute" ((pkg-id u32) (a2 u32) (a3 u32) (a4 u32) (a5 u32))
  (case pkg-id
    ((#x002 #x202) nil)                 ; cellGcmSetFlipMode's two for a head
    (t (lib:say 1 "sys_rsx_attribute: package " (hex pkg-id 3) " (" (hex a2 8) " " (hex a3 8) " " (hex a4 8) " " (hex a5 8)
            ") is answered and not done")))
  cell_ok)
