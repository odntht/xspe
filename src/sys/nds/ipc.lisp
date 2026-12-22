;;;; ipc.lisp - the IPC port between the ARM9 and an ARM7 that runs its program: two FIFOs and the sync registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2016-2026 melonDS team
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; A port of [MELONDS] src/NDS.cpp's IPC registers (GPL-3.0-or-later), for
;;;; an ARM7 run from its program (arm7cpu.lisp); with the HLE ARM7 the
;;;; ARM9's side is io.lisp's own. Side C is the CPU: 0 the ARM9, 1 the ARM7;
;;;; each side's registers are at the same addresses on its own bus
;;;; (GBATEK "DS Inter Process Communication" *(unverified)*):
;;;;
;;;;   IPCSYNC 04000180h     bits 0-3 what the other side shows (its bits
;;;;                         8-11), 8-11 what this side shows, 13 (written)
;;;;                         asks the other side's sync interrupt (bit 16),
;;;;                         which it takes when its bit 14 is on
;;;;   IPCFIFOCNT 04000184h  bit 0 the send FIFO empty, 1 full, 2 an
;;;;                         interrupt (bit 17) when it empties, 3 (written)
;;;;                         empties it, 8 the receive FIFO empty, 9 full, 10
;;;;                         an interrupt (bit 18) when it has a word, 14 the
;;;;                         error (a send to a full FIFO, a read of an empty
;;;;                         one; a 1 written clears it), 15 the FIFOs on
;;;;   IPCFIFOSEND 04000188h a word into the send FIFO, 16 words
;;;;   IPCFIFORECV 04100000h the oldest word of the receive FIFO (the other
;;;;                         side's send FIFO); empty, the last word again
;;;;
;;;; A send into an empty FIFO asks the other side's receive interrupt; a
;;;; read that empties it asks the sender's send interrupt. Turning an
;;;; interrupt on while its condition holds asks it at once.

(in-package :sys.nds)

(declaim (type (simple-array u16 (2)) *ipc2-sync* *ipc2-cnt*) (type (simple-array u32 (32)) *ipc2-fifo*)
         (type (simple-array u32 (2)) *ipc2-at* *ipc2-count* *ipc2-last*))
(defparameter *ipc2-sync* (make-array 2 :element-type 'u16 :initial-element 0))
(defparameter *ipc2-cnt* (make-array 2 :element-type 'u16 :initial-element 0))
(defparameter *ipc2-fifo* (make-array 32 :element-type 'u32 :initial-element 0))   ; side C's send FIFO at 16 x C
(defparameter *ipc2-at* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *ipc2-count* (make-array 2 :element-type 'u32 :initial-element 0))
(defparameter *ipc2-last* (make-array 2 :element-type 'u32 :initial-element 0))  ; the last word side C read

(defmacro other (c) `(- 1 ,c))

(defun ipc2-reset ()
  (dotimes (c 2)
    (setf (aref *ipc2-sync* c) 0 (aref *ipc2-cnt* c) 0 (aref *ipc2-at* c) 0 (aref *ipc2-count* c) 0
          (aref *ipc2-last* c) 0))
  nil)

(defun ipc2-sync-read (c) (declare (type u8 c)) (aref *ipc2-sync* c))

(defun ipc2-sync-write (c v)
  "side C writes IPCSYNC: what it shows (bits 8-11) to the other side's bits 0-3, its bit 14, a sync interrupt asked"
  (declare (type u8 c) (type u32 v))
  (let ((o (other c)))
    (setf (aref *ipc2-sync* c) (logior (logand (aref *ipc2-sync* c) #x000F) (logand v #x4F00))
          (aref *ipc2-sync* o) (logior (logand (aref *ipc2-sync* o) #xFFF0) (ldb (byte 4 8) v)))
    (when (and (logbitp 13 v) (logbitp 14 (aref *ipc2-sync* o))) (board-irq-raise-cpu o +irq-ipc-sync+)))
  nil)

(defun ipc2-cnt-read (c)
  "side C's IPCFIFOCNT: its bits and its FIFOs' states"
  (declare (type u8 c))
  (let ((sent (aref *ipc2-count* c)) (got (aref *ipc2-count* (other c))))
    (logior (aref *ipc2-cnt* c) (cond ((= sent 0) 1) ((= sent 16) 2) (t 0))
            (cond ((= got 0) #x100) ((= got 16) #x200) (t 0)))))

(defun ipc2-cnt-write (c v)
  "side C writes IPCFIFOCNT"
  (declare (type u8 c) (type u32 v))
  (let ((was (aref *ipc2-cnt* c)))
    (when (logbitp 3 v) (setf (aref *ipc2-count* c) 0))
    (when (and (logbitp 2 v) (not (logbitp 2 was)) (= (aref *ipc2-count* c) 0))
      (board-irq-raise-cpu c +irq-ipc-send-empty+))
    (when (and (logbitp 10 v) (not (logbitp 10 was)) (/= (aref *ipc2-count* (other c)) 0))
      (board-irq-raise-cpu c +irq-ipc-recv+))
    (setf (aref *ipc2-cnt* c)
          (logior (logand v #x8404) (if (logbitp 14 v) 0 (logand was #x4000)))))
  nil)

(defun ipc2-send (c word)
  "side C writes IPCFIFOSEND"
  (declare (type u8 c) (type u32 word))
  (when (logbitp 15 (aref *ipc2-cnt* c))
    (let ((n (aref *ipc2-count* c)))
      (if (= n 16)
          (setf (aref *ipc2-cnt* c) (logior (aref *ipc2-cnt* c) #x4000))
          (progn
            (when (= c 0) (save-request-seen word))
            (setf (aref *ipc2-fifo* (+ (* 16 c) (logand (+ (aref *ipc2-at* c) n) 15))) word
                  (aref *ipc2-count* c) (+ n 1))
            (when (and (= n 0) (logbitp 10 (aref *ipc2-cnt* (other c))))
              (board-irq-raise-cpu (other c) +irq-ipc-recv+))))))
  nil)

(defun ipc2-recv (c)
  "side C reads IPCFIFORECV: the other side's oldest word"
  (declare (type u8 c))
  (let* ((o (other c)) (n (aref *ipc2-count* o)))
    (cond ((not (logbitp 15 (aref *ipc2-cnt* c))) (aref *ipc2-last* c))
          ((= n 0) (setf (aref *ipc2-cnt* c) (logior (aref *ipc2-cnt* c) #x4000)) (aref *ipc2-last* c))
          (t (let ((w (aref *ipc2-fifo* (+ (* 16 o) (aref *ipc2-at* o)))))
               (setf (aref *ipc2-at* o) (logand (+ (aref *ipc2-at* o) 1) 15) (aref *ipc2-count* o) (- n 1)
                     (aref *ipc2-last* c) w)
               (when (and (= n 1) (logbitp 2 (aref *ipc2-cnt* o))) (board-irq-raise-cpu o +irq-ipc-send-empty+))
               w)))))
