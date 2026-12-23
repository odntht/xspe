;;;; fbpicture.lisp - the picture of a machine whose pixels lie finished in memory: where they lie and what they mean.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What a display controller does with them is src/isa/scanout/pixel.lisp's. A machine says the rest. (src/dev/video/fb is
;;;; such a surface as a device, for a display engine that is one itself: Tegra's.)
;;;;
;;;;   (define-fb-picture NAME
;;;;     :size (W H)              ; pixels a line and lines; the most there are, with :NOW
;;;;     :now (W H)               ; forms of the size, when the machine's program chooses it
;;;;     :format FORM             ; one of the formats of ISA.SCANOUT, +BLANK+ while nothing is shown
;;;;     :stride FORM             ; pixels from a line to the next, any number: lines past the room of +SCAN-ROOM+ words are black
;;;;     :word (I FORM))          ; the word of 32 bits I words after the picture's first pixel
;;;;
;;;;   (NAME-latch)               a new picture, by the controller's registers as they are now
;;;;   (NAME-pixel x y)           its pixel, #xRRGGBB. The memory is read when the first one is asked for
;;;;
;;;; and with :NODES CORE::SCANOUT-SCAN-NODES :ROWS NAME the machine's DEFINE-PICTURE-SHOW has the graphics chip make it.

(in-package :dev.video.fbpicture)

(defmacro define-fb-picture (name &key size now format stride word &aux (pixels `(min ,stride #xFFFFF)))
  (destructuring-bind (w h) (if now (loop for s in '("WIDE" "HIGH") collect (intern (format nil "*~A-~A*" name s))) size)
    `(progn
       (define-picture-rows ,name
         :isa isa.scanout:scan :step isa.scanout:scan-step :state (isa.scanout:make-scan)
         :size ,size ,@(when now `(:now ,now)) :x isa.scanout::x :y isa.scanout::y :colour isa.scanout::rgb
         :program (2 k (isa.scanout:scan-insn k ,format))
         :values ((isa.scanout::stride ,pixels))
         :memories ((isa.scanout::memory ,isa.scanout:+scan-room+ ,@word :words (isa.scanout:scan-words ,format (+ (* (the u32 ,pixels) (- ,h 1)) ,w)))))
       (defun ,(intern (format nil "~A-LATCH" name)) ()
         "a new picture, by the display controller's registers as they are now"
         (dotimes (y ,(if now (second now) h)) (,(intern (format nil "~A-LINE" name)) y))
         nil))))
