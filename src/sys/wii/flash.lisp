;;;; flash.lisp - the Wii's NAND flash: its controller at 0D010000h, the pages behind it, and their error correction.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The controller, as an open firmware drives it ([MINI] nand.c, irq.c):
;;;;
;;;;   NAND_CTRL 0D010000h   31 start, clear again when done; 30 an interrupt at the end; 29 an error;
;;;;                         28-24 which of the five address bytes the command takes; 23-16 the command;
;;;;                         15 wait for the chip; 14 data to the chip; 13 data from the chip; 12 work out the ECC;
;;;;                         11-0 how many bytes. Bits 30 and 29 stay as a status until a 1 is written to them
;;;;                         (irq.c writes 7FFFFFFFh "to shut it up")
;;;;   ADDR0 008h, ADDR1 00Ch   the byte in the page, the page
;;;;   DATABUF 010h, ECCBUF 014h   where a page's 2048 bytes are, and where its 64 spare bytes are, both at a multiple of
;;;;                         16; the ECC that the controller works out from the data goes to ECCBUF XOR 40h ([WIIBREW]
;;;;                         Hardware/NAND Interface), which is ECCBUF + 40h where the buffer is at a multiple of 80h
;;;;
;;;; A page is read by 00h with its address and 30h with the transfer, written by 80h with the address and the
;;;; transfer and 10h, a block of 64 pages erased by 60h with the page and D0h. Every transfer is done at once.
;;;; 10h and D0h take the page that 80h and 60h came with, and do nothing without them, said once.
;;;;
;;;; The ECC of 512 bytes is a word: from the error's address that [MINI] nand_correct takes out of two such words
;;;; (the bit's address in one half, its complement in the other), the word is, over the addresses of all bits that
;;;; are 1, the exclusive or of them and of their complements.
;;;;
;;;; The chip here is one block: a page past it reads as an erased one and takes nothing, said once.

(in-package :sys.gc)

(defconstant +flash-page+ 2048)
(defconstant +flash-spare+ 64)
(defconstant +flash-pages+ 64)          ; the pages kept: one block
(defconstant +flash-row+ 2112)

(declaim (type (simple-array u8 (131072)) *hw-nand-data*)
         (type (simple-array u8 (4096)) *hw-nand-spare*)
         (type (simple-array u8 (2112)) *flash-row*)
         (type u8 *flash-said* *flash-first*)
         (type u32 *flash-target* *hw-nand-ctrl* *hw-nand-conf* *hw-nand-addr0* *hw-nand-addr1* *hw-nand-databuf* *hw-nand-eccbuf*))
(defparameter *hw-nand-data* (make-array 131072 :element-type 'u8 :initial-element #xFF))
(defparameter *hw-nand-spare* (make-array 4096 :element-type 'u8 :initial-element #xFF))
(defparameter *flash-row* (make-array 2112 :element-type 'u8 :initial-element #xFF)) ; the chip's own page register
(defparameter *flash-said* 0)           ; what was said once: bit 0 a page past the block, 1 a command, 2 a second half alone
(defparameter *flash-first* 0)          ; the command that waits for its second half, 80h or 60h; 0 none
(defparameter *flash-target* 0)         ; the page it came with
(defparameter *hw-nand-ctrl* 0)
(defparameter *hw-nand-conf* 0)
(defparameter *hw-nand-addr0* 0)
(defparameter *hw-nand-addr1* 0)
(defparameter *hw-nand-databuf* 0)
(defparameter *hw-nand-eccbuf* 0)

(defun flash-page-p (page)
  "is PAGE one of those kept? Said once where it is not"
  (declare (type u32 page))
  (or (< page +flash-pages+)
      (progn
        (when (= (logand *flash-said* 1) 0)
          (setq *flash-said* (logior *flash-said* 1))
          (say 1 "wii: the flash's page " (hex page 8) " is past the " (udec +flash-pages+)
               " kept here: it reads as erased and takes nothing"))
        nil)))

(defun flash-erase (page)
  "the block of PAGE, all ones"
  (declare (type u32 page))
  (when (flash-page-p page)
    (let ((first (logandc2 page 63)))
      (declare (type u32 first))
      (dotimes (i (* 64 +flash-page+)) (setf (aref *hw-nand-data* (+ (* first +flash-page+) i)) #xFF))
      (dotimes (i (* 64 +flash-spare+)) (setf (aref *hw-nand-spare* (+ (* first +flash-spare+) i)) #xFF))))
  nil)

(defun flash-load (page)
  "PAGE into the chip's page register"
  (declare (type u32 page))
  (if (flash-page-p page)
      (progn
        (dotimes (i +flash-page+) (setf (aref *flash-row* i) (aref *hw-nand-data* (+ (* page +flash-page+) i))))
        (dotimes (i +flash-spare+)
          (setf (aref *flash-row* (+ +flash-page+ i)) (aref *hw-nand-spare* (+ (* page +flash-spare+) i)))))
      (dotimes (i +flash-row+) (setf (aref *flash-row* i) #xFF)))
  nil)

(defun flash-program (page)
  "the page register into PAGE: a bit that is 0 stays 0 until the block is erased"
  (declare (type u32 page))
  (when (flash-page-p page)
    (dotimes (i +flash-page+)
      (let ((at (+ (* page +flash-page+) i)))
        (declare (type u32 at))
        (setf (aref *hw-nand-data* at) (logand (aref *hw-nand-data* at) (aref *flash-row* i)))))
    (dotimes (i +flash-spare+)
      (let ((at (+ (* page +flash-spare+) i)))
        (declare (type u32 at))
        (setf (aref *hw-nand-spare* at) (logand (aref *hw-nand-spare* at) (aref *flash-row* (+ +flash-page+ i)))))))
  nil)

(defun flash-ecc (quarter)
  "the ECC word of the 512 bytes QUARTER (0 to 3) of the page register"
  (declare (type u32 quarter))
  (let ((ones 0) (zeros 0) (bits 0) (lo 0) (nlo 0))
    (declare (type u32 ones zeros lo nlo) (type u8 bits))
    (dotimes (i 512)
      (let ((b (aref *flash-row* (+ (* quarter 512) i))))
        (declare (type u8 b))
        (setq bits (logxor bits b))
        ;; the byte's part of the address counts once for each 1 in it: where their number is odd
        (when (= (logand (logcount b) 1) 1) (setq ones (logxor ones i) zeros (logxor zeros (logxor i 511))))))
    (dotimes (k 8) (when (logbitp k bits) (setq lo (logxor lo k) nlo (logxor nlo (logxor k 7)))))
    (let ((odd (logior (ash ones 3) lo)) (even (logior (ash zeros 3) nlo)))
      (declare (type u32 odd even))
      (logior (ash (logand even #xFF) 24) (ash (ash even -8) 16) (ash (logand odd #xFF) 8) (ash odd -8)))))

(defun flash-store8 (pa v)
  (declare (type u32 pa) (type u8 v))
  (when (hw-dma-ram-p pa) (hw-dma-write8 pa v))
  nil)

(defun flash-to-memory (len ecc)
  "LEN bytes of the page register: the page's to DATABUF, its spare bytes to ECCBUF; ECC 1: the four ECC words to
   ECCBUF XOR 40h"
  (declare (type u32 len ecc))
  (dotimes (i (min len +flash-row+))
    (flash-store8 (wrap 32 (if (< i +flash-page+) (+ *hw-nand-databuf* i) (+ *hw-nand-eccbuf* (- i +flash-page+))))
                  (aref *flash-row* i)))
  (when (= ecc 1)
    (dotimes (q 4)
      (let ((w (flash-ecc q)))
        (declare (type u32 w))
        (dotimes (k 4)
          (flash-store8 (wrap 32 (+ (logxor *hw-nand-eccbuf* #x40) (* 4 q) k)) (logand (ash w (- (* 8 k) 24)) #xFF))))))
  nil)

(defun flash-from-memory (len)
  "LEN bytes into the page register, the page's from DATABUF, its spare bytes from ECCBUF; the rest of it all ones"
  (declare (type u32 len))
  (dotimes (i +flash-row+)
    (let ((pa (wrap 32 (if (< i +flash-page+) (+ *hw-nand-databuf* i) (+ *hw-nand-eccbuf* (- i +flash-page+))))))
      (declare (type u32 pa))
      (setf (aref *flash-row* i) (if (and (< i len) (hw-dma-ram-p pa)) (hw-dma-read8 pa) #xFF))))
  nil)

(defun flash-answer (len b0 b1 b2 b3)
  "a short answer of the chip to DATABUF: these bytes, zeros after them, LEN in all"
  (declare (type u32 len) (type u8 b0 b1 b2 b3))
  (dotimes (i len)
    (flash-store8 (wrap 32 (+ *hw-nand-databuf* i)) (case i (0 b0) (1 b1) (2 b2) (3 b3) (t 0))))
  nil)

(defun flash-alone (cmd first)
  "the second half CMD came without FIRST: nothing is done, said once"
  (declare (type u32 cmd first))
  (when (= (logand *flash-said* 4) 0)
    (setq *flash-said* (logior *flash-said* 4))
    (say 1 "wii: the flash command " (hex cmd 2) " without " (hex first 2) " right before it: nothing is done"))
  nil)

(defun flash-start (v)
  "NAND_CTRL written with its start bit"
  (declare (type u32 v))
  (let ((cmd (logand (ash v -16) #xFF)) (len (logand v #xFFF)) (in (logbitp 13 v)) (out (logbitp 14 v))
        (ecc (if (logbitp 12 v) 1 0)) (first *flash-first*))
    (declare (type u32 cmd len ecc) (type u8 first))
    (when (/= cmd #x70) (setq *flash-first* 0))
    (case cmd
      (#x90 (when in (flash-answer len #xEC #xDC #x10 #x95))) ; its maker and kind: a 512 MiB chip *(unverified)*
      (#x70 (when in (flash-answer len #xE0 0 0 0))) ; ready, not write-protected, no error *(unverified)*
      ((#x00 #xFF) nil)                              ; an address, or a reset: nothing to move
      (#x60 (setq *flash-first* #x60 *flash-target* *hw-nand-addr1*))
      (#x30 (flash-load *hw-nand-addr1*) (when in (flash-to-memory len ecc)))
      (#x80 (flash-from-memory (if out len 0)) (setq *flash-first* #x80 *flash-target* *hw-nand-addr1*))
      (#x10 (if (= first #x80) (flash-program *flash-target*) (flash-alone cmd #x80)))
      (#xD0 (if (= first #x60) (flash-erase *flash-target*) (flash-alone cmd #x60)))
      (t (when (= (logand *flash-said* 2) 0)
           (setq *flash-said* (logior *flash-said* 2))
           (say 1 "wii: the flash command " (hex cmd 2) " (NAND_CTRL " (hex v 8) ") is not described: nothing is done")))))
  nil)

(defun flash-ctrl-write (v)
  "NAND_CTRL := V -> 1 where a command that asks for an interrupt ended"
  (declare (type u32 v))
  (if (logbitp 31 v)
      (progn
        (flash-start v)
        (setq *hw-nand-ctrl* (logand v #x5FFFFFFF)) ; done, with no error
        (if (logbitp 30 v) 1 0))
      (progn (setq *hw-nand-ctrl* (logior (logand v #x1FFFFFFF) (logandc2 (logand *hw-nand-ctrl* #x60000000) v))) 0)))

(defun flash-reset ()
  "the controller as power leaves it, the chip erased"
  (setq *hw-nand-ctrl* 0 *hw-nand-conf* 0 *hw-nand-addr0* 0 *hw-nand-addr1* 0 *hw-nand-databuf* 0 *hw-nand-eccbuf* 0
        *flash-said* 0 *flash-first* 0 *flash-target* 0)
  (dotimes (i +flash-row+) (setf (aref *flash-row* i) #xFF))
  (flash-erase 0)
  nil)
