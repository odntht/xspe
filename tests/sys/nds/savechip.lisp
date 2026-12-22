;;;; savechip.lisp - the card's save chip on AUXSPI (save.lisp), each kind by its size, driven as a program does.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Only the static subset (docs/lisp.md): ctil evaluates it (nds_save_chip,
;;;; with runboot.lisp) and lowers it to C (lower_nds_save_chip); both must
;;;; print tests/golden/nds_save_chip.out. No CPU runs: this file writes the
;;;; ARM7's registers itself. For each size: the status with writes on (02h,
;;;; the smallest chip's F2h), two bytes written across a high address, the
;;;; status after (writes off again), the two read back, the byte after them
;;;; (FFh), a write with writes off (lost), the ID (FFh). Then the flash: a
;;;; program clears bits only, an erase of a page sets them, and its
;;;; neighbour stays; the busy bit. Then who says the size, without
;;;; --save-size: the game's request block (its words sent as the SDK sends
;;;; them), a block whose two sizes differ (not taken), the file's size, an
;;;; address past its end, no file: for each the chip's bytes, whether the
;;;; file is written (1) and its size after a write. Then, for each page size,
;;;; two bytes written over a page's end: they read back as the page's last
;;;; byte, the next page's first (FFh, not written) and the page's first. Then
;;;; an EEPROM's block protect bits, each value: the status, the bytes below
;;;; and at the protected part (at 3, its first and last) and whether the save
;;;; changed; the status after a status write with no write enable, and after
;;;; one with no byte (the enable stays). Last an empty slot.

(in-package :sys.nds)

