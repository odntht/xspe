;;;; se.lisp - Tegra's security engine (SE): AES with key slots (ECB, CBC, OFB, CTR), SHA-1/-224/-256/-384/-512, its random numbers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As [HEKATE] bdk/sec/se.c and se_t210.h drive it (the T210 TRM "Security
;;;; Engine", not read here: *unverified* beyond that use). An operation
;;;; is configured, then started by OPERATION (008h) = 1; it reads its input
;;;; through the IN linked list (018h) and writes through the OUT one (024h):
;;;; a list is a count less one, then that many (address, size) pairs. It
;;;; ends in the access that starts it, with OP_DONE (4), IN_DONE (1) and
;;;; OUT_DONE (3) in INT_STATUS (010h, write one to clear), STATUS (800h)
;;;; idle and ERR_STATUS (804h) 0; one that is refused also sets ERR_STAT
;;;; (16) and ERR_STATUS's DST (2).
;;;;
;;;; CONFIG (014h): the destination (4:2: memory, the hash registers, a
;;;; key slot, the SRK, the RSA registers), the decrypt algorithm (11:8:
;;;; AES), the encrypt one (15:12: AES, RNG, SHA), their modes (23:16 and
;;;; 31:24: a key of 128, 192 or 256 bits; SHA-1, -224, -256, -384, -512).
;;;;
;;;; AES. Sixteen key slots of sixteen words: the key (0-7), the original
;;;; IV (8-11), the updated IV (12-15), written and read through
;;;; KEYTABLE_ADDR (31Ch: the slot 7:4, the word 3:0) and KEYTABLE_DATA
;;;; (320h). KEYTABLE_ACCESS (284h + 4 * slot) gives a slot's rights, 1
;;;; allowed: KEYREAD (0: else the key reads 0), KEYUPDATE (1: else a write
;;;; to the key is dropped), OIVREAD (2), OIVUPDATE (3), UIVREAD (4),
;;;; UIVUPDATE (5) the same for the IVs, KEYUSE (6) ([HEKATE] se_t210.h
;;;; SE_KEY_TBL_DIS_*, written as ~flags). KEYUSE clear does not stop the
;;;; secure world (TSE-AES, TSE-RSA); a non-secure operation is refused by name.
;;;;
;;;; The security registers are sticky: a write can clear their bits, not
;;;; set them, until the next reset ([AMS] libexosphere se_suspend.cpp
;;;; "sticky bits", the values the secure monitor checks; the reset values
;;;; are all rights given, *unverified*): SE_SECURITY (000h) HARD_SETTING
;;;; (0) and PERKEY_SETTING (2), reset 1 (ENG_DIS (1) and SOFT_SETTING (16)
;;;; written freely, reset 0 and 1); TZRAM_SECURITY (004h) bit 0;
;;;; CRYPTO_SECURITY_PERKEY (280h) a bit per slot; KEYTABLE_ACCESS 7 bits;
;;;; RSA_SECURITY_PERKEY (40Ch) 2 bits; RSA_KEYTABLE_ACCESS (410h, 414h) 3
;;;; bits. Who may access them (the secure world only, by PERKEY_SETTING) is
;;;; not modelled. CRYPTO_CONFIG (304h) gives the datapath of
;;;; each 16-byte block: the key slot (27:24), the core (8: encrypt), the
;;;; input (4:3: memory, the random source, the last AES output, the
;;;; counter at 308h-314h), XOR (2:1: bypass, before the core, after it)
;;;; with the chaining value (6:5: the memory block, the last AES output,
;;;; the last memory block), the first chaining value the original or the
;;;; updated IV (7), the counter's increment (18:11). LAST_BLOCK (318h) is
;;;; the blocks less one. ECB, CBC encrypt and decrypt, OFB and CTR are
;;;; settings of this datapath; after an operation the updated IV holds
;;;; the last chaining value and the counter its next value (big-endian
;;;; over its 16 bytes, *unverified*). The key-slot destination (KEYTABLE_DST,
;;;; 330h: the slot 11:8, the quad 1:0) writes the output block into a slot.
;;;; The SRK destination (3) writes it into the secure reference key, which
;;;; no register reads back ([AMS] libexosphere se: the secure monitor makes
;;;; it with RNG at its start; only the context save, refused, uses it).
;;;;
;;;; SHA-1/-224/-256/-384/-512. The message is the IN list's bytes; MSG_LENGTH
;;;; (204h-210h) is the whole message's bits, MSG_LEFT (214h-220h) the bits
;;;; still to hash counting this part. SHA_CONFIG (200h) bit 0 starts a new
;;;; hash; else it goes on. A part whose MSG_LEFT does not exceed its own
;;;; bits is the last: it is padded with MSG_LENGTH. HASH_RESULT (030h-04Ch,
;;;; or 030h-06Ch for SHA-384/-512, UNVERIFIED) holds H0..Hn.
;;;;
;;;; The random source (ALG_RNG, or the RANDOM input): the model's, not the
;;;; SE's DRBG: a 128-bit counter from 0, encrypted with AES-128 under the
;;;; zero key, a block each time (the same numbers on every run).
;;;;
;;;; Its interrupt (DEV-IRQ): INT_STATUS (010h) and INT_ENABLE (00Ch) share
;;;; a bit.
;;;;
;;;; Refused, said once: unsupported AES key sizes (>2), SHA modes other than
;;;; SHA-1/-224/-256/-384/-512, RSA, and the context save.

(in-package :dev.soc.tegra)

