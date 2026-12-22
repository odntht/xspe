;;;; loader.lisp - CDC Cyber 180 Virtual State hex image loader (@SEG:OFF origins, "#" comments).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Reads whitespace-separated big-endian hex tokens (2-digit bytes, 4-digit halfwords,
;;;; 8-digit words, or 16-digit 64-bit words) into mapped Cyber 180 segments.
;;;; "@SEG:OFF" sets the current segment (hex) and byte offset (hex); "@OFF" sets offset in
;;;; the current segment; "#" or ";" skips to end of line.

(in-package :sys.cy180)

(defun cy180-load-hex-bytes (buf size init-seg init-off)
  "Parse Cyber 180 hex image from staging memory BUF (SIZE bytes) into mapped segments -> fmt- status."
  (declare (type u32 buf size init-seg init-off))
  (let ((cpu *cpu*)
        (v 0) (digits 0) (skip 0) (mode 0) (bad 0)
        (seg init-seg) (off init-off))
    (declare (type cy180 cpu) (type u64 v) (type u32 digits seg off) (type u8 skip mode bad))
    ;; Load in Monitor mode so Segment 0 code pages are writable during image load
    (let ((saved-mon (cy180-mon cpu)))
      (declare (type u8 saved-mon))
      (setf (cy180-mon cpu) 1 (cy180-exc cpu) +exc-none+)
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
            ((and (= c 58) (= mode 1) (> digits 0)) ; ':' in @SEG:OFF
             (setq seg (wrap 32 v) v 0 digits 0 mode 2))
            (t
             (when (> digits 0)
               (cond
                 ((or (= mode 1) (= mode 2))
                  (setq off (wrap 32 v) mode 0))
                 ((or (= digits 2) (= digits 4) (= digits 8) (= digits 16))
                  (let* ((nbytes (ash digits -1))
                         (pva (cy180-make-pva 1 (logand seg #xFFF) off)))
                    (declare (type u32 nbytes) (type u64 pva))
                    (dotimes (b nbytes)
                      (let ((shift (* 8 (- (- nbytes 1) b))))
                        (declare (type u32 shift))
                        (isa.cy180::cy180-vmem-write8
                         cpu (cy180-pva-add pva b)
                         (wrap 8 (ash v (- shift))))))
                    (if (/= (cy180-exc cpu) +exc-none+)
                        (setq bad 1)
                        (setq off (+ off nbytes)
                              *loaded* (+ *loaded* nbytes)))))
                 (t (setq bad 1))))
             (setq v 0 digits 0)
             (cond ((or (= c 35) (= c 59)) (setq skip 1)) ; '#' or ';' comment
                   ((= c 64) (setq mode 1)))))))          ; '@' origin directive
      (setf (cy180-mon cpu) saved-mon (cy180-exc cpu) +exc-none+))
    (if (= bad 1)
        (progn
          (say 0 "cy180: invalid hex token or unmapped segment/offset in image")
          fmt-e-space)
        fmt-ok)))
