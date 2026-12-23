;;;; wlan.lisp - tests of the BCM4318 wireless card: what a driver reads of it before it starts the radio, by its IO function.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each access is the bytes of a CMD52 or CMD53 to function 1. The values are from the sources that bcm4318.lisp names:
;;;;  1. the cores: the chip's number, revision, package and count, and who each of the four is;
;;;;  2. the window: another 32 KiB of the backplane, where nothing is, and back;
;;;;  3. a core's reset and clock word is kept, its identity is not written;
;;;;  4. the wireless core's memory: a word written and read at its place, the halves, the step to the next word, another store,
;;;;     a word behind a store's end;
;;;;  5. 18Ch and its halves at 604h and 606h, the check that a driver makes;
;;;;  6. the PHY's and the radio's identity, a register of each written and read;
;;;;  7. the description: every tuple by number and length, the maker, the chip, the hardware address;
;;;;  8. a reset forgets what was written.

(in-package :dev.net.wlan)

(declaim (type wlan *w*) (type u32 *fails* *ea*))
(defparameter *w* (make-wlan))
(defparameter *fails* 0)
(defparameter *ea* 0)

(defun chk (what got want)
  (declare (type u32 got want))
  (host-write-string (if (= got want) "ok " "FAIL ")) (host-write-string what) (host-write-string ": ")
  (host-write-hex got 8)
  (unless (= got want)
    (host-write-string " want ") (host-write-hex want 8)
    (setq *fails* (+ *fails* 1)))
  (host-newline))

(defun rd (addr n)
  "N bytes, the first the lowest"
  (declare (type u32 addr n))
  (wlan-io *w* 1 addr *ea* n 1 0)
  (let ((v 0)) (declare (type u32 v))
    (dotimes (i n) (setq v (logior v (ash (mem-read 8 (+ *ea* i)) (* 8 i)))))
    v))
(defun wr (addr n v)
  (declare (type u32 addr n v))
  (dotimes (i n) (mem-write 8 (+ *ea* i) (ldb (byte 8 (* 8 i)) v)))
  (wlan-io *w* 1 addr *ea* n 1 1))
(defun cis (addr) (declare (type u32 addr)) (wlan-cis *w* addr))

(define-entry main "main" ()
  (setq *ea* (stage-alloc 64))
  (setf (wl-mac-hi *w*) #x02AABBCC (wl-mac-lo *w*) #x00DDEE)
  (wlan-reset *w*)
  ;; 1. the cores
  (chk "1. the chip" (rd #x8000 4) #x04224318)
  (chk "1. core 0, chip common" (rd #x8FFC 4) #x4243800D)
  (chk "1. core 1, 802.11" (rd #x9FFC 4) #x42438129)
  (chk "1. core 2, PCI" (rd #xAFFC 4) #x4243804C)
  (chk "1. core 3, PCMCIA" (rd #xBFFC 4) #x424380D7)
  (chk "1. no core 4" (rd #xCFFC 4) 0)
  ;; 2. the window
  (wr #x1000B 1 #x19)
  (chk "2. the window at 19000000h: nothing" (rd #x8000 4) 0)
  (wr #x1000B 1 0) (wr #x1000C 1 #x18)
  (chk "2. back at 18000000h" (rd #x8000 4) #x04224318)
  (wr #x1000A 1 #x80)
  (chk "2. at 18008000h: nothing" (rd #x8000 4) 0)
  (wr #x1000A 1 0)
  ;; 3. a core's part of the backplane
  (chk "3. core 1 has a PHY for 2.4 GHz" (rd #x9F9C 4) #x10000)
  (wr #x9F98 4 #x00050000)
  (chk "3. its reset and clock word" (rd #x9F98 4) #x50000)
  (wr #x9FFC 4 0)
  (chk "3. who it is stays" (rd #x9FFC 4) #x42438129)
  ;; 4. the wireless core's memory
  (wr #x9160 4 #x00010003) (wr #x9164 4 #x55AAAA55)
  (wr #x9160 4 #x00010004) (wr #x9164 4 #x11223344)
  (wr #x9160 4 #x00010003)
  (chk "4. shared word 3" (rd #x9164 4) #x55AAAA55)
  (wr #x1166 2 #xBEEF)
  (chk "4. its upper half written alone" (rd #x9164 4) #xBEEFAA55)
  (wr #x9160 4 #x02010003)
  (chk "4. read with the step" (rd #x9164 4) #xBEEFAA55)
  (chk "4. and the next word" (rd #x9164 4) #x11223344)
  (chk "4. the place after two steps" (rd #x9160 4) #x02010005)
  (wr #x9160 4 #x00020003)
  (chk "4. the scratch store's word 3 is another" (rd #x9164 4) 0)
  (wr #x9160 4 #x00012000) (wr #x9164 4 1)
  (chk "4. behind a store's end nothing is kept" (rd #x9164 4) 0)
  ;; 5. a register with two halves elsewhere
  (wr #x118C 2 #xAAAA) (wr #x918C 4 #xCCCCBBBB)
  (chk "5. 604h, the lower half of 18Ch" (rd #x1604 2) #xBBBB)
  (chk "5. 606h, the upper" (rd #x1606 2) #xCCCC)
  ;; 6. the PHY and the radio
  (chk "6. the PHY: 3, 2, 7" (rd #x13E0 2) #x3207)
  (wr #x13F6 2 1)
  (chk "6. the radio's lower half" (rd #x13FA 2) #x017F)
  (chk "6. and upper" (rd #x13F8 2) #x8205)
  (wr #x13FC 2 #x811) (wr #x13FE 2 #x8C) (wr #x13FC 2 #x812) (wr #x13FE 2 #x12)
  (wr #x13FC 2 #x811)
  (chk "6. a register of the PHY" (rd #x13FE 2) #x8C)
  (wr #x13F6 2 #x52) (wr #x13FA 2 #x77)
  (chk "6. one of the radio" (rd #x13FA 2) #x77)
  ;; 7. the description
  (let ((at #x1000) (mac 0))
    (declare (type u32 at mac))
    (host-write-string "tuples:")
    (loop while (/= (cis at) 255)
          do (progn
               (host-write-string " ") (host-write-hex (cis at) 2) (host-write-string "/") (host-write-udec (cis (+ at 1)))
               (when (and (= (cis at) #x22) (= (cis (+ at 2)) 4)) (setq mac at))
               (setq at (+ at 2 (cis (+ at 1))))))
    (host-newline)
    (chk "7. the maker and the card" (logior (cis #x1002) (ash (cis #x1003) 8) (ash (cis #x1004) 16) (ash (cis #x1005) 24)) #x044B02D0)
    (chk "7. the address, its first four bytes" (logior (ash (cis (+ mac 4)) 24) (ash (cis (+ mac 5)) 16) (ash (cis (+ mac 6)) 8) (cis (+ mac 7))) #x02AABBCC)
    (chk "7. and its last two" (logior (ash (cis (+ mac 8)) 8) (cis (+ mac 9))) #xDDEE))
  (chk "7. function 1's starts at 2000h" (cis #x2000) #x21)
  (chk "7. nothing between" (cis #x1800) 255)
  ;; 8. a reset
  (wlan-reset *w*)
  (wr #x9160 4 #x00010003)
  (chk "8. the memory after a reset" (rd #x9164 4) 0)
  (chk "8. the clock word after it" (rd #x9F98 4) #x10000)
  (host-write-string "failures: ") (host-write-udec *fails*) (host-newline))

#-ctil (main)
