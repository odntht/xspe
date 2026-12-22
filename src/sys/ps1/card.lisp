;;;; card.lisp - memory cards: 128 KiB of 128-byte frames, read and written through SIO0.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "Controllers and Memory Cards": "Memory Card Read/Write
;;;; Commands" (after the address byte 81h: 52h "R" read a frame, 57h "W"
;;;; write one, 53h "S" get the ID; the FLAG byte, bit 3 set until the first
;;;; write: "new card"; IDs 5Ah 5Dh, acknowledges 5Ch 5Dh, the checksum (MSB
;;;; xor LSB xor the data), the end byte 47h "G" good, 4Eh bad checksum, FFh
;;;; bad frame) and "Memory Card Data Format" (a blank card: the header frame
;;;; "MC", fifteen free directory frames A0h, twenty broken-sector frames
;;;; FFFFFFFFh, the write test frame 63 as frame 0; each with its checksum at
;;;; 7Fh). With --cards the two cards are the files ps1/card1.mcd and
;;;; ps1/card2.mcd of the platform's file system root (--fs-root; made
;;;; blank when absent), written back whole at vertical blank after a change
;;;; (src/lib/savefile.lisp), with what a longer file has past the card;
;;;; without, no card answers (the default: a run then never depends on
;;;; files). A save state has the slots and not what the cards hold
;;;; (DEFINE-SLOT-CARDS): after a load the game finds the card as its file
;;;; is, changed when it is another than the state's.

(in-package :sys.ps1)

