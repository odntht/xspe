;;;; tms9918.lisp - Texas Instruments TMS9918A / TMS9928A Video Display Processor.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Shared VDP used by MSX1, ColecoVision, SG-1000/SC-3000, TI-99/4A and other
;;;; classic Z80/9900 systems:
;;;; - 16 KiB private VRAM, auto-incrementing 14-bit address pointer, 2-byte
;;;;   control/address latch and read-ahead buffer;
;;;; - 8 write-only registers (R0..R7) and status register (bit 7 = F frame flag,
;;;;   bit 6 = 5S fifth sprite on a scanline, bit 5 = C sprite collision, bits
;;;;   4..0 = fifth sprite index);
;;;; - Graphics I (Mode 0), Text (Mode 1, 40x24), Graphics II (Mode 2, 3-third
;;;;   bitmap/tile), and Multicolor (Mode 3, 64x48);
;;;; - 32 hardware sprites (8x8 or 16x16, 1x or 2x magnified, early clock,
;;;;   4-sprites-per-scanline limit, Y = D0h terminator).
;;;;
;;;; This keeps, as each line begins, what the chip works out for it: the registers of a pixel's instructions
;;;; (src/isa/tms9918a) and the memory that they see. The 256x192 picture is made from that (LIB:DEFINE-PICTURE-ROWS), by the
;;;; processor or by a graphics chip.

(in-package :dev.video.tms9918)

(defconstant +tms-w+ 256)
(defconstant +tms-h+ 192)

(declaim (type (simple-array u8 (16384)) *tms-vram*)
         (type (simple-array u8 (8)) *tms-regs*)
         (type (simple-array u32 (16)) *tms-palette*)
         (type u16 *tms-addr*)
         (type u8 *tms-latch* *tms-latch-hi* *tms-read-buf* *tms-status*))

