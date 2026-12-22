;;;; save.lisp - the saves' files: the cartridge's SRAM or FlashRAM, its EEPROM, Controller Pak 1.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As [AETHER64] src/frontend/main.c keeps them (load_save, store_save):
;;;; each memory whole in its own file, read at boot when the file is
;;;; there, written back when it changed. With --saves the files are in the
;;;; platform's file system root (--fs-root), named by the cartridge's
;;;; CRC1 (so each game and version has its own):
;;;;
;;;;   n64/<CRC1>.sra   the save chip in domain 2 (SRAM or FlashRAM), 128 KiB
;;;;   n64/<CRC1>.eep   the EEPROM, 512 or 2048 bytes
;;;;   n64/<CRC1>.mpk   the Controller Pak in port 1, 32 KiB
;;;;
;;;; and are written at the vertical blank after a change (N64-SAVES-FLUSH).
;;;; Without --saves (the default) nothing is read or written: a run then
;;;; never depends on files.
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

;; the platform's guest file system (unix: below --fs-root; the same
;; host functions as the PS3's, src/sys/ps3/lv2/hosts.lisp, declared again)
(defhost host-fs-open ((path u32) (len u32) (flags u32)) s32 -1)
(defhost host-fs-close ((h u32)) s32 0)
(defhost host-fs-read ((h u32) (ea u32) (n u64)) s64 0)
(defhost host-fs-write ((h u32) (ea u32) (n u64)) s64 n)
(defhost host-fs-mkdir ((path u32) (len u32)) s32 0)

(declaim (type u8 *saves-on*) (type u32 *save-path*))
(defparameter *saves-on* 0)
(defparameter *save-path* 0)           ; staging: "/n64/XXXXXXXX.ext"

(defun save-path (ext)
  "\"/n64/<CRC1>.<EXT>\" in staging (EXT: 0 sra, 1 eep, 2 mpk) -> its length"
  (declare (type u8 ext))
  (when (= *save-path* 0) (setq *save-path* (stage-alloc 64)))
  (put-literal *save-path* "/n64/")
  (let ((crc (cart-crc1)))
    (dotimes (i 8)
      (let ((d (logand (ash crc (- (* 4 (- 7 i)))) #xF)))
        (mem-write 8 (+ *save-path* 5 i) (if (< d 10) (+ 48 d) (+ 55 d))))))
  (case ext
    (0 (put-literal (+ *save-path* 13) ".sra"))
    (1 (put-literal (+ *save-path* 13) ".eep"))
    (t (put-literal (+ *save-path* 13) ".mpk")))
  17)

(defun save-load (ext ea n)
  "file EXT into guest EA (N bytes), if it is there -> 0, or the error of one that is there and cannot be opened (said)"
  (declare (type u8 ext) (type u32 ea n))
  (let ((h (host-fs-open *save-path* (save-path ext) 0)))
    (when (>= h 0)
      (let ((got (host-fs-read h ea n)))
        (say 1 "save: " (udec got) " bytes from " (text *save-path* 17)))
      (host-fs-close h))
    ;; -1, no such file, is a new save
    (if (< h -1)
        (progn (say 0 "save: " (text *save-path* 17)
                    " is there and cannot be opened: nothing is run, the file stays as it is")
               h)
        0)))

(defun save-store (ext ea n)
  "guest EA (N bytes) to file EXT -> its new dirty flag"
  (declare (type u8 ext) (type u32 ea n))
  (let ((len (save-path ext))) (save-file-flush ext *save-path* len ea n)))

(defun n64-saves-open ()
  "--saves: the saves from their files (after the reset, which erased them) -> 0, or SAVE-LOAD's error"
  (setq *saves-on* 1)
  (when (= *save-path* 0) (setq *save-path* (stage-alloc 64)))
  (put-literal *save-path* "/n64")
  (host-fs-mkdir *save-path* 4)
  (let ((r (save-load 0 +save-base+ +flash-size+)))
    (declare (type s32 r))
    (when (and (= r 0) (> *eeprom-size* 0)) (setq r (save-load 1 +eeprom-mem+ *eeprom-size*)))
    (when (= r 0) (setq r (save-load 2 +mempak-mem+ +mempak-size+)))
    (setq *flash-dirty* 0 *eeprom-dirty* 0)
    (setf (aref *mempak-dirty* 0) 0)
    r))

(defun n64-saves-flush ()
  "the saves that changed back to their files"
  (when (= *saves-on* 1)
    (when (= *flash-dirty* 1) (setq *flash-dirty* (save-store 0 +save-base+ +flash-size+)))
    (when (and (= *eeprom-dirty* 1) (> *eeprom-size* 0)) (setq *eeprom-dirty* (save-store 1 +eeprom-mem+ *eeprom-size*)))
    (when (= (aref *mempak-dirty* 0) 1) (setf (aref *mempak-dirty* 0) (save-store 2 +mempak-mem+ +mempak-size+))))
  nil)
