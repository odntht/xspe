;;;; hooks.lisp - the HLE ARM7's hooks: the board's calls into it (sched.lisp declares them), its services and its sound driver joined.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2016-2022 melonDS team
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; [SCARLETNX-NDS] src/nds/hle/pxi.c's nds_pxi_sync, nds_pxi_request,
;;;; nds_pxi_line and nds_pxi_init (pxi.lisp says what each service does).

(in-package :sys.nds)

;;; ---- the hooks ----------------------------------------------------------------------------------------------

(defun arm7-sync ()
  (let ((v (ldb (byte 4 8) *ipcsync*)))
    (cond ((< v 5) (nds-ipc-sync-in (+ v 1)))
          ((= v 5) (nds-ipc-sync-in 0) (dma-write 32 #x027FFF8C #x0000FFF0))))
  nil)

(defun arm7-send (word)
  (declare (type u32 word))
  (setq *pxi-requests* (+ *pxi-requests* 1))
  (let ((service (logand word #x1F)) (flag (logand (ash word -5) 1)) (data (ash word -6)))
    (case service
      (4 (when (= flag 0) (pxi-firmware data)))
      (5 (when (= flag 0) (pxi-rtc data)))
      (6 (when (= flag 0) (pxi-touch data)))
      (7 (sound-request data))
      (8 (when (= flag 0) (pxi-power data)))
      (9 (when (= flag 0) (pxi-mic data)))
      (10 (when (once 12) (say 1 "arm7: no wireless: its requests get no answer, as with the radio off")))
      (11 (when (= flag 1) (pxi-save data)))
      (12 (when (= data #x1000) (pxi-reply +pxi-os+ #x1000 0)))
      (13 (when (= (logand data #x3F) 1) (pxi-reply +pxi-card+ 1 0)))
      ;; the wireless library's loader (its start-up 10000h and its end 20000h): the command back with a
      ;; result of 0, as the game's receive handler reads it (the command in bits 16-31, the result in 0-7);
      ;; nothing is loaded, the radio stays off
      (15 (if (or (= data #x10000) (= data #x20000))
              (pxi-reply 15 data 0)
              (progn (setq *pxi-unknown* (+ *pxi-unknown* 1) *arm7-unanswered* (+ *arm7-unanswered* 1))
                     (when (once 56) (say 0 "arm7: service 15's request " (hex data 8) " is not described")))))
      (t (setq *pxi-unknown* (+ *pxi-unknown* 1) *arm7-unanswered* (+ *arm7-unanswered* 1))
         (when (once (+ 13 (logand service 15)))
           (say 0 "arm7: the game asks service " (udec service) " (" (hex word 8) "), which is not described")))))
  nil)

(defun arm7-line (line)
  (declare (type u32 line))
  ;; X, Y and the hinge, where the ARM7 keeps them
  (dma-write 16 #x027FFFA8 (logior (ash (logand *extkeyin* 1) 10) (ash (logand (ash *extkeyin* -1) 1) 11) #x2000
                                   (ash (logand (ash *extkeyin* -7) 1) 15)))
  (let ((i 0) (done 0))
    (declare (type u32 i) (type u8 done))
    (loop while (and (< i *touch-samples*) (= done 0))
          do (when (= line (aref *touch-lines* i))
               (touch-sample) (pxi-reply +pxi-touch+ (logior #x03009000 i) 0) (setq done 1))
             (setq i (+ i 1))))
  (when (= line +screen-lines+)
    (dma-write 32 #x027FFC3C (wrap 32 (+ (dma-read 32 #x027FFC3C) 1))))
  nil)

(defun arm7-reset ()
  (dotimes (i 64) (setf (aref *pxi-words* i) 0))
  (dotimes (i 8) (setf (aref *power-reg* i) 0))
  (setf (aref *power-reg* 0) #x0D)       ; the sound on, both backlights on
  (setq *touch-state* 0 *touch-samples* 0 *flash-we* 0 *save-command* 0 *save-words* 0 *save-buffer* 0
        *pxi-requests* 0 *pxi-unknown* 0)
  (flash-make)
  (sound-reset)
  nil)

(defun arm7-say-summary ()
  (say 1 "arm7: requests " (udec *pxi-requests*) ", of unknown services " (udec *pxi-unknown*) ", save memory "
       (hex *save-size* 1) " bytes")
  (sound-say-summary)
  nil)
