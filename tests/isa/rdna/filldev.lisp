;;;; filldev.lisp - the amdgpu presenter's fill on the device, in steps of growing size, each timed and read back.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; rdna_fill_hw_gfx* (tests.cmake): skipped where the card is not of the test's model. Each step is run only when the one before it held its value: 5 x 3 pixels (one group), 512 x 512
;;;; (one submission), 1280 x 720 (one submission), 4096 x 2048 (two, of 1024 rows: the target's size), then a
;;;; frame of 16 clears of 64 x 64 at their own places in one submission, then a guest's own programs between clears.
;;;; Each step checks every pixel it wrote and the pixel past the last.

(in-package :present)

(defhost host-time-usec ((clock u32)) u64 0)

(defun filldev-step (w h v)
  "a W x H fill at guest 10000h, rows 4 W bytes apart: 1 when every pixel holds V and the one past the last
   does not"
  (declare (type u32 w h v))
  (let ((t0 (host-time-usec 0)) (ok 0) (bad 0) (end (+ #x10000 (* 4 w h))))
    (declare (type u64 t0) (type u32 ok bad end))
    (mem-write 32 end 0 :le)
    (setq ok (present-am-fill-guest #x10000 (* 4 w) w h v))
    (when (= ok 1) (setq ok (present-am-submit)))   ; the frame's end
    (let ((t1 (host-time-usec 0)))
      (declare (type u64 t1))
      (dotimes (i (* w h))
        (unless (= (mem-read 32 (+ #x10000 (* 4 i)) :le) v) (setq bad (+ bad 1))))
      (host-write-string "fill ") (host-write-udec w) (host-write-string " x ") (host-write-udec h)
      (host-write-string ": ") (host-write-udec ok)
      (host-write-string ", ") (host-write-udec (- t1 t0)) (host-write-string " us, wrong ")
      (host-write-udec bad) (host-write-string ", past ")
      (host-write-hex (mem-read 32 end :le) 8)
      (host-newline))
    (if (and (= ok 1) (= bad 0) (= (mem-read 32 end :le) 0)) 1 0)))

(defun filldev-frame ()
  "16 clears of 64 x 64 in one frame (a 256 x 256 picture, rows 1024 bytes apart, at guest 20000h), one
   submission: each block's value read back"
  (let ((j *am-jobs*) (bad 0) (t0 (host-time-usec 0)))
    (declare (type u64 j t0) (type u32 bad))
    (dotimes (b 16)
      (present-am-fill-guest (+ #x20000 (* (floor b 4) 64 1024) (* (mod b 4) 256)) 1024 64 64 (+ #x01010101 b)))
    (present-am-submit)
    (let ((t1 (host-time-usec 0)))
      (declare (type u64 t1))
      (dotimes (y 256)
        (dotimes (x 256)
          (unless (= (mem-read 32 (+ #x20000 (* y 1024) (* x 4)) :le) (+ #x01010101 (* 4 (floor y 64)) (floor x 64)))
            (setq bad (+ bad 1)))))
      (host-write-string "frame of 16 clears: submissions ") (host-write-udec (- *am-jobs* j))
      (host-write-string ", ") (host-write-udec (- t1 t0)) (host-write-string " us, wrong ") (host-write-udec bad)
      (host-newline))
    (if (= bad 0) 1 0)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun filldev-product ()
    "the program: the arguments' first address, the io words' (two inputs, then the result), and the inputs' product"
    (flet ((load2 (to from)
             (cond ((>= (rdna-gfx) 11) (error "filldev: no program for this model"))
                   ((< (rdna-gfx) 10) (am-enc 's_load_dwordx2 :sdata to :sbase (ash from -1) :offset 0 :imm 1))
                   (t (am-enc 's_load_dwordx2 :sdata to :sbase (ash from -1) :offset 0 :soffset +src-null+))))
           (settle () (am-enc 's_waitcnt :simm16 0)))
      (append (load2 4 0) (settle) (load2 6 4) (settle)
              (am-enc 's_mul_i32 :sdst 8 :ssrc0 6 :ssrc1 7)
              (am-enc 'v_mov_b32 :vdst 1 :src0 8) (am-enc 'v_mov_b32 :vdst 2 :src0 (rdna-inline-operand 0))
              (am-enc 'global_store_dword :addr 2 :data 1 :saddr 4 :offset 8) (settle) (am-enc 's_endpgm)))))
(declaim (type (simple-array u32 (768)) *filldev-code*) (type (simple-array u32 (8)) *filldev-in*))
(defvar *filldev-in* (make-array 8 :element-type 'u32 :initial-element 0))
(defmacro filldev-code ()
  (let ((w (filldev-product)))
    `(progn (defconstant +filldev-code+ ,(length w))
            (defvar *filldev-code* (make-array 768 :element-type 'u32 :initial-contents ',(append w (loop repeat (- 768 (length w)) collect 0)))))))
(filldev-code)
(defun filldev-compute ()
  "a guest's own program, 32 times, each behind a clear of the same frame that covers its result: the guest's order"
  (let ((bad 0) (t0 (host-time-usec 0)))
    (declare (type u32 bad) (type u64 t0))
    (dotimes (i 32)
      (setf (aref *filldev-in* 0) (+ i 3) (aref *filldev-in* 1) (+ 1000 (* 7 i)))
      (unless (and (= (present-am-fill-guest #x18000 64 16 1 #xEEEEEEEE) 1)
                   (= (present-am-compute *filldev-code* +filldev-code+ 4 #xC0 *filldev-in* 2 (wrap 32 (+ #x18000 (* 4 (logand i 15))))) 1))
        (setq bad (+ bad 1)))
      (dotimes (k 16)
        (unless (= (mem-read 32 (+ #x18000 (* 4 k)) :le) (if (= k (logand i 15)) (* (+ i 3) (+ 1000 (* 7 i))) #xEEEEEEEE))
          (setq bad (+ bad 1)))))
    (host-write-string "32 programs of a guest, each behind a clear: ") (host-write-udec (- (host-time-usec 0) t0))
    (host-write-string " us, wrong ") (host-write-udec bad) (host-newline)
    (if (= bad 0) 1 0)))

(defun filldev-device ()
  "a buffer and work of the presenter's other files, which go to the driver by themselves: on the same open device"
  (let* ((g (am-device)) (b (am-bo 65536)) (ok 0) (t0 (host-time-usec 0)))
    (declare (type s32 b) (type u32 ok) (type u64 t0))
    (when (>= b 0)
      (dotimes (i 64) (host-amdgpu-map-write32 (aref (amdgpu-bo-map g) b) (wrap 64 (* 4 i)) +pm4-nop-1dw+))
      (setq ok (if (and (= (amdgpu-submit g (amdgpu-const "AMDGPU_HW_IP_COMPUTE") 0 b 64 (amdgpu-const "AMDGPU_IB_FLAG_EMIT_MEM_SYNC")) 1)
                        (= (amdgpu-wait-cs g (amdgpu-const "AMDGPU_HW_IP_COMPUTE") 0 1000) 1) (/= (amdgpu-seq (am-device)) 0))
                   1 0))
      (amdgpu-bo-free g b))
    (host-write-string "work by the driver's own calls on the same device: ") (host-write-udec ok)
    (host-write-string ", ") (host-write-udec (- (host-time-usec 0) t0)) (host-write-string " us") (host-newline)
    ;; and the card's calls go on after it
    (if (and (= ok 1) (= (filldev-step 64 64 #x13579BDF) 1)) 1 0)))

(define-entry main "main" ()
  (when (/= (present-open 64 64 2) 0) (host-write-string "no screen: rdna_fill_hw: FAIL") (host-newline) (return-from main nil))
  (when (= (present-am-gpu) 0) (host-write-string "SKIP: the card is not of this model") (host-newline) (present-close) (return-from main nil))
  (let ((good (if (and (= (filldev-step 5 3 #x44332211) 1) (= (filldev-step 512 512 #x55667788) 1)
                       (= (filldev-step 1280 720 #x99AABBCC) 1) (= (filldev-step 4096 2048 #x0F1E2D3C) 1)
                       (= (filldev-frame) 1) (= (filldev-compute) 1) (= (filldev-device) 1))
                  1 0)))
    (declare (type u32 good))
    (present-close)
    (host-write-string (if (= good 1) "rdna_fill_hw: PASS" "rdna_fill_hw: FAIL")) (host-newline))
  nil)
