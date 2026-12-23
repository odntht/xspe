;;;; pixel.lisp - the instructions of a DS 2D pixel (src/isa/nds2d/pixel.lisp) against the line's own code, on random states.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The judge (tests/grv/judge.lisp): E2D-LINE makes a line of an engine whose registers, palette, OAM and VRAM are random,
;;;; and leaves each background's dots and the objects' behind it. From these the program makes the pixel again, run by
;;;; P2-STEP and as a graph (DEFINE-PIXEL-NODES), and gives what the engine showed. Each instruction is left out in turn,
;;;; which must be missed. The priorities are a few that meet, and a window or an effect is on in about half of the
;;;; states. Engine A has the 3D picture as background 0 in half of its states.
;;;;
;;;; Not in it: how a background's or an object's dot is made, the display modes, the capture and the master brightness.

(in-package :isa.nds2d)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (import '(isel::define-judge isel::judge-random isel::judge-below isel::judge-in isel::judge-input isel::judge-x isel::judge-left-out-p
            core::define-pixel-nodes core::pixel-registers core::pixel-register core::pixel-begin core::pixel-const core::*pixel-why*)))

(declaim (type (simple-array (unsigned-byte 8) (655360)) *vr*) (type (simple-array (unsigned-byte 8) (2048)) *pr* *or*)
         (type e2d *a* *b*) (type p2 *p2*) (type u32 *engine* *picture*))