(defstruct (tegra-se (:include dev) (:conc-name tse-))
  (keys (make-array (* 16 16) :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (hash (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (hash64 (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (chain (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16)))          ; the chaining value
  (rng 0 :type (unsigned-byte 64))                       ; the random source's counter
  (srk (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))          ; the secure reference key
  (sha1-w (make-array 80 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (80)))         ; SHA-1 message schedule scratch
  (sha512-w (make-array 80 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (80)))         ; SHA-384/-512 message schedule scratch
  (sha-tail (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (128)))         ; partial-block buffer (UNVERIFIED)
  (sha-tail-n 0 :type (unsigned-byte 32))
  (rsa-keys (make-array (* 2 2 64) :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))        ; 2 slots x 2 tables (0=EXP, 1=MOD) x 64 limbs
  (rsa-base (make-array 66 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (66)))
  (rsa-acc (make-array 66 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (66)))
  (rsa-mod (make-array 66 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (66)))
  (rsa-mul (make-array 66 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (66)))
  (rsa-r2 (make-array 66 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (66)))
  (rsa-buf 0 :type (unsigned-byte 32))                   ; 256-byte scratch from TSE-ATTACH
  (stage 0 :type (unsigned-byte 32)))                    ; flat scratch, 128 bytes, from TSE-ATTACH:
                                                         ; 0 a memory block (64/128 for SHA), 32 the output,
                                                         ; 64 the core's block, 96 a key

(defmacro tse-r (s off) `(dev-reg ,s ,off))

(defun tse-attach (s)
  "after the device's reset: its scratch, and the security registers at their reset values"
  (declare (type tegra-se s))
  (when (= (tse-stage s) 0) (setf (tse-stage s) (stage-alloc 128)))
  (when (= (tse-rsa-buf s) 0) (setf (tse-rsa-buf s) (stage-alloc 256)))
  (setf (tse-r s #x000) #x10005 (tse-r s #x004) 1 (tse-r s #x280) #xFFFF (tse-r s #x40C) 3
        (tse-r s #x410) 7 (tse-r s #x414) 7)
  (dotimes (k 256) (setf (aref (tse-keys s) k) 0))
  (dotimes (k 16) (setf (tse-r s (+ #x284 (* 4 k))) #x7F))
  nil)

(defun tse-reset (s)
  "reset the SE registers, key table, SHA state, chaining IV, RNG counter, and SRK"
  (declare (type tegra-se s))
  (dev-reset s)
  (dotimes (i 256) (setf (aref (tse-keys s) i) 0 (aref (tse-rsa-keys s) i) 0))
  (dotimes (i 8) (setf (aref (tse-hash s) i) 0 (aref (tse-hash64 s) i) 0))
  (dotimes (i 16) (setf (aref (tse-chain s) i) 0))
  (dotimes (i 4) (setf (aref (tse-srk s) i) 0))
  (setf (tse-rng s) 0 (tse-sha-tail-n s) 0)
  (tse-attach s))

(defun tse-sticky (s off v mask bits)
  "a sticky register's write: of BITS, only those already 1 that the write keeps 1"
  (declare (type tegra-se s) (type u32 off v mask bits))
  (setf (tse-r s off) (logand (tse-r s off) (dev-merge (tse-r s off) v mask) bits))
  nil)

(defmacro tse-right (s slot bit)
  `(logbitp ,bit (tse-r ,s (+ #x284 (* 4 ,slot)))))

;; the right a key-table word needs: the key 0-7, the original IV 8-11, the updated IV 12-15
(defmacro tse-word-right (w write)
  `(cond ((< ,w 8) ,(if write 1 0)) ((< ,w 12) ,(if write 3 2)) (t ,(if write 5 4))))

(defun tse-blk (s) (declare (type tegra-se s)) (+ (tse-stage s) 64))   ; one AES block
(defun tse-key (s) (declare (type tegra-se s)) (+ (tse-stage s) 96))   ; a key, 32 bytes

;;; ---- the linked lists ------------------------------------------------------------------------
;;; The lists and the bytes they name are bus addresses: the machine
;;; translates them (the T210's SMMU, src/sys/nx/soc). TSE-IOVA is declared
;;; notinline so a machine defines it again: here an address is physical.

(declaim (notinline tse-iova))

(defun tse-iova (s a)
  "the physical address of the SE's bus address A"
  (declare (type tegra-se s) (type u64 a) (ignore s))
  a)

(defun tse-ll-bytes (s ll)
  "the bytes the list at LL covers"
  (declare (type tegra-se s) (type u32 ll))
  (let ((n 0))
    (dotimes (i (+ (dev-dma-read32 (tse-iova s ll)) 1))
      (setq n (+ n (ldb (byte 24 0) (dev-dma-read32 (tse-iova s (+ ll 8 (* 8 i))))))))
    n))

(defun tse-ll-copy (s ll k ea n out)
  "N bytes between byte K of the list at LL and flat EA: OUT 0 from the list to EA, 1 from EA to the list.
   The list is walked once, a page translated once"
  (declare (type tegra-se s) (type u32 ll ea n out) (type u64 k))
  (let ((i 0) (done 0) (vp #xFFFFFFFFFFFFFFFF) (pp 0) (entries (+ (dev-dma-read32 (tse-iova s ll)) 1)))
    (declare (type u64 vp pp) (type u32 i done))
    (loop while (and (< done n) (< i entries)) do
      (let ((a (dev-dma-read32 (tse-iova s (+ ll 4 (* 8 i)))))
            (sz (ldb (byte 24 0) (dev-dma-read32 (tse-iova s (+ ll 8 (* 8 i)))))))
        (if (>= k sz)
            (setq k (- k sz))
            (progn
              (loop while (and (< done n) (< k sz)) do
                (let ((va (+ a k)))
                  (when (/= (ash va -12) vp)
                    (setq vp (ash va -12) pp (ash (tse-iova s (ash vp 12)) -12)))
                  (let ((pa (logior (ash pp 12) (logand va #xFFF))))
                    (if (= out 0)
                        (mem-write 8 (+ ea done) (dev-dma-read8 pa))
                        (dev-dma-write8 pa (mem-read 8 (+ ea done))))))
                (setq k (+ k 1) done (+ done 1)))
              (setq k 0)))
        (setq i (+ i 1))))
    ;; past the list's end: the bytes read as zeros, writes dropped
    (when (= out 0) (loop while (< done n) do (mem-write 8 (+ ea done) 0) (setq done (+ done 1)))))
  nil)

(defun tse-in (s k ea n)
  "N input bytes from byte K of the IN list to flat EA"
  (declare (type tegra-se s) (type u64 k) (type u32 ea n))
  (tse-ll-copy s (tse-r s #x18) k ea n 0))

(defun tse-out (s k ea n)
  "N output bytes from flat EA to byte K of the OUT list"
  (declare (type tegra-se s) (type u64 k) (type u32 ea n))
  (tse-ll-copy s (tse-r s #x24) k ea n 1))

;;; ---- key slots -------------------------------------------------------------------------------

(defun tse-slot-word (s slot w)
  (declare (type tegra-se s) (type u32 slot w))
  (aref (tse-keys s) (+ (* 16 slot) w)))

(defun tse-load-key (s slot bits)
  "the key of SLOT into lib's AES context"
  (declare (type tegra-se s) (type u32 slot bits))
  (dotimes (i (floor bits 8))
    (mem-write 8 (+ (tse-key s) i) (ldb (byte 8 (* 8 (mod i 4))) (tse-slot-word s slot (floor i 4)))))
  (aes-set-key (tse-key s) bits))

(defun tse-aes-block (ea enc)
  "the AES block at flat EA, encrypted (ENC 1) or decrypted, in place"
  (declare (type u32 ea enc))
  (if (= enc 1) (aes-ecb-encrypt ea 16) (aes-ecb-decrypt ea 16)))

;;; ---- operations ------------------------------------------------------------------------------

(defun tse-fail (s)
  (declare (type tegra-se s))
  (setf (tse-r s #x10) (logior (tse-r s #x10) #x10010) (tse-r s #x804) (logior (tse-r s #x804) 4)
        (tse-r s #x800) 0)
  nil)

(defun tse-done (s)
  (declare (type tegra-se s))
  (setf (tse-r s #x10) (logior (tse-r s #x10) #x1A) (tse-r s #x800) 0)
  nil)

(defun tse-ctr-next (s)
  "the counter at 308h-314h stepped by the increment, big-endian over its bytes"
  (declare (type tegra-se s))
  (let ((carry (ldb (byte 8 11) (tse-r s #x304))))
    (loop for i from 15 downto 0 do
      (let* ((off (+ #x308 (* 4 (floor i 4)))) (sh (* 8 (mod i 4)))
             (b (+ (ldb (byte 8 sh) (tse-r s off)) carry)))
        (setf (tse-r s off) (dpb (ldb (byte 8 0) b) (byte 8 sh) (tse-r s off)))
        (setq carry (ash b -8)))))
  nil)

(defun tse-random-block (s ea)
  "the model's random source's next block to flat EA"
  (declare (type tegra-se s) (type u32 ea))
  (dotimes (i 32) (mem-write 8 (+ (tse-key s) i) 0))
  (aes-set-key (tse-key s) 128)
  (dotimes (i 16) (mem-write 8 (+ ea i) (if (< i 8) 0 (ldb (byte 8 (* 8 (- 15 i))) (tse-rng s)))))
  (setf (tse-rng s) (wrap 64 (+ (tse-rng s) 1)))
  (aes-ecb-encrypt ea 16))

(defun tse-key-ns-p (s slot)
  "true if AES keyslot SLOT is accessible to non-secure software (SE_CRYPTO_SECURITY_PERKEY bit SLOT = 1)"
  (declare (type tegra-se s) (type u32 slot))
  (logbitp slot (tse-r s #x280)))

(defun tse-rsa-ns-p (s slot)
  "true if RSA keyslot SLOT is accessible to non-secure software (SE_RSA_SECURITY_PERKEY bit SLOT = 1)"
  (declare (type tegra-se s) (type u32 slot))
  (logbitp (logand slot 1) (tse-r s #x40C)))

(defun tse-put32 (ea off val)
  "write little-endian u32 VAL at flat EA + OFF"
  (declare (type u32 ea off val))
  (mem-write 8 (+ ea off) (ldb (byte 8 0) val))
  (mem-write 8 (+ ea off 1) (ldb (byte 8 8) val))
  (mem-write 8 (+ ea off 2) (ldb (byte 8 16) val))
  (mem-write 8 (+ ea off 3) (ldb (byte 8 24) val))
  nil)

(defun tse-load-srk (s)
  "load the 128-bit secure reference key (tse-srk) into lib's AES context"
  (declare (type tegra-se s))
  (dotimes (i 16)
    (mem-write 8 (+ (tse-key s) i) (ldb (byte 8 (* 8 (mod i 4))) (aref (tse-srk s) (floor i 4)))))
  (aes-set-key (tse-key s) 128))

(defun tse-srk-cbc-block (s blk out-off)
  "AES-128-CBC encrypt the 16-byte block at flat BLK using current chain IV, store to OUT_LL at OUT-OFF"
  (declare (type tegra-se s) (type u32 blk out-off))
  (dotimes (i 16)
    (mem-write 8 (+ blk i) (logxor (mem-read 8 (+ blk i)) (aref (tse-chain s) i))))
  (aes-ecb-encrypt blk 16)
  (dotimes (i 16)
    (setf (aref (tse-chain s) i) (mem-read 8 (+ blk i))))
  (tse-out s out-off blk 16))

(defun tse-aes (s rng &optional (ns 0))
  "the AES datapath over LAST_BLOCK + 1 blocks (RNG 1: the encrypt algorithm is the random source)"
  (declare (type tegra-se s) (type u32 rng ns))
  (let* ((cfg (tse-r s #x14)) (cc (tse-r s #x304)) (enc (ldb (byte 1 8) cc))
         (hash-en (and (= rng 0) (logbitp 0 cc)))
         (mode (if (= enc 1) (ldb (byte 8 24) cfg) (ldb (byte 8 16) cfg)))
         (bits (cond ((= mode 0) 128) ((= mode 1) 192) ((= mode 2) 256) (t 0)))
         (input (ldb (byte 2 3) cc)) (xor (ldb (byte 2 1) cc)) (vct (ldb (byte 2 5) cc))
         (slot (ldb (byte 4 24) cc)) (dst (ldb (byte 3 2) cfg))
         (blocks (+ (ldb (byte 20 0) (tse-r s #x318)) 1))
         (blk (tse-blk s)) (mem (tse-stage s)) (out (+ (tse-stage s) 32)))
    (cond ((and (= bits 0) (= rng 0))
           (dev-refuse s 0 "tegra se: unsupported AES key size " (udec mode)) (tse-fail s))
          ((and hash-en (= enc 0))
           (dev-refuse s 7 "tegra se: AES HASH_ENABLE without encrypt is not described (UNVERIFIED)")
           (tse-fail s))
          ((> dst 3) (dev-refuse s 1 "tegra se: the RSA destinations are not described") (tse-fail s))
          ((and (/= ns 0) (= rng 0) (not (tse-key-ns-p s slot)))
           (tse-fail s))
          ((and (/= ns 0) (= dst 3))
           (tse-fail s))
          ((and (/= ns 0) (= dst 2) (not (tse-key-ns-p s (ldb (byte 4 8) (tse-r s #x330)))))
           (tse-fail s))
          ;; KEYUSE clear does not stop the secure world: the secure monitor clears it on its key-encryption slots
          ;; and goes on decrypting with them ([AMS] secmon_boot_setup.cpp, InitializeKeys; se_common.hpp, AllLockKek).
          ;; What it stops is not known: refused for the non-secure world alone
          ((and (/= ns 0) (= rng 0) (not (tse-right s slot 6)))
           (dev-refuse s 6 "tegra se: a non-secure AES operation with keyslot " (udec slot) ", its KEYUSE clear: what the SE does is not known")
           (tse-fail s))
          (t
           (when (= rng 0) (tse-load-key s slot bits))
           ;; the first chaining value: the original or the updated IV
           (dotimes (i 16)
             (setf (aref (tse-chain s) i)
                   (ldb (byte 8 (* 8 (mod i 4))) (tse-slot-word s slot (+ (if (logbitp 7 cc) 12 8) (floor i 4))))))
           (dotimes (b blocks)
             ;; the memory block: the IN list's, zeros when there is no list
             (if (/= (tse-r s #x18) 0) (tse-in s (* 16 b) mem 16) (dotimes (i 16) (mem-write 8 (+ mem i) 0)))
             ;; the core's input
             (cond ((or (= rng 1) (= input 1)) (tse-random-block s blk) (when (= rng 0) (tse-load-key s slot bits)))
                   ((= input 2) (dotimes (i 16) (mem-write 8 (+ blk i) (aref (tse-chain s) i))))
                   ((= input 3) (dotimes (i 16) (mem-write 8 (+ blk i) (ldb (byte 8 (* 8 (mod i 4))) (tse-r s (+ #x308 (* 4 (floor i 4))))))))
                   (t (dotimes (i 16) (mem-write 8 (+ blk i) (mem-read 8 (+ mem i))))))
             (when (= xor 2)                                     ; before the core
               (dotimes (i 16) (mem-write 8 (+ blk i) (logxor (mem-read 8 (+ blk i)) (aref (tse-chain s) i)))))
             (when (= rng 0) (tse-aes-block blk enc))
             (dotimes (i 16) (mem-write 8 (+ out i) (mem-read 8 (+ blk i))))
             (when (= xor 3)                                     ; after the core: the memory block
               (dotimes (i 16)                                   ; for OFB and CTR, else the chaining value
                 (mem-write 8 (+ out i)
                            (logxor (mem-read 8 (+ out i))
                                    (if (or (= input 2) (= input 3)) (mem-read 8 (+ mem i)) (aref (tse-chain s) i))))))
             ;; the next chaining value
             (dotimes (i 16)
               (setf (aref (tse-chain s) i)
                     (cond ((= input 2) (mem-read 8 (+ blk i)))     ; OFB: the core's output
                           ((= vct 2) (mem-read 8 (+ blk i)))       ; the last AES output
                           ((= vct 3) (mem-read 8 (+ mem i)))       ; the last memory block
                           (t (mem-read 8 (+ mem i))))))
             (when (= input 3) (tse-ctr-next s))
             (when (or (not hash-en) (= b (- blocks 1)))
               (let ((out-off (if hash-en 0 (* 16 b))))
                 (cond ((= dst 0) (tse-out s out-off out 16))
                       ((= dst 1)
                        ;; HASH_REG destination (CMAC / hash output; UNVERIFIED)
                        (dotimes (w 4)
                          (setf (tse-r s (+ #x30 (* 4 w)))
                                (logior (mem-read 8 (+ out (* 4 w))) (ash (mem-read 8 (+ out (* 4 w) 1)) 8)
                                        (ash (mem-read 8 (+ out (* 4 w) 2)) 16) (ash (mem-read 8 (+ out (* 4 w) 3)) 24)))))
                       ((= dst 3)
                        (dotimes (w 4)
                          (setf (aref (tse-srk s) w)
                                (logior (mem-read 8 (+ out (* 4 w))) (ash (mem-read 8 (+ out (* 4 w) 1)) 8)
                                        (ash (mem-read 8 (+ out (* 4 w) 2)) 16) (ash (mem-read 8 (+ out (* 4 w) 3)) 24)))))
                       ((= dst 2)
                        (let* ((kd (tse-r s #x330)) (ks (ldb (byte 4 8) kd)) (q (ldb (byte 2 0) kd)) (word (* 4 q)))
                          (when (tse-right s ks (tse-word-right word t))
                            (dotimes (w 4)
                              (setf (aref (tse-keys s) (+ (* 16 ks) word w))
                                    (logior (mem-read 8 (+ out (* 4 w))) (ash (mem-read 8 (+ out (* 4 w) 1)) 8)
                                            (ash (mem-read 8 (+ out (* 4 w) 2)) 16) (ash (mem-read 8 (+ out (* 4 w) 3)) 24)))))))))))
           ;; the updated IV: the last chaining value
           (when (= rng 0)
             (dotimes (w 4)
               (setf (aref (tse-keys s) (+ (* 16 slot) 12 w))
                     (logior (aref (tse-chain s) (* 4 w)) (ash (aref (tse-chain s) (+ (* 4 w) 1)) 8)
                             (ash (aref (tse-chain s) (+ (* 4 w) 2)) 16) (ash (aref (tse-chain s) (+ (* 4 w) 3)) 24)))))
           (tse-done s))))
  nil)

(defun sha224-init (h)
  "initialize H with the FIPS 180-4 5.3.2 SHA-224 initial hash values (UNVERIFIED on Tegra hardware)"
  (declare (type (simple-array (unsigned-byte 32) (8)) h))
  (setf (aref h 0) #xC1059ED8 (aref h 1) #x367CD507 (aref h 2) #x3070DD17 (aref h 3) #xF70E5939
        (aref h 4) #xFFC00B31 (aref h 5) #x68581511 (aref h 6) #x64F98FA7 (aref h 7) #xBEFA4FA4)
  nil)

(defun tse-sha1-init (h)
  "initialize H[0..4] with the FIPS 180-4 5.3.1 SHA-1 initial hash values (UNVERIFIED on Tegra hardware)"
  (declare (type (simple-array (unsigned-byte 32) (8)) h))
  (setf (aref h 0) #x67452301 (aref h 1) #xEFCDAB89 (aref h 2) #x98BADCFE (aref h 3) #x10325476
        (aref h 4) #xC3D2E1F0 (aref h 5) 0 (aref h 6) 0 (aref h 7) 0)
  nil)

(defmacro tse-sha1-rotl (x k) `(wrap 32 (logior (ash ,x ,k) (ash ,x (- ,k 32)))))

(defun tse-sha1-block (s h ea)
  "compress the 64-byte block at flat EA into SHA-1 state H[0..4] (FIPS 180-4, UNVERIFIED on Tegra)"
  (declare (type tegra-se s) (type (simple-array (unsigned-byte 32) (8)) h) (type u32 ea))
  (let ((w (tse-sha1-w s)))
    (dotimes (i 16)
      (setf (aref w i) (logior (ash (mem-read 8 (+ ea (* 4 i))) 24) (ash (mem-read 8 (+ ea (* 4 i) 1)) 16)
                               (ash (mem-read 8 (+ ea (* 4 i) 2)) 8) (mem-read 8 (+ ea (* 4 i) 3)))))
    (loop for i from 16 below 80 do
      (setf (aref w i) (tse-sha1-rotl (logxor (aref w (- i 3)) (aref w (- i 8))
                                          (aref w (- i 14)) (aref w (- i 16)))
                                  1)))
    (let ((a (aref h 0)) (b (aref h 1)) (c (aref h 2)) (d (aref h 3)) (e (aref h 4)))
      (declare (type u32 a b c d e))
      (dotimes (i 80)
        (let ((f 0) (k 0))
          (declare (type u32 f k))
          (cond ((< i 20) (setq f (logior (logand b c) (logand (logxor b #xFFFFFFFF) d)) k #x5A827999))
                ((< i 40) (setq f (logxor b c d) k #x6ED9EBA1))
                ((< i 60) (setq f (logior (logand b c) (logand b d) (logand c d)) k #x8F1BBCDC))
                (t (setq f (logxor b c d) k #xCA62C1D6)))
          (let ((tmp (wrap 32 (+ (tse-sha1-rotl a 5) f e k (aref w i)))))
            (setq e d d c c (tse-sha1-rotl b 30) b a a tmp))))
      (setf (aref h 0) (wrap 32 (+ (aref h 0) a)) (aref h 1) (wrap 32 (+ (aref h 1) b))
            (aref h 2) (wrap 32 (+ (aref h 2) c)) (aref h 3) (wrap 32 (+ (aref h 3) d))
            (aref h 4) (wrap 32 (+ (aref h 4) e)))))
  nil)

(declaim (type (simple-array (unsigned-byte 64) (80)) *sha512-k*)
         (type (simple-array (unsigned-byte 64) (8)) *sha384-h0* *sha512-h0*))
(defparameter *sha512-h0*
  (make-array 8 :element-type '(unsigned-byte 64)
              :initial-contents '(#x6A09E667F3BCC908 #xBB67AE8584CAA73B #x3C6EF372FE94F82B #xA54FF53A5F1D36F1
                                  #x510E527FADE682D1 #x9B05688C2B3E6C1F #x1F83D9ABFB41BD6B #x5BE0CD19137E2179)))
(defparameter *sha384-h0*
  (make-array 8 :element-type '(unsigned-byte 64)
              :initial-contents '(#xCBBB9D5DC1059ED8 #x629A292A367CD507 #x9159015A3070DD17 #x152FECD8F70E5939
                                  #x67332667FFC00B31 #x8EB44A8768581511 #xDB0C2E0D64F98FA7 #x47B5481DBEFA4FA4)))
(defparameter *sha512-k*
  (make-array 80 :element-type '(unsigned-byte 64)
              :initial-contents '(#x428A2F98D728AE22 #x7137449123EF65CD #xB5C0FBCFEC4D3B2F #xE9B5DBA58189DBBC
                                  #x3956C25BF348B538 #x59F111F1B605D019 #x923F82A4AF194F9B #xAB1C5ED5DA6D8118
                                  #xD807AA98A3030242 #x12835B0145706FBE #x243185BE4EE4B28C #x550C7DC3D5FFB4E2
                                  #x72BE5D74F27B896F #x80DEB1FE3B1696B1 #x9BDC06A725C71235 #xC19BF174CF692694
                                  #xE49B69C19EF14AD2 #xEFBE4786384F25E3 #x0FC19DC68B8CD5B5 #x240CA1CC77AC9C65
                                  #x2DE92C6F592B0275 #x4A7484AA6EA6E483 #x5CB0A9DCBD41FBD4 #x76F988DA831153B5
                                  #x983E5152EE66DFAB #xA831C66D2DB43210 #xB00327C898FB213F #xBF597FC7BEEF0EE4
                                  #xC6E00BF33DA88FC2 #xD5A79147930AA725 #x06CA6351E003826F #x142929670A0E6E70
                                  #x27B70A8546D22FFC #x2E1B21385C26C926 #x4D2C6DFC5AC42AED #x53380D139D95B3DF
                                  #x650A73548BAF63DE #x766A0ABB3C77B2A8 #x81C2C92E47EDAEE6 #x92722C851482353B
                                  #xA2BFE8A14CF10364 #xA81A664BBC423001 #xC24B8B70D0F89791 #xC76C51A30654BE30
                                  #xD192E819D6EF5218 #xD69906245565A910 #xF40E35855771202A #x106AA07032BBD1B8
                                  #x19A4C116B8D2D0C8 #x1E376C085141AB53 #x2748774CDF8EEB99 #x34B0BCB5E19B48A8
                                  #x391C0CB3C5C95A63 #x4ED8AA4AE3418ACB #x5B9CCA4F7763E373 #x682E6FF3D6B2B8A3
                                  #x748F82EE5DEFB2FC #x78A5636F43172F60 #x84C87814A1F0AB72 #x8CC702081A6439EC
                                  #x90BEFFFA23631E28 #xA4506CEBDE82BDE9 #xBEF9A3F7B2C67915 #xC67178F2E372532B
                                  #xCA273ECEEA26619C #xD186B8C721C0C207 #xEADA7DD6CDE0EB1E #xF57D4F7FEE6ED178
                                  #x06F067AA72176FBA #x0A637DC5A2C898A6 #x113F9804BEF90DAE #x1B710B35131C471B
                                  #x28DB77F523047D84 #x32CAAB7B40C72493 #x3C9EBE0A15C9BEBC #x431D67C49C100D4C
                                  #x4CC5D4BECB3E42B6 #x597F299CFC657E2A #x5FCB6FAB3AD6FAEC #x6C44198C4A475817)))

(defmacro sha512-rotr (x k) `(wrap 64 (logior (ash ,x (- ,k)) (ash ,x (- 64 ,k)))))

(defun sha512-init (h mode)
  "initialize 64-bit SHA state H for MODE 6 (SHA-384) or 7 (SHA-512) (FIPS 180-4 5.3.4-5.3.5, UNVERIFIED on Tegra)"
  (declare (type (simple-array (unsigned-byte 64) (8)) h) (type u32 mode))
  (let ((init (if (= mode 6) *sha384-h0* *sha512-h0*)))
    (dotimes (i 8) (setf (aref h i) (aref init i))))
  nil)

(defun sha512-block (s h ea)
  "compress the 128-byte block at flat EA into 64-bit state H[0..7] (FIPS 180-4 6.4, UNVERIFIED on Tegra)"
  (declare (type tegra-se s) (type (simple-array (unsigned-byte 64) (8)) h) (type u32 ea))
  (let ((w (tse-sha512-w s)))
    (dotimes (i 16)
      (let ((v 0))
        (declare (type u64 v))
        (dotimes (b 8)
          (setq v (logior (ash v 8) (mem-read 8 (+ ea (* 8 i) b)))))
        (setf (aref w i) v)))
    (loop for i from 16 below 80 do
      (let* ((x (aref w (- i 15))) (y (aref w (- i 2)))
             (s0 (logxor (sha512-rotr x 1) (sha512-rotr x 8) (ash x -7)))
             (s1 (logxor (sha512-rotr y 19) (sha512-rotr y 61) (ash y -6))))
        (setf (aref w i) (wrap 64 (+ (aref w (- i 16)) s0 (aref w (- i 7)) s1)))))
    (let ((a (aref h 0)) (b (aref h 1)) (c (aref h 2)) (d (aref h 3))
          (e (aref h 4)) (f (aref h 5)) (g (aref h 6)) (hh (aref h 7)))
      (declare (type u64 a b c d e f g hh))
      (dotimes (i 80)
        (let* ((s1 (logxor (sha512-rotr e 14) (sha512-rotr e 18) (sha512-rotr e 41)))
               (ch (logxor (logand e f) (logand (logxor e #xFFFFFFFFFFFFFFFF) g)))
               (t1 (wrap 64 (+ hh s1 ch (aref *sha512-k* i) (aref w i))))
               (s0 (logxor (sha512-rotr a 28) (sha512-rotr a 34) (sha512-rotr a 39)))
               (maj (logxor (logand a b) (logand a c) (logand b c)))
               (t2 (wrap 64 (+ s0 maj))))
          (setq hh g g f f e e (wrap 64 (+ d t1)) d c c b b a a (wrap 64 (+ t1 t2)))))
      (setf (aref h 0) (wrap 64 (+ (aref h 0) a)) (aref h 1) (wrap 64 (+ (aref h 1) b))
            (aref h 2) (wrap 64 (+ (aref h 2) c)) (aref h 3) (wrap 64 (+ (aref h 3) d))
            (aref h 4) (wrap 64 (+ (aref h 4) e)) (aref h 5) (wrap 64 (+ (aref h 5) f))
            (aref h 6) (wrap 64 (+ (aref h 6) g)) (aref h 7) (wrap 64 (+ (aref h 7) hh)))))
  nil)

(defun tse-sha64 (s mode)
  "SHA-384 (mode 6) or SHA-512 (mode 7) over the IN list's bytes (UNVERIFIED on Tegra silicon)"
  (declare (type tegra-se s) (type u32 mode))
  (let* ((ll (tse-r s #x18)) (n (if (= ll 0) 0 (tse-ll-bytes s ll)))
         (tot-lo (logior (tse-r s #x204) (ash (tse-r s #x208) 32)))
         (tot-hi (logior (tse-r s #x20C) (ash (tse-r s #x210) 32)))
         (left-lo (logior (tse-r s #x214) (ash (tse-r s #x218) 32)))
         (left-hi (logior (tse-r s #x21C) (ash (tse-r s #x220) 32)))
         (bits (* 8 n))
         (last (and (= left-hi 0) (<= left-lo bits)))
         (buf (tse-stage s)) (k 0) (h (tse-hash64 s)))
    (declare (type u64 tot-lo tot-hi left-lo left-hi bits) (type u32 n buf k))
    (when (logbitp 0 (tse-r s #x200))
      (sha512-init h mode)
      (setf (tse-sha-tail-n s) 0))
    (loop while (< k n) do
      (let ((take (min (- n k) (- 128 (tse-sha-tail-n s)))))
        (declare (type u32 take))
        (tse-in s k buf take)
        (dotimes (i take)
          (setf (aref (tse-sha-tail s) (+ (tse-sha-tail-n s) i)) (mem-read 8 (+ buf i))))
        (setq k (+ k take))
        (setf (tse-sha-tail-n s) (+ (tse-sha-tail-n s) take))
        (when (= (tse-sha-tail-n s) 128)
          (dotimes (i 128) (mem-write 8 (+ buf i) (aref (tse-sha-tail s) i)))
          (sha512-block s h buf)
          (setf (tse-sha-tail-n s) 0))))
    (when last
      (let ((r (tse-sha-tail-n s)))
        (dotimes (i 128) (mem-write 8 (+ buf i) 0))
        (dotimes (i r) (mem-write 8 (+ buf i) (aref (tse-sha-tail s) i)))
        (mem-write 8 (+ buf r) #x80)
        (when (> r 111) (sha512-block s h buf) (dotimes (i 128) (mem-write 8 (+ buf i) 0)))
        (dotimes (i 8) (mem-write 8 (+ buf 112 i) (ldb (byte 8 (* 8 (- 7 i))) tot-hi)))
        (dotimes (i 8) (mem-write 8 (+ buf 120 i) (ldb (byte 8 (* 8 (- 7 i))) tot-lo)))
        (sha512-block s h buf)
        (setf (tse-sha-tail-n s) 0)))
    (let ((new-lo (cond (last 0) (t (wrap 64 (- left-lo bits)))))
          (new-hi (cond (last 0) ((< left-lo bits) (wrap 64 (- left-hi 1))) (t left-hi))))
      (declare (type u64 new-lo new-hi))
      (setf (tse-r s #x214) (ldb (byte 32 0) new-lo)
            (tse-r s #x218) (ldb (byte 32 32) new-lo)
            (tse-r s #x21C) (ldb (byte 32 0) new-hi)
            (tse-r s #x220) (ldb (byte 32 32) new-hi)))
    (let ((hashes (if (= mode 6) 6 8)))
      (dotimes (i 8)
        (let ((v (if (< i hashes) (aref h i) 0)))
          (declare (type u64 v))
          (setf (tse-r s (+ #x30 (* 8 i))) (ldb (byte 32 32) v)
                (tse-r s (+ #x30 (* 8 i) 4)) (ldb (byte 32 0) v)))))
    (tse-done s))
  nil)

(defun tse-sha-compress (s mode buf)
  "compress one 64-byte block at flat BUF for SE SHA mode MODE (0=SHA-1, 4=SHA-224, 5=SHA-256)"
  (declare (type tegra-se s) (type u32 mode buf))
  (if (= mode 0) (tse-sha1-block s (tse-hash s) buf) (sha256-block (tse-hash s) buf))
  nil)

(defun tse-sha (s)
  "SHA-1 (mode 0, UNVERIFIED), SHA-224 (mode 4, UNVERIFIED), SHA-256 (mode 5),
   SHA-384 (mode 6, UNVERIFIED), or SHA-512 (mode 7, UNVERIFIED) over the IN list's bytes"
  (declare (type tegra-se s))
  (let* ((cfg (tse-r s #x14)) (mode (ldb (byte 8 24) cfg)))
    (cond ((or (= mode 6) (= mode 7)) (tse-sha64 s mode))
          ((and (/= mode 0) (/= mode 4) (/= mode 5))
           (dev-refuse s 2 "tegra se: SHA modes other than SHA-1/-224/-256/-384/-512 are not described")
           (tse-fail s))
          (t
           (let* ((ll (tse-r s #x18)) (n (if (= ll 0) 0 (tse-ll-bytes s ll)))
                  (total (logior (tse-r s #x204) (ash (tse-r s #x208) 32)))
                  (left (logior (tse-r s #x214) (ash (tse-r s #x218) 32)))
                  (last (<= left (* 8 n))) (buf (tse-stage s)) (k 0))
             (when (logbitp 0 (tse-r s #x200))
               (case mode
                 (0 (tse-sha1-init (tse-hash s)))
                 (4 (sha224-init (tse-hash s)))
                 (t (sha256-init (tse-hash s))))
               (setf (tse-sha-tail-n s) 0))
             (loop while (< k n) do
               (let ((take (min (- n k) (- 64 (tse-sha-tail-n s)))))
                 (declare (type u32 take))
                 (tse-in s k buf take)
                 (dotimes (i take)
                   (setf (aref (tse-sha-tail s) (+ (tse-sha-tail-n s) i)) (mem-read 8 (+ buf i))))
                 (setq k (+ k take))
                 (setf (tse-sha-tail-n s) (+ (tse-sha-tail-n s) take))
                 (when (= (tse-sha-tail-n s) 64)
                   (dotimes (i 64) (mem-write 8 (+ buf i) (aref (tse-sha-tail s) i)))
                   (tse-sha-compress s mode buf)
                   (setf (tse-sha-tail-n s) 0))))
             (when last
               ;; the rest, padded: a 1 bit, zeros, the whole message's bits
               (let ((r (tse-sha-tail-n s)))
                 (dotimes (i 64) (mem-write 8 (+ buf i) 0))
                 (dotimes (i r) (mem-write 8 (+ buf i) (aref (tse-sha-tail s) i)))
                 (mem-write 8 (+ buf r) #x80)
                 (when (> r 55) (tse-sha-compress s mode buf) (dotimes (i 64) (mem-write 8 (+ buf i) 0)))
                 (dotimes (i 8) (mem-write 8 (+ buf 56 i) (ldb (byte 8 (* 8 (- 7 i))) total)))
                 (tse-sha-compress s mode buf)
                 (setf (tse-sha-tail-n s) 0)))
             (let ((new-left (if last 0 (- left (* 8 n)))))
               (declare (type (unsigned-byte 64) new-left))
               (setf (tse-r s #x214) (ldb (byte 32 0) new-left)
                     (tse-r s #x218) (ldb (byte 32 32) new-left)))
             (let ((words (case mode (0 5) (4 7) (t 8))))
               (dotimes (i 8)
                 (setf (tse-r s (+ #x30 (* 4 i))) (if (< i words) (aref (tse-hash s) i) 0))))
             (tse-done s)))))
  nil)

;;; ---- RSA modular exponentiation (UNVERIFIED) -------------------------------------------------

(defun tse-rsa-right (s slot bit)
  "true if RSA right BIT (0=KEYREAD, 1=KEYUPDATE, 2=KEYUSE) is set on SLOT"
  (declare (type tegra-se s) (type u32 slot bit))
  (logbitp bit (tse-r s (+ #x410 (* 4 (logand slot 1))))))

(defun tse-rsa-ge (a b n)
  "1 if A >= B over N LSB-first u32 limbs, else 0"
  (declare (type (simple-array (unsigned-byte 32) (66)) a b) (type u32 n))
  (let ((res 1) (done 0))
    (declare (type u32 res done))
    (dotimes (k n)
      (when (= done 0)
        (let* ((i (- (- n 1) k))
               (av (aref a i))
               (bv (aref b i)))
          (declare (type u32 i av bv))
          (when (/= av bv)
            (setq res (if (> av bv) 1 0) done 1)))))
    res))

(defun tse-rsa-sub-in (a b n)
  "A <- (A - B) mod 2^(32N) over N limbs"
  (declare (type (simple-array (unsigned-byte 32) (66)) a b) (type u32 n))
  (let ((borrow 0))
    (declare (type u64 borrow))
    (dotimes (i n)
      (let* ((av (the u64 (aref a i)))
             (bv (+ (the u64 (aref b i)) borrow)))
        (declare (type u64 av bv))
        (if (>= av bv)
            (setf (aref a i) (wrap 32 (- av bv)) borrow 0)
            (setf (aref a i) (wrap 32 (- (+ av #x100000000) bv)) borrow 1)))))
  nil)

(defun tse-rsa-add-mod (dst a b m n)
  "DST <- (A + B) mod M over N limbs (A, B < M; handles DST aliasing A or B)"
  (declare (type (simple-array (unsigned-byte 32) (66)) dst a b m) (type u32 n))
  (let ((carry 0))
    (declare (type u64 carry))
    (dotimes (i n)
      (let ((sum (+ (the u64 (aref a i)) (the u64 (aref b i)) carry)))
        (declare (type u64 sum))
        (setf (aref dst i) (wrap 32 sum)
              carry (ash sum -32))))
    (when (or (/= carry 0) (= (tse-rsa-ge dst m n) 1))
      (tse-rsa-sub-in dst m n)))
  nil)

(defun tse-rsa-shl1-mod (a m n)
  "A <- (2 * A) mod M in place over N limbs (A < M)"
  (declare (type (simple-array (unsigned-byte 32) (66)) a m) (type u32 n))
  (let ((carry 0))
    (declare (type u32 carry))
    (dotimes (i n)
      (let* ((v (aref a i))
             (nc (ash v -31)))
        (declare (type u32 v nc))
        (setf (aref a i) (logior (wrap 32 (ash v 1)) carry)
              carry nc)))
    (when (or (/= carry 0) (= (tse-rsa-ge a m n) 1))
      (tse-rsa-sub-in a m n)))
  nil)

(defun tse-rsa-mod-mul (dst a b m tmp n)
  "DST <- (A * B) mod M over N limbs (A, B < M; DST may alias A or B)"
  (declare (type (simple-array (unsigned-byte 32) (66)) dst a b m tmp) (type u32 n))
  (dotimes (i n) (setf (aref tmp i) 0))
  (let ((top n))
    (declare (type u32 top))
    (loop while (and (> top 0) (= (aref b (- top 1)) 0)) do
      (setq top (- top 1)))
    (dotimes (k top)
      (let ((w (aref b (- (- top 1) k))))
        (declare (type u32 w))
        (dotimes (bk 32)
          (let ((bit (- 31 bk)))
            (declare (type u32 bit))
            (tse-rsa-shl1-mod tmp m n)
            (when (logbitp bit w)
              (tse-rsa-add-mod tmp tmp a m n)))))))
  (dotimes (i n) (setf (aref dst i) (aref tmp i)))
  nil)

(defun tse-rsa-n0inv (m0)
  "(- M0^-1) mod 2^32 for odd M0"
  (declare (type u32 m0))
  (let ((inv 1))
    (declare (type u64 inv))
    (dotimes (i 5)
      (let ((prod (wrap 32 (* (the u64 m0) inv))))
        (declare (type u64 prod))
        (setq inv (wrap 32 (* inv (wrap 32 (- #x100000002 prod)))))))
    (wrap 32 (- #x100000000 inv))))

(defun tse-rsa-mont-mul (dst a b m tmp n n0inv)
  "DST <- (A * B * R^-1) mod M over N limbs via CIOS Montgomery multiplication"
  (declare (type (simple-array (unsigned-byte 32) (66)) dst a b m tmp) (type u32 n n0inv))
  (dotimes (i (+ n 2)) (setf (aref tmp i) 0))
  (dotimes (i n)
    (let ((bi (the u64 (aref b i)))
          (c 0))
      (declare (type u64 bi c))
      (dotimes (j n)
        (let ((u (+ (the u64 (aref tmp j)) (* (the u64 (aref a j)) bi) c)))
          (declare (type u64 u))
          (setf (aref tmp j) (wrap 32 u)
                c (ash u -32))))
      (let ((u (+ (the u64 (aref tmp n)) c)))
        (declare (type u64 u))
        (setf (aref tmp n) (wrap 32 u)
              (aref tmp (+ n 1)) (wrap 32 (+ (the u64 (aref tmp (+ n 1))) (ash u -32)))))
      (let* ((q (the u64 (wrap 32 (* (the u64 (aref tmp 0)) (the u64 n0inv)))))
             (c2 (ash (+ (the u64 (aref tmp 0)) (* q (the u64 (aref m 0)))) -32)))
        (declare (type u64 q c2))
        (dotimes (jj (- n 1))
          (let* ((j (+ jj 1))
                 (u (+ (the u64 (aref tmp j)) (* q (the u64 (aref m j))) c2)))
            (declare (type u32 j) (type u64 u))
            (setf (aref tmp (- j 1)) (wrap 32 u)
                  c2 (ash u -32))))
        (let ((u (+ (the u64 (aref tmp n)) c2)))
          (declare (type u64 u))
          (setf (aref tmp (- n 1)) (wrap 32 u)
                (aref tmp n) (wrap 32 (+ (the u64 (aref tmp (+ n 1))) (ash u -32)))
                (aref tmp (+ n 1)) 0)))))
  (when (or (/= (aref tmp n) 0) (= (tse-rsa-ge tmp m n) 1))
    (tse-rsa-sub-in tmp m n))
  (dotimes (i n) (setf (aref dst i) (aref tmp i)))
  nil)

(defun tse-rsa (s &optional (ns 0))
  "RSA modular exponentiation IN_LL^E mod M from SE_RSA_KEYTABLE (UNVERIFIED)"
  (declare (type tegra-se s) (type u32 ns))
  (let* ((slot (ldb (byte 1 24) (tse-r s #x400)))
         (mod-words (* (+ (ldb (byte 2 0) (tse-r s #x404)) 1) 16))
         (raw-exp (ldb (byte 7 0) (tse-r s #x408)))
         (exp-words (if (> raw-exp 64) 64 (if (< raw-exp 1) 1 raw-exp)))
         (dst (ldb (byte 3 2) (tse-r s #x14)))
         (keys (tse-rsa-keys s))
         (mod (tse-rsa-mod s))
         (base (tse-rsa-base s))
         (acc (tse-rsa-acc s))
         (mul (tse-rsa-mul s))
         (r2 (tse-rsa-r2 s))
         (buf (tse-rsa-buf s))
         (bytes (* mod-words 4))
         (nonzero 0)
         (mod-gt1 0))
    (declare (type u32 slot mod-words raw-exp exp-words dst buf bytes nonzero mod-gt1))
    (dotimes (i mod-words)
      (let ((w (aref keys (+ (* 128 slot) 64 i))))
        (declare (type u32 w))
        (setf (aref mod i) w)
        (when (/= w 0) (setq nonzero 1))
        (when (or (and (= i 0) (> w 1)) (and (> i 0) (/= w 0))) (setq mod-gt1 1))))
    (cond ((and (/= ns 0) (not (tse-rsa-ns-p s slot)))
           (tse-fail s))
          ;; KEYUSE clear: as for the AES slots, the secure world goes on using its own ([AMS] se_rsa.cpp LockRsaKeySlot,
          ;; secmon_boot_setup.cpp InitializeKeys, then secmon_boot_rsa.cpp and secmon_smc_rsa.cpp)
          ((and (/= ns 0) (not (tse-rsa-right s slot 2)))
           (dev-refuse s 6 "tegra se: a non-secure RSA operation with keyslot " (udec slot) ", its KEYUSE clear: what the SE does is not known")
           (tse-fail s))
          ((= nonzero 0)
           (dev-refuse s 4 "tegra se: RSA modulus is zero (UNVERIFIED)")
           (tse-fail s))
          ((and (/= dst 0) (/= dst 4))
           (dev-refuse s 1 "tegra se: unsupported RSA destination (UNVERIFIED)")
           (tse-fail s))
          (t
           ;; read big-endian IN_LL into MUL temporarily, then reduce mod MOD into BASE
           (tse-ll-copy s (tse-r s #x18) 0 buf bytes 0)
           (dotimes (i mod-words)
             (let ((off (+ buf (* 4 (- (- mod-words 1) i)))))
               (declare (type u32 off))
               (setf (aref mul i) (logior (ash (mem-read 8 off) 24)
                                          (ash (mem-read 8 (+ off 1)) 16)
                                          (ash (mem-read 8 (+ off 2)) 8)
                                          (mem-read 8 (+ off 3))))))
           ;; reduce MUL mod MOD into BASE using acc as unit-one (0 if mod==1, else 1)
           (dotimes (i mod-words) (setf (aref base i) 0 (aref acc i) 0))
           (when (= mod-gt1 1) (setf (aref acc 0) 1))
           (dotimes (k mod-words)
             (let ((w (aref mul (- (- mod-words 1) k))))
               (declare (type u32 w))
               (dotimes (bk 32)
                 (tse-rsa-shl1-mod base mod mod-words)
                 (when (logbitp (- 31 bk) w)
                   (tse-rsa-add-mod base base acc mod mod-words)))))
           ;; exponentiate BASE^E mod MOD in ACC
           (dotimes (i mod-words) (setf (aref acc i) 0))
           (when (= mod-gt1 1) (setf (aref acc 0) 1))
           (let ((exp-top exp-words)
                 (exp-base (* 128 slot)))
             (declare (type u32 exp-top exp-base))
             (loop while (and (> exp-top 0) (= (aref keys (+ exp-base (- exp-top 1))) 0)) do
               (setq exp-top (- exp-top 1)))
             (if (and (= mod-gt1 1) (logbitp 0 (aref mod 0)))
                 (let ((n0inv (tse-rsa-n0inv (aref mod 0))))
                   (declare (type u32 n0inv))
                   (dotimes (i mod-words) (setf (aref r2 i) 0))
                   (setf (aref r2 0) 1)
                   (dotimes (sbit (* 64 mod-words))
                     (tse-rsa-shl1-mod r2 mod mod-words))
                   (tse-rsa-mont-mul base base r2 mod mul mod-words n0inv)
                   (tse-rsa-mont-mul acc acc r2 mod mul mod-words n0inv)
                   (dotimes (k exp-top)
                     (let ((ew (aref keys (+ exp-base (- (- exp-top 1) k)))))
                       (declare (type u32 ew))
                       (dotimes (bk 32)
                         (tse-rsa-mont-mul acc acc acc mod mul mod-words n0inv)
                         (when (logbitp (- 31 bk) ew)
                           (tse-rsa-mont-mul acc acc base mod mul mod-words n0inv)))))
                   (dotimes (i mod-words) (setf (aref r2 i) 0))
                   (setf (aref r2 0) 1)
                   (tse-rsa-mont-mul acc acc r2 mod mul mod-words n0inv))
                 (dotimes (k exp-top)
                   (let ((ew (aref keys (+ exp-base (- (- exp-top 1) k)))))
                     (declare (type u32 ew))
                     (dotimes (bk 32)
                       (tse-rsa-mod-mul acc acc acc mod mul mod-words)
                       (when (logbitp (- 31 bk) ew)
                         (tse-rsa-mod-mul acc acc base mod mul mod-words)))))))
           (if (= dst 4)
               (dotimes (i mod-words)
                 (setf (tse-r s (+ #x428 (* 4 i))) (aref acc i)))
               (progn
                 (dotimes (i mod-words)
                   (let ((off (+ buf (* 4 (- (- mod-words 1) i))))
                         (w (aref acc i)))
                     (declare (type u32 off w))
                     (mem-write 8 off (ldb (byte 8 24) w))
                     (mem-write 8 (+ off 1) (ldb (byte 8 16) w))
                     (mem-write 8 (+ off 2) (ldb (byte 8 8) w))
                     (mem-write 8 (+ off 3) (ldb (byte 8 0) w))))
                 (tse-ll-copy s (tse-r s #x24) 0 buf bytes 1)))
           (tse-done s))))
  nil)

(defun tse-ctx-save (s &optional (ns 0))
  "SE_OPERATION = 2 (CTX_SAVE): encrypt selected context block(s) with AES-128-CBC under SRK and zero IV to OUT_LL"
  (declare (type tegra-se s) (type u32 ns))
  (setf (tse-r s #x800) 1)
  (if (or (/= ns 0) (logbitp 1 (tse-r s #x000)))
      (tse-fail s)
      (let* ((cfg (tse-r s #x070))
             (src (ldb (byte 3 29) cfg))
             (kidx (ldb (byte 4 24) cfg))
             (wq (ldb (byte 2 20) cfg))
             (rsa-wq (ldb (byte 4 16) cfg))
             (sticky-wq (ldb (byte 4 12) cfg))
             (blk (tse-blk s)))
        (dotimes (i 16) (setf (aref (tse-chain s) i) 0))
        (tse-load-srk s)
        (case src
          (0
           (let* ((in-ll (tse-r s #x18))
                  (n (if (= in-ll 0) 0 (tse-ll-bytes s in-ll)))
                  (blocks (if (= n 0) 0 (floor (+ n 15) 16))))
             (dotimes (b blocks)
               (tse-in s (* 16 b) blk 16)
               (tse-srk-cbc-block s blk (* 16 b)))
             (tse-done s)))
          (1
           (if (= sticky-wq 0)
               (progn
                 (tse-put32 blk 0 (tse-r s #x000))
                 (tse-put32 blk 4 (tse-r s #x004))
                 (tse-put32 blk 8 (tse-r s #x280))
                 (tse-put32 blk 12 (tse-r s #x40C)))
               (dotimes (i 4)
                 (let ((idx (+ (* 4 (- sticky-wq 1)) i)))
                   (tse-put32 blk (* 4 i)
                              (cond ((< idx 16) (tse-r s (+ #x284 (* 4 idx))))
                                    ((< idx 18) (tse-r s (+ #x410 (* 4 (- idx 16)))))
                                    (t 0))))))
           (tse-srk-cbc-block s blk 0)
           (tse-done s))
          (2
           (let ((word (* 4 wq)))
             (dotimes (i 4)
               (tse-put32 blk (* 4 i) (tse-slot-word s kidx (+ word i)))))
           (tse-srk-cbc-block s blk 0)
           (tse-done s))
          (4
           (let ((base (+ (* 128 (logand kidx 1)) (* 4 rsa-wq))))
             (dotimes (i 4)
               (tse-put32 blk (* 4 i) (aref (tse-rsa-keys s) (+ base i)))))
           (tse-srk-cbc-block s blk 0)
           (tse-done s))
          (6
           (dotimes (i 16) (mem-write 8 (+ blk i) 0))
           (tse-srk-cbc-block s blk 0)
           (tse-done s))
          (t
           (dev-refuse s 5 "tegra se: unsupported CTX_SAVE source")
           (tse-fail s)))))
  nil)

(defun tse-start (s &optional (ns 0))
  (declare (type tegra-se s) (type u32 ns))
  (setf (tse-r s #x800) 1)
  (if (logbitp 1 (tse-r s #x000))
      (tse-fail s)
      (let* ((cfg (tse-r s #x14)) (enc-alg (ldb (byte 4 12) cfg)) (dec-alg (ldb (byte 4 8) cfg)))
        (cond ((= enc-alg 3) (tse-sha s))
              ((= enc-alg 2) (tse-aes s 1 ns))
              ((or (= enc-alg 1) (= dec-alg 1)) (tse-aes s 0 ns))
              ((= enc-alg 4) (tse-rsa s ns))
              (t (tse-done s)))))
  nil)

;;; ---- registers -------------------------------------------------------------------------------

(defun tse-read-ns (s off ns)
  "read SE register OFF with TrustZone security state NS (0=secure, /=0=non-secure)"
  (declare (type tegra-se s) (type u32 off ns))
  (cond ((= off #x320)
         (let* ((a (tse-r s #x31C)) (slot (ldb (byte 4 4) a)) (w (ldb (byte 4 0) a)))
           (if (and (or (= ns 0) (tse-key-ns-p s slot))
                    (tse-right s slot (tse-word-right w nil)))
               (tse-slot-word s slot w)
               0)))
        ((= off #x424)
         (let* ((a (tse-r s #x420))
                (word (ldb (byte 6 0) a))
                (ty (ldb (byte 1 6) a))
                (slot (ldb (byte 1 7) a)))
           (if (and (or (= ns 0) (tse-rsa-ns-p s slot))
                    (tse-rsa-right s slot 0))
               (aref (tse-rsa-keys s) (+ (* 128 slot) (* 64 ty) word))
               0)))
        ((and (>= off #x284) (< off #x2C4))
         (if (and (/= ns 0) (not (tse-key-ns-p s (ash (- off #x284) -2))))
             0
             (dev-read s off)))
        ((or (= off #x410) (= off #x414))
         (if (and (/= ns 0) (not (tse-rsa-ns-p s (ash (- off #x410) -2))))
             0
             (dev-read s off)))
        (t (dev-read s off))))

(defun tse-write-ns (s off v mask ns)
  "write V (byte lanes MASK) to SE register OFF with TrustZone security state NS (0=secure, /=0=non-secure)"
  (declare (type tegra-se s) (type u32 off v mask ns))
  (cond ((= off #x08)
         (let ((op (ldb (byte 3 0) (dev-merge 0 v mask))))
           (cond ((= op 1) (tse-start s ns))
                 ((= op 2) (tse-ctx-save s ns))
                 ((= op 0) nil)
                 (t (dev-refuse s 5 "tegra se: unsupported SE operation")
                    (tse-fail s)))))
        ((= off #x10) (dev-w1c s off v mask))
        ((= off #x804) (dev-w1c s off v mask))
        ((= off #x320)
         (let* ((a (tse-r s #x31C)) (slot (ldb (byte 4 4) a)) (w (ldb (byte 4 0) a)))
           (when (and (or (= ns 0) (tse-key-ns-p s slot))
                      (tse-right s slot (tse-word-right w t)))
             (setf (aref (tse-keys s) (+ (* 16 slot) w)) (dev-merge (tse-slot-word s slot w) v mask)))))
        ((= off #x424)
         (let* ((a (tse-r s #x420))
                (word (ldb (byte 6 0) a))
                (ty (ldb (byte 1 6) a))
                (slot (ldb (byte 1 7) a))
                (idx (+ (* 128 slot) (* 64 ty) word)))
           (when (and (or (= ns 0) (tse-rsa-ns-p s slot))
                      (tse-rsa-right s slot 1))
             (setf (aref (tse-rsa-keys s) idx) (dev-merge (aref (tse-rsa-keys s) idx) v mask)))))
        ((= off #x000)
         (when (= ns 0)
           (let ((n (dev-merge (tse-r s off) v mask)))
             (setf (tse-r s off) (logior (logand n #x10002) (logand (tse-r s off) n 5))))))
        ((= off #x004)
         (when (= ns 0) (tse-sticky s off v mask 1)))
        ((= off #x280)
         (when (= ns 0) (tse-sticky s off v mask #xFFFF)))
        ((and (>= off #x284) (< off #x2C4))
         (when (or (= ns 0) (tse-key-ns-p s (ash (- off #x284) -2)))
           (tse-sticky s off v mask #x7F)))
        ((= off #x40C)
         (when (= ns 0) (tse-sticky s off v mask 3)))
        ((or (= off #x410) (= off #x414))
         (when (or (= ns 0) (tse-rsa-ns-p s (ash (- off #x410) -2)))
           (tse-sticky s off v mask 7)))
        ((= off #x800) nil)
        (t (dev-store s off v mask)))
  (setf (dev-irq s) (if (/= 0 (logand (tse-r s #x10) (tse-r s #x0C))) 1 0))
  nil)

(defun tse-read (s off)
  (declare (type tegra-se s) (type u32 off))
  (tse-read-ns s off 0))

(defun tse-write (s off v mask)
  (declare (type tegra-se s) (type u32 off v mask))
  (tse-write-ns s off v mask 0))