(defparameter *tms-vram* (make-array 16384 :element-type 'u8 :initial-element 0))
(defparameter *tms-regs* (make-array 8 :element-type 'u8 :initial-element 0))
(defparameter *tms-addr* 0)
(defparameter *tms-latch* 0)
(defparameter *tms-latch-hi* 0)
(defparameter *tms-read-buf* 0)
(defparameter *tms-status* 0)

;; TMS9918A 16-colour palette (#x00RRGGBB)
(defparameter *tms-palette*
  (make-array 16 :element-type 'u32
              :initial-contents '(#x000000 #x000000 #x21C842 #x5EDC78
                                  #x5455ED #x7D76FC #xD4524D #x42EBF5
                                  #xFC5554 #xFF7978 #xD4C154 #xE6CE80
                                  #x21B03B #xC95BBA #xCCCCCC #xFFFFFF)))

(declaim (type (simple-array u8 (64)) *tms-marks*))
(defvar *tms-marks* (make-array 64 :element-type 'u8 :initial-element 0))      ; a page of 256 bytes was written

(defun tms-reset ()
  "reset TMS9918A registers, VRAM and status"
  (dotimes (i 16384) (setf (aref *tms-vram* i) 0))
  (dotimes (i 8) (setf (aref *tms-regs* i) 0))
  (setq *tms-addr* 0 *tms-latch* 0 *tms-latch-hi* 0
        *tms-read-buf* 0 *tms-status* 0)
  nil)

(defun tms-read-data ()
  "read VRAM data port (port 0): return read-ahead buffer, fetch next byte, increment address"
  (let ((v *tms-read-buf*))
    (declare (type u8 v))
    (setq *tms-read-buf* (aref *tms-vram* (logand *tms-addr* #x3FFF))
          *tms-addr* (logand (+ *tms-addr* 1) #x3FFF)
          *tms-latch-hi* 0)
    v))

(defun tms-write-data (v)
  "write VRAM data port (port 0): store V at VRAM[*tms-addr*], update read-ahead, increment address"
  (declare (type u8 v))
  (setf (aref *tms-vram* (logand *tms-addr* #x3FFF)) v)
  (mark-picture-page *tms-marks* 256 (logand *tms-addr* #x3FFF))
  (setq *tms-read-buf* v
        *tms-addr* (logand (+ *tms-addr* 1) #x3FFF)
        *tms-latch-hi* 0)
  nil)

(defun tms-read-status ()
  "read VDP status port (port 1): return status and clear F, 5S, C flags and write latch"
  (let ((s *tms-status*))
    (declare (type u8 s))
    (setq *tms-status* (logand s #x1F)
          *tms-latch-hi* 0)
    s))

(defun tms-write-ctrl (v)
  "write VDP control port (port 1): 2-byte address setup or register write"
  (declare (type u8 v))
  (if (= *tms-latch-hi* 0)
      (setq *tms-latch* v *tms-latch-hi* 1)
      (progn
        (setq *tms-latch-hi* 0)
        (if (= (logand v #xC0) #x80)
            (setf (aref *tms-regs* (logand v 7)) *tms-latch*)
            (progn
              (setq *tms-addr* (logior (ash (logand v #x3F) 8) *tms-latch*))
              (when (= (logand v #x40) 0)
                (setq *tms-read-buf* (aref *tms-vram* *tms-addr*)
                      *tms-addr* (logand (+ *tms-addr* 1) #x3FFF)))))))
  nil)

(defun tms-irq-p ()
  "1 when both VBlank frame flag (status bit 7) and IE (R1 bit 5) are set, else 0"
  (if (and (/= (logand *tms-status* #x80) 0)
           (/= (logand (aref *tms-regs* 1) #x20) 0))
      1 0))

(defun tms-vblank ()
  "latch VBlank frame flag (status bit 7)"
  (setq *tms-status* (logior *tms-status* #x80))
  nil)

;;; ---- a line -------------------------------------------------------------------------------------------

;; what the chip works out before it draws a line: the registers of src/isa/tms9918a/pixel.lisp
(declaim (type u8 *tms-mode* *tms-ink* *tms-ground*)
         (type u16 *tms-names* *tms-patterns* *tms-colours* *tms-third* *tms-pattern-mask* *tms-colour-mask*)
         (type (simple-array u32 (4)) *tms-place* *tms-bits* *tms-paint*))
(defparameter *tms-mode* 0) (defparameter *tms-ink* 0) (defparameter *tms-ground* 0)
(defparameter *tms-names* 0) (defparameter *tms-patterns* 0) (defparameter *tms-colours* 0) (defparameter *tms-third* 0)
(defparameter *tms-pattern-mask* 0) (defparameter *tms-colour-mask* 0)
(defvar *tms-place* (make-array 4 :element-type 'u32 :initial-element 0))
(defvar *tms-bits* (make-array 4 :element-type 'u32 :initial-element 0))
(defvar *tms-paint* (make-array 4 :element-type 'u32 :initial-element 0))
(define-run-variables *tms-mode* *tms-ink* *tms-ground* *tms-names* *tms-patterns* *tms-colours* *tms-third* *tms-pattern-mask*
                      *tms-colour-mask* *tms-place* *tms-bits* *tms-paint* *tms-marks*)

(defun tms-twice (b)
  "the 16 bits B, each twice"
  (declare (type u32 b))
  (let* ((b (logand (logior b (ash b 8)) #x00FF00FF)) (b (logand (logior b (ash b 4)) #x0F0F0F0F))
         (b (logand (logior b (ash b 2)) #x33333333)) (b (logand (logior b (ash b 1)) #x55555555)))
    (declare (type u32 b))
    (logior b (ash b 1))))

(defun tms-find-sprites (y)
  "the first four sprites on line Y into *TMS-PLACE*, *TMS-BITS* and *TMS-PAINT*; a fifth one, and two that meet, into the status"
  (declare (type u32 y))
  (let* ((r1 (aref *tms-regs* 1)) (sat (ash (logand (aref *tms-regs* 5) #x7F) 7)) (spg (ash (logand (aref *tms-regs* 6) #x07) 11))
         (size (if (logbitp 1 r1) 16 8)) (mag (if (logbitp 0 r1) 1 0)) (n 0))
    (declare (type u8 r1 size mag) (type u32 sat spg n))
    (flet ((at (a) (declare (type u32 a)) (the u32 (aref *tms-vram* (logand a #x3FFF)))))
      (dotimes (i 32)
        (let* ((e (+ sat (* 4 i))) (top (at e)) (dy (- (the s32 y) (if (>= top #xE0) (- (the s32 top) 255) (+ (the s32 top) 1)))))
          (declare (type u32 e top) (type s32 dy))
          (when (= top #xD0) (return))
          (when (and (>= dy 0) (< dy (the s32 (ash size mag))))
            (when (= n 4)
              ;; the first one, and none while the frame flag is set ([TMS9918A-DM] 2.3.3)
              (when (= (logand *tms-status* #xC0) 0)
                (setq *tms-status* (logior (logand *tms-status* #xE0) #x40 (logand i #x1F))))
              (return))
            (let* ((attr (at (+ e 3))) (place (- (+ (at (+ e 1)) 32) (if (logbitp 7 attr) 32 0)))
                   (row (+ spg (* 8 (if (= size 16) (logand (at (+ e 2)) #xFC) (at (+ e 2)))) (ash (the u32 dy) (- mag))))
                   (dots (logior (ash (at row) 8) (if (= size 16) (at (+ row 16)) 0)))
                   (bits (if (= mag 1) (tms-twice dots) (ash dots 16))))
              (declare (type u32 attr place row dots bits))
              ;; no more than the screen: what lies left of it, and right of it
              (when (< place 32) (setq bits (logand bits (ash #xFFFFFFFF (- (the s32 place) 32)))))
              (when (> place 256) (setq bits (logand bits (wrap 32 (ash #xFFFFFFFF (- place 256))))))
              (dotimes (k n)
                (let* ((d (- (the s32 place) (the s32 (aref *tms-place* k)))) (other (aref *tms-bits* k)))
                  (declare (type s32 d) (type u32 other))
                  (when (and (> d -32) (< d 32) (/= (logand other (if (>= d 0) (ash bits (- d)) (wrap 32 (ash bits (- d))))) 0))
                    (setq *tms-status* (logior *tms-status* #x20)))))
              (setf (aref *tms-place* n) place (aref *tms-bits* n) bits (aref *tms-paint* n) (logand attr 15))
              (setq n (+ n 1)))))))
    nil))

(defun tms-sees (p)
  "can the line read page P? Its names, its patterns and its colours; the sprites are found here"
  (declare (type u32 p))
  (flet ((in (first pages) (declare (type u32 first pages)) (< (logand (- p (ash first -8)) 63) pages)))
    (case *tms-mode*
      ((4 5) nil)
      (t (or (in *tms-names* 1) (in (+ *tms-names* (if (= *tms-mode* 3) 39 31)) 1) (in (+ *tms-patterns* (* 8 (logand *tms-third* *tms-pattern-mask*))) 8)
             (case *tms-mode*
               (0 (in *tms-colours* 1))
               (1 (in (+ *tms-colours* (* 8 (logand *tms-third* *tms-colour-mask*))) 8))
               (t nil)))))))

(define-picture-rows tms-rows
  :isa isa.tms9918a:vdp :step isa.tms9918a:vdp-step :state (isa.tms9918a:make-vdp)
  :size (256 192) :x isa.tms9918a::x :y isa.tms9918a::y :colour isa.tms9918a::rgb
  :program (6 k (isa.tms9918a:vdp-insn k *tms-mode*))
  :values ((isa.tms9918a::names *tms-names*) (isa.tms9918a::patterns *tms-patterns*) (isa.tms9918a::colours *tms-colours*)
           (isa.tms9918a::third *tms-third*) (isa.tms9918a::pattern-mask *tms-pattern-mask*) (isa.tms9918a::colour-mask *tms-colour-mask*)
           (isa.tms9918a::ink *tms-ink*) (isa.tms9918a::ground *tms-ground*)
           ((isa.tms9918a::place 0) (aref *tms-place* 0)) ((isa.tms9918a::bits 0) (aref *tms-bits* 0)) ((isa.tms9918a::paint 0) (aref *tms-paint* 0))
           ((isa.tms9918a::place 1) (aref *tms-place* 1)) ((isa.tms9918a::bits 1) (aref *tms-bits* 1)) ((isa.tms9918a::paint 1) (aref *tms-paint* 1))
           ((isa.tms9918a::place 2) (aref *tms-place* 2)) ((isa.tms9918a::bits 2) (aref *tms-bits* 2)) ((isa.tms9918a::paint 2) (aref *tms-paint* 2))
           ((isa.tms9918a::place 3) (aref *tms-place* 3)) ((isa.tms9918a::bits 3) (aref *tms-bits* 3)) ((isa.tms9918a::paint 3) (aref *tms-paint* 3)))
  :memories ((isa.tms9918a::memory 16384 i (aref *tms-vram* i) :page 256 :marks *tms-marks* :seen (p (tms-sees p)) :copies 256)
             (isa.tms9918a::palette 16 i (aref *tms-palette* i))))

(defun tms-line (y)
  "line Y (0 to 191) of the picture begins, with the registers as they are"
  (declare (type u32 y))
  (when (>= y +tms-h+) (return-from tms-line nil))
  (macrolet ((r (n) `(the u32 (aref *tms-regs* ,n))))
    (let* ((m1 (logbitp 4 (r 1))) (m2 (logbitp 3 (r 1))) (m3 (logbitp 1 (r 0))) (ground (logand (r 7) 15)) (ink (ash (r 7) -4))
           (row (ash y -3)) (sub (logand y 7))
           (mode (cond ((not (logbitp 6 (r 1))) 4) ((and m1 m2) 5) (m1 3) (m2 2) (m3 1) (t 0)))
           (table (if m3 (ash (logand (r 4) 4) 11) (ash (logand (r 4) 7) 11))))   ; with M3, R4's other two bits are the thirds'
      (declare (type u32 ground ink row sub mode table))
      (setq *tms-mode* mode *tms-ground* ground *tms-ink* (if (= ink 0) ground ink)
            *tms-names* (+ (ash (logand (r 2) 15) 10) (* row (if (= mode 3) 40 32)))
            *tms-patterns* (+ table (if (= mode 2) (+ (* (logand row 3) 2) (logand (ash y -2) 1)) sub))
            *tms-colours* (if (= mode 1) (+ (ash (logand (r 3) #x80) 6) sub) (ash (r 3) 6))
            *tms-third* (if m3 (ash (ash row -3) 8) 0)
            *tms-pattern-mask* (logior (ash (logand (r 4) 3) 8) #xFF) *tms-colour-mask* (logior (ash (logand (r 3) #x7F) 3) 7))
      (dotimes (k 4) (setf (aref *tms-bits* k) 0))
      (when (< mode 3) (tms-find-sprites y))
      (tms-rows-line y)))
  nil)

(defun tms-pixel (x y)
  "the pixel at (X, Y) as #x00RRGGBB"
  (declare (type u32 x y))
  (tms-rows-pixel x y))
