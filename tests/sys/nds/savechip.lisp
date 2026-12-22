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
;;;; neighbour stays; the busy bit; an empty slot.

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
  (setq *card-size* 0)
  (save-reset)
  (host-write-string "no card:")
  (t-byte #x9F 1) (t-show (t-byte 0 0))
  (host-newline)
  0)