(defconstant card-bytes #x20000)
(defconstant card-file-max #x100000)    ; the longest file, with what other programs put after the card

(declaim (type (simple-array (unsigned-byte 8) (262144)) *card-data*)
         (type (simple-array (unsigned-byte 8) (2)) *card-on* *card-flag* *card-dirty*)
         (type u32 *card-buf*))
(defparameter *card-data* (make-array 262144 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *card-on* (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *card-flag* (make-array 2 :element-type '(unsigned-byte 8) :initial-element 8))
(defparameter *card-dirty* (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *card-buf* 0)             ; staging, taken once: a path, then a card's file at 64
(define-run-variables *card-buf* *card-dirty*)
(define-slot-cards :data *card-data* :bytes card-bytes :on *card-on* :has *card-has* :sum *card-sum* :wait *card-wait*
                   :note cards-note :loaded card-loaded :step cards-step)

(defun card-path (port)
  "\"/ps1/cardN.mcd\" in staging -> its length"
  (declare (type u8 port))
  (let ((n (put-literal *card-buf* "/ps1/card1.mcd")))
    (mem-write 8 (+ *card-buf* 9) (+ 49 port))
    n))

(defun card-frame-checksum (port frame)
  (declare (type u8 port) (type u32 frame))
  (let ((x 0) (b (+ (* port card-bytes) (* frame 128))))
    (declare (type u8 x))
    (dotimes (i 127) (setq x (logxor x (aref *card-data* (+ b i)))))
    (setf (aref *card-data* (+ b 127)) x))
  nil)

(defun card-blank-dir (port)
  "block 0 of card PORT blank: the header \"MC\", fifteen free directory frames, twenty broken-sector frames with
   no sector, frame 63 as frame 0"
  (declare (type u8 port))
  (let ((b (* port card-bytes)))
    (dotimes (i #x2000) (setf (aref *card-data* (+ b i)) 0))
    (setf (aref *card-data* b) 77 (aref *card-data* (+ b 1)) 67)          ; "MC"
    (card-frame-checksum port 0)
    (loop for f from 1 to 15 do
      (let ((o (+ b (* f 128))))
        (setf (aref *card-data* o) #xA0 (aref *card-data* (+ o 8)) #xFF (aref *card-data* (+ o 9)) #xFF)
        (card-frame-checksum port f)))
    (loop for f from 16 to 35 do
      (let ((o (+ b (* f 128))))
        (dotimes (k 4) (setf (aref *card-data* (+ o k)) #xFF))
        (setf (aref *card-data* (+ o 8)) #xFF (aref *card-data* (+ o 9)) #xFF)
        (card-frame-checksum port f)))
    (dotimes (i 128) (setf (aref *card-data* (+ b (* 63 128) i)) (aref *card-data* (+ b i)))))
  nil)

(defun card-format (port)
  "a blank card in slot PORT"
  (declare (type u8 port))
  (let ((b (* port card-bytes)))
    (dotimes (i card-bytes) (setf (aref *card-data* (+ b i)) 0)))
  (card-blank-dir port))

(defun card-insert (port)
  "insert a blank card in slot PORT in memory only (no host file)"
  (declare (type u8 port))
  (card-format port)
  (setf (aref *card-on* port) 1 (aref *card-flag* port) 8 (aref *card-dirty* port) 0)
  0)

(defun card-to-buffer (port)
  "card PORT's bytes to the staging buffer -> their address"
  (declare (type u8 port))
  (let ((data (+ *card-buf* 64)))
    (declare (type u32 data))
    (dotimes (i card-bytes) (mem-write 8 (+ data i) (aref *card-data* (+ (* port card-bytes) i))))
    data))

(defun card-open (port)
  "insert card PORT from its file (made blank when there is none) -> 0; -2 (said) when it is there and cannot be
   opened or read, or is shorter than a card or longer than CARD-FILE-MAX: the file stays as it is"
  (declare (type u8 port))
  (when (= *card-buf* 0) (setq *card-buf* (stage-alloc (+ 64 card-file-max))))
  (put-literal *card-buf* "/ps1")
  (save-file-mkdir *card-buf* 4)
  (let* ((len (card-path port)) (h (save-file-open *card-buf* len)) (data (+ *card-buf* 64)))
    (declare (type u32 len data) (type s32 h))
    (cond ((= h -2) (return-from card-open -2))
          ((>= h 0)
           (let ((size (save-file-size h)) (got 0))
             (declare (type s64 size got))
             (when (or (< size card-bytes) (> size card-file-max))
               (say 0 "card: " (text *card-buf* len) " has " (dec size) " bytes, a memory card " (udec card-bytes)
                    ": nothing is run, the file stays as it is")
               (save-file-close h)
               (return-from card-open -2))
             (setq got (save-file-read h *card-buf* len data card-bytes))
             (save-file-close h)
             (when (= got -2) (return-from card-open -2))
             (when (> size card-bytes)
               (say 0 "card: " (text *card-buf* len) " has " (dec (- size card-bytes)) " bytes after the card's "
                    (udec card-bytes) ": they stay in it"))
             (dotimes (i card-bytes)
               (setf (aref *card-data* (+ (* port card-bytes) i)) (mem-read 8 (+ data i))))))
          (t
           (card-format port)
           (file-write-whole *card-buf* len (card-to-buffer port) card-bytes))))
  (setf (aref *card-has* port) 1 (aref *card-on* port) 1 (aref *card-flag* port) 8 (aref *card-dirty* port) 0)
  0)

(defun card-save-frame (port frame)
  "mark card PORT changed after FRAME was written (flushed whole at vertical blank)"
  (declare (type u8 port) (type u32 frame) (ignore frame))
  (setf (aref *card-dirty* port) 1)
  nil)

(defun card-flush ()
  "the cards that changed back to their files, whole (src/lib/savefile.lisp), and what a file has past the card"
  (dotimes (port 2)
    (when (and (= (aref *card-has* port) 1) (= (aref *card-dirty* port) 1))
      (let* ((len (card-path port)) (data (card-to-buffer port))
             (n (save-file-tail *card-buf* len data card-bytes card-file-max)))
        (declare (type u32 len data) (type u64 n))
        (setf (aref *card-dirty* port) (save-file-flush port *card-buf* len data n)))))
  nil)

;;; ---- the SIO sequences --------------------------------------------------------------------

(declaim (type u32 *mc-cmd* *mc-addr* *mc-chk* *mc-port*))
(defparameter *mc-cmd* 0)
(defparameter *mc-addr* 0)
(defparameter *mc-chk* 0)
(defparameter *mc-port* 0)

(defun card-answer (port step b)
  "card PORT's answer to byte B at STEP (1: the command) of its sequence ->
   the byte + 256 when it acknowledges"
  (declare (type u8 port) (type u32 step b))
  (let ((base (* port card-bytes)))
    (if (= step 1)
        (progn (setq *mc-cmd* b *mc-port* port) (+ 256 (aref *card-flag* port)))
        (case *mc-cmd*
          (#x52                                   ; read
           (cond ((= step 2) (+ 256 #x5A))
                 ((= step 3) (+ 256 #x5D))
                 ((= step 4) (setq *mc-addr* (ash (logand b 3) 8)) (+ 256 0))
                 ((= step 5) (setq *mc-addr* (logior *mc-addr* b)) (+ 256 (ash *mc-addr* -8)))
                 ((= step 6) (+ 256 #x5C))
                 ((= step 7) (+ 256 #x5D))
                 ((= step 8) (setq *mc-chk* (logxor (ash *mc-addr* -8) (logand *mc-addr* #xFF)))
                  (+ 256 (ash *mc-addr* -8)))
                 ((= step 9) (+ 256 (logand *mc-addr* #xFF)))
                 ((< step 138) (let ((d (aref *card-data* (+ base (* 128 (logand *mc-addr* #x3FF)) (- step 10)))))
                                 (setq *mc-chk* (logxor *mc-chk* d))
                                 (+ 256 d)))
                 ((= step 138) (+ 256 *mc-chk*))
                 (t #x47)))
          (#x57                                   ; write
           (cond ((= step 2) (+ 256 #x5A))
                 ((= step 3) (+ 256 #x5D))
                 ((= step 4) (setq *mc-addr* (ash (logand b 3) 8) *mc-chk* b) (+ 256 0))
                 ((= step 5) (setq *mc-addr* (logior *mc-addr* b) *mc-chk* (logxor *mc-chk* b)) (+ 256 0))
                 ((< step 134) (setf (aref *card-data* (+ base (* 128 (logand *mc-addr* #x3FF)) (- step 6))) b)
                  (setq *mc-chk* (logxor *mc-chk* b))
                  (+ 256 0))
                 ((= step 134) (setq *mc-chk* (logxor *mc-chk* b)) (+ 256 0))
                 ((= step 135) (+ 256 #x5C))
                 ((= step 136) (+ 256 #x5D))
                 (t (setf (aref *card-flag* port) 0)
                    (card-save-frame port (logand *mc-addr* #x3FF))
                    (if (= *mc-chk* 0) #x47 #x4E))))
          (#x53                                   ; get ID
           (case step
             (2 (+ 256 #x5A)) (3 (+ 256 #x5D)) (4 (+ 256 #x5C)) (5 (+ 256 #x5D))
             (6 (+ 256 4)) (7 (+ 256 0)) (8 (+ 256 0)) (t #x80)))
          (t #xFF)))))