(defvar *vr* (make-array 655360 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *pr* (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *or* (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *a* (make-e2d))
(defvar *b* (make-e2d :id 1))
(defvar *p2* (make-p2))
(defvar *engine* 0)
(defvar *picture* 0)
(define-decoder p2-number p2)

(defmacro engine () '(if (= *engine* 0) *a* *b*))

;;; the board's memories: five spaces of 128 KiB (+sp-...+), the palettes, OAM, and a 3D picture that is a hash of its place

(defun e2d-vram (e width space offset)
  (declare (type e2d e) (type u8 width space) (type u32 offset) (ignore e))
  (let ((at (+ (* space 131072) (logand offset #x1FFFF))))
    (if (= width 8) (aref *vr* at) (logior (aref *vr* at) (ash (aref *vr* (logior at 1)) 8)))))
(defun e2d-pal (e width offset)
  (declare (type e2d e) (type u8 width) (type u32 offset) (ignore e width))
  (logior (aref *pr* (logand offset #x7FE)) (ash (aref *pr* (logior (logand offset #x7FE) 1)) 8)))
(defun e2d-oam (e width offset)
  (declare (type e2d e) (type u8 width) (type u32 offset) (ignore e width))
  (logior (aref *or* (logand offset #x7FE)) (ash (aref *or* (logior (logand offset #x7FE) 1)) 8)))
(defun e2d-3d (e x y)
  "alpha 0, nothing drawn, at a dot in four, and 31 at another"
  (declare (type e2d e) (type u32 x y) (ignore e))
  (let ((h (wrap 32 (* (logxor *picture* (+ (* y 256) x)) #x9E3779B1))))
    (declare (type u32 h))
    (logior (logand (ash h -3) #x3F3F3F)
            (ash (case (logand (ash h -28) 3) (0 0) (1 31) (t (logand (ash h -23) 31))) 24))))

(defun fill-memories ()
  (e2d-reset *a* 0) (e2d-reset *b* 1)
  (dotimes (i 655360) (setf (aref *vr* i) (judge-below 256)))
  nil)

(defun some-state ()
  (setq *engine* (judge-below 2) *picture* (wrap 32 (judge-random)))
  (dotimes (i 2048) (setf (aref *pr* i) (judge-below 256) (aref *or* i) (judge-below 256)))
  ;; a third of the objects hidden, so that a line is not full of them
  (dotimes (i 256) (when (= (judge-below 3) 0) (setf (aref *or* (+ (* 8 i) 1)) 2)))
  (let ((e (engine)))
    (declare (type e2d e))
    (dotimes (i #x58) (e2d-io-write e 8 (+ 8 i) (judge-below 256)))
    ;; the rotated backgrounds near the identity, so that they show their texels and not what lies outside
    (dotimes (k 2)
      (let ((at (+ #x20 (* 16 k))))
        (e2d-io-write e 32 at (logior (+ #xC0 (judge-below 128)) (ash (judge-below 64) 16)))
        (e2d-io-write e 32 (+ at 4) (logior (judge-below 64) (ash (+ #xC0 (judge-below 128)) 16)))
        (e2d-io-write e 32 (+ at 8) (judge-below #x8000)) (e2d-io-write e 32 (+ at 12) (judge-below #x8000))))
    (e2d-io-write e 32 0 (logior #x10000 (logand (judge-random) (if (= (judge-below 2) 0) #xFC78FF7F #xFC781F7F))
                                 (if (= (judge-below 32) 0) #x80 0)))
    (e2d-io-write e 16 #x6C 0)
    (p2-assemble *p2* e 0))
  nil)

(defun some-line (y)
  "the line by the engine's own code, and its dots as the pixels' inputs: 0-3 the backgrounds', 4 the objects'"
  (declare (type u32 y))
  (let ((e (engine)))
    (declare (type e2d e))
    (e2d-line e y)
    (dotimes (x 256)
      (dotimes (n 4) (setf (judge-in n x) (bgl n x)))
      (setf (judge-in 4 x) (aref (e2d-o-col e) x) (judge-in 5 x) (aref (e2d-o-prio e) x) (judge-in 6 x) (aref (e2d-o-kind e) x)
            (judge-in 7 x) (aref (e2d-o-alpha e) x) (judge-in 8 x) (aref (e2d-o-win e) x)
            (judge-in 9 x) y (judge-in 10 x) (bit-field (e2d-dispcnt e) 8 4)
            (judge-in 11 x) (rgb6 (e2d-pal e 16 (* (e2d-id e) #x400)))))
    (p2-assemble *p2* e y))
  nil)

(defun by-program (x)
  (declare (type u32 x))
  (let ((p *p2*))
    (setf (p2-x p) x (p2-o-col p) (judge-in 4 x) (p2-o-prio p) (judge-in 5 x) (p2-o-kind p) (judge-in 6 x)
          (p2-o-alpha p) (judge-in 7 x) (p2-o-win p) (judge-in 8 x))
    (dotimes (n 4) (setf (aref (p2-bg p) n) (judge-in n x)))
    (dotimes (k (p2-steps p))
      (let ((w (aref (p2-program p) k)))
        (unless (judge-left-out-p (wrap 32 (p2-number w))) (p2-step p w))))
    (p2-out p)))

(defun say-state ()
  (let ((e (engine)))
    (host-write-string "  engine ") (host-write-string (if (= *engine* 0) "A" "B"))
    (host-write-string ", DISPCNT ") (host-write-hex (e2d-dispcnt e) 8)
    (host-write-string ", BLDCNT and BLDALPHA ") (host-write-hex (reg32 e #x50) 8)
    (host-write-string ", WININ and WINOUT ") (host-write-hex (reg32 e #x48) 8) (host-newline))
  nil)

;;; ---- the graph --------------------------------------------------------------------------------------

(defmacro no-memory (memory place) (declare (ignore place)) (error "these rules read no memory: ~S" memory))
(define-pixel-nodes p2-nodes p2 :read no-memory)
(defvar *p2-nodes* (make-array (pixel-registers p2-nodes) :element-type 'u32 :initial-element 0))
(defmacro set-nodes (&rest pairs)
  "(REGISTER [NUMBER] NODE) ..."
  `(setf ,@(loop for p in pairs append `((aref *p2-nodes* (pixel-register p2-nodes ,@(butlast p))) ,(car (last p))))))

(defun graph ()
  "the line's program as a graph -> the node of what the engine shows: the line's values as constants, a pixel's as inputs"
  (let ((p *p2*))
    (pixel-begin)
    (set-nodes (x (judge-x)) (bg 0 (judge-input 0)) (bg 1 (judge-input 1)) (bg 2 (judge-input 2)) (bg 3 (judge-input 3))
               (o-col (judge-input 4)) (o-prio (judge-input 5)) (o-kind (judge-input 6)) (o-alpha (judge-input 7)) (o-win (judge-input 8))
               (y (judge-input 9)) (on (judge-input 10)) (backdrop (judge-input 11)) (evy (pixel-const (p2-evy p)))
               (winin (pixel-const (p2-winin p))) (winout (pixel-const (p2-winout p)))
               (win-h 0 (pixel-const (aref (p2-win-h p) 0))) (win-h 1 (pixel-const (aref (p2-win-h p) 1)))
               (win-v 0 (pixel-const (aref (p2-win-v p) 0))) (win-v 1 (pixel-const (aref (p2-win-v p) 1))))
    (dotimes (k (p2-steps p)) (p2-nodes (aref (p2-program p) k) *p2-nodes*))
    (unless (= *pixel-why* 0)
      (host-write-string "nds2d: the program is no graph, ") (host-write-udec *pixel-why*) (host-newline)))
  (aref *p2-nodes* (pixel-register p2-nodes out)))

(define-judge ds-2d-pixel :size (256 192) :states *p2-states* :lines *p2-lines*
  :state ((some-state))
  :line ((y) (some-line y))
  :say ((say-state))
  :today ((x y) (aref (e2d-shown (engine)) x))
  :made ((x y) (by-program x))
  :graph ((graph))
  :without (length (isa-insn-list 'p2)))

(define-entry main "main" ()
  (fill-memories)
  (if (= (ds-2d-pixel) 0) 0 1))
