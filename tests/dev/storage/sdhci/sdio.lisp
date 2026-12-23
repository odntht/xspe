;;;; sdio.lisp - tests of a card of IO functions behind the SD host controller: its commands, and data with and without DMA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The device is 256 bytes of the test's own behind function 1, byte N holding N + 10h. The host's side is the
;;;; controller's registers alone. What each answer must be is from the sources that sdio.lisp and sdhci.lisp of src name:
;;;;  1. CMD5, CMD3, CMD7: R4 with one function and no memory, an address, R1 with the state 15;
;;;;  2. CMD52: function 1 enabled and then ready; a byte written and read after it; a function that is not there: R5 bit 9;
;;;;  3. CMD53 of 6 bytes, a read through the port: read ready, the bytes, transfer complete;
;;;;  4. CMD53 of 6 bytes, a write through the port: the last word's two upper lanes are not the card's;
;;;;  5. two blocks of 8 bytes written through the port: write ready again after the first, complete after the second;
;;;;  6. one address for all bytes (not rising), the port written by halves: the last byte stays;
;;;;  7. a write whose block size is not the card's: a data timeout, the device as it was;
;;;;  8. the same bytes by SDMA, in the flat memory, both ways; ADMA is refused there;
;;;;  9. a function's interrupt: asked for only while it and all are enabled;
;;;; 10. the power off and on again: no address, and no function enabled.

(in-package :dev.storage.sdhci)

(declaim (type sdhci *h*) (type u32 *fails* *dev* *mem*))
(defparameter *h* (make-sdhci))
(defparameter *fails* 0)
(defparameter *dev* 0)     ; the device's 256 bytes
(defparameter *mem* 0)     ; the host's memory, for SDMA

