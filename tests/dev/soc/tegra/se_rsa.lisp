;;;; se_rsa.lisp - Tegra SE RSA keyslot permissions and 512-bit modular exponentiation tests.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :dev.soc.tegra)

(defparameter *sersa-fails* 0)
(defconstant +all+ #xFFFFFFFF)

(defun sersa-check (label got want)
  (let ((ok (equal got want)))
    (format t "~:[FAIL~;ok~] ~A~:[ (got ~S, want ~S)~;~2*~]~%" ok label ok got want)
    (unless ok (incf *sersa-fails*))))

(defun sersa-hex-bytes (hex)
  (loop for i from 0 below (length hex) by 2
        collect (parse-integer hex :start i :end (+ i 2) :radix 16)))

(defun sersa-put-hex (pa hex)
  (loop for b in (sersa-hex-bytes hex) for i from 0 do (dev-dma-write8 (+ pa i) b)))

(defun sersa-get-hex (pa n)
  (with-output-to-string (out)
    (dotimes (i n) (format out "~2,'0x" (dev-dma-read8 (+ pa i))))))

(defun sersa-ll (pa addr size)
  (dev-dma-write32 pa 0)
  (dev-dma-write32 (+ pa 4) addr)
  (dev-dma-write32 (+ pa 8) size))

(defun sersa-write-key (s slot ty words)
  (loop for w in words for i from 0 do
    (tse-write s #x420 (logior (ash (logand slot 1) 7) (ash (logand ty 1) 6) i) +all+)
    (tse-write s #x424 w +all+)))

(defun sersa-read-word (s slot ty idx)
  (tse-write s #x420 (logior (ash (logand slot 1) 7) (ash (logand ty 1) 6) idx) +all+)
  (tse-read s #x424))

(let* ((s (make-tegra-se))
       (n-limbs '(#xD31A34FD #x3B2B646E #x0AD77D7A #x00121FA0 #x00000000 #x00000000 #x00000000 #x80000000
                  #xCCCCCE26 #x0CCCCCCC #x00000000 #x00000000 #x00000000 #x00000000 #x00000000 #x90000000))
       (d-limbs '(#xC5E4D7C1 #x1A77B653 #x955EA6BF #x8AC01EF4 #x8AB3754C #x8AB3754C #x8AB3754C #x8AB3754C
                  #x0D8DF362 #x8D8DF272 #x849C7B63 #x849C7B63 #x849C7B63 #x849C7B63 #x849C7B63 #x649C7B63))
       (m-hex "1F536361726C65744E582D54656772613231302D53452D5253412D3531322D54657374215A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A5A")
       (c-hex "2FE0CF19A062C9A211CAF08042B2FCE99E76AA6E60717878F30CBFA8C05B59FC2BE256656760C17DAD716D2B35565766675AD248276033354650941AAF6F9733"))
  (tse-reset s)

  ;; 1. Keytable write/read + KEYREAD (bit 0) / KEYUPDATE (bit 1) sticky permissions on slot 0
  (sersa-write-key s 0 1 n-limbs)
  (sersa-write-key s 0 0 '(#x00010001))
  (let ((rd-before (list (sersa-read-word s 0 1 0) (sersa-read-word s 0 0 0))))
    (tse-write s #x410 #x05 +all+) ; clear KEYUPDATE (bit 1)
    (tse-write s #x420 (ash 1 6) +all+)
    (tse-write s #x424 #xDEADBEEF +all+)
    (let ((after-noupd (sersa-read-word s 0 1 0)))
      (tse-write s #x410 #x04 +all+) ; clear KEYREAD (bit 0); cannot re-enable via sticky write
      (tse-write s #x410 #x07 +all+)
      (sersa-check "rsa keytable permissions (rw, lock update, lock read sticky)"
                   (list rd-before after-noupd (sersa-read-word s 0 1 0))
                   '((#xD31A34FD #x00010001) #xD31A34FD 0))))

  ;; 2. 512-bit RSA encrypt (e = 65537) -> DST=4 (SE_RSA_OUTPUT #x428..#x464) on slot 1
  (sersa-write-key s 1 1 n-limbs)
  (sersa-write-key s 1 0 '(#x00010001))
  (sersa-put-hex #x80030000 m-hex)
  (sersa-ll #x80032000 #x80030000 64)
  (sersa-ll #x80032100 #x80031000 64)
  (tse-write s #x14 (logior (ash 4 12) (ash 4 2)) +all+) ; ENC_ALG=4 (RSA), DST=4 (RSA_REG)
  (tse-write s #x18 #x80032000 +all+)
  (tse-write s #x400 (ash 1 24) +all+) ; KEYSLOT 1
  (tse-write s #x404 0 +all+)          ; 512-bit (16 words)
  (tse-write s #x408 1 +all+)          ; EXP_SIZE = 1 word
  (tse-write s #x08 1 +all+)
  (sersa-check "rsa512 encrypt DST=4 (SE_RSA_OUTPUT)"
               (list (logand (tse-read s #x10) #x10010) (tse-read s #x428) (tse-read s #x464))
               '(#x10 #xAF6F9733 #x2FE0CF19))

  ;; 3. 512-bit RSA encrypt -> DST=0 (MEMORY OUT_LL big-endian)
  (tse-write s #x10 #x1F +all+)
  (tse-write s #x14 (logior (ash 4 12) (ash 0 2)) +all+) ; DST=0 (MEMORY)
  (tse-write s #x24 #x80032100 +all+)
  (tse-write s #x08 1 +all+)
  (sersa-check "rsa512 encrypt DST=0 (OUT_LL)"
               (list (logand (tse-read s #x10) #x10010) (sersa-get-hex #x80031000 64))
               (list #x10 c-hex))

  ;; 4. 512-bit RSA decrypt round-trip (C^d mod N == M) on slot 1
  (sersa-write-key s 1 0 d-limbs)
  (sersa-put-hex #x80030000 c-hex)
  (tse-write s #x10 #x1F +all+)
  (tse-write s #x408 16 +all+)         ; EXP_SIZE = 16 words
  (tse-write s #x08 1 +all+)
  (sersa-check "rsa512 decrypt round-trip"
               (list (logand (tse-read s #x10) #x10010) (sersa-get-hex #x80031000 64))
               (list #x10 m-hex))

  ;; 5. KEYUSE clear (bit 2 of slot 1): the secure world's operation runs, as the secure monitor's own do ([AMS]
  ;; secmon_boot_setup.cpp, InitializeKeys, then secmon_boot_rsa.cpp); a non-secure one is refused with ERR_STAT (#x10010)
  (tse-write s #x10 #xFFFFFFFF +all+)
  (tse-write s #x804 #xFFFFFFFF +all+)
  (tse-write s #x414 #x03 +all+)
  (tse-write s #x08 1 +all+)
  (sersa-check "rsa KEYUSE off: a secure operation runs"
               (list (logand (tse-read s #x10) #x10010) (sersa-get-hex #x80031000 64))
               (list #x10 m-hex))
  (tse-write s #x10 #xFFFFFFFF +all+)
  (tse-write-ns s #x08 1 +all+ 1)
  (sersa-check "rsa KEYUSE off: a non-secure operation is refused with ERR_STAT"
               (list (logand (tse-read s #x10) #x10010) (/= (tse-read s #x804) 0) (/= (dev-refused s) 0))
               '(#x10010 t t)))

(when (/= *sersa-fails* 0)
  (error "se_rsa failed: ~D checks failed" *sersa-fails*))
