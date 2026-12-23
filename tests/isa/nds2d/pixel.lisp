;;;; pixel.lisp - the instructions of a DS 2D pixel (src/isa/nds2d/pixel.lisp) against the line's own code, on random states.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The judge (tests/grv/judge.lisp): E2D-LINE makes a line of an engine whose registers, palette, OAM and VRAM are random,
;;;; and leaves the objects' dots and the 3D picture's behind it. From these the program makes the pixel again, run by
;;;; P2-STEP and as a graph (DEFINE-PIXEL-NODES), and gives what the engine showed. The compiled test
;;;; leaves out each instruction in turn, which must be missed. A window is on in about half of the
;;;; states, and a third are in mode 0. Engine A has the 3D picture as background 0 in half of its states.
;;;;
;;;; Then the same for the GBA's display, whose instructions are the DS's or its own.
;;;;
;;;; Not in it: how an object's dot is made, the display modes, the capture and the master brightness.

(in-package :isa.nds2d)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (import '(isel::define-judge isel::judge-random isel::judge-below isel::judge-in isel::judge-input isel::judge-x isel::judge-left-out-p
            core::define-pixel-nodes core::pixel-registers core::pixel-register core::pixel-begin core::pixel-const core::*pixel-why*)))

(declaim (type (simple-array (unsigned-byte 8) (655360)) *vr*) (type (simple-array (unsigned-byte 8) (2048)) *pr* *or*)
         (type e2d *a* *b* *g*) (type p2 *p2*) (type u32 *engine* *picture*))
