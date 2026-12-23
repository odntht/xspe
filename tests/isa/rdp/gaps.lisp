;;;; gaps.lisp - what the RDP's description does not do: each gap met by its own list, counted, said one time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after asm.lisp and draw.lisp: a new MAIN. Each case runs a
;;;; command list that meets one gap (src/isa/rdp/state.lisp, "what the
;;;; description does not do") and checks that the gap's count went up and
;;;; no other count moved; a second run of the same list counts again but
;;;; says nothing. The console lines ("rdp: ...") are in the golden file,
;;;; one for each gap.

(in-package :isa.rdp)

(declaim (type (simple-array (unsigned-byte 64) (8)) *before*))
(defvar *before* (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0))

(defun gap-mark ()
  (dotimes (g 8) (setf (aref *before* g) (rdp-gap-count *r* g)))
  nil)

(defun gap-check (name gap)
  "since GAP-MARK: GAP counted, no other gap"
  (declare (type u8 gap))
  (dotimes (g 8)
    (let ((moved (- (rdp-gap-count *r* g) (aref *before* g))))
      (if (= g gap)
          (check name (if (> moved 0) 1 0) 1)
          (check name moved 0))))
  (host-write-string name) (host-write-string ": counted") (host-newline)
  nil)

(defun gap-modes (modes)
  "a 16-bit image, the scissor, MODES, a combiner of the primitive colour alone"
  (declare (type u64 modes))
  (setup +fmt-rgba+ +siz-16+ 32 modes)
  (emit (c-combine 15 15 31 3 7 7 7 3))
  (emit (c-prim-color #x80808080)))

(defun case-gaps ()
  (dotimes (twice 2)
    ;; an opcode that is no command
    (gap-mark)
    (emit (op #x31)) (emit (op #x05))
    (run-list *r*)
    (gap-check "opcode 31h, 05h" +gap-opcode+)
    ;; Set Scissor with its interlace field on
    (gap-mark)
    (emit (logior (c-scissor 0 0 (* 4 32) (* 4 8)) (ash 1 25)))
    (run-list *r*)
    (gap-check "scissor field" +gap-field+)
    ;; the span registers
    (gap-mark)
    (check "span read" (rdp-span-read *r* 3) 0)
    (rdp-span-write *r* 1 1)
    (gap-check "span registers" +gap-span+)
    ;; the combiner's NOISE (colour A = 7)
    (gap-mark)
    (gap-modes +no-dither+)
    (emit (c-combine 7 15 31 7 7 7 7 3))
    (emit (c-fill-rect 0 0 (* 4 4) (* 4 2)))
    (emit (c-sync-full))
    (run-list *r*)
    (gap-check "noise" +gap-noise+)
    ;; texture LOD (other modes bit 48)
    (gap-mark)
    (gap-modes (logior +no-dither+ (ash 1 48)))
    (emit (c-fill-rect 0 0 (* 4 4) (* 4 2)))
    (emit (c-sync-full))
    (run-list *r*)
    (gap-check "texture LOD" +gap-lod+)
    ;; a colour image of 4-bit pixels
    (gap-mark)
    (setup +fmt-rgba+ +siz-16+ 32 +mode-fill+)
    (emit (c-color-image +fmt-rgba+ +siz-4+ 32 +fb+))
    (emit (c-fill-rect 0 0 (* 4 4) 0))
    (emit (c-sync-full))
    (run-list *r*)
    (gap-check "4-bit colour image" +gap-image4+)
    ;; copy mode into a 32-bit image
    (gap-mark)
    (setup +fmt-rgba+ +siz-32+ 16 +mode-copy+)
    (emit (c-tex-rect 0 0 0 (* 4 3) 0 0))
    (emit (c-tex-coords 0 0 #x1000 #x400))
    (emit (c-sync-full))
    (run-list *r*)
    (gap-check "copy mode, 32-bit image" +gap-copy32+)
    ;; a fill past RDRAM (4 MiB of it)
    (gap-mark)
    (setf (rdp-rdram-size *r*) #x400000)
    (emit (c-other-modes +mode-fill+))
    (emit (c-color-image +fmt-rgba+ +siz-16+ 32 #x500000))
    (emit (c-fill-rect 0 0 (* 4 3) 0))
    (emit (c-sync-full))
    (run-list *r*)
    (setf (rdp-rdram-size *r*) #x800000)
    (gap-check "past RDRAM" +gap-beyond+)))

(define-entry main "main" ()
  (setq *bad* 0)
  (rdp-reset *r*)
  (case-gaps)
  (host-write-string "failed checks ") (host-write-udec *bad*) (host-newline))
#-ctil (main)
