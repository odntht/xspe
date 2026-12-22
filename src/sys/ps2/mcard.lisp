;;;; mcard.lisp - the PS2's memory cards on the SIO2's card ports (2 and 3).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PS2TEK] "SIO2 PS2 Memcards", the answers laid out as [PCSX2]'s
;;;; pcsx2/SIO/Memcard/MemoryCardProtocol.cpp has them (read for facts) and
;;;; at the places [PS2SDK] mcman's mcsio2.c reads them. An 8 MB card: 16384
;;;; sectors of 512 bytes and 16 spare ones (the ECC mcman writes), erased to
;;;; FFh a block of 16 sectors at a time, written as flash is, a write only
;;;; clearing bits. A card's transfer is 81h, its command, its bytes; the
;;;; answer is 00h 00h, then the command's, which ends with 2Bh and the
;;;; terminator (55h at reset; mcman sets 5Ah):
;;;;   11h probe, 12h, 81h the end of a read or write: 2Bh, the terminator
;;;;   21h, 22h, 23h the sector of an erase, a write, a read (4 bytes from
;;;;       the lowest, and their xor): the place to read or write is its start
;;;;   26h the card's size: 2Bh, 512, 16 and 16384 from their lowest byte,
;;;;       their xor (52h), the terminator
;;;;   27h a new terminator: 00h, 2Bh, it
;;;;   28h: 2Bh, the terminator, the terminator again
;;;;   42h N bytes written at the place: 00h, 2Bh, 00h for each, their xor,
;;;;       the terminator; the place moves on N
;;;;   43h N bytes read there: 00h, 2Bh, the bytes, their xor, the terminator
;;;;   82h the sector's block erased; BFh, F7h; F3h, the terminator back to
;;;;       55h: 2Bh, the terminator, at the transfer's end
;;;;   F0h, SECRMAN's xor step: modes 01h 02h 04h 0Fh 11h 13h answer 00h,
;;;;       2Bh, 00h for each of 8 bytes, their xor, the terminator; 06h 07h
;;;;       0Bh, and the others, 2Bh and the terminator at the transfer's end
;;;; With --cards, the cards are the files ps2/mcard0.bin and mcard1.bin of the
;;;; platform's file system root (--fs-root), each 16384 sectors of 528
;;;; bytes, made blank when absent (MCMAN's format of an empty card,
;;;; mcfs.lisp, as the PS1's --cards makes its cards blank) and written back a
;;;; sector at a time (what cannot be written is said and tried again; a file
;;;; that is not a card's or cannot be read stops the run and stays as it is);
;;;; without, no card answers (a run then never depends on files), and the
;;;; port's bytes come back FFh. A save state has the slots and not what the
;;;; cards hold (DEFINE-SLOT-CARDS): after a load the game finds the card as
;;;; its file is, changed when it is another than the state's.

(in-package :sys.ps2)

(defconstant +mc-sector+ 528)
(defconstant +mc-bytes+ (* 528 16384))   ; 8650752
;; *mc-data* starts erased, FFh, as a card's flash does; ctil lowers a one-value fill to a loop, not 17 M values
(declaim (type (simple-array (unsigned-byte 8) (17301504)) *mc-data*)
         (type (simple-array (unsigned-byte 32) (2)) *mc-on* *mc-term* *mc-place* *mc-sec*)
         (type (unsigned-byte 32) *mc-buf* *mc-said*))
(defparameter *mc-data* (make-array 17301504 :element-type '(unsigned-byte 8) :initial-element #xFF))
(defparameter *mc-on* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mc-term* (make-array 2 :element-type '(unsigned-byte 32) :initial-element #x55))
(defparameter *mc-place* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0)) ; the byte read or written next
(defparameter *mc-sec* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))   ; the sector 21h-23h gave
(defparameter *mc-buf* 0)                ; staging: the path, a sector
(defparameter *mc-said* 0)               ; transfers of a command without a description
(define-run-variables *mc-buf*)
(define-slot-cards :data *mc-data* :bytes +mc-bytes+ :on *mc-on* :has *mc-has* :sum *mc-sum* :wait *mc-wait*
                   :note mc-note :loaded mc-loaded :step mc-step)

;; the platform's guest file system (unix: below --fs-root), for a card's sectors, which are written in their place
(defhost host-fs-open ((path u32) (len u32) (flags u32)) s32 -1)
(defhost host-fs-close ((h u32)) s32 0)
(defhost host-fs-size ((h u32)) s64 0)
(defhost host-fs-read ((h u32) (ea u32) (n u64)) s64 0)
(defhost host-fs-write ((h u32) (ea u32) (n u64)) s64 n)
(defhost host-fs-seek ((h u32) (off s64) (whence u32)) s64 off)
(defhost host-fs-mkdir ((path u32) (len u32)) s32 0)
(defhost host-fs-unlink ((path u32) (len u32)) s32 0)

(defun mc-path (slot)
  "\"/ps2/mcardN.bin\" in staging -> its length"
  (declare (type (unsigned-byte 32) slot))
  (let ((n (put-literal *mc-buf* "/ps2/mcard0.bin")))
    (mem-write 8 (+ *mc-buf* 10) (+ 48 slot))
    n))

(defun mc-reset ()
  (dotimes (s 2) (setf (aref *mc-has* s) 0 (aref *mc-on* s) 0 (aref *mc-term* s) #x55 (aref *mc-place* s) 0 (aref *mc-sec* s) 0))
  (setq *mc-said* 0)
  nil)

(declaim (type (simple-array (unsigned-byte 32) (2)) *mc-lo* *mc-hi*))
(defparameter *mc-lo* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mc-hi* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))
(define-run-variables *mc-lo* *mc-hi*)   ; the sectors from LO below HI are not in the card's file yet (HI 0: all are)

(defun mc-write (slot first count)
  "COUNT sectors of the card in SLOT from FIRST to their place in its file; the whole card, when the file is new -> 1,
   or 0 when not every byte could be written (a new file is taken away again)"
  (declare (type (unsigned-byte 32) slot first count))
  (let* ((len (mc-path slot)) (h (host-fs-open *mc-buf* len #o101)) (s (+ *mc-buf* 64)) (ok 1) (new 0))   ; write, make
    (declare (type (signed-byte 32) h) (type (unsigned-byte 32) s) (type (unsigned-byte 8) ok new))
    (when (< h 0) (return-from mc-write 0))
    (when (< (host-fs-size h) +mc-bytes+) (setq new 1 first 0 count 16384))
    (unless (= (host-fs-seek h (* first +mc-sector+) 0) (* first +mc-sector+)) (setq ok 0))
    (dotimes (k count)
      (when (= ok 0) (return))
      (dotimes (i +mc-sector+)
        (mem-write 8 (+ s i) (aref *mc-data* (+ (* slot +mc-bytes+) (* (+ first k) +mc-sector+) i))))
      (unless (= (host-fs-write h s +mc-sector+) +mc-sector+) (setq ok 0)))
    (unless (= (host-fs-close h) 0) (setq ok 0))
    (when (and (= ok 0) (= new 1)) (host-fs-unlink *mc-buf* len))
    ok))

(defun mc-flush (slot)
  "the sectors of the card in SLOT that are not in its file yet, written; said when they cannot be, and tried again"
  (declare (type (unsigned-byte 32) slot))
  (let ((ok (mc-write slot (aref *mc-lo* slot) (- (aref *mc-hi* slot) (aref *mc-lo* slot)))))
    (declare (type (unsigned-byte 8) ok))
    (when (= (save-file-tried (wrap 8 slot) *mc-buf* (mc-path slot) ok) 0) (setf (aref *mc-hi* slot) 0)))
  nil)

(defun mc-save (slot first count)
  "COUNT sectors of the card in SLOT from FIRST back to its file (none for a card MC-OPEN did not open). After a write
   that failed MC-FLUSH-LATE writes them, with those that failed"
  (declare (type (unsigned-byte 32) slot first count))
  (when (= *mc-buf* 0) (return-from mc-save nil))
  (let ((late (if (= (aref *mc-hi* slot) 0) 0 1)) (end (+ first count)))
    (declare (type (unsigned-byte 32) late end))
    (setf (aref *mc-lo* slot) (if (= late 1) (min first (aref *mc-lo* slot)) first)
          (aref *mc-hi* slot) (max end (aref *mc-hi* slot)))
    (when (= late 0) (mc-flush slot)))
  nil)

(defun mc-flush-late ()
  "a vertical blank, or the run's end: what a card's file still lacks after a write that failed, once a second"
  (dotimes (slot 2)
    (when (and (/= (aref *mc-hi* slot) 0) (= (save-file-waits (wrap 8 slot)) 0)) (mc-flush slot)))
  nil)

(defun mc-open (slot)
  "the card in SLOT from its file, made blank when there is none (erased, then formatted: MCFS-FORMAT) -> 0, or FMT-E-IO
   for a file that is there and is not a card's, or cannot be read (said): its bytes are the user's, and a game would
   format what it finds"
  (declare (type (unsigned-byte 32) slot))
  (when (= *mc-buf* 0) (setq *mc-buf* (stage-alloc 1024)))
  (put-literal *mc-buf* "/ps2")
  (host-fs-mkdir *mc-buf* 4)
  (setf (aref *mc-hi* slot) 0)
  (let* ((base (* slot +mc-bytes+)) (len (mc-path slot)) (h (save-file-open *mc-buf* len)) (s (+ *mc-buf* 64)) (got 0))
    (declare (type (unsigned-byte 32) base len s) (type (signed-byte 32) h) (type (signed-byte 64) got))
    (when (= h -2) (return-from mc-open fmt-e-io))
    (dotimes (i +mc-bytes+) (setf (aref *mc-data* (+ base i)) #xFF))
    (when (>= h 0)
      (setq got (host-fs-size h))
      (when (= got +mc-bytes+)
        (dotimes (k 16384)
          (unless (= (host-fs-read h s +mc-sector+) +mc-sector+) (setq got -1) (return))
          (dotimes (i +mc-sector+) (setf (aref *mc-data* (+ base (* k +mc-sector+) i)) (mem-read 8 (+ s i))))))
      (host-fs-close h)
      (unless (= got +mc-bytes+)
        (say 0 "mcard: " (text *mc-buf* len) " cannot be read or has not a card's " (udec +mc-bytes+)
             " bytes: nothing is run, the file stays as it is")
        (return-from mc-open fmt-e-io)))
    (setf (aref *mc-has* slot) 1 (aref *mc-on* slot) 1 (aref *mc-term* slot) #x55)
    (when (= h -1) (mcfs-format slot)))
  0)

(defun mc-end (slot n)
  "2Bh and the terminator as the last two of the N bytes"
  (declare (type (unsigned-byte 32) slot n))
  (when (>= n 2)
    (loop for k from 2 below (- n 2) do (setf (aref *sio2-ans* k) 0))
    (setf (aref *sio2-ans* (- n 2)) #x2B (aref *sio2-ans* (- n 1)) (aref *mc-term* slot)))
  nil)

(defun mc-answer (slot n)
  "the card in SLOT (0 or 1) answers the N bytes of *SIO2-CMD* in *SIO2-ANS* (already FFh) -> 1, or 0 with no card
   there or a transfer that is not a card's"
  (declare (type (unsigned-byte 32) slot n))
  (if (or (< n 4) (= (aref *mc-on* slot) 0) (/= (aref *sio2-cmd* 0) #x81))
      0
      (let ((cmd (aref *sio2-cmd* 1)) (base (* slot +mc-bytes+)))
        (declare (type (unsigned-byte 32) cmd base))
        (setf (aref *sio2-ans* 0) 0 (aref *sio2-ans* 1) 0)
        (case cmd
          ((#x11 #x12 #x81 #xBF #xF7) (mc-end slot n))
          (#xF3 (setf (aref *mc-term* slot) #x55) (mc-end slot n))
          ((#x21 #x22 #x23)
           (let ((sec (logior (aref *sio2-cmd* 2) (ash (aref *sio2-cmd* 3) 8) (ash (aref *sio2-cmd* 4) 16)
                              (ash (aref *sio2-cmd* 5) 24))))
             (setf (aref *mc-sec* slot) (logand sec #x3FFF) (aref *mc-place* slot) (* (logand sec #x3FFF) +mc-sector+))
             (mc-end slot n)))
          (#x26 (setf (aref *sio2-ans* 2) #x2B
                      (aref *sio2-ans* 3) 0 (aref *sio2-ans* 4) 2                       ; 512 bytes a sector
                      (aref *sio2-ans* 5) 16 (aref *sio2-ans* 6) 0                      ; 16 sectors a block
                      (aref *sio2-ans* 7) 0 (aref *sio2-ans* 8) #x40 (aref *sio2-ans* 9) 0 (aref *sio2-ans* 10) 0
                      (aref *sio2-ans* 11) #x52 (aref *sio2-ans* 12) (aref *mc-term* slot)))
          (#x27 (setf (aref *mc-term* slot) (aref *sio2-cmd* 2)
                      (aref *sio2-ans* 2) 0 (aref *sio2-ans* 3) #x2B (aref *sio2-ans* 4) (aref *mc-term* slot)))
          (#x28 (setf (aref *sio2-ans* 2) #x2B (aref *sio2-ans* 3) (aref *mc-term* slot)
                      (aref *sio2-ans* 4) (aref *mc-term* slot)))
          (#x42 (let ((len (aref *sio2-cmd* 2)) (x 0) (place (aref *mc-place* slot)))
                  (declare (type (unsigned-byte 32) len x place))
                  (setf (aref *sio2-ans* 2) 0 (aref *sio2-ans* 3) #x2B)
                  (dotimes (k len)
                    (let ((b (aref *sio2-cmd* (+ 3 k))) (at (+ base (mod (+ place k) +mc-bytes+))))
                      (setq x (logxor x b))
                      (setf (aref *mc-data* at) (logand (aref *mc-data* at) b) (aref *sio2-ans* (+ 4 k)) 0)))
                  (setf (aref *sio2-ans* (+ 4 len)) x (aref *sio2-ans* (+ 5 len)) (aref *mc-term* slot)
                        (aref *mc-place* slot) (+ place len))
                  (mc-save slot (floor place +mc-sector+) 1)))
          (#x43 (let ((len (aref *sio2-cmd* 2)) (x 0) (place (aref *mc-place* slot)))
                  (declare (type (unsigned-byte 32) len x place))
                  (setf (aref *sio2-ans* 2) 0 (aref *sio2-ans* 3) #x2B)
                  (dotimes (k len)
                    (let ((b (aref *mc-data* (+ base (mod (+ place k) +mc-bytes+)))))
                      (setq x (logxor x b))
                      (setf (aref *sio2-ans* (+ 4 k)) b)))
                  (setf (aref *sio2-ans* (+ 4 len)) x (aref *sio2-ans* (+ 5 len)) (aref *mc-term* slot)
                        (aref *mc-place* slot) (+ place len))))
          (#x82 (let ((first (* 16 (floor (aref *mc-sec* slot) 16))))
                  (dotimes (i (* 16 +mc-sector+)) (setf (aref *mc-data* (+ base (* first +mc-sector+) i)) #xFF))
                  (mc-save slot first 16)
                  (mc-end slot n)))
          (#xF0 (let ((mode (aref *sio2-cmd* 2)))
                  (if (or (= mode 1) (= mode 2) (= mode 4) (= mode #x0F) (= mode #x11) (= mode #x13))
                      (let ((x 0))
                        (declare (type (unsigned-byte 32) x))
                        (setf (aref *sio2-ans* 2) 0 (aref *sio2-ans* 3) #x2B)
                        (dotimes (k 8) (setq x (logxor x (aref *sio2-cmd* (+ 3 k)))) (setf (aref *sio2-ans* (+ 4 k)) 0))
                        (setf (aref *sio2-ans* 12) x (aref *sio2-ans* 13) (aref *mc-term* slot)))
                      (mc-end slot n))))
          (t (setq *mc-said* (+ *mc-said* 1))
             (when (= *mc-said* 1)
               (say 0 "mcard: command " (hex cmd 2) " has no description here: the card answers its first two bytes "
                    "alone (said once, counted)"))))
        1)))
