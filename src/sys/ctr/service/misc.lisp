;;;; misc.lisp - cfg, ptm, ndm, ac, ir:rst.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; After ScarletNX's src/3ds/services/cfg.c, system.c, ac.c and
;;;; irrst.c ([SCARLETNX], which follow Azahar's) (unverified):
;;;;
;;;;   cfg:u (cfg:s, cfg:i)  the configuration blocks a game reads: English, the
;;;;                         United States, stereo, the 3DS XL; another block is
;;;;                         zeros, said once
;;;;   ptm:u (ptm:sysm)      the shell open, the battery full, an Old 3DS
;;;;   ndm:u                 the daemons' states: nothing to suspend
;;;;   ac:u                  no Wi-Fi
;;;;   ir:rst                the Circle Pad Pro's block and event: nothing is
;;;;                         plugged in, the block stays zeros

(in-package :sys.ctr.hle)

(defctr-interface "xspe::ctr::cfg" :services ("cfg:u" "cfg:s" "cfg:i") :commands ())
(defctr-interface "xspe::ctr::ndm" :services ("ndm:u") :commands ())
(defctr-interface "xspe::ctr::ac" :services ("ac:u" "ac:i") :commands ())
(ctr-alias "ptm:u" "snx::ctr::ptm")
(ctr-alias "ptm:s" "snx::ctr::ptm")

;;; ---- cfg -----------------------------------------------------------------------------------------

(defun cfg-block (id ea size)
  "configuration block ID (SIZE bytes) at EA"
  (declare (type u32 id ea size))
  (guest-zero ea size)
  (case id
    (#x00050005                                  ; StereoCameraSettings (floats)
     (let ((v (stage-alloc 32)))
       (declare (ignorable v))
       (when (>= size 32)
         (wr32 ea #x42780000) (wr32 (+ ea 4) #x43908000) (wr32 (+ ea 8) #x4299999A) (wr32 (+ ea 12) #x4238522D)
         (wr32 (+ ea 16) #x41200000) (wr32 (+ ea 20) #x40A00000) (wr32 (+ ea 24) #x425E51EC)
         (wr32 (+ ea 28) #x41AC8F5C))))
    (#x00050001 (wr8 (+ ea 1) 2))                ; BacklightControls
    (#x00070001 (wr8 ea 1))                      ; SoundOutputMode: stereo
    (#x000A0000 (put-literal-16 ea))             ; the user's name
    (#x000A0001 (wr8 ea 11) (wr8 (+ ea 1) 7))    ; birthday
    (#x000A0002 (wr8 ea 1))                      ; language: English
    (#x000B0000 (wr8 (+ ea 2) 2) (wr8 (+ ea 3) 49)) ; country: the United States
    (#x000D0000 (wr8 ea #x7F) (wr8 (+ ea 1) #x7F)) ; EULA 127.127
    (#x000F0004 (wr8 ea 1))                      ; the model: 3DS XL
    (#x00110000 (wr8 ea 1))
    ((#x00030001 #x00050009 #x00090000 #x00090001 #x00090002 #x000B0001 #x000B0002 #x000B0003 #x000C0000
      #x000C0001 #x000C0002 #x000E0000 #x000F0006 #x00130000 #x00150000 #x00160000 #x00170000)
     nil)
    (t (when (first-time-p (+ #x40000000 (logand id #xFFFFFF)))
         (say 0 "ctr: cfg: block " (hex id 8) " is not described yet: zeros (once)"))))
  nil)

(defun put-literal-16 (ea)
  "the user's name, xspe, in UTF-16 -> its length, 4 units"
  (declare (type u32 ea))
  (wr16 ea 120) (wr16 (+ ea 2) 115) (wr16 (+ ea 4) 112) (wr16 (+ ea 6) 101)
  4)

;; GetConfigInfoBlk2 (#x1) and GetConfigInfoBlk8 (#x401): (size, block ID, the buffer mapped for
;; writing) -> the buffer's descriptor
(defun cfg-get (id)
  (declare (type u32 id))
  (let ((size (in 1)) (blk (in 2)) (desc (in 3)) (ea (in 4)))
    (cfg-block blk ea (min size #x1000))
    (out 0 (logior (ash id 16) #x42)) (out 1 0) (out 2 desc) (out 3 ea))
  nil)
(defun ipc-cfg-1 () (cfg-get 1))
(defun ipc-cfg-401 () (cfg-get #x401))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (ctr-body-add "xspe::ctr::cfg" #x1 'ipc-cfg-1)
  (ctr-body-add "xspe::ctr::cfg" #x401 'ipc-cfg-401))

;; GetRegion -> 1, the Americas; GetTransferableId -> 0; IsCoppacsSupported -> 1; GetSystemModel -> 1,
;; the 3DS XL; GetModelNintendo2DS -> 1, no 2DS; SecureInfoGetRegion (cfg:s, cfg:i)
(defctr-raw-command "xspe::ctr::cfg" #x2 (2 0) (out 2 1) +ok+)
(defctr-raw-command "xspe::ctr::cfg" #x3 (3 0) (out 2 0) (out 3 0) +ok+)
(defctr-raw-command "xspe::ctr::cfg" #x4 (2 0) (out 2 1) +ok+)
(defctr-raw-command "xspe::ctr::cfg" #x5 (2 0) (out 2 1) +ok+)
(defctr-raw-command "xspe::ctr::cfg" #x6 (2 0) (out 2 1) +ok+)
(defctr-raw-command "xspe::ctr::cfg" #x406 (2 0) (out 2 1) +ok+)

;;; ---- ptm -----------------------------------------------------------------------------------------

(defctr-command "snx::ctr::ptm" #x40A "CheckNew3DS"
  :outs ((is-new u32))
  (setq is-new 0) +ok+)
(defctr-command "snx::ctr::ptm" #x818 "ConfigureNew3DSCPU"
  :args ((configuration u32))
  +ok+)
;; GetAdapterState -> 1, GetShellState -> 1 open, GetBatteryLevel -> 5, GetBatteryChargeState -> 0,
;; GetPedometerState -> 0, GetTotalStepCount -> 0
(defctr-raw-command "snx::ctr::ptm" #x5 (2 0) (out 2 1) +ok+)
(defctr-raw-command "snx::ctr::ptm" #x6 (2 0) (out 2 1) +ok+)
(defctr-raw-command "snx::ctr::ptm" #x7 (2 0) (out 2 5) +ok+)
(defctr-raw-command "snx::ctr::ptm" #x8 (2 0) (out 2 0) +ok+)
(defctr-raw-command "snx::ctr::ptm" #x9 (2 0) (out 2 0) +ok+)
(defctr-raw-command "snx::ctr::ptm" #xC (2 0) (out 2 0) +ok+)

;;; ---- ndm, ac -------------------------------------------------------------------------------------

;; EnterExclusiveState, LeaveExclusiveState, SuspendDaemons, ResumeDaemons, SuspendScheduler,
;; ResumeScheduler, OverrideDefaultDaemons: nothing runs in the background
(defctr-raw-command "xspe::ctr::ndm" #x1 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ndm" #x2 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ndm" #x6 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ndm" #x7 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ndm" #x8 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ndm" #x9 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ndm" #x14 (1 0) +ok+)

;; CreateDefaultConfig -> #x200 bytes of zeros in receive buffer 0
(defun ipc-ac-1 ()
  (let ((to (receive-buffer 0)))
    (unless (= to 0) (guest-zero to #x200))
    (out 0 #x00010042) (out 1 0) (out 2 (logior (ash #x200 14) 2)) (out 3 to))
  nil)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (ctr-body-add "xspe::ctr::ac" #x1 'ipc-ac-1))
;; ConnectAsync, CloseAsync, SetClientVersion: done; GetLastErrorCode, GetStatus, GetWifiStatus,
;; IsConnected -> 0, no network
(defctr-raw-command "xspe::ctr::ac" #x4 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ac" #x8 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ac" #x40 (1 0) +ok+)
(defctr-raw-command "xspe::ctr::ac" #xA (2 0) (out 2 0) +ok+)
(defctr-raw-command "xspe::ctr::ac" #xC (2 0) (out 2 0) +ok+)
(defctr-raw-command "xspe::ctr::ac" #xD (2 0) (out 2 0) +ok+)
(defctr-raw-command "xspe::ctr::ac" #x3E (2 0) (out 2 0) +ok+)

;;; ---- ir:rst --------------------------------------------------------------------------------------

(declaim (type u32 *irrst-block* *irrst-event*))
(defparameter *irrst-block* 0)
(defparameter *irrst-event* 0)

(defctr-command "snx::ctr::irrst" #x1 "GetHandles"
  :out-handles ((memory move) (event move))
  (when (= *irrst-block* 0)
    (setq *irrst-block* (block-sys #x1000) *irrst-event* (event-new 0))
    (unless (= *irrst-block* 0) (obj-ref *irrst-block*)))
  (setq memory (copy-handle *irrst-block*) event (copy-handle *irrst-event*))
  (if (= memory 0) +r-out-of-memory+ +ok+))
(defctr-command "snx::ctr::irrst" #x2 "Initialize"
  :args ((update-period u32) (raw-c-stick u32))
  +ok+)
(defctr-command "snx::ctr::irrst" #x3 "Shutdown"
  +ok+)

(defun misc-reset ()
  (setq *irrst-block* 0 *irrst-event* 0)
  nil)
