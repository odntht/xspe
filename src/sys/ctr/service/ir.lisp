;;;; ir.lisp - ir:USER with no infrared accessory in range (the Circle Pad Pro, a second console).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Azahar's core/hle/service/ir/ir_user.cpp with nothing connected [AZAHAR],
;;;; as ScarletNX's src/3ds/services/ir.c ports it [SCARLETNX] (unverified on
;;;; a console):
;;;;
;;;;   * InitializeIrNopShared(the block's size, the receive and send sizes
;;;;     and counts, the baud rate; the block) writes the block's header
;;;;     (16 bytes: its byte 14, initialized, 1) and its empty receive queue's
;;;;     (16 zeros), as the service, another process, writes them with the
;;;;     block's others' permission: one without write is refused
;;;;     (D900182E, WrongPermission), a size under those 32 bytes or past the
;;;;     block's too (E0E01BF5), said.
;;;;   * RequireConnection marks the header as trying to connect (bytes 8 and
;;;;     9, 1 and 2); Disconnect clears it (bytes 8 and 12). No accessory ever
;;;;     answers: the connection status event is never signalled, so a game
;;;;     waiting on it times out and goes on without one.
;;;;   * The receive, send and connection status events are kernel events.
;;;;   * SendIrNop: nothing connected (C8A10C0D); ReleaseReceivedData of a
;;;;     packet: none came (C8810FEF), of 0: success.
;;;;
;;;; Each body reads the request before it writes the reply over it.

(in-package :sys.ctr.hle)

(defctr-interface "xspe::ctr::ir" :services ("ir:USER") :commands ())

(defconstant +ir-wrong-permission+ #xD900182E)
(defconstant +ir-bad-size+ #xE0E01BF5)
(defconstant +ir-not-connected+ #xC8A10C0D)
(defconstant +ir-no-data+ #xC8810FEF)

(declaim (type u32 *ir-block* *ir-receive-event* *ir-send-event* *ir-status-event*))
(defparameter *ir-block* 0)           ; the block InitializeIrNopShared was given, 0 for none
(defparameter *ir-receive-event* 0)
(defparameter *ir-send-event* 0)
(defparameter *ir-status-event* 0)

(defun ir-reset () (setq *ir-block* 0 *ir-receive-event* 0 *ir-send-event* 0 *ir-status-event* 0) nil)

(defun ir-reply (normal translate)
  (declare (type u32 normal translate))
  (out 0 (logior (ash *ipc-cmd* 16) (ash normal 6) translate))
  (out 1 +ok+)
  nil)

(defun ir-header (at v)
  "byte AT of the header of the block InitializeIrNopShared was given: V (nothing without one)"
  (declare (type u32 at v))
  (unless (= *ir-block* 0) (wr8 (+ (block-va *ir-block*) at) v))
  nil)

(defun ir-event (which)
  "the receive (0), send (1) or connection status (2) event, made at its first request, as a copied handle"
  (declare (type u32 which))
  (let ((o (case which (0 *ir-receive-event*) (1 *ir-send-event*) (t *ir-status-event*))))
    (declare (type u32 o))
    (when (= o 0)
      (setq o (event-new 0))
      (case which (0 (setq *ir-receive-event* o)) (1 (setq *ir-send-event* o)) (t (setq *ir-status-event* o))))
    (let ((h (copy-handle o)))
      (declare (type u32 h))
      (if (= h 0) (ipc-error +r-out-of-handles+) (progn (ir-reply 1 2) (out 2 0) (out 3 h)))))
  nil)

;; InitializeIrNopShared(size, receive size and count, send size and count, baud; the block)
(defun ir-initialize ()
  (let* ((size (in 1)) (o (handle-of-kind (in 8) +o-block+)))
    (declare (type u32 size o))
    (cond ((or (= o 0) (< size 32) (> size (ob o)))
           (say 0 "ctr: ir:USER: InitializeIrNopShared's block (handle " (hex (in 8) 8) ", size " (hex size 8)
                ") is no block of 32 bytes or more: refused (E0E01BF5)")
           (ipc-error +ir-bad-size+))
          ((not (logbitp 1 (od o)))
           (say 0 "ctr: ir:USER: InitializeIrNopShared's block lets others no write (permission " (hex (od o) 1)
                "): refused (D900182E)")
           (ipc-error +ir-wrong-permission+))
          (t (let ((va (block-va o)))
               (declare (type u32 va))
               (guest-zero va 32)
               (wr8 (+ va 14) 1))
             (setq *ir-block* o)
             (ir-reply 1 0))))
  nil)

(defun ir-run ()
  (case *ipc-cmd*
    (#x02 (setq *ir-block* 0) (ir-reply 1 0))             ; FinalizeIrNop
    (#x06 (ir-header 8 1) (ir-header 9 2) (ir-reply 1 0))   ; RequireConnection(device): trying, never connected
    (#x09 (ir-header 8 0) (ir-header 12 0) (ir-reply 1 0))  ; Disconnect
    (#x0A (ir-event 0))
    (#x0B (ir-event 1))
    (#x0C (ir-event 2))
    (#x0D (ipc-error +ir-not-connected+))                ; SendIrNop
    (#x18 (ir-initialize))
    (#x19 (if (= (in 1) 0) (ir-reply 1 0) (ipc-error +ir-no-data+)))   ; ReleaseReceivedData(count)
    (t (ipc-unknown (iface-of "xspe::ctr::ir") *ipc-cmd*)))
  nil)

(defun ipc-ir () (ir-run))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (dolist (c '(#x02 #x06 #x09 #x0A #x0B #x0C #x0D #x18 #x19))
    (ctr-body-add "xspe::ctr::ir" c 'ipc-ir)))
