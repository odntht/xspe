;;;; device.lisp - the MC6847's picture made by a graphics chip (src/present/pixelpicture.lisp), against its instructions run here.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every set of the pins (32 programs), each with a random memory and a random start of the picture: the hash of the
;;;; host's pixels against that of VDG-STEP's. mc6847_pixel holds those against the two machines. The host is whichever
;;;; the test loads: the build's Vulkan device with the whole picture (large.lisp), the software one evaluated with a part
;;;; of it (small.lisp).

(in-package :isel)
(macrolet ((nodes () (written-pixel-nodes 'core::mc6847-vdg-nodes 'isa.mc6847:vdg))) (nodes))

(in-package :mc6847-device-test)

(declaim (type vdg *vdg*) (type u32 *pins* *seed* *start*))
(defvar *vdg* (make-vdg))
(defparameter *pins* 0)
(defparameter *seed* 1)
(defparameter *start* 0)
(defun random-below (n)
  (declare (type u32 n))
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (mod (ash *seed* -8) n))

(define-picture-rows vdg-rows
  :isa isa.mc6847:vdg :step isa.mc6847:vdg-step :state (isa.mc6847:make-vdg)
  :size (+shown-w+ +shown-h+) :x isa.mc6847::x :y isa.mc6847::y :colour isa.mc6847::rgb
  :program (3 k (aref (vdg-program *vdg*) k))
  :values ((isa.mc6847::row (vdg-row *vdg*)))
  :memories ((isa.mc6847::memory 65536 i (aref (vdg-memory *vdg*) i) :page 512)
             (isa.mc6847::palette 16 i (vdg-colour i))))
(define-pixel-picture vdg-picture :nodes core::mc6847-vdg-nodes :rows vdg-rows)

(defun row-of (y) "a start of its own for each line" (declare (type u32 y)) (wrap 16 (+ *start* (* y 77))))
(defun vdg-made (x y)
  (declare (type u32 x y))
  (setf (vdg-x *vdg*) x (vdg-y *vdg*) y (vdg-row *vdg*) (row-of y))
  (dotimes (k +vdg-steps+) (vdg-step *vdg* (aref (vdg-program *vdg*) k)))
  (vdg-rgb *vdg*))
(define-picture-hash vdg-hash (+ +shown-w+ (ash +shown-h+ 16)) (x y) (vdg-made x y))

(define-entry main "main" ()
  (if (/= (present-open +shown-w+ +shown-h+ 2) 0)
      (progn (host-write-string "SKIP: no device") (host-newline))
      (let ((differ 0) (unmade 0))
        (declare (type u32 differ unmade))
        (dotimes (i 16) (setf (aref (vdg-palette *vdg*) i) (vdg-colour i)))
        ;; twice round: the second time each program is there already, with another memory
        (dotimes (k 64)
          (setq *pins* (ash (logand k 31) 3))
          (setq *start* (random-below 65536))
          (dotimes (i 65536) (setf (aref (vdg-memory *vdg*) i) (random-below 256)))
          (vdg-assemble *vdg* *pins*)
          (dotimes (y +shown-h+) (setf (vdg-row *vdg*) (row-of y)) (vdg-rows-line y))
          (setq *picture-hash-made* 0 *picture-hash-due* 1)
          (if (or (= (vdg-picture) 0) (= *picture-hash-made* 0))
              (setq unmade (+ unmade 1))
              (let ((want (vdg-hash)))
                (declare (type u64 want))
                (unless (= want *picture-hash-made*)
                  (when (= differ 0)
                    (host-write-string "the pins ") (host-write-hex *pins* 2) (host-write-string ": the device's ") (host-write-hex *picture-hash-made* 16)
                    (host-write-string ", here ") (host-write-hex want 16) (host-newline))
                  (setq differ (+ differ 1))))))
        (host-write-string "64 pictures of 32 programs: ") (host-write-udec differ) (host-write-string " differ, ")
        (host-write-udec unmade) (host-write-string " not made") (host-newline)
        (present-close))))
