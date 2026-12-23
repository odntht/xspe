;;;; mem.lisp - TRS-80 Color Computer memory map: dual MC6821 PIAs, MC6883 SAM, and 6809 bus.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.coco)

(defun coco-update-irqs ()
  (setf (m6809-irq *cpu*) (pia-irq-p *pia0*)
        (m6809-firq *cpu*) (pia-irq-p *pia1*))
  nil)

(defun sam-write (addr)
  "update MC6883 SAM control bits from write to FFC0h-FFDFh (even clears bit, odd sets bit)"
  (declare (type u16 addr))
  (let* ((idx (logand (- addr #xFFC0) #x1F))
         (bit-num (ash idx -1))
         (set-p (= (logand idx 1) 1)))
    (declare (type u8 idx bit-num))
    (cond
      ((< bit-num 3) ; V0..V2
       (if set-p
           (setq *sam-vmode* (logior *sam-vmode* (ash 1 bit-num)))
           (setq *sam-vmode* (logand *sam-vmode* (logxor #xFF (ash 1 bit-num))))))
      ((and (>= bit-num 3) (< bit-num 10)) ; F0..F6 (video base = F * 512)
       (let ((fbit (- bit-num 3)))
         (declare (type u8 fbit))
         (if set-p
             (setq *sam-vbase* (logior *sam-vbase* (ash 1 (+ fbit 9))))
             (setq *sam-vbase* (logand *sam-vbase* (logxor #xFFFF (ash 1 (+ fbit 9))))))))
      ((= bit-num 15) ; TY (all-RAM mode)
       (setq *sam-allram* (if set-p 1 0)))
      (t nil)))
  nil)

(defun coco-peek8 (addr)
  (declare (type u16 addr))
  (cond
    ((and (>= addr #x8000) (< addr #xFF00) (= *sam-allram* 0) (> *rom-size* 0)
          (>= addr #xC000))
     (mem-read 8 (+ +rom+ (mod (- addr #xC000) *rom-size*))))
    (t (mem-read 8 (+ +ram+ addr)))))

(defun coco-bus-read8 (addr)
  (declare (type u16 addr))
  (cond
    ((and (>= addr #xFF00) (< addr #xFF20))
     (let ((v (pia-read *pia0* (logand addr 3))))
       (declare (type u8 v))
       (coco-update-irqs)
       v))
    ((and (>= addr #xFF20) (< addr #xFF40))
     (let ((v (pia-read *pia1* (logand addr 3))))
       (declare (type u8 v))
       (coco-update-irqs)
       v))
    ((and (>= addr #xC000) (< addr #xFF00) (= *sam-allram* 0) (> *rom-size* 0))
     (mem-read 8 (+ +rom+ (mod (- addr #xC000) *rom-size*))))
    (t (mem-read 8 (+ +ram+ addr)))))

(defun coco-bus-write8 (addr val)
  (declare (type u16 addr) (type u8 val))
  (cond
    ((and (>= addr #xFF00) (< addr #xFF20))
     (pia-write *pia0* (logand addr 3) val)
     (coco-update-irqs))
    ((and (>= addr #xFF20) (< addr #xFF40))
     (pia-write *pia1* (logand addr 3) val)
     (setq *vdg-ctrl* (logand (pia-out-b *pia1*) #xF8))
     (coco-dac-update)
     (coco-update-irqs))
    ((and (>= addr #xFFC0) (< addr #xFFE0))
     (sam-write addr))
    (t
     (mark-picture-page *ram-marks* 512 addr)
     (mem-write 8 (+ +ram+ addr) val)))
  nil)

(defun isa.m6809:m6809-bus-read8 (a)
  (declare (type u32 a))
  (coco-bus-read8 (logand a #xFFFF)))

(defun isa.m6809:m6809-bus-write8 (a v)
  (declare (type u32 a) (type u8 v))
  (coco-bus-write8 (logand a #xFFFF) v)
  nil)
