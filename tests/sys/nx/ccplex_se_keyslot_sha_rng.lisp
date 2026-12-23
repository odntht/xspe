;;;; ccplex_se_keyslot_sha_rng.lisp - T210 CCPLEX A57 Security Engine (0x70012000) extended test:
;;;; 4-block AES-128 CBC linked-list DMA round-trip, full 64-byte SHA-256 digest verification,
;;;; ALG_RNG multi-block entropy output, keyslot sticky read-protect, and an operation with a slot whose KEYUSE is clear.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; UNVERIFIED live boot.

(in-package :sys.nx.ccplex)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +all+   #xFFFFFFFF)
(defconstant +car+   #x60006000)
(defconstant +flow+  #x60007000)
(defconstant +sb+    #x6000C000)
(defconstant +pmc+   #x7000E400)
(defconstant +se+    #x70012000)
(defconstant +tzram+ #x7C010000)

(defun w32 (pa v) (soc-write32 pa v +all+))
(defun r32 (pa) (soc-read32 pa))

(defun read-words (pa count)
  (loop for i below count collect (dev-dma-read32 (+ pa (* 4 i)))))

(defun write-words (pa words)
  (loop for w in words for i from 0 do (dev-dma-write32 (+ pa (* 4 i)) w)))

(defun se-ll (ll-pa buf-pa size)
  (dev-dma-write32 ll-pa 0)
  (dev-dma-write32 (+ ll-pa 4) buf-pa)
  (dev-dma-write32 (+ ll-pa 8) size))

;; Minimal AArch64 instruction encoders.
(defun a64-movz (rd imm16 hw)
  (logior #xD2800000 (ash hw 21) (ash (logand imm16 #xFFFF) 5) rd))
(defun a64-movk (rd imm16 hw)
  (logior #xF2800000 (ash hw 21) (ash (logand imm16 #xFFFF) 5) rd))
(defun a64-strw (rt rn off)
  (logior #xB9000000 (ash (ash off -2) 10) (ash rn 5) rt))
(defun a64-ldrw (rt rn off)
  (logior #xB9400000 (ash (ash off -2) 10) (ash rn 5) rt))

(defvar *emit-pc* 0)
(defvar *emit-n* 0)
(defvar *ccplex-powered* nil)

(defun emit-begin ()
  (setq *emit-pc* +tzram+ *emit-n* 0))

(defun emit (insn)
  (w32 *emit-pc* insn)
  (setq *emit-pc* (+ *emit-pc* 4) *emit-n* (+ *emit-n* 1)))

(defun emit-imm32 (rd val)
  (emit (a64-movz rd (logand val #xFFFF) 0))
  (let ((hi (logand (ash val -16) #xFFFF)))
    (when (/= hi 0) (emit (a64-movk rd hi 1)))))

(defun emit-se-write (off val)
  (emit-imm32 1 val)
  (emit (a64-strw 1 0 off)))

(defun emit-se-read (rd off)
  (emit (a64-ldrw rd 0 off)))

(defun emit-se-key-w (slot word val)
  (emit-se-write #x31C (logior (ash slot 4) word))
  (emit-se-write #x320 val))

(defun emit-se-key-r (rd slot word)
  (emit-se-write #x31C (logior (ash slot 4) word))
  (emit-se-read rd #x320))

(defun power-on-parts (parts)
  (dolist (p parts) (w32 (+ +pmc+ #x30) (logior #x100 p))))

(defun reset-for-a64 ()
  (soc-reset)
  (ccplex-reset)
  (setq *soc-cpu* 0 *soc-ns* 0 *ccplex-powered* nil))

(defun emit-run-a64 ()
  (emit #x14000000) ; b .
  (unless *ccplex-powered*
    (power-on-parts '(0 15 14))
    (w32 (+ +flow+ #x040) 1)
    (w32 (+ +sb+ #x230) +tzram+)
    (w32 (+ +sb+ #x234) 0)
    (w32 (+ +car+ #x454) (logior 1 (ash 1 16) (ash 1 29)))
    (setq *ccplex-powered* t))
  (dotimes (i (+ *emit-n* 2)) (ccplex-step)))

(defun test-se-multiblock-cbc ()
  (reset-for-a64)
  (let ((key '(#x23222120 #x27262524 #x2B2A2928 #x2F2E2D2C))
        (iv  '(#x00112233 #x44556677 #x8899AABB #xCCDDEEFF))
        (pt  (loop for i below 16 collect (logior #xA0000000 (* i #x010101)))))
    (write-words #x80100200 pt)
    (se-ll #x80100000 #x80100200 64)
    (se-ll #x80100100 #x80100300 64)
    (emit-begin)
    (emit-imm32 0 +se+)
    (loop for w in key for i from 0 do (emit-se-key-w 2 i w))
    (loop for w in iv  for i from 0 do (emit-se-key-w 2 (+ 8 i) w))
    (emit-se-write #x014 (ash 1 12)) ; ALG_AES 128-bit encrypt, dst=memory
    (emit-se-write #x304 (logior (ash 2 24) (ash 1 8) (ash 2 5) (ash 2 1))) ; slot=2, enc, CBC
    (emit-se-write #x318 3)          ; 4 blocks (64 bytes)
    (emit-se-write #x018 #x80100000)
    (emit-se-write #x024 #x80100100)
    (emit-se-write #x008 1)
    (emit-run-a64)
    (let ((ct (read-words #x80100300 16)))
      (check "SE 4-block AES-128 CBC encrypt matches known ciphertext"
             ct
             '(#xEFA4331B #x4EF5CA46 #x1F448D57 #x88F2F21D
               #xC7B4324B #x5F222766 #xE8107DC2 #xB83BE5C8
               #xF8B9EFB3 #xF0ED114B #x1F39956B #x049DA602
               #xAB291040 #x8DCD1E57 #xE4A982DE #x717BA087))
      ;; Decrypt back into #x80100400 using the same keyslot 2 + IV
      (ccplex-reset)
      (setq *soc-cpu* 0 *soc-ns* 0)
      (se-ll #x80100000 #x80100300 64)
      (se-ll #x80100100 #x80100400 64)
      (emit-begin)
      (emit-imm32 0 +se+)
      (emit-se-write #x014 (ash 1 8)) ; ALG_AES 128-bit decrypt, dst=memory
      (emit-se-write #x304 (logior (ash 2 24) (ash 3 5) (ash 3 1))) ; slot=2, dec, CBC
      (emit-se-write #x318 3)
      (emit-se-write #x018 #x80100000)
      (emit-se-write #x024 #x80100100)
      (emit-se-write #x008 1)
      (emit-run-a64)
      (check "SE 4-block AES-128 CBC decrypt round-trip matches plaintext"
             (read-words #x80100400 16) pt))))

(defun test-se-sha256-64byte ()
  (reset-for-a64)
  ;; Full 64-byte (512-bit) ramp buffer: bytes 0x00, 0x01, ..., 0x3F
  (let ((words (loop for i below 16
                     for b = (* i 4)
                     collect (logior b (ash (+ b 1) 8) (ash (+ b 2) 16) (ash (+ b 3) 24)))))
    (write-words #x80100600 words)
    (se-ll #x80100500 #x80100600 64)
    (emit-begin)
    (emit-imm32 0 +se+)
    ;; CONFIG: SHA-256 (enc_mode=5, enc_alg=3, dst=HASH_REG=1)
    (emit-se-write #x014 (logior (ash 5 24) (ash 3 12) (ash 1 2)))
    (emit-se-write #x200 1)           ; HASH_TASK_CONFIG: HASH_INIT=1
    (emit-se-write #x204 512)         ; MSG_LENGTH = 512 bits
    (emit-se-write #x208 0)
    (emit-se-write #x20C 0)
    (emit-se-write #x210 0)
    (emit-se-write #x214 512)         ; MSG_LEFT = 512 bits
    (emit-se-write #x218 0)
    (emit-se-write #x21C 0)
    (emit-se-write #x220 0)
    (emit-se-write #x018 #x80100500)
    (emit-se-write #x008 1)
    (emit-run-a64)
    (check "SE SHA-256 over 64-byte ramp matches FIPS 180-4 digest"
           (loop for i below 8 collect (r32 (+ +se+ #x030 (* 4 i))))
           '(#xFDEAB9AC #xF3710362 #xBD2658CD #xC9A29E8F
             #x9C757FCF #x9811603A #x8C447CD1 #xD9151108))))

(defun test-se-rng-and-keyslot-access ()
  (reset-for-a64)
  (se-ll #x80100100 #x80100700 32)
  (emit-begin)
  (emit-imm32 0 +se+)
  ;; ALG_RNG (enc_alg=2, dst=memory), 2 blocks (32 bytes)
  (emit-se-write #x014 (ash 2 12))
  (emit-se-write #x018 0)
  (emit-se-write #x024 #x80100100)
  (emit-se-write #x318 1)
  (emit-se-write #x008 1)
  ;; Keyslot 2 read-protect sticky lock (#x28C)
  (emit-se-key-w 2 0 #x11223344)
  (emit-se-key-r 2 2 0)               ; x2 = #x11223344 before lock
  (emit-se-write #x28C #x7C)          ; clear KEYREAD (0) & KEYUPDATE (1)
  (emit-se-key-r 3 2 0)               ; x3 = 0 after lock
  (emit-se-key-w 2 0 #x99887766)      ; ignored while KEYUPDATE cleared
  (emit-se-write #x28C #x7F)          ; sticky: cannot re-enable
  (emit-se-key-r 4 2 0)               ; x4 = 0 still locked
  ;; Keyslot 3 with KEYUSE clear (#x290): EL3 goes on using it ([AMS] secmon_setup.cpp, ExpectedSeStickyBits)
  (emit-se-write #x010 #x1001A)        ; W1C INT_STATUS
  (emit-se-write #x804 #x4)           ; W1C ERR_STATUS
  (emit-se-write #x290 #x3F)          ; clear KEYUSE (bit 6)
  (emit-se-write #x014 (ash 1 12))    ; ALG_AES 128-bit encrypt
  (emit-se-write #x304 (logior (ash 3 24) (ash 1 8))) ; slot=3, enc, ECB
  (emit-se-write #x318 0)
  (emit-se-write #x008 1)
  (emit-se-read 5 #x010)              ; x5 = INT_STATUS (bit 16 ERR_STAT clear)
  (emit-se-read 6 #x804)              ; x6 = ERR_STATUS (bit 2 clear)
  (emit-run-a64)
  (let ((b0 (read-words #x80100700 4))
        (b1 (read-words #x80100710 4))
        (c0 (aref *ccplex* 0)))
    (check "SE ALG_RNG emits 2 distinct advancing counter blocks"
           (list (not (equal b0 b1)) (nth 3 b0) (nth 3 b1))
           '(t #x2E2B34CA #x5A45E7A4))
    (check "SE keyslot 2 sticky lock blocks read and overwrite"
           (list (aref (a64-x c0) 2) (aref (a64-x c0) 3) (aref (a64-x c0) 4))
           '(#x11223344 0 0))
    (check "SE keyslot 3 with KEYUSE clear still serves EL3"
           (list (ldb (byte 1 16) (aref (a64-x c0) 5))
                 (ldb (byte 1 2) (aref (a64-x c0) 6)))
           '(0 0)))
  (check "no unmapped SoC accesses" *soc-unmapped* 0))

(test-se-multiblock-cbc)
(test-se-sha256-64byte)
(test-se-rng-and-keyslot-access)
(format t "nx_ccplex_se_keyslot_sha_rng: all passed~%")
