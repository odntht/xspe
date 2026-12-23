;;;; am3dclear.lisp - the raw AMD 3D presenter's clears (src/present/am3d.lisp) on this machine's card, in steps.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; amdgpu_clear_hw_gfx902_1 and _2 (tests.cmake): skipped where the card is not of the test's model. A program that starts
;;;; with too few registers has hung a Vega, so that step 1 is one dispatch and nothing else: 64 x 16 pixels into memory
;;;; that the processor reads. Step 2 is two clears in one submission, colour and depth in the card's own memory, 640 x 480,
;;;; and their copies. Every word is compared, and so is the first one past the end.

(in-package :present)

(defun am3dclear-wrong (words value what)
  "words of the readback buffer that are not VALUE, said as WHAT"
  (declare (type u32 words value) (type string what))
  (let ((m (aref (amdgpu-bo-map (am-device)) *am3d-bo-rb*)) (bad 0))
    (declare (type u32 m bad))
    (dotimes (i words) (unless (= (host-amdgpu-map-read32 m (* 4 i)) value) (setq bad (+ bad 1))))
    (unless (= (host-amdgpu-map-read32 m (* 4 words)) #xA5A5A5A5) (setq bad (+ bad 1)))
    (host-write-string what) (host-write-string ": words ") (host-write-udec words) (host-write-string ", wrong ") (host-write-udec bad)
    (host-newline)
    bad))
(defun am3dclear-mark (words)
  (declare (type u32 words))
  (dotimes (i (+ words 1)) (host-amdgpu-map-write32 (aref (amdgpu-bo-map (am-device)) *am3d-bo-rb*) (* 4 i) #xA5A5A5A5))
  nil)

(defun am3dclear-one ()
  (let ((rb (aref (amdgpu-bo-va (am-device)) *am3d-bo-rb*)))
    (declare (type u64 rb))
    (am3dclear-mark 1024)
    (when (or (= (am3d-dispatch-2d *am3d-clear-va* *am3d-clear-vgprs* 2 16 rb 0 0 0 0 0 0 64 16 64 #x11223344 0 15) 0) (= (am3d-flush) 0))
      (return-from am3dclear-one 1))
    (am3dclear-wrong 1024 #x11223344 "one clear")))

(defun am3dclear-two ()
  (let ((rb (aref (amdgpu-bo-va (am-device)) *am3d-bo-rb*)) (c (aref (amdgpu-bo-va (am-device)) *am3d-bo-color*))
        (z (aref (amdgpu-bo-va (am-device)) *am3d-bo-depth*)) (bad 0))
    (declare (type u64 rb c z) (type u32 bad))
    (am3dclear-mark 307200)
    (when (or (= (am3d-dispatch-2d *am3d-clear-va* *am3d-clear-vgprs* 20 480 c 0 0 0 0 0 0 640 480 640 #x55667788 0 15) 0)
              (= (am3d-dispatch-2d *am3d-clear-va* *am3d-clear-vgprs* 20 480 0 z 0 0 0 0 0 640 480 640 0 #x00FFFFFF 16) 0)
              (= (am3d-copy-chunked c rb 307200) 0))
      (return-from am3dclear-two 1))
    (setq bad (am3dclear-wrong 307200 #x55667788 "colour"))
    (am3dclear-mark 307200)
    (when (= (am3d-copy-chunked z rb 307200) 0) (return-from am3dclear-two (+ bad 1)))
    (+ bad (am3dclear-wrong 307200 #x00FFFFFF "depth"))))

(define-entry main "main" ()
  (when (/= (present-open 64 64 2) 0) (host-write-string "no screen: amdgpu_clear_hw: FAIL") (host-newline) (return-from main nil))
  (when (= (present-am-gpu) 0) (host-write-string "SKIP: the card is not of this model") (host-newline) (present-close) (return-from main nil))
  (let ((good 0))
    (declare (type u32 good))
    (when (= (am3d-open) 1)
      (host-write-string "clear: VGPRs ") (host-write-udec *am3d-clear-vgprs*) (host-write-string ", RSRC1 ")
      (host-write-hex (isa.rdna::rdna-compute-rsrc1 *am3d-clear-vgprs* 104 +am3d-float-mode+) 8) (host-newline)
      (when (= (if (= +am3dclear-step+ 1) (am3dclear-one) (am3dclear-two)) 0) (setq good 1)))
    (present-close)
    (host-write-string (if (= good 1) "amdgpu_clear_hw: PASS" "amdgpu_clear_hw: FAIL")) (host-newline))
  nil)
