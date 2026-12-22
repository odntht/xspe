;;;; loader.lisp - CDC Cyber 205 hex parcel/word image loader (@BYTEADDR origins, "#" comments).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Reads whitespace-separated big-endian hex tokens (2-digit bytes, 8-digit 32-bit parcels,
;;;; or 16-digit 64-bit words) into mapped Cyber 205 memory. "@HEXBYTE" sets the current
;;;; virtual byte address; "#" or ";" comments skip to end of line.

(in-package :sys.cy205)

(defun cy205-load-hex-bytes (buf size init-byte-addr)
  "Parse Cyber 205 hex image from staging memory BUF (SIZE bytes) into mapped memory -> fmt- status."
  (declare (type u32 buf size init-byte-addr))
  (let ((cpu *cpu*)
        (v 0) (digits 0) (skip 0) (set-org 0) (bad 0)
        (ba init-byte-addr))
    (declare (type cy200 cpu) (type u64 v) (type u32 digits ba) (type u8 skip set-org bad))
    (let ((saved-mon (cy200-mon cpu)))
      (declare (type u8 saved-mon))
      (setf (cy200-mon cpu) 1 (cy200-exc cpu) +exc-none+)
      (setq *loaded* 0)
      (dotimes (k (+ size 1))
        (let* ((c (if (< k size) (mem-read 8 (+ buf k)) 32))
               (d (keyfile-hex c)))
          (declare (type u8 c d))
          (when (= c 10) (setq skip 0))
          (cond
            ((= skip 1) nil)
            ((< d 16)
             (if (>= digits 16)
                 (setq bad 1)
                 (setq v (logior (ash v 4) d)
                       digits (+ digits 1))))
            (t
             (when (> digits 0)
               (cond
                 ((= set-org 1)
                  (setq ba (wrap 32 v) set-org 0))
                 ((or (= digits 2) (= digits 8) (= digits 16))
                  (let ((nbytes (ash digits -1)))
                    (declare (type u32 nbytes))
                    (dotimes (b nbytes)
                      (let ((shift (* 8 (- (- nbytes 1) b))))
                        (declare (type u32 shift))
                        (isa.cy200::cy200-vmem-write8
                         cpu (+ ba b) (wrap 8 (ash v (- shift))))))
                    (if (/= (cy200-exc cpu) +exc-none+)
                        (setq bad 1)
                        (setq ba (+ ba nbytes)
                              *loaded* (+ *loaded* nbytes)))))
                 (t (setq bad 1))))
             (setq v 0 digits 0)
             (cond ((or (= c 35) (= c 59)) (setq skip 1))
                   ((= c 64) (setq set-org 1)))))))
      (setf (cy200-mon cpu) saved-mon (cy200-exc cpu) +exc-none+))
    (if (= bad 1)
        (progn
          (say 0 "cy205: invalid hex token or unmapped virtual address in image")
          fmt-e-space)
        fmt-ok)))