(defun t-byte (v hold)
  "a byte out and the answer: AUXSPICNT with the chip select held after it, or not"
  (declare (type u8 v hold))
  (bus7-write 16 #x040001A0 (logior #xA000 (ash hold 6)))
  (bus7-write 8 #x040001A2 v)
  (setq *arm7-cycles* (+ *arm7-cycles* 64))
  (bus7-read 8 #x040001A2))

(defun t-start (cmd a abytes)
  (declare (type u8 cmd abytes) (type u32 a))
  (t-byte cmd 1)
  (dotimes (i abytes) (t-byte (logand (ash a (- (* 8 (- abytes 1 i)))) #xFF) 1))
  nil)

(defun t-show (v) (declare (type u8 v)) (host-write-string " ") (host-write-hex v 2) nil)

(defun t-status () (t-byte #x05 1) (t-show (t-byte 0 0)) nil)

(defun t-chip (size a abytes rd wr)
  (declare (type u32 size a) (type u8 abytes rd wr))
  (setq *opt-save-size* size)
  (save-reset)
  (t-byte #x06 0)                        ; the first command: the chip's size is said
  (host-write-udec size)
  (host-write-string ":")
  (t-status)
  (t-start wr a abytes) (t-byte #x5A 1) (t-byte #xC3 0)
  (t-status)
  (t-start rd a abytes) (t-show (t-byte 0 1)) (t-show (t-byte 0 1)) (t-show (t-byte 0 0))
  (t-start wr a abytes) (t-byte #x11 0)
  (t-start rd a abytes) (t-show (t-byte 0 0))
  (t-byte #x9F 1) (t-show (t-byte 0 0))
  (host-newline)
  nil)

(defun t-who (type size file a abytes)
  "a chip with no --save-size: the game's block with TYPE and SIZE (0 none), a file of FILE bytes, a byte written at A"
  (declare (type u32 type size file a) (type u8 abytes))
  (setq *opt-save-size* 0)
  (save-reset)
  (setq *save-size* file)
  (mem-write 32 (+ +main-base+ #x1004) type :le)
  (mem-write 32 (+ +main-base+ #x1018) size :le)
  (unless (= type 0)
    (save-request-seen #x0000002B)
    (save-request-seen (logior (ash #x02001000 6) #x2B)))
  (t-byte #x06 0)
  (t-start (if (= abytes 3) #x0A #x02) a abytes) (t-byte #x5A 0)
  (host-write-udec *save-chip*)
  (host-write-string (if (= *save-dirty* 1) " bytes, written, the file " " bytes, not written, the file "))
  (host-write-udec *save-size*)
  (host-newline)
  nil)

(defun t-page (size page abytes wr)
  "two bytes written from the last byte of the chip's second page"
  (declare (type u32 size page) (type u8 abytes wr))
  (setq *opt-save-size* size)
  (save-reset)
  (t-byte #x06 0)
  (let ((a (- (* 2 page) 1)))
    (declare (type u32 a))
    (t-start wr a abytes) (t-byte #x5A 1) (t-byte #xC3 0)
    (host-write-udec size)
    (host-write-string " over a page's end:")
    (t-start #x03 a abytes) (t-show (t-byte 0 1)) (t-show (t-byte 0 0))
    (t-start #x03 page abytes) (t-show (t-byte 0 0)))
  (host-newline)
  nil)

(defun t-dropped ()
  "request 0 sent to a full FIFO, which drops it, and then again: the block is the second one's"
  (save-reset)
  (setf (aref *ipc2-cnt* 0) #x8000 (aref *ipc2-count* 0) 16)
  (ipc2-send 0 #x0000002B)
  (setf (aref *ipc2-count* 0) 0)
  (ipc2-send 0 #x0000002B)
  (ipc2-send 0 (logior (ash #x02001000 6) #x2B))
  (host-write-string "a request sent twice, its block: ")
  (host-write-hex *save-block* 8)
  (host-newline)
  nil)

(defun t-protect (v low high)
  "8 KiB with the status written as V, a byte written at LOW and at HIGH"
  (declare (type u8 v) (type u32 low high))
  (setq *opt-save-size* 8192)
  (save-reset)
  (t-byte #x06 0) (t-byte #x01 1) (t-byte v 0)
  (host-write-string "protect")
  (t-show v)
  (host-write-string ":")
  (t-status)
  (t-byte #x06 0) (t-start #x02 low 2) (t-byte #x5A 0)
  (t-byte #x06 0) (t-start #x02 high 2) (t-byte #x5A 0)
  (t-start #x03 low 2) (t-show (t-byte 0 0))
  (t-start #x03 high 2) (t-show (t-byte 0 0))
  (host-write-string (if (= *save-dirty* 1) " changed" " unchanged"))
  (host-newline)
  nil)

(define-entry main "main" ()
  (setq *fmt-verbose* 0)
  (board-power-on)
  (setq *arm7-lle* 1 *card-size* #x1000)
  (io-reset)
  (setq *exmemcnt* #xE880)               ; the card's slot the ARM7's
  (board-cpu-switch 1)
  (t-chip 512 #xE0 1 #x03 #x02)
  (t-chip 512 #xE0 1 #x0B #x0A)
  (host-write-string "its byte 1E0h:") (t-show (mem-read 8 (+ +save-store+ #x1E0))) (host-newline)
  (t-chip 8192 #x1234 2 #x03 #x02)
  (t-chip 65536 #xABCD 2 #x03 #x02)
  (t-chip 131072 #x1ABCD 3 #x03 #x02)
  (t-chip 262144 #x3ABCD 3 #x03 #x0A)
  (t-chip 1048576 #xFABCD 3 #x03 #x0A)
  (host-write-string "flash, 5Ah programmed with 0Fh, its page erased, the next page:")
  (t-byte #x06 0) (t-start #x0A #xFAC00 3) (t-byte #x77 0)
  (t-byte #x06 0) (t-start #x02 #xFABCD 3) (t-byte #x0F 0)
  (t-start #x03 #xFABCD 3) (t-show (t-byte 0 0))
  (t-byte #x06 0) (t-byte #xDB 1) (t-byte #x0F 1) (t-byte #xAB 1) (t-byte #xCD 0)
  (t-start #x03 #xFABCD 3) (t-show (t-byte 0 0))
  (t-start #x03 #xFAC00 3) (t-show (t-byte 0 0))
  (host-newline)
  (host-write-string "busy, then not:")
  (bus7-write 8 #x040001A2 #x05)
  (t-show (bus7-read 8 #x040001A0))
  (setq *arm7-cycles* (+ *arm7-cycles* 64))
  (t-show (bus7-read 8 #x040001A0))
  (host-newline)
  (t-who #x1302 #x80000 0 #x7F010 3)
  (t-who #x0D01 #x2000 0 #x10 2)
  (t-who #x1202 #x40000 #x1000 #x10 3)
  (t-who #x1202 #x40000 #x80000 #x10 3)
  (t-who #x1302 #x40000 0 #x10 2)
  (t-who #x51302 #x80000 0 #x7F010 3)
  (t-dropped)
  (t-who 0 0 #x2000 #x10 2)
  (t-who 0 0 #x2000 #x2010 2)
  (t-who 0 0 #x40000 #x40010 3)
  (t-who 0 0 #x1388 #x2010 2)
  (t-who 0 0 0 #x10 2)
  (t-page 512 16 1 #x02)
  (t-page 8192 32 2 #x02)
  (t-page 65536 128 2 #x02)
  (t-page 131072 256 3 #x02)
  (t-page 262144 256 3 #x0A)
  (t-protect #x00 #x17FF #x1FFF)
  (t-protect #x04 #x17FF #x1800)
  (t-protect #x08 #x0FFF #x1000)
  (t-protect #x0C #x0000 #x1FFF)
  (setq *opt-save-size* 8192)
  (save-reset)
  (t-byte #x01 1) (t-byte #x0C 0)
  (host-write-string "status write with no enable, then with no byte:")
  (t-status)
  (t-byte #x06 0) (t-byte #x01 0)
  (t-status)
  (host-newline)
  (setq *card-size* 0)
  (save-reset)
  (host-write-string "no card:")
  (t-byte #x9F 1) (t-show (t-byte 0 0))
  (host-newline)
  0)
