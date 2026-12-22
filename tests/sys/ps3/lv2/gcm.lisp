;; cellGcmSys driving the RSX: init, the IO map, labels, the command buffer
;; (writes, flushes, the segment wrap), flips and their status, handlers,
;; tiles (after check.lisp)

(in-package :sys.ps3.lv2)

(hle-reset)
(defparameter *m* #x00200000)
(defparameter *io* #x30100000)          ; the game's IO region: 1 MiB
(defvar *gcm* (hle-module "cellGcmSys"))
(defvar *cpu* (make-cpu))

(defun gcm (name &rest args) (apply (function call) *cpu* *gcm* (compute-nid name) args) (r3 *cpu*))
(defun ctx () (mem-read 32 (+ *m* #x700)))
(defun ctx-field (i) (mem-read 32 (+ (ctx) (* 4 i))))     ; begin end current callback
(defun control (i) (mem-read 32 (+ *gcm-control* (* 4 i)))) ; put get ref

;;; init: the context, the control registers, the RSX's windows
(check "init" (gcm "_cellGcmInitBody" (+ *m* #x700) #x10000 #x100000 *io*) cell_ok)
(check "context" (mapcar #'hexs (list (ctx-field 0) (ctx-field 1) (ctx-field 2)))
       (list "30101000" "30107FFC" "30101000"))
(check "callback" (ctx-field 3) (hle-opd-address (hle-index "cellGcmSys" "cellGcmCallback")))
(check "control" (mapcar #'hexs (list (control 0) (control 1) (control 2))) (list "00001000" "00001000" "FFFFFFFF"))
(check "control register" (gcm "cellGcmGetControlRegister") *gcm-control*)
(check "rsx windows" (list (rsx-control *gcm-rsx*) (rsx-label-base *gcm-rsx*) (hexs (rsx-io *gcm-rsx* #x1234)))
       (list *gcm-control* *gcm-labels* "30101234"))
(check "initial semaphore dma" (hexs (aref (rsx-regs *gcm-rsx*) (ash #x60 -2))) "66616661")
(check "bad alignment" (gcm "_cellGcmInitBody" (+ *m* #x700) #x10000 #x100000 (+ *io* #x100)) cell_gcm_error_invalid_alignment)

;;; the IO map
(let ((out (+ *m* #x800)))
  (check "map main" (list (gcm "cellGcmMapMainMemory" #x40000000 #x200000 out) (hexs (mem-read 32 out)))
         (list cell_ok "00100000"))
  (check "map another" (list (gcm "cellGcmMapMainMemory" #x40400000 #x100000 out) (hexs (mem-read 32 out)))
         (list cell_ok "00300000"))
  (check "map unaligned" (gcm "cellGcmMapMainMemory" #x40480000 #x100000 out) cell_gcm_error_failure)
  (gcm "cellGcmAddressToOffset" #x40123456 out)
  (check "address to offset" (hexs (mem-read 32 out)) "00223456")
  (gcm "cellGcmIoOffsetToAddress" #x00223456 out)
  (check "offset to address" (hexs (mem-read 32 out)) "40123456")
  (gcm "cellGcmGetOffsetTable" out)
  (let ((io-table (mem-read 32 out)) (ea-table (mem-read 32 (+ out 4))))
    (check "offset table" (mapcar #'hexs (list (mem-read 16 (+ io-table (* 2 #x401))) (mem-read 16 (+ ea-table (* 2 3)))
                                               (mem-read 16 (+ io-table (* 2 #x405)))))
           (list "00000002" "00000404" "0000FFFF")))
  (check "map at" (gcm "cellGcmMapEaIoAddress" #x50000000 #x00800000 #x100000) cell_ok)
  (check "rsx sees it" (hexs (rsx-io *gcm-rsx* #x00800010)) "50000010")
  (check "unmap" (gcm "cellGcmUnmapIoAddress" #x00100000) cell_ok)
  (check "unmapped" (list (gcm "cellGcmAddressToOffset" #x40123456 out) (rsx-io *gcm-rsx* #x00123456))
         (list cell_gcm_error_failure 0))
  (check "unmap by ea" (gcm "cellGcmUnmapEaIoAddress" #x50000000) cell_ok)
  ;; separate contiguous mappings must unmap independently (not swallow adjacent blocks)
  (check "map adj 1" (gcm "cellGcmMapEaIoAddress" #x51000000 #x01000000 #x200000) cell_ok)
  (check "map adj 2" (gcm "cellGcmMapEaIoAddress" #x51200000 #x01200000 #x100000) cell_ok)
  (check "unmap interior refused" (gcm "cellGcmUnmapIoAddress" #x01100000) cell_gcm_error_failure)
  (check "unmap adj 1" (gcm "cellGcmUnmapIoAddress" #x01000000) cell_ok)
  (check "adj 1 gone" (list (gcm "cellGcmAddressToOffset" #x51000010 out) (rsx-io *gcm-rsx* #x01100010))
         (list cell_gcm_error_failure 0))
  (check "adj 2 kept" (list (gcm "cellGcmAddressToOffset" #x51200010 out) (hexs (mem-read 32 out))
                            (hexs (rsx-io *gcm-rsx* #x01200010)))
         (list cell_ok "01200010" "51200010"))
  (check "unmap adj 2" (gcm "cellGcmUnmapEaIoAddress" #x51200000) cell_ok)
  (check "max io" (hexs (gcm "cellGcmGetMaxIoMapSize")) "10000000"))

;;; labels and reports
;; a label before its first write holds LV2's four words, so a wait for "label >= n" on one never written ends;
;; label 1 is the flip's and holds 0 (no flip owed)
(check "labels as LV2 leaves them"
       (mapcar #'hexs (loop for k below 4 collect (mem-read 32 (+ (gcm "cellGcmGetLabelAddress" 201) (* 4 k)))))
       (list "1337C0D3" "1337BABE" "1337BEEF" "1337F001"))
(check "first and last label" (mapcar #'hexs (list (mem-read 32 *gcm-labels*) (mem-read 32 (+ *gcm-labels* #xFFC))))
       (list "1337C0D3" "1337F001"))
(check "the flip's label" (loop for k below 4 collect (mem-read 32 (+ (gcm "cellGcmGetLabelAddress" 1) (* 4 k))))
       (list 0 0 0 0))
(check "reports start at 0" (mem-read 32 (+ *gcm-labels* #x1000)) 0)
(check "label 3" (gcm "cellGcmGetLabelAddress" 3) (+ *gcm-labels* #x30))
(check "report local" (gcm "cellGcmGetReportDataAddressLocation" 2 0) (+ *gcm-labels* #x1420))

;;; the command buffer: the game writes at current, then flips
(defparameter *frame*
  (rsx-assemble 0 `((NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash 64 16) ,(ash 32 16) #x128 256 0)
                    (NV4097_SET_COLOR_CLEAR_VALUE #xFF204080)
                    (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash 64 16) ,(ash 32 16))
                    (NV4097_CLEAR_SURFACE #xF0)
                    (NV406E_SET_REFERENCE 7))))

(defun emit (words)
  (let ((at (ctx-field 2)))
    (dolist (w words) (mem-write 32 at w) (incf at 4))
    (mem-write 32 (+ (ctx) 8) at)))

(gcm "cellGcmSetDisplayBuffer" 0 0 256 64 32)
(gcm "cellGcmSetDisplayBuffer" 1 #x8000 256 64 32)
(gcm "cellGcmResetFlipStatus")
(check "flip waiting" (gcm "cellGcmGetFlipStatus") cell_gcm_display_flip_status_waiting)
(emit *frame*)
(check "nothing ran yet" (list (control 1) (gfx-clear-serial (rsx-gfx *gcm-rsx*))) (list #x1000 0))
(check "set flip" (gcm "cellGcmSetFlip" (ctx) 1) cell_ok)
;; the default flip mode is VSYNC: the frame ran and the FIFO is past the flip, which waits for the next vblank
(defun flip-label () (hexs (mem-read 32 (+ *gcm-labels* #x10))))
(defun shown-buffer ()
  "the id cellGcmGetCurrentDisplayBufferId gives"
  (gcm "cellGcmGetCurrentDisplayBufferId" (+ *m* #x880))
  (mem-read 8 (+ *m* #x880)))
(check "VSYNC: the flip waits, the FIFO does not"
       (list (gcm "cellGcmGetFlipStatus") (rsx-flips *gcm-rsx*) (rsx-status *gcm-rsx*)
             (gfx-clear-serial (rsx-gfx *gcm-rsx*)) (hexs (control 2)) (flip-label))
       (list cell_gcm_display_flip_status_waiting 1 +rsx-idle+ 1 "00000007" "FFFFFFFF"))
(check "VSYNC: the next vblank is a deadline" (plat-next-deadline) (vblank-time (+ *plat-vblanks* 1)))
(gcm-service)
(check "VSYNC: still waiting, buffer 0 on the screen" (list (gcm "cellGcmGetFlipStatus") (flip-label) (shown-buffer))
       (list cell_gcm_display_flip_status_waiting "FFFFFFFF" 0))
(gcm-vblank 16683)
(check "flipped at the vblank" (list (gcm "cellGcmGetFlipStatus") (rsx-flips *gcm-rsx*) (rsx-flip-buffer *gcm-rsx*)
                                     (gcm "cellGcmGetLastFlipTime") (flip-label) (shown-buffer))
       (list cell_gcm_display_flip_status_done 1 1 16683 "00000000" 1))
(check "no deadline without a flip waiting" (plat-next-deadline) no-deadline)
(check "caught up" (list (control 0) (control 1) (rsx-status *gcm-rsx*))
       (list (- (ctx-field 2) *io*) (- (ctx-field 2) *io*) +rsx-idle+))
(check "clear colour" (list (gfx-clear-r (rsx-gfx *gcm-rsx*)) (gfx-clear-a (rsx-gfx *gcm-rsx*)))
       (list (/ 32.0 255.0) 1.0))

;;; handlers: the flip handler is owed one call, the vblank handler one per vblank
(check "no handler" (gcm-next-handler) 0)
(gcm "cellGcmSetFlipHandler" #x12340)
(gcm "cellGcmSetVBlankHandler" #x56780)
(gcm "cellGcmSetFlip" (ctx) 0)
(check "no flip handler before the vblank" (gcm-next-handler) 0)
(gcm-vblank 33366)
(check "flip handler" (list (gcm-next-handler) *gcm-handler-arg*) (list #x12340 1))
(check "vblank handler" (list (gcm-next-handler) (gcm "cellGcmGetVBlankCount")) (list #x56780 2))
(check "nothing more" (gcm-next-handler) 0)
;;; the vblank and second-V frequencies (xspe #566): DISABLE stops a handler's calls while the vblanks go on
;;; counting, SCANOUT brings them back, a value outside 1-3 is said and keeps the one in effect
(gcm "cellGcmSetSecondVHandler" #x9A000)
(gcm-vblank 50049)
(check "vblank, then second-V handler" (list (gcm-next-handler) (gcm-next-handler) (gcm-next-handler))
       (list #x56780 #x9A000 0))
(gcm "cellGcmSetVBlankFrequency" 3)
(gcm-vblank 66732)
(check "vblank handler disabled, the count goes on"
       (list (gcm-next-handler) (gcm-next-handler) (gcm "cellGcmGetVBlankCount")) (list #x9A000 0 4))
(gcm "cellGcmSetVBlankFrequency" 7)
(check "frequency 7 said, 3 kept" *gcm-vblank-frequency* 3)
(gcm "cellGcmSetVBlankFrequency" 2)
(gcm "cellGcmSetSecondVFrequency" 3)
(gcm-vblank 83415)
(check "scanout: the vblank handler again, the second-V one disabled" (list (gcm-next-handler) (gcm-next-handler))
       (list #x56780 0))
(gcm "cellGcmSetSecondVFrequency" 0)
(check "second-V frequency 0 said, 3 kept" *gcm-second-v-frequency* 3)
(gcm "cellGcmSetSecondVHandler" 0)
(gcm "cellGcmSetVBlankFrequency" 1)
(gcm "cellGcmSetSecondVFrequency" 1)
;;; vblanks raised while the handler has not run: a call for each, as the system library's interrupt thread takes
;;; one event per vblank
(gcm-vblank 100098)
(gcm-vblank 116781)
(gcm-vblank 133464)
(check "three vblanks, three vblank handler calls"
       (list (gcm-next-handler) (gcm-next-handler) (gcm-next-handler) (gcm-next-handler) (gcm "cellGcmGetVBlankCount"))
       (list #x56780 #x56780 #x56780 0 8))

;;; the flip modes: VSYNC waits for the vblank, HSYNC and HSYNC_WITH_NOISE show at once; another value is
;;; said, and shows at once
(gcm "cellGcmSetFlipMode" 3)
(check "HSYNC_WITH_NOISE: at once" (rsx-flip-sync *gcm-rsx*) 0)
(gcm "cellGcmSetFlipMode" 2)
(check "VSYNC: at the vblank" (rsx-flip-sync *gcm-rsx*) 1)
(gcm "cellGcmSetFlipMode" 7)
(check "mode 7: at once (said)" (rsx-flip-sync *gcm-rsx*) 0)
(gcm "cellGcmSetFlipMode" 1)
(check "HSYNC: at once" (rsx-flip-sync *gcm-rsx*) 0)

;;; the user interrupt: a user command owes the user handler a call with its cause
(emit (rsx-assemble 0 '((GCM_SET_USER_COMMAND #x10001) (GCM_SET_USER_COMMAND 7))))
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))
(gcm-service)
(check "user command, no handler" (list (rsx-user-count *gcm-rsx*) (gcm-next-handler) (rsx-user-count *gcm-rsx*))
       (list 2 0 0))
(gcm "cellGcmSetUserHandler" #x9ABC0)
(emit (rsx-assemble 0 '((GCM_SET_USER_COMMAND #x10001) (GCM_SET_USER_COMMAND 7))))
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))
(gcm-service)
(check "user handler, first cause" (list (gcm-next-handler) (hexs *gcm-handler-arg*)) (list #x9ABC0 "00010001"))
(check "user handler, second cause" (list (gcm-next-handler) *gcm-handler-arg*) (list #x9ABC0 7))
(check "no more user calls" (gcm-next-handler) 0)


;;; wait for the flip, with the old flip command (no flush) and a label wait
(gcm "_cellGcmSetFlipCommandWithWaitLabel" (ctx) 1 5 9)
(gcm "cellGcmSetWaitFlip" (ctx))
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))         ; the game's flush
(gcm-service)
(check "blocked on label 5" (list (rsx-status *gcm-rsx*) (rsx-flips *gcm-rsx*)) (list +rsx-blocked+ 2))
(mem-write 32 (+ *gcm-labels* #x50) 9)
(gcm-service)
(check "label released, flipped, flip waited" (list (rsx-status *gcm-rsx*) (rsx-flips *gcm-rsx*))
       (list +rsx-idle+ 3))

;;; the segment wrap: context->callback moves to the next segment, the RSX follows the jump
(mem-write 32 (+ (ctx) 8) (- (ctx-field 1) 8))                  ; nearly full
(emit (rsx-assemble 0 '((NV406E_SET_REFERENCE 11))))
(check "callback" (gcm "cellGcmCallback" (ctx) 8) cell_ok)
(check "next segment" (mapcar #'hexs (list (ctx-field 0) (ctx-field 1) (ctx-field 2)))
       (list "30108000" "3010FFFC" "30108000"))
(check "jump written" (hexs (mem-read 32 #x30107FFC)) "20008000")
(emit (rsx-assemble 0 '((NV406E_SET_REFERENCE 12))))
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))
(gcm-service)
(check "after the jump" (list (hexs (control 2)) (hexs (control 1))) (list "0000000C" "00008008"))
(mem-write 32 (+ (ctx) 8) (- (ctx-field 1) 4))                  ; the last word: wrap back
(gcm "cellGcmCallback" (ctx) 8)
(check "back to the first" (mapcar #'hexs (list (ctx-field 0) (ctx-field 1))) (list "30101000" "30107FFC"))

;;; tiles, z-cull, pitches
(check "tile" (gcm "cellGcmSetTile" 1 0 #x100000 #x400000 #x1400 0 0 0) cell_ok)
(let ((t1 (+ (gcm "cellGcmGetTileInfo") 16)))
  (check "tile info" (mapcar #'hexs (list (mem-read 32 t1) (mem-read 32 (+ t1 4)) (mem-read 32 (+ t1 8))
                                          (mem-read 32 (+ t1 12))))
         (list "00100001" "004F0000" "00001400" "4007E000")))
(check "tile bad" (gcm "cellGcmSetTile" 1 0 #x100 #x400000 #x1400 0 0 0) cell_gcm_error_invalid_alignment)
(check "tile info, unbound" (gcm "cellGcmSetTileInfo" 2 1 #x200000 #x10000 #x200 0 3 1) cell_ok)
(let ((t2 (+ (gcm "cellGcmGetTileInfo") 32)))
  (check "tile info 2" (mapcar #'hexs (list (mem-read 32 t2) (mem-read 32 (+ t2 4)) (mem-read 32 (+ t2 8))
                                          (mem-read 32 (+ t2 12))))
         (list "80200012" "80200000" "00000200" "40006003")))
(check "tile info bad enum" (gcm "cellGcmSetTileInfo" 2 2 #x200000 #x10000 #x200 0 3 1) cell_gcm_error_invalid_enum)
(check "tiled pitches" (list (gcm "cellGcmGetTiledPitchSize" 0) (gcm "cellGcmGetTiledPitchSize" 5120)
                             (gcm "cellGcmGetTiledPitchSize" 1281) (gcm "cellGcmGetTiledPitchSize" #x10001))
       (list 0 #x1400 #x600 0))
;;; a flip without the FIFO, as the system library makes it: cellGcmSetPrepareFlip queues the buffer under a flip
;;; index and puts the queue method in the FIFO (head 1's flip flags get bit 30 and the buffer's bit), nothing
;;; shows; cellGcmSetFlipImmediate flips the buffer queued under that index
(let ((flags (+ (rsx-driver-info *gcm-rsx*) #x10C0 #x40)))
  (mem-write 32 flags 0)
  (check "prepare flip: flip index 1" (gcm "cellGcmSetPrepareFlip" (ctx) 1) 1)
  (mem-write 32 *gcm-control* (- (ctx-field 2) *io*))         ; the game's flush
  (gcm-service)
  (check "prepare flip: queued, nothing shown" (list (hexs (mem-read 32 flags)) (rsx-flips *gcm-rsx*))
         (list "40000002" 3)))
(check "flip immediate of index 1: buffer 1 shown"
       (list (gcm "cellGcmSetFlipImmediate" 1) (rsx-flips *gcm-rsx*) (rsx-flip-buffer *gcm-rsx*) (gcm-next-handler))
       (list cell_ok 4 1 #x12340))
(check "flip index 1 again: taken (said)" (list (gcm "cellGcmSetFlipImmediate" 1) (rsx-flips *gcm-rsx*))
       (list cell_gcm_error_failure 4))
(check "flip index 8 (said)" (list (gcm "cellGcmSetFlipImmediate" 8) (rsx-flips *gcm-rsx*))
       (list cell_gcm_error_failure 4))
(check "prepare flip of buffer 8 (said)" (gcm "cellGcmSetPrepareFlip" (ctx) 8) cell_gcm_error_failure)
;;; the queue: an index is looked up without taking it; a flip takes the queue up to its index; 7 queued is full
(check "two queued" (list (gcm "cellGcmSetPrepareFlip" (ctx) 2) (gcm "cellGcmSetPrepareFlip" (ctx) 0)) (list 2 3))
(check "buffers by flip index"
       (mapcar (lambda (i) (gcm "cellGcmGetDisplayBufferByFlipIndex" i)) '(1 2 3 4))
       (list #xFFFFFFFF 2 0 #xFFFFFFFF))
(check "flip index 3 takes index 2 too"
       (list (gcm "cellGcmSetFlipImmediate" 3) (rsx-flips *gcm-rsx*) (rsx-flip-buffer *gcm-rsx*)
             (gcm "cellGcmGetDisplayBufferByFlipIndex" 2) (gcm-next-handler))
       (list cell_ok 5 0 #xFFFFFFFF #x12340))
(check "7 queued, then full (said)"
       (list (mapcar (lambda (b) (gcm "cellGcmSetPrepareFlip" (ctx) b)) '(0 1 0 1 0 1 0))
             (gcm "cellGcmSetPrepareFlip" (ctx) 1))
       (list '(4 5 6 7 0 1 2) cell_gcm_error_failure))
;;; the queue interrupt: each queue method the RSX runs owes the queue handler a call, its argument the head (1);
;;; with no queue handler the calls owed are dropped (the first flush above)
(gcm "cellGcmSetQueueHandler" #x5A5A0)
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))         ; the game's flush
(gcm-service)
(check "a queue handler call of head 1 for each of the 9 queue methods since the last flush"
       (list (gcm-next-handler) *gcm-handler-arg*
             (count #x5A5A0 (mapcar (lambda (i) (gcm-next-handler)) '(2 3 4 5 6 7 8 9 10 11))))
       (list #x5A5A0 1 8))
(gcm "cellGcmSetQueueHandler" 0)
;;; in VSYNC mode cellGcmSetFlipImmediate waits for the next vblank
(gcm "cellGcmSetFlipMode" cell_gcm_display_vsync)
(gcm "cellGcmResetFlipStatus")
(check "flip immediate VSYNC: waits"
       (list (gcm "cellGcmSetFlipImmediate" 4) (rsx-flips *gcm-rsx*)
             (gcm "cellGcmGetFlipStatus") (gcm-flip-waits-p))
       (list cell_ok 5 cell_gcm_display_flip_status_waiting t))
(gcm-vblank 123456)
(check "flip immediate VSYNC: shown at vblank"
       (list (rsx-flips *gcm-rsx*) (rsx-flip-buffer *gcm-rsx*)
             (gcm "cellGcmGetFlipStatus") (gcm "cellGcmGetLastFlipTime")
             (gcm-next-handler) (gcm-flip-waits-p))
       (list 6 0 cell_gcm_display_flip_status_done 123456 #x12340 nil))
(gcm "cellGcmSetFlipMode" cell_gcm_display_hsync)

;;; a handler's call ends with its thread. The game creates a thread right after: it takes
;;; the slot the handler left (the lowest free one). The next owed call starts all the same,
;;; where the platform once took the new thread in that slot for the handler still running
;;; and started no handler again (host threads: the game's create comes before the
;;; platform's next look)
(plat-reset)
(gcm "cellGcmSetFlip" (ctx) 0)
(plat-handlers)
(defparameter *first-handler* *plat-handler*)
(check "a handler call runs" (list (< *first-handler* ppu-thread-max) (aref *thr-entry* *first-handler*))
       (list t #x12340))
(gcm "cellGcmSetFlip" (ctx) 0)
(plat-handlers)
(check "the next call waits for it" *plat-handler* *first-handler*)
(thread-exit *first-handler* 0)
(let ((param (+ *m* #x900)) (id (+ *m* #x910)))
  (mem-write 32 param #x77770) (mem-write 32 (+ param 4) 0)
  (check "the game creates a thread" (list (sc *cpu* 52 id param 0 0 1000 #x4000 0 0) (mem-read 64 id))
         (list cell_ok (ppu-thread-id *first-handler*))))
(plat-handlers)
(check "the next call runs beside it" (list (/= *plat-handler* *first-handler*) (< *plat-handler* ppu-thread-max)
                                            (aref *thr-entry* (min *plat-handler* (- ppu-thread-max 1))))
       (list t t #x12340))

(format t "gcm: ~D commands, ~D flips~%" (rsx-commands *gcm-rsx*) (rsx-flips *gcm-rsx*))

;;; the system mode: with CELL_GCM_SYSTEM_MODE_IOMAP_512MB the IO space is 512 MiB; a new init keeps the mode
(check "system mode 512 MiB" (gcm "cellGcmInitSystemMode" 1) cell_ok)
(check "init again" (gcm "_cellGcmInitBody" (+ *m* #x700) #x10000 #x100000 *io*) cell_ok)
(check "max io at 512 MiB" (hexs (gcm "cellGcmGetMaxIoMapSize")) "20000000")
(check "map past 256 MiB" (gcm "cellGcmMapEaIoAddress" #x50000000 #x18000000 #x100000) cell_ok)
(check "the RSX sees it" (hexs (rsx-io *gcm-rsx* #x18000010)) "50000010")
(check "map past 512 MiB" (gcm "cellGcmMapEaIoAddress" #x50100000 #x20000000 #x100000) cell_gcm_error_failure)
(check "system mode with unknown bits" (gcm "cellGcmInitSystemMode" #x12) cell_ok)
(check "max io at 256 MiB" (hexs (gcm "cellGcmGetMaxIoMapSize")) "10000000")
(check "map past 256 MiB, refused" (gcm "cellGcmMapEaIoAddress" #x50200000 #x19000000 #x100000) cell_gcm_error_failure)

;;; cellResc, the model of its flip: a source becomes the display buffer of its index and its flip
;;; is queued in the game's command buffer; the flip status and the wait are GCM's
(defparameter *resc* (hle-module "cellResc"))
(defun resc (name &rest args) (apply (function call) *cpu* *resc* (compute-nid name) args) (r3 *cpu*))
(let ((cfg (+ *m* #x2000)) (out (+ *m* #x2100)) (surf (+ *m* #x2200)) (src (+ *m* #x2300)))
  (guest-fill cfg 28 0) (mem-write 32 cfg 28) (mem-write 32 (+ cfg 8) (logior 4 8))
  (check "resc: not initialized" (resc "cellRescSetDisplayMode" 4) cell_resc_error_not_initialized)
  (check "resc: init" (resc "cellRescInit" cfg) cell_ok)
  (check "resc: init twice" (resc "cellRescInit" cfg) cell_resc_error_reinitialized)
  (check "resc: 720p's buffer mode" (list (resc "cellRescVideoOutResolutionId2RescBufferMode" 2 out) (mem-read 32 out))
         (list cell_ok 4))
  (check "resc: a mode the configuration lacks" (resc "cellRescSetDisplayMode" 1) cell_resc_error_bad_argument)
  (check "resc: display mode 720p" (resc "cellRescSetDisplayMode" 4) cell_ok)
  (guest-fill out 12 #xEE)
  (check "resc: its buffers need nothing" (list (resc "cellRescGetBufferSize" out (+ out 4) (+ out 8))
                                               (mem-read 32 out) (mem-read 32 (+ out 4)) (mem-read 32 (+ out 8)))
         (list cell_ok 0 0 0))
  (check "resc: a colour buffer not aligned to 128" (resc "cellRescSetBufferAddress" (+ out 4) out out)
         cell_resc_error_bad_alignment)
  (guest-fill surf 64 0)
  (mem-write 8 (+ surf 2) 8) (mem-write 32 (+ surf 8) #x8000) (mem-write 32 (+ surf 24) 256)
  (mem-write 16 (+ surf 52) 64) (mem-write 16 (+ surf 54) 32)                  ; width, height at 52
  (check "resc: a GCM surface as a source"
         (list (resc "cellRescGcmSurface2RescSrc" surf src) (mem-read 32 src) (mem-read 32 (+ src 4))
               (mem-read 16 (+ src 8)) (mem-read 16 (+ src 10)) (hexs (mem-read 32 (+ src 12))))
         (list cell_ok 8 256 64 32 "00008000"))
  (check "resc: source 8" (resc "cellRescSetSrc" 8 src) cell_resc_error_bad_argument)
  (check "resc: source 1" (resc "cellRescSetSrc" 1 src) cell_ok)
  (resc "cellRescResetFlipStatus")
  (check "resc: flip waiting" (resc "cellRescGetFlipStatus") cell_gcm_display_flip_status_waiting)
  (gcm "cellGcmSetDisplayBuffer" 1 #x9000 512 128 48)
  (let ((flips (rsx-flips *gcm-rsx*)) (at (ctx-field 2)) (info (+ (gcm "cellGcmGetDisplayInfo") 16)))
    (check "resc: convert and flip source 1" (resc "cellRescSetConvertAndFlip" (ctx) 1) cell_ok)
    (check "resc: display buffer 1 is the source"
           (list (hexs (aref (rsx-display-offset *gcm-rsx*) 1)) (aref (rsx-display-pitch *gcm-rsx*) 1)
                 (aref (rsx-display-width *gcm-rsx*) 1) (aref (rsx-display-height *gcm-rsx*) 1))
           (list "00008000" 256 64 32))
    (check "resc: cellGcmGetDisplayInfo's entry 1 is still cellGcmSetDisplayBuffer's"
           (loop for i below 4 collect (mem-read 32 (+ info (* 4 i)))) '(#x9000 512 128 48))
    (resc "cellRescSetWaitFlip" (ctx))
    (check "resc: the wait queued after the flip" (> (ctx-field 2) at) t)
    (mem-write 32 *gcm-control* (- (ctx-field 2) *io*))         ; the game's flush
    (gcm-service)
    (check "resc: the flip waits for the vblank (VSYNC)"
           (list (- (rsx-flips *gcm-rsx*) flips) (resc "cellRescGetFlipStatus") (rsx-status *gcm-rsx*))
           (list 1 cell_gcm_display_flip_status_waiting +rsx-blocked+))   ; at cellRescSetWaitFlip's wait
    (gcm-vblank 50050)
    (check "resc: flipped to buffer 1, the status done"
           (list (- (rsx-flips *gcm-rsx*) flips) (rsx-flip-buffer *gcm-rsx*) (resc "cellRescGetFlipStatus"))
           (list 1 1 cell_gcm_display_flip_status_done))))

;;; additional cellGcmSys functions: notify data, _cellGcmFunc12, SetWaitFlipUnsafe, Terminate,
;;; and 0xB70B4AD3 (cellGcmInit2_xB70B4AD3, main and local FIFO modes)
(check "notify data unmapped" (gcm "cellGcmGetNotifyDataAddress" 0) 0)
(check "map page 241 for notify" (gcm "cellGcmMapEaIoAddress" #x50000000 #x0F100000 #x100000) cell_ok)
(check "notify data mapped"
       (list (hexs (gcm "cellGcmGetNotifyDataAddress" 0)) (hexs (gcm "cellGcmGetNotifyDataAddress" 3)))
       (list "50000000" "500000C0"))
(check "unmap notify page" (gcm "cellGcmUnmapIoAddress" #x0F100000) cell_ok)
(check "notify data unmapped again" (gcm "cellGcmGetNotifyDataAddress" 0) 0)
(check "_cellGcmFunc12 returns local report base"
       (gcm "_cellGcmFunc12") (gcm "cellGcmGetReportDataAddress" 0))
(let ((before (ctx-field 2)))
  (gcm "cellGcmSetWaitFlipUnsafe" (ctx))
  (check "wait flip unsafe emits 3-word semaphore wait"
         (list (- (ctx-field 2) before) (hexs (mem-read 32 (+ before 4))) (hexs (mem-read 32 (+ before 8))))
         (list 12 "00000010" "00000000")))
(check "cellGcmTerminate" (gcm "cellGcmTerminate") cell_ok)

(defun gcm-nid (nid-val &rest args) (apply (function call) *cpu* *gcm* nid-val args) (r3 *cpu*))
(check "0xB70B4AD3 resolves" (>= (hle-resolve *gcm* #xB70B4AD3) 0) t)
(check "init2 null context" (gcm-nid #xB70B4AD3 0 #x10000 0 0 0) cell_gcm_error_failure)
(check "init2 bad cmd size" (gcm-nid #xB70B4AD3 (+ *m* #x700) #x4000 0 0 0) cell_gcm_error_invalid_alignment)
(check "init2 main memory mode" (gcm-nid #xB70B4AD3 (+ *m* #x700) #x10000 #x100000 *io* 1) cell_ok)
(check "init2 main context"
       (mapcar #'hexs (list (ctx-field 0) (ctx-field 1) (ctx-field 2)))
       (list "30101000" "30107FFC" "30101000"))
(check "init2 local FIFO mode" (gcm-nid #xB70B4AD3 (+ *m* #x700) #x10000 0 0 0) cell_ok)
(let ((cfg (+ *m* #x2400)) (out (+ *m* #x2440)))
  (gcm "cellGcmGetConfiguration" cfg)
  (check "init2 local context and config"
         (mapcar #'hexs (list (ctx-field 0) (ctx-field 1) (ctx-field 2)
                              (mem-read 32 cfg) (mem-read 32 (+ cfg 4)) (mem-read 32 (+ cfg 12))))
         (list "C0001000" "C0007FFC" "C0001000" "C0000000" "C0000000" "00000000"))
  (check "init2 local: map main memory uses IO page 0 without clobbering local FIFO"
         (list (gcm "cellGcmMapMainMemory" #x40000000 #x100000 out)
               (hexs (mem-read 32 out)) (hexs (rsx-io *gcm-rsx* 0)))
         (list cell_ok "00000000" "40000000"))
  (emit (rsx-assemble 0 '((NV406E_SET_REFERENCE 42))))
  (gcm-flush (ctx))
  (check "init2 local: FIFO runs commands from local memory despite IO page 0 mapping"
         (list (hexs (control 1)) (hexs (control 2)) (rsx-status *gcm-rsx*))
         (list "00001008" "0000002A" +rsx-idle+))
  (mem-write 32 (+ (ctx) 8) (ctx-field 1))
  (check "init2 local: callback wraps to segment 1"
         (list (gcm "cellGcmCallback" (ctx) 8) (hexs (ctx-field 0)) (hexs (mem-read 32 #xC0007FFC)))
         (list cell_ok "C0008000" "20008000")))

;;; guest context->callback invocation when a command-writing GCM or RESC call fills the buffer
(check "init for guest callback tests" (gcm "_cellGcmInitBody" (+ *m* #x700) #x10000 #x100000 *io*) cell_ok)
(let* ((opd (+ *m* #x2500))
       (cb-entry #x00014000)
       (cb-toc #x00098000)
       (caller-lr #x00012344)
       (user-thunk (hle-thunk-address (hle-index "cellGcmSys" "cellGcmSetUserCommand")))
       (flip-thunk (hle-thunk-address (hle-index "cellGcmSys" "cellGcmSetFlip")))
       (resc-wait-thunk (hle-thunk-address (hle-index "cellResc" "cellRescSetWaitFlip")))
       (custom (+ *m* #x2520))
       (seg-a (+ *io* #x20000))
       (seg-b (+ *io* #x28000))
       (resc-mod (hle-module "cellResc")))
  (mem-write 32 opd cb-entry)
  (mem-write 32 (+ opd 4) cb-toc)
  ;; custom non-default context with guest callback, full (current == end)
  (mem-write 32 custom seg-a)
  (mem-write 32 (+ custom 4) (+ seg-a #x100))
  (mem-write 32 (+ custom 8) (+ seg-a #x100))
  (mem-write 32 (+ custom 12) opd)
  (setf (ppu-lr *cpu*) caller-lr)
  (gcm "cellGcmSetUserCommand" custom #x42)
  (check "guest callback tail-call from cellGcmSetUserCommand"
         (list (hexs (ppu-npc *cpu*)) (hexs (aref (ppu-gpr *cpu*) 2))
               (hexs (ppu-lr *cpu*)) (hexs (r3 *cpu*)) (aref (ppu-gpr *cpu*) 4))
         (list (hexs cb-entry) (hexs cb-toc) (hexs user-thunk) (hexs custom) 2))
  ;; guest callback switches custom context to seg-b and returns CELL_OK to cellGcmSetUserCommand's thunk
  (mem-write 32 custom seg-b)
  (mem-write 32 (+ custom 4) (+ seg-b #x100))
  (mem-write 32 (+ custom 8) seg-b)
  (setf (ppu-lr *cpu*) user-thunk)
  (gcm "cellGcmSetUserCommand" cell_ok)
  (check "guest callback resume writes user command and restores caller LR"
         (list (hexs (ppu-npc *cpu*)) (hexs (mem-read 32 (+ custom 8)))
               (hexs (mem-read 32 seg-b)) (hexs (mem-read 32 (+ seg-b 4))))
         (list (hexs caller-lr) (hexs (+ seg-b 8))
               (hexs (logior (ash 1 18) (gcm-method GCM_SET_USER_COMMAND))) "00000042"))
  ;; guest callback returning an error aborts cellGcmSetFlip without writing
  (mem-write 32 (+ custom 8) (+ seg-b #x100))
  (mem-write 32 (+ seg-b #x100) #xDEADBEEF)
  (setf (ppu-lr *cpu*) caller-lr)
  (gcm "cellGcmSetFlip" custom 0)
  (check "guest callback tail-call from cellGcmSetFlip"
         (list (hexs (ppu-npc *cpu*)) (hexs (r3 *cpu*)) (aref (ppu-gpr *cpu*) 4))
         (list (hexs cb-entry) (hexs custom) 2))
  (setf (ppu-lr *cpu*) flip-thunk)
  (gcm "cellGcmSetFlip" cell_gcm_error_failure)
  (check "guest callback error aborts flip and returns error"
         (list (hexs (ppu-npc *cpu*)) (r3 *cpu*) (hexs (mem-read 32 (+ seg-b #x100))))
         (list (hexs caller-lr) cell_gcm_error_failure "DEADBEEF"))
  ;; null callback does not overflow past end
  (mem-write 32 (+ custom 12) 0)
  (mem-write 32 (+ custom 8) (+ seg-b #x100))
  (setf (ppu-lr *cpu*) caller-lr)
  (check "null callback refuses full cellGcmSetFlip without overflow"
         (list (gcm "cellGcmSetFlip" custom 0) (hexs (mem-read 32 (+ custom 8)))
               (hexs (mem-read 32 (+ seg-b #x100))))
         (list cell_gcm_error_failure (hexs (+ seg-b #x100)) "DEADBEEF"))
  (gcm "cellGcmSetUserCommand" custom #x99)
  (check "null callback skips full cellGcmSetUserCommand without overflow"
         (list (hexs (mem-read 32 (+ custom 8))) (hexs (mem-read 32 (+ seg-b #x100))))
         (list (hexs (+ seg-b #x100)) "DEADBEEF"))
  ;; default context with replaced guest callback + nested command inside callback
  (mem-write 32 (+ (ctx) 12) opd)
  (mem-write 32 (+ (ctx) 8) (ctx-field 1))
  (setf (ppu-lr *cpu*) caller-lr)
  (gcm "cellGcmSetFlip" (ctx) 0)
  (check "default context invokes replaced guest callback"
         (list (hexs (ppu-npc *cpu*)) (hexs (r3 *cpu*)) (aref (ppu-gpr *cpu*) 4))
         (list (hexs cb-entry) (hexs (ctx)) 2))
  ;; callback switches default context to segment 1 and emits a user command before returning
  (mem-write 32 (ctx) (+ *io* #x8000))
  (mem-write 32 (+ (ctx) 4) (+ *io* #xFFFC))
  (mem-write 32 (+ (ctx) 8) (+ *io* #x8000))
  (setf (ppu-lr *cpu*) (+ cb-entry #x20))
  (gcm "cellGcmSetUserCommand" (ctx) #x77)
  (setf (ppu-lr *cpu*) flip-thunk)
  (gcm "cellGcmSetFlip" cell_ok)
  (check "default context resumes flip after nested user command"
         (list (hexs (ppu-npc *cpu*)) (r3 *cpu*) (hexs (ctx-field 2))
               (hexs (mem-read 32 (+ *io* #x8004)))
               (hexs (mem-read 32 (+ *io* #x8008))))
         (list (hexs caller-lr) cell_ok (hexs (+ *io* #x8010))
               "00000077" (hexs (logior (ash 1 18) (gcm-method GCM_FLIP_COMMAND)))))
  ;; cellRescSetWaitFlip invokes guest callback when full
  (mem-write 32 (+ custom 12) opd)
  (mem-write 32 (+ custom 8) (+ seg-b #x100))
  (setf (ppu-lr *cpu*) caller-lr)
  (call *cpu* resc-mod (compute-nid "cellRescSetWaitFlip") custom)
  (check "cellRescSetWaitFlip tail-calls guest callback with 3 words"
         (list (hexs (ppu-npc *cpu*)) (hexs (r3 *cpu*)) (aref (ppu-gpr *cpu*) 4))
         (list (hexs cb-entry) (hexs custom) 3))
  (mem-write 32 (+ custom 8) seg-b)
  (setf (ppu-lr *cpu*) resc-wait-thunk)
  (call *cpu* resc-mod (compute-nid "cellRescSetWaitFlip") cell_ok)
  (check "cellRescSetWaitFlip resumes and writes 3-word wait"
         (list (hexs (ppu-npc *cpu*)) (hexs (mem-read 32 (+ custom 8))) (hexs (mem-read 32 (+ seg-b 4))))
         (list (hexs caller-lr) (hexs (+ seg-b 12)) "00000010")))

;;; A game with two command lists, used in turn. A list waits for the last flip, writes its frame's number to label
;;; 66, flips, and jumps back to the frame's segment. Once the game reads a frame's number there it writes the
;;; frame after next over the same list, the jump after the flip too. Here it does so before the first flip's
;;; vblank: a FIFO that stood at that flip would go on into the third frame's jump, to PUT, and run neither the
;;; second frame nor the third.
(gcm "cellGcmSetFlipMode" cell_gcm_display_vsync)
(let ((lists '(#x80000 #x90000)) (flips (rsx-flips *gcm-rsx*)) (label (+ *gcm-labels* (* 16 66)))
      (get (control 1)) (time 1000000) (wait t))
  (labels ((put-words (io items)
             (loop for w in (rsx-assemble io items) for a from (+ *io* io) by 4 do (mem-write 32 a w)))
           (segment (n) (+ #xA0000 (* 16 n)))
           (frame (n)
             (let ((list (nth (mod n 2) lists)))
               (put-words list `(,@(when wait '((NV406E_SEMAPHORE_OFFSET #x10) (NV406E_SEMAPHORE_ACQUIRE 0)))
                                 (NV406E_SEMAPHORE_OFFSET #x420) (NV406E_SEMAPHORE_RELEASE ,n)
                                 (GCM_FLIP_COMMAND ,(mod n 2)) (:jump ,(+ (segment n) 4))))
               (put-words (segment n) `((:jump ,list)))
               (put-words (+ (segment (- n 1)) 4) `((:jump ,(segment n))))
               (mem-write 32 *gcm-control* (+ (segment n) 4))
               (gcm-service)))
           (start ()                     ; no frame done yet, the FIFO at segment 0's end
             (mem-write 32 label 0)
             (mem-write 32 *gcm-control* (+ (segment 0) 4))
             (mem-write 32 (+ *gcm-control* 4) (+ (segment 0) 4)))
           (flush-words (items)          ; ITEMS alone, from there, not run yet
             (start)
             (put-words (+ (segment 0) 4) items)
             (mem-write 32 *gcm-control* (+ (segment 0) 4 (* 4 (length (rsx-assemble 0 items))))))
           (run-words (items) (flush-words items) (gcm-service))
           (done () (mem-read 32 label))
           (vblank () (incf time 16683) (gcm-vblank time) (done)))
    (start)
    (setf (rsx-flip-wait *gcm-rsx*) 0)    ; not the flip the checks above left waiting
    (mem-write 32 (+ *gcm-labels* #x10) 0)
    (frame 1)
    (check "two lists: frame 1 is done" (done) 1)
    (frame 2)
    (frame 3)
    (check "frame 2 waits for frame 1's flip" (list (done) (flip-label)) (list 1 "FFFFFFFF"))
    (check "then a frame a vblank, none lost" (list (vblank) (vblank) (vblank)) (list 2 3 3))
    (check "three flips done, the FIFO at its end"
           (list (- (rsx-flips *gcm-rsx*) flips) (flip-label) (control 1) (rsx-status *gcm-rsx*))
           (list 3 "00000000" (+ (segment 3) 4) +rsx-idle+))
    ;; two flips with no wait between them: the second takes the first one's place, one end at the vblank and one
    ;; handler call, as on a console (src/isa/rsx/README.md, "Flips on a console")
    (let ((handlers (rsx-flip-handlers *gcm-rsx*)))
      (run-words '((GCM_FLIP_COMMAND 0) (GCM_FLIP_COMMAND 1) (NV406E_SEMAPHORE_OFFSET #x420) (NV406E_SEMAPHORE_RELEASE 9)))
      (check "a second flip does not hold the FIFO" (list (done) (rsx-status *gcm-rsx*) (flip-label))
             (list 9 +rsx-idle+ "FFFFFFFF"))
      (check "the second is shown at the vblank, with one handler call"
             (list (vblank) (shown-buffer) (flip-label) (- (rsx-flip-handlers *gcm-rsx*) handlers))
             (list 9 1 "00000000" 1)))
    ;; the same two lists with no wait for the flip in them: each frame is written over the frame before last once
    ;; that one's number is read, and every frame runs
    (start)
    (setq wait nil)
    (let ((sent 2))
      (frame 1) (frame 2)
      (dotimes (v 4)
        (loop while (and (< sent 6) (>= (done) (- sent 1))) do (incf sent) (frame sent))
        (vblank))
      (check "lists that wait for no flip: 6 frames sent, 6 run" (list sent (done) (control 1))
             (list 6 6 (+ (segment 6) 4))))
    ;; immediate flips beside the FIFO's before one vblank, from buffer 0: what the call returns, the buffer shown and
    ;; the handler calls are a console's (src/isa/rsx/README.md, "Flips on a console"). The FIFO's flip is flushed and
    ;; not run yet where an immediate one follows it
    (labels ((fifo (id) (flush-words `((GCM_FLIP_COMMAND ,id))))
             (immediate (id)
               (let ((index (logand (+ *gcm-flip-queue-write* 1) 7)))
                 (setf (aref *gcm-flip-queue* index) id *gcm-flip-queue-write* index)
                 (gcm "cellGcmSetFlipImmediate" index)))
             (outcome (first second)     ; the answers, the buffer before and after the vblank, the handler calls
               (fifo 0) (gcm-service) (vblank)
               (let* ((handlers (rsx-flip-handlers *gcm-rsx*)) (a (funcall first)) (b (funcall second)))
                 (gcm-service)
                 (list a b (shown-buffer) (progn (vblank) (shown-buffer)) (- (rsx-flip-handlers *gcm-rsx*) handlers)
                       (progn (vblank) (shown-buffer))))))
      (check "an immediate flip alone" (outcome (lambda () (immediate 2)) (lambda () nil)) (list 0 nil 0 2 1 2))
      (check "the FIFO's flip to 1, then an immediate one to 2: the FIFO's stands, the other is lost with no error"
             (outcome (lambda () (fifo 1) nil) (lambda () (immediate 2))) (list nil 0 0 1 1 1))
      (check "an immediate flip to 2, then the FIFO's to 1: the FIFO's stands"
             (outcome (lambda () (immediate 2)) (lambda () (fifo 1) nil)) (list 0 nil 0 1 1 1))
      (check "two immediate flips, to 2 and to 1: the later one stands"
             (outcome (lambda () (immediate 2)) (lambda () (immediate 1))) (list 0 0 0 1 1 1)))
    ;; a VSYNC flip waits and the mode changes: an immediate flip takes its place, one handler call for the two
    (let ((handlers (rsx-flip-handlers *gcm-rsx*)))
      (run-words '((GCM_FLIP_COMMAND 1)))
      (gcm "cellGcmSetFlipMode" cell_gcm_display_hsync)
      (rsx-flip *gcm-rsx* 0)
      (check "a VSYNC flip, then an HSYNC immediate one: buffer 0, one handler call"
             (progn (vblank) (list (shown-buffer) (- (rsx-flip-handlers *gcm-rsx*) handlers))) (list 0 1)))
    (mem-write 32 *gcm-control* get)
    (mem-write 32 (+ *gcm-control* 4) get)))
(gcm "cellGcmSetFlipMode" cell_gcm_display_hsync)
