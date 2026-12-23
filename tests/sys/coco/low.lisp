;;;; low.lisp - TRS-80 Color Computer evaluated and lowered to C99: VDG CG6 + DAC + FS IRQ.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.coco)

(declaim (type (simple-array u8 (113)) *coco-bin*))
(defparameter *coco-bin*
  (make-array 113 :element-type 'u8 :initial-contents
    '(;; CoCo .BIN chunk header: flag=00, len=0067h (103), addr=0E00h
      #x00 #x00 #x67 #x0E #x00
      ;; 0E00h: LDS #$0DF0; install IRQ vector FFF8h -> 0E60h
      #x10 #xCE #x0D #xF0
      #xCC #x0E #x60 #xFD #xFF #xF8
      ;; SAM display base = 0600h (F0=1, F1=1)
      #xB7 #xFF #xC7 #xB7 #xFF #xC9
      ;; SAM display mode CG6 (V2=1, V1=1)
      #xB7 #xFF #xC3 #xB7 #xFF #xC5
      ;; PIA1 Port A (DAC) & Port B (VDG CG6 = E0h) + CB2=1 (DAC enable)
      #x86 #x00 #xB7 #xFF #x21 #xB7 #xFF #x23
      #x86 #xFC #xB7 #xFF #x20 #x86 #xF8 #xB7 #xFF #x22
      #x86 #x04 #xB7 #xFF #x21 #x86 #x3C #xB7 #xFF #x23
      #x86 #xE0 #xB7 #xFF #x22 #x86 #xF0 #xB7 #xFF #x20
      ;; CG6 pixels at 0600h = 1Bh (Green, Yellow, Blue, Red)
      #x86 #x1B #xB7 #x06 #x00
      ;; Enable PIA0 CB1 falling-edge FS VSync IRQ
      #x86 #x05 #xB7 #xFF #x03
      ;; Sentinel C0h -> 0300h, CLR 0301h, unmask IRQ, idle loop
      #x86 #xC0 #xB7 #x03 #x00 #x7F #x03 #x01
      #x1C #xEF #x20 #xFE
      ;; Padding 0E52h..0E5Fh (14 bytes)
      0 0 0 0 0 0 0 0 0 0 0 0 0 0
      ;; 0E60h: IRQ handler: LDA $FF02; INC $0301; RTI
      #xB6 #xFF #x02 #x7C #x03 #x01 #x3B
      ;; CoCo .BIN trailer: flag=FF, len=0000, exec=0E00h
      #xFF #x00 #x00 #x0E #x00)))

(define-entry main "main" ()
  (setq *audio-on* 0)
  (dotimes (i #x10000) (mem-write 8 (+ +ram+ i) 0))
  (let ((buf (stage-alloc 113)))
    (declare (type u32 buf))
    (dotimes (i 113) (mem-write 8 (+ buf i) (aref *coco-bin* i)))
    (let ((rc (bin-load-bytes buf 113)))
      (declare (type s32 rc))
      (say 0 "bin rc " (udec rc) ", entry " (hex *entry-addr* 4))))
  (coco-power-on 0)
  (setq *hash-every* 1)
  (dotimes (f 2)
    (setq *frame-limit* (+ *frames* 1) *coco-stop* 0)
    (coco-run))
  (say 0 "frames " (udec *frames*)
       ", sentinel " (hex (mem-read 8 (+ +ram+ #x0300)) 2)
       ", irqs " (udec (mem-read 8 (+ +ram+ #x0301)))
       ", audio-nz " (udec (if (> *audio-nonzero* 0) 1 0)))
  (say 0 "pixels g " (hex (screen-pixel 0 0) 6)
       " y " (hex (screen-pixel 2 0) 6)
       " b " (hex (screen-pixel 4 0) 6)
       " r " (hex (screen-pixel 6 0) 6)))