(defun dev.storage.sdcard:sdio-io (c fn addr ea n rising write)
  (declare (type sdcard c) (type u32 fn addr ea n rising write) (ignore c fn))
  (dotimes (i n)
    (let ((at (+ *dev* (logand (if (= rising 1) (+ addr i) addr) #xFF))))
      (declare (type u32 at))
      (if (= write 1) (mem-write 8 at (mem-read 8 (+ ea i))) (mem-write 8 (+ ea i) (mem-read 8 at)))))
  nil)

(defun chk (what got want)
  (declare (type u32 got want))
  (host-write-string (if (= got want) "ok " "FAIL ")) (host-write-string what) (host-write-string ": ")
  (host-write-hex got 8)
  (unless (= got want)
    (host-write-string " want ") (host-write-hex want 8)
    (setq *fails* (+ *fails* 1)))
  (host-newline))

(defun wr (off v) (declare (type u32 off v)) (sdhci-write *h* off v #xFFFFFFFF) nil)
(defun rd (off) (declare (type u32 off)) (sdhci-read *h* off))
(defun ints ()
  "the interrupt status, cleared after it"
  (let ((v (rd #x30))) (declare (type u32 v)) (wr #x30 v) v))
(defun cmd (n arg mode)
  "command N with a 48-bit response, with data where MODE says more than 0"
  (declare (type u32 n arg mode))
  (wr #x08 arg)
  (wr #x0C (logior (ash n 24) (if (= mode 0) #x20000 #x220000) (if (= mode #xFFFF) 0 mode)))
  (rd #x10))
(defun dev-word (at)
  "four bytes of the device, the first the lowest"
  (declare (type u32 at))
  (let ((v 0)) (declare (type u32 v))
    (dotimes (i 4) (setq v (logior v (ash (mem-read 8 (+ *dev* at i)) (* 8 i)))))
    v))
(defun io-arg (write blocks rising addr count)
  "CMD53's argument for function 1"
  (declare (type u32 write blocks rising addr count))
  (logior (ash write 31) #x10000000 (ash blocks 27) (ash rising 26) (ash addr 9) count))

(defconstant +pio-w+ #xFFFF)               ; a write without DMA: the transfer mode's bits are all 0

(define-entry main "main" ()
  (setq *dev* (stage-alloc 256) *mem* (stage-alloc 4096))
  (dotimes (i 256) (mem-write 8 (+ *dev* i) (logand (+ i 16) 255)))
  (sdhci-attach *h*)
  (setf (sdhci-flat *h*) 1)
  (wr #x34 #xFFFFFFFF)
  (sdio-attach (sdhci-card *h*) 1)
  (wr #x28 #xF00)                          ; 3.3 V, the power on
  (wr #x2C #x5)                            ; the clock on, to the card too
  ;; 1. the card found and chosen
  (chk "1. CMD5" (logand (cmd 5 #x300000 0) #xF8000000) #x90000000)
  (chk "1. CMD3's address" (cmd 3 0 0) #x10000)
  (chk "1. CMD7" (cmd 7 #x10000 0) #x1E00)
  ;; 2. a byte at a time
  (chk "2. function 1 not ready" (cmd 52 #x00000600 0) #x1000)
  (chk "2. enabled" (cmd 52 #x88000402 0) #x1002)
  (chk "2. ready" (cmd 52 #x00000600 0) #x1002)
  (chk "2. device byte 5" (cmd 52 #x10000A00 0) #x1015)
  (chk "2. written, read after" (cmd 52 #x98000AA7 0) #x10A7)
  (chk "2. function 2" (logand (cmd 52 #x20000000 0) #xFF00) #x1200)
  (ints)
  ;; 3. a read through the port
  (wr #x04 #x00010006)
  (chk "3. R5" (cmd 53 (io-arg 0 0 1 #x20 6) #x10) #x1000)
  (chk "3. command, read ready" (ints) #x21)
  (chk "3. present: data to read" (logand (rd #x24) #xF00) #xA00)
  (chk "3. bytes 0-3" (rd #x20) #x33323130)
  (chk "3. bytes 4-5" (logand (rd #x20) #xFFFF) #x3534)
  (chk "3. complete" (ints) #x02)
  ;; 4. a write through the port
  (chk "4. R5" (cmd 53 (io-arg 1 0 1 #x40 6) +pio-w+) #x1000)
  (chk "4. command, write ready" (ints) #x11)
  (chk "4. present: room to write" (logand (rd #x24) #xF00) #x500)
  (wr #x20 #x04030201)
  (chk "4. not complete yet" (ints) 0)
  (wr #x20 #xEEEE0605)
  (chk "4. complete" (ints) #x02)
  (chk "4. device 40h" (dev-word #x40) #x04030201)
  (chk "4. device 44h" (dev-word #x44) #x57560605)
  (chk "4. present: no more" (logand (rd #x24) #xF00) 0)
  ;; 5. two blocks
  (chk "5. block size" (cmd 52 #x88022008 0) #x1008)
  (ints)
  (wr #x04 #x00020008)
  (chk "5. R5" (cmd 53 (io-arg 1 1 1 #x60 2) #x22) #x1000)
  (ints)
  (wr #x20 #x11111111) (wr #x20 #x22222222)
  (chk "5. write ready again" (ints) #x10)
  (wr #x20 #x33333333) (wr #x20 #x44444444)
  (chk "5. complete" (ints) #x02)
  (chk "5. device 60h" (dev-word #x60) #x11111111)
  (chk "5. device 6Ch" (dev-word #x6C) #x44444444)
  (chk "5. device 70h kept" (dev-word #x70) #x83828180)
  ;; 6. one address
  (wr #x04 #x00010004)
  (cmd 53 (io-arg 1 0 0 #x80 4) +pio-w+)
  (sdhci-write *h* #x20 #xEEEEB2A1 #x0000FFFF)
  (chk "6. half a word: not complete" (ints) #x11)
  (sdhci-write *h* #x20 #xD4C3EEEE #xFFFF0000)
  (chk "6. device 80h" (dev-word #x80) #x939291D4)
  (ints)
  ;; 7. another size than the card's
  (wr #x04 #x00010008)
  (cmd 53 (io-arg 1 0 1 #x90 4) +pio-w+)
  (chk "7. data timeout" (ints) #x00108001)
  (chk "7. device 90h kept" (dev-word #x90) #xA3A2A1A0)
  ;; 8. SDMA in the flat memory
  (wr #x04 #x00017008)
  (wr #x00 *mem*)
  (cmd 53 (io-arg 0 0 1 #x20 8) #x11)
  (chk "8. read complete" (ints) #x03)
  (chk "8. memory" (mem-read 8 (+ *mem* 7)) #x37)
  (dotimes (i 8) (mem-write 8 (+ *mem* i) (+ #xC0 i)))
  (wr #x00 *mem*)
  (cmd 53 (io-arg 1 0 1 #xA0 8) #x01)
  (chk "8. write complete" (ints) #x03)
  (chk "8. device A4h" (dev-word #xA4) #xC7C6C5C4)
  (wr #x28 #xF10)
  (cmd 53 (io-arg 0 0 1 #x20 8) #x11)
  (chk "8. ADMA refused" (ints) #x02008001)
  (wr #x28 #xF00)
  ;; 9. the interrupt
  (chk "9. not enabled" (sdio-ask (sdhci-card *h*) 2) 0)
  (cmd 52 #x80000803 0)
  (chk "9. enabled" (sdio-ask (sdhci-card *h*) 2) 1)
  (chk "9. nobody asks" (sdio-ask (sdhci-card *h*) 0) 0)
  ;; 10. the power
  (wr #x28 0) (wr #x28 #xF00)
  (ints)
  (cmd 52 #x00000600 0)
  (chk "10. CMD52 before an address: a command timeout" (ints) #x00018000)
  (cmd 5 #x300000 0) (cmd 3 0 0) (cmd 7 #x10000 0)
  (chk "10. function 1 not ready" (cmd 52 #x00000600 0) #x1000)
  (host-write-string "failures: ") (host-write-udec *fails*) (host-newline))

#-ctil (main)