(defvar *vr* (make-array 655360 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *pr* (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *or* (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *a* (make-e2d))
(defvar *b* (make-e2d :id 1))
(defvar *g* (make-e2d :agb 1))
(defvar *p2* (make-p2))
(defvar *engine* 0)
(defvar *picture* 0)
(define-decoder p2-number p2)

(defmacro engine () "0 and 1 the DS's engines, 2 the GBA's display" '(case *engine* (0 *a*) (1 *b*) (t *g*)))

;; each judge leaves out the instructions of its own machine, the K-th of them the K-th time
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *ds-alone* '("PICTURE" "EXTENDED" "HOLD-BITMAP" "HOLD-LARGE" "MAP-TURNED-WIDE" "DIRECT-2" "DIRECT-3")
    "how the names begin of what the GBA has not")
  (defun kind-numbers (agb)
    "the numbers of the instructions that the GBA (AGB true) or the DS has"
    (let* ((names (mapcar (lambda (i) (symbol-name (core::insn-name i))) (isa-insn-list 'p2)))
           (own (lambda (n) (and (> (length n) 4) (string= (subseq n (- (length n) 4)) "-AGB"))))
           (ds (lambda (n) (or (member (concatenate 'string n "-AGB") names :test #'string=)
                               (some (lambda (a) (and (>= (length n) (length a)) (string= (subseq n 0 (length a)) a))) *ds-alone*)))))
      (loop for n in names for k from 0
            when (if agb (or (funcall own n) (not (funcall ds n))) (not (funcall own n)))
              collect k))))
(defmacro place-among (number agb)
  `(case ,number ,@(loop for n in (kind-numbers agb) for k from 0 collect `(,n ,k)) (t 255)))

;;; the board's memories: the VRAM (engine B has 128 KiB for its backgrounds), the palettes, OAM, and a 3D picture that is a hash of its place

(defun e2d-vram (e width space offset)
  (declare (type e2d e) (type u8 width space) (type u32 offset))
  (let ((at (cond ((= space +sp-bg+) offset) ((= space +sp-obj+) (+ #x80000 (logand offset #x1FFFF)))
                  (t (+ #x80000 (logand (+ (* space #x8000) offset) #x1FFFF))))))
    (declare (type u32 at))
    (when (and (= space +sp-bg+) (>= offset (cond ((= (e2d-agb e) 1) #x18000) ((= (e2d-id e) 0) #x80000) (t #x20000)))) (return-from e2d-vram 0))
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
  (e2d-reset *a* 0) (e2d-reset *b* 1) (e2d-reset *g* 0)
  (dotimes (i 655360) (setf (aref *vr* i) (judge-below 256)))
  nil)

(defun some-state (engine)
  (declare (type u32 engine))
  (setq *engine* engine *picture* (wrap 32 (judge-random)))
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
        (e2d-io-write e 32 (+ at 8) (wrap 32 (- (judge-below #x8000) #x2000)))
        (e2d-io-write e 32 (+ at 12) (wrap 32 (- (judge-below #x8000) #x2000)))))
    ;; mode 0, whose four backgrounds are all text, in a third of the states
    (e2d-io-write e 32 0 (logior #x10000 (if (= (judge-below 4) 0) 0 (judge-below 8))
                                 (logand (judge-random) (if (= (judge-below 2) 0) #xFC78FF78 #xFC781F78))
                                 (if (= (judge-below 32) 0) #x80 0)
                                 ;; the extended palettes, in three states of four
                                 (if (= (judge-below 2) 0) #x40000000 0)))
    (e2d-io-write e 16 #x6C 0)
    (p2-bind *p2* e)
    (p2-assemble *p2* e 0))
  nil)

(defun some-line (y)
  "the line by the engine's own code, and its dots as the pixels' inputs: 0-3 the backgrounds', 4 the objects'"
  (declare (type u32 y))
  (let ((e (engine)))
    (declare (type e2d e))
    ;; first the values, since the line moves the rotated backgrounds' points on
    (p2-assemble *p2* e y)
    (e2d-line e y)
    (dotimes (x 256)
      ;; the 3D picture's dot alone is given: the others are the program's to make
      (dotimes (n 4) (setf (judge-in n x) (if (= (p2-ground e n) 6) (bgl n x) 0)))
      (setf (judge-in 4 x) (aref (e2d-o-col e) x) (judge-in 5 x) (aref (e2d-o-prio e) x) (judge-in 6 x) (aref (e2d-o-kind e) x)
            (judge-in 7 x) (aref (e2d-o-alpha e) x) (judge-in 8 x) (aref (e2d-o-win e) x)
            (judge-in 9 x) y (judge-in 10 x) (bit-field (e2d-dispcnt e) 8 4)
            (judge-in 11 x) (p2-backdrop *p2*))
      (dotimes (m 2)
        (setf (judge-in (+ 12 m) x) (aref (p2-ref-x *p2*) m) (judge-in (+ 14 m) x) (aref (p2-ref-y *p2*) m)))))
  nil)

(defun by-program (x)
  (declare (type u32 x))
  (let ((p *p2*))
    (setf (p2-x p) x (p2-o-col p) (judge-in 4 x) (p2-o-prio p) (judge-in 5 x) (p2-o-kind p) (judge-in 6 x)
          (p2-o-alpha p) (judge-in 7 x) (p2-o-win p) (judge-in 8 x))
    (dotimes (n 4) (setf (aref (p2-bg p) n) (judge-in n x)))
    (dotimes (k (p2-steps p))
      (let ((w (aref (p2-program p) k)))
        (unless (judge-left-out-p (let ((n (wrap 32 (p2-number w)))) (if (= *engine* 2) (place-among n t) (place-among n nil))))
          (p2-step p w))))
    (p2-out p)))

(defun say-state ()
  (let ((e (engine)))
    (host-write-string "  engine ") (host-write-string (case *engine* (0 "A") (1 "B") (t "of the GBA")))
    (host-write-string ", DISPCNT ") (host-write-hex (e2d-dispcnt e) 8)
    (host-write-string ", BLDCNT and BLDALPHA ") (host-write-hex (reg32 e #x50) 8)
    (host-write-string ", WININ and WINOUT ") (host-write-hex (reg32 e #x48) 8) (host-newline))
  nil)

;;; ---- the graph --------------------------------------------------------------------------------------

;; the graph's memory: the program's VRAM from 0, the extended palettes from 80000h, the palettes from 88000h
(defun isel::judge-memory (addr)
  (declare (type u32 addr))
  (let ((i (logand (ash addr -1) (lognot 1))) (p *p2*))
    (declare (type u32 i))
    (cond ((< i #x40000) (logior (aref (p2-vram p) i) (ash (aref (p2-vram p) (+ i 1)) 16)))
          ((< i #x44000) (logior (aref (p2-extended p) (- i #x40000)) (ash (aref (p2-extended p) (- i #x3FFFF)) 16)))
          ((< i #x44400) (logior (aref (p2-palette p) (- i #x44000)) (ash (aref (p2-palette p) (- i #x43FFF)) 16)))
          (t 0))))
(defun halfword-node (from place)
  (declare (type u32 from place))
  (let ((at (grv "add" (grv "const" :imm from) (grv "shl" place (grv "const" :imm 1)))))
    (declare (type u32 at))
    (grv "and" (grv "shr" (isel::judge-load at) (grv "shl" (grv "and" at (grv "const" :imm 2)) (grv "const" :imm 3)))
         (grv "const" :imm 65535))))
(defmacro p2-word (memory place)
  `(halfword-node ,(cond ((core::same-name-p memory 'vram) 0) ((core::same-name-p memory 'extended) #x80000)
                         ((core::same-name-p memory 'palette) #x88000) (t (error "no memory ~S" memory)))
                  ,place))
(define-pixel-nodes p2-nodes p2 :read p2-word)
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
               (win-on (pixel-const (p2-win-on p))) (bldcnt (pixel-const (p2-bldcnt p))) (bldalpha (pixel-const (p2-bldalpha p)))
               (bgcnt 0 (pixel-const (aref (p2-bgcnt p) 0))) (bgcnt 1 (pixel-const (aref (p2-bgcnt p) 1)))
               (bgcnt 2 (pixel-const (aref (p2-bgcnt p) 2))) (bgcnt 3 (pixel-const (aref (p2-bgcnt p) 3)))
               (mosaic-w (pixel-const (p2-mosaic-w p))) (mosaic-h (pixel-const (p2-mosaic-h p)))
               (tiles-at (pixel-const (p2-tiles-at p))) (maps-at (pixel-const (p2-maps-at p)))
               (engine-b (pixel-const (p2-engine-b p)))
               (hofs 0 (pixel-const (aref (p2-hofs p) 0))) (hofs 1 (pixel-const (aref (p2-hofs p) 1)))
               (hofs 2 (pixel-const (aref (p2-hofs p) 2))) (hofs 3 (pixel-const (aref (p2-hofs p) 3)))
               (vofs 0 (pixel-const (aref (p2-vofs p) 0))) (vofs 1 (pixel-const (aref (p2-vofs p) 1)))
               (vofs 2 (pixel-const (aref (p2-vofs p) 2))) (vofs 3 (pixel-const (aref (p2-vofs p) 3)))
               (ref-x 0 (judge-input 12)) (ref-x 1 (judge-input 13)) (ref-y 0 (judge-input 14)) (ref-y 1 (judge-input 15))
               (pa 0 (pixel-const (aref (p2-pa p) 0))) (pa 1 (pixel-const (aref (p2-pa p) 1)))
               (pc 0 (pixel-const (aref (p2-pc p) 0))) (pc 1 (pixel-const (aref (p2-pc p) 1))) (frame (pixel-const (p2-frame p)))
               (win-h 0 (pixel-const (aref (p2-win-h p) 0))) (win-h 1 (pixel-const (aref (p2-win-h p) 1)))
               (win-v 0 (pixel-const (aref (p2-win-v p) 0))) (win-v 1 (pixel-const (aref (p2-win-v p) 1))))
    (dotimes (k (p2-steps p)) (p2-nodes (aref (p2-program p) k) *p2-nodes*))
    (unless (= *pixel-why* 0)
      (host-write-string "nds2d: the program is no graph, ") (host-write-udec *pixel-why*) (host-newline)))
  (aref *p2-nodes* (pixel-register p2-nodes out)))

(define-judge ds-2d-pixel :size (256 192) :states *p2-states* :lines *p2-lines*
  :state ((some-state (judge-below 2)))
  :line ((y) (some-line y))
  :say ((say-state))
  :today ((x y) (aref (e2d-shown (engine)) x))
  :made ((x y) (by-program x))
  :graph ((graph))
  :without (and *p2-without* (length (kind-numbers nil))))
(define-judge gba-2d-pixel :size (240 160) :states *p2-states* :lines *p2-lines*
  :state ((some-state 2))
  :line ((y) (some-line y))
  :say ((say-state))
  :today ((x y) (aref (e2d-shown (engine)) x))
  :made ((x y) (by-program x))
  :graph ((graph))
  :without (and *p2-without* (length (kind-numbers t))))

(define-entry main "main" ()
  (fill-memories)
  (if (= (+ (ds-2d-pixel) (gba-2d-pixel)) 0) 0 1))
