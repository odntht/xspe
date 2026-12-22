;;;; resc.lisp - cellResc: a behavioural model of the resolution converter's flip.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; No public source documents how libresc converts a frame (RPCS3's Modules/cellResc.cpp
;;;; [RPCS3] checks the arguments and leaves every conversion a todo). What a game sees is
;;;; modelled instead, as LV2's GCM already has it: cellRescSetConvertAndFlip makes the source
;;;; buffer SetSrc gave the display buffer of the same index and queues its flip in the game's
;;;; command buffer (gcmsys.lisp), so the frame shows when the RSX reaches it; the presenter
;;;; scales it to the window. cellRescGetFlipStatus and cellRescResetFlipStatus are the GCM flip
;;;; status, cellRescSetWaitFlip the GCM wait. The structures' layouts are PSL1GHT's
;;;; ppu/include/rsx/resc.h, the checks and error codes RPCS3's.

(in-package :sys.ps3.lv2)

(defconstant cell_resc_error_not_initialized #x80210301)
(defconstant cell_resc_error_reinitialized #x80210302)
(defconstant cell_resc_error_bad_alignment #x80210303)
(defconstant cell_resc_error_bad_argument #x80210304)
(defconstant resc-src-max 8)

;; rescSrc: format, pitch, width, height (16 bits each), offset in local memory
(define-guest-struct cell-resc-src (:pack 4)
  (format u32) (pitch u32) (width u16) (height u16) (offset u32))
;; rescDsts: format, pitch, height alignment
(define-guest-struct cell-resc-dsts (:pack 4) (format u32) (pitch u32) (height-align u32))
;; CellGcmSurface (RPCS3's Emu/RSX/GCM.h): the colour surfaces' offsets and pitches, the size
(define-guest-struct cell-gcm-surface (:pack 4)
  (type u8) (antialias u8) (color-format u8) (color-target u8) (color-location u8 4)
  (color-offset u32 4) (color-pitch u32 4) (depth-format u8) (depth-location u8) (padding u8 2)
  (depth-offset u32) (depth-pitch u32) (width u16) (height u16) (x u16) (y u16))

(declaim (type (unsigned-byte 32) *resc-init* *resc-modes* *resc-mode*)
         (type (simple-array (unsigned-byte 32) (8)) *resc-src-offset* *resc-src-pitch* *resc-src-width*
               *resc-src-height*))
(defparameter *resc-init* 0)
(defparameter *resc-modes* 0)           ; the buffer modes the configuration supports (a mask)
(defparameter *resc-mode* 0)
(defparameter *resc-src-offset* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *resc-src-pitch* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *resc-src-width* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *resc-src-height* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))

(defun resc-reset () (setq *resc-init* 0 *resc-modes* 0 *resc-mode* 0))

;; rescInitConfig: size, resource policy, supported modes, ratio, PAL temporal mode, interlace, flip mode
(defhle "cellResc" "cellRescInit" ((config u32))
  (cond ((= *resc-init* 1) cell_resc_error_reinitialized)
        ((or (= config 0) (> (mem-read 32 config) 28)) cell_resc_error_bad_argument)
        (t (setq *resc-init* 1 *resc-modes* (mem-read 32 (+ config 8)))
           cell_ok)))

(defhle "cellResc" "cellRescExit" ()
  (:returns void)
  (setq *resc-init* 0))

;; the buffer mode of a video-out resolution: 1080, 720, 480, 576 (CELL_VIDEO_OUT_RESOLUTION_ 1, 2,
;; 4, 5) to RESC_1920x1080, 1280x720, 720x480, 720x576 (8, 4, 1, 2)
(defhle "cellResc" "cellRescVideoOutResolutionId2RescBufferMode" ((resolution u32) (mode u32))
  (let ((m (case resolution (1 8) (2 4) (4 1) (5 2) (otherwise 0))))
    (cond ((or (= mode 0) (= m 0)) cell_resc_error_bad_argument)
          (t (mem-write 32 mode m) cell_ok))))

(defhle "cellResc" "cellRescSetDsts" ((mode u32) (dsts u32))
  (cond ((= *resc-init* 0) cell_resc_error_not_initialized)
        ((or (= dsts 0) (= mode 0) (> mode 8)) cell_resc_error_bad_argument)
        (t cell_ok)))                   ; the model writes no destination buffer

(defhle "cellResc" "cellRescSetDisplayMode" ((mode u32))
  (cond ((= *resc-init* 0) cell_resc_error_not_initialized)
        ((or (= mode 0) (> mode 8) (= (logand mode *resc-modes*) 0)) cell_resc_error_bad_argument)
        (t (setq *resc-mode* mode) cell_ok)))

;; the model needs none of libresc's buffers: their sizes are 0, which the game's allocation takes
(defhle "cellResc" "cellRescGetBufferSize" ((color u32) (vertex u32) (fragment u32))
  (cond ((= *resc-init* 0) cell_resc_error_not_initialized)
        (t (unless (= color 0) (mem-write 32 color 0))
           (unless (= vertex 0) (mem-write 32 vertex 0))
           (unless (= fragment 0) (mem-write 32 fragment 0))
           cell_ok)))

(defhle "cellResc" "cellRescSetBufferAddress" ((color u32) (vertex u32) (fragment u32))
  (cond ((= *resc-init* 0) cell_resc_error_not_initialized)
        ((or (= color 0) (= vertex 0) (= fragment 0)) cell_resc_error_bad_argument)
        ((or (/= (logand color 127) 0) (/= (logand vertex 3) 0) (/= (logand fragment 63) 0))
         cell_resc_error_bad_alignment)
        (t cell_ok)))

(defhle "cellResc" "cellRescGcmSurface2RescSrc" ((surface u32) (src u32))
  (cond ((or (= surface 0) (= src 0)) cell_resc_error_bad_argument)
        (t (guest-set cell-resc-src format src (guest-ref cell-gcm-surface color-format surface))
           (guest-set cell-resc-src pitch src (mem-read 32 (+ surface (guest-offset cell-gcm-surface color-pitch))))
           (guest-set cell-resc-src width src (guest-ref cell-gcm-surface width surface))
           (guest-set cell-resc-src height src (guest-ref cell-gcm-surface height surface))
           (guest-set cell-resc-src offset src (mem-read 32 (+ surface (guest-offset cell-gcm-surface color-offset))))
           cell_ok)))

(defhle "cellResc" "cellRescSetSrc" ((idx s32) (src u32))
  (cond ((= *resc-init* 0) cell_resc_error_not_initialized)
        ((or (< idx 0) (>= idx resc-src-max) (= src 0)) cell_resc_error_bad_argument)
        ((or (= (guest-ref cell-resc-src width src) 0) (= (guest-ref cell-resc-src height src) 0)
             (> (guest-ref cell-resc-src height src) 4096))
         cell_resc_error_bad_argument)
        (t (setf (aref *resc-src-offset* idx) (guest-ref cell-resc-src offset src)
                 (aref *resc-src-pitch* idx) (guest-ref cell-resc-src pitch src)
                 (aref *resc-src-width* idx) (guest-ref cell-resc-src width src)
                 (aref *resc-src-height* idx) (guest-ref cell-resc-src height src))
           cell_ok)))

;; source IDX becomes display buffer IDX and its flip is queued in CONTEXT
(defhle "cellResc" "cellRescSetConvertAndFlip" ((context u32) (idx s32))
  (:returns void)
  (let ((thunk (hle-thunk-address (hle-index "cellResc" "cellRescSetConvertAndFlip"))))
    (when (gcm-cb-resume-p cpu thunk) (return-from hle nil))
    (cond ((= *resc-init* 0) (hle-set-result cpu s32 cell_resc_error_not_initialized))
          ((or (< idx 0) (>= idx resc-src-max)) (hle-set-result cpu s32 cell_resc_error_bad_argument))
          (t (gcm-set-display-buffer (ldb (byte 8 0) idx) (aref *resc-src-offset* idx) (aref *resc-src-pitch* idx)
                                     (aref *resc-src-width* idx) (aref *resc-src-height* idx))
             (let ((res (gcm-room-reserve cpu thunk context 2 gcm-op-resc-flip (wrap 32 idx) 0 0)))
               (cond ((= res gcm-room-ready) (gcm-finish-op cpu gcm-op-resc-flip context (wrap 32 idx) 0 0))
                     ((= res gcm-room-failed) (hle-set-result cpu s32 cell_gcm_error_failure))))))))

(defhle "cellResc" "cellRescSetWaitFlip" ((context u32))
  (:returns void)
  ;; as cellGcmSetWaitFlip: the FIFO waits until the last flip is done (label 1 is 0)
  (let ((thunk (hle-thunk-address (hle-index "cellResc" "cellRescSetWaitFlip"))))
    (when (gcm-cb-resume-p cpu thunk) (return-from hle nil))
    (when (= (gcm-room-reserve cpu thunk context 3 gcm-op-wait-flip 0 0 0) gcm-room-ready)
      (gcm-finish-op cpu gcm-op-wait-flip context 0 0 0))))

(defhle "cellResc" "cellRescGetFlipStatus" ()
  (:returns u32)
  (gcm-service)
  (rsx-flip-status *gcm-rsx*))

(defhle "cellResc" "cellRescResetFlipStatus" ()
  (:returns void)
  (setf (rsx-flip-status *gcm-rsx*) cell_gcm_display_flip_status_waiting))
