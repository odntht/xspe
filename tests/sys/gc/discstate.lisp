;;;; discstate.lisp - a save state made with a disc in, loaded by another run, which reads its own image after it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Lowered only (discstate.cmake runs it once for each process): discstate save|load IMAGE KIND ROOM --load-state STATE
;;;;   KIND  how IMAGE is stored: 0 WIA, 1 RVZ, 2 RVZ with Zstandard, 3 not at all
;;;;   ROOM  how many KiB the run takes from the stage first, so that its buffers lie elsewhere
;;;; save: reads the disc's end and saves. load: reads its start, loads, and reads the whole disc, which must be the disc.

(in-package :sys.gc)

(define-state :packages (:sys.gc))      ; as main.lisp's, without the version, which is the run interface's
(define-host-setting "LOAD_STATE" "FILE" "the state's file, for this test's save and its load")
(defhost host-state-save () s32 -1)
(defhost host-state-load () s32 -1)

(defun arg-word (i ea)
  "argument I at EA -> its length"
  (declare (type u32 i ea))
  (wrap 32 (max 0 (host-arg i ea 200))))
(defun arg-number (i)
  (declare (type u32 i))
  (let* ((b (stage-alloc 256)) (n (arg-word i b)) (v 0))
    (declare (type u32 b n v))
    (dotimes (k n) (setq v (+ (* v 10) (- (mem-read 8 (+ b k)) 48))))
    v))

(defun disc-in (name n kind)
  "the disc stored as KIND in the file NAME, and mounted"
  (declare (type u32 name n kind))
  (let* ((iso (stage-alloc #x10040)) (f (stage-alloc #x10440)) (size #x10020) (h 0))
    (declare (type u32 iso f size) (type s32 h))
    (test-iso iso)
    (if (= kind 3) (setq f iso) (setq size (test-container f iso kind)))
    (setq h (host-file-create name n))
    (when (or (< h 0) (/= (host-file-write (wrap 32 h) 0 f size) size)) (say 0 "the image could not be written"))
    (di-mount-handle h size)
    (say 0 "disc: kind " (udec kind) ", " (udec *di-size*) " bytes")))

(defun disc-read (off len)
  "LEN bytes of the disc from OFF to 20000h -> how many of them are not the disc's"
  (declare (type u32 off len))
  (let ((iso (stage-alloc #x10040)) (bad 0))
    (declare (type u32 iso bad))
    (test-iso iso)
    (dotimes (i len) (mem-write 8 (+ #x20000 i) #x77))
    (when (/= (di-dma-read off #x20000 len) 0) (return-from disc-read #xFFFFFFFF))
    (dotimes (i len) (when (/= (mem-read 8 (+ #x20000 i)) (mem-read 8 (+ iso off i))) (setq bad (+ bad 1))))
    bad))

(define-entry main "main" ()
  (let* ((word (stage-alloc 256)) (name (stage-alloc 256)) (n 0) (save 0) (kind (arg-number 2)) (room (arg-number 3)))
    (declare (type u32 word name n save kind room))
    (arg-word 0 word)
    (setq save (if (= (mem-read 8 word) 115) 1 0) n (arg-word 1 name))
    (when (> room 0) (stage-alloc (* 1024 room)))
    (gc-reset)
    (disc-in name n kind)
    (if (= save 1)
        (progn
          (say 0 "end of the disc: " (udec (disc-read #x9000 #x7000)) " bytes wrong")
          (setq *insns* 1234567)
          (state-note)
          (say 0 "saved: " (dec (host-state-save))))
        (let ((work *rvz-work*))
          (declare (type u32 work))
          (say 0 "start of the disc: " (udec (disc-read 0 #x4000)) " bytes wrong")
          (say 0 "loaded: " (dec (host-state-load)) ", instructions " (udec *insns*))
          (state-loaded)
          (if (= work *rvz-work*) (say 0 "its buffers where they were") (say 0 "its buffers elsewhere"))
          (say 0 "the disc after it: " (udec (disc-read 0 #x10000)) " bytes wrong, then its end " (udec (disc-read #x9000 #x7000)))))))
