;;;; mtlcleargpu.lisp - live Apple GPU test for masked colour clear (present-clear-masked) and integer targets.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(declaim (type core:gfx *mtl-clear-gfx*))
(defvar *mtl-clear-gfx* (make-gfx))

(define-entry main "main" ()
  (let ((rc (present-open 64 64 2)))
    (declare (type s32 rc))
    (when (< rc 0)
      (host-write-string "FAIL: present-open") (host-newline)
      (return-from main 1))
    (let* ((p *present*)
           (g *mtl-clear-gfx*)
           (fmt (mtl-value MTLPixelFormatRGBA8Unorm)))
      (setf (gfx-ref g color-target count) 1
            (gfx-ref g pass width) 64
            (gfx-ref g pass height) 64
            (gfx-ref g attachment 0 address) #x20000000
            (gfx-ref g color-target 0 format) fmt
            (gfx-ref g clear aspects) 1
            (gfx-ref g clear attachment) 0
            (gfx-ref g clear write-mask) #xF
            (gfx-ref g clear r) 0.0
            (gfx-ref g clear g) 1.0
            (gfx-ref g clear b) 0.0
            (gfx-ref g clear a) 1.0
            (gfx-ref g clear x) 0
            (gfx-ref g clear y) 0
            (gfx-ref g clear width) 64
            (gfx-ref g clear height) 64)
      ;; Full clear to green (0, 255, 0, 255) -> #x00FF00FF
      (present-clear p g)
      ;; Masked clear of R and B (#x5) with (1, 0, 1, 0) -> preserves G and A -> #xFFFFFFFF
      (setf (gfx-ref g clear write-mask) #x5
            (gfx-ref g clear r) 1.0
            (gfx-ref g clear g) 0.0
            (gfx-ref g clear b) 1.0
            (gfx-ref g clear a) 0.0)
      (present-clear p g)
      (let ((img (present-target p #x20000000 64 64 fmt)))
        (present-frame-end p img))
      (let ((px (host-mtlp-pixel 16 16)))
        (declare (type u32 px))
        (host-write-string "clearmask=#x") (host-write-hex px 8)
        (host-write-string " clears=") (host-write-udec (pr-clears p))
        (host-newline)
        (present-close)
        (when (or (/= px #xFFFFFFFF) (/= (pr-clears p) 2))
          (host-write-string "FAIL: clearmask mismatch") (host-newline)
          (return-from main 1)))))
  (unless (= (present-open 64 64 2) 0)
    (return-from main 1))
  ;; an integer target takes the register's bits as its value: R8Uint 7 and R8Sint -3, each alone and beside
  ;; a float target
  (let ((p *present*)
        (g *mtl-clear-gfx*)
        (u8u (mtl-value MTLPixelFormatR8Uint))
        (u8s (mtl-value MTLPixelFormatR8Sint)))
    (setf (gfx-ref g color-target 0 format) u8u
          (gfx-ref g attachment 0 address) #x21000000
          (gfx-ref g clear write-mask) #xF
          (gfx-ref g clear r) (bits-f32 7))
    (present-clear p g)
    (let ((a (present-target p #x21000000 64 64 u8u)))
      (present-frame-end p 0)
      (host-mtlp-wait)
      (host-mtlp-read-image a 64 64 0 1))
    (let ((got (host-mtlp-get 0 1)))
      (declare (type u32 got))
      (host-write-string "r8uint=") (host-write-udec got) (host-newline)
      (unless (= got 7) (host-write-string "FAIL: r8uint") (host-newline) (return-from main 1)))
    (present-frame p)
    (setf (gfx-ref g color-target count) 2
          (gfx-ref g color-target 1 format) u8s
          (gfx-ref g attachment 1 address) #x22000000
          (gfx-ref g clear attachment) 1
          (gfx-ref g clear r) (bits-f32 #xFFFFFFFD))
    (present-clear p g)
    (let ((b (present-target p #x22000000 64 64 u8s)))
      (present-frame-end p 0)
      (host-mtlp-wait)
      (host-mtlp-read-image b 64 64 0 1))
    (let ((got (host-mtlp-get 0 1)))
      (declare (type u32 got))
      (host-write-string "r8sint=") (host-write-udec got) (host-newline)
      (unless (= got 253) (host-write-string "FAIL: r8sint") (host-newline) (return-from main 1)))
    (host-write-string "integer clears=") (host-write-udec (pr-clears p))
    (host-write-string " skipped=") (host-write-udec (pr-skipped p))
    (host-newline)
    (present-close)
    (when (or (/= (pr-clears p) 2) (/= (pr-skipped p) 0))
      (host-write-string "FAIL: integer clear skipped") (host-newline)
      (return-from main 1)))
  0)
