;;;; nvwords.lisp - every word that a raw NVIDIA presenter hands to the card, printed for a golden.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; nvrm_present_words and d3dkmt_nv_present_words run the same operations over their reference kernels. After each
;;;; one the GPFIFO entries that it added are read back from the card's memory, and with them the pushbuffers, the
;;;; QMDs that those launch and the constant buffer in front of each QMD.

(in-package :present)

(defun nvw-row (read32 va words)
  "Print WORDS words at VA by eights; a row of zeros is left out."
  (loop for i from 0 below words by 8
        for row = (loop for k from i below (min words (+ i 8)) collect (funcall read32 (+ va (* k 4))))
        unless (every #'zerop row)
          do (format t "    ~3,'0X:~{ ~8,'0X~}~%" (* i 4) row)))

(defun nvw-pushbuffer (read32 va words)
  "Print the pushbuffer at VA, and the constant buffer and the QMD of each launch in it."
  (format t "  pushbuffer ~X, ~D words~%" va words)
  (nvw-row read32 va words)
  (let ((i 0))
    (loop while (< i words) do
      (let* ((hdr (funcall read32 (+ va (* i 4))))
             (count (if (= (ldb (byte 3 29) hdr) 4) 0 (ldb (byte 13 16) hdr))))
        ;; SEND_PCAS_A of the compute subchannel: the QMD's address in units of 256 bytes
        (when (and (= (ldb (byte 3 13) hdr) 1) (= (ash (ldb (byte 12 0) hdr) 2) #x2B4) (> count 0))
          (let ((qmd (ash (funcall read32 (+ va (* (1+ i) 4))) 8)))
            (format t "  constants ~X~%" (- qmd #x100))
            (nvw-row read32 (- qmd #x100) 64)
            (format t "  qmd ~X~%" qmd)
            (nvw-row read32 qmd 64)))
        (incf i (1+ count))))))

(defun nvw-entries (read32 ring from to entries)
  "Print what the GPFIFO entries FROM (inclusive) to TO (exclusive) of the RING of ENTRIES entries point at."
  (loop until (= from to) do
    (let* ((lo (funcall read32 (+ ring (* from 8))))
           (hi (funcall read32 (+ ring (* from 8) 4))))
      (format t "  entry ~D: ~8,'0X ~8,'0X~%" from lo hi)
      (nvw-pushbuffer read32 (logior (logand lo #xFFFFFFFC) (ash (logand hi #xFF) 32)) (ldb (byte 21 10) hi)))
    (setq from (mod (1+ from) entries))))

(defun nvw-run (name read32 ring entries put clear draw fill-gpu)
  "Run the operations on the open presenter. PUT gives the ring's put, CLEAR and DRAW are the presenter's own,
FILL-GPU is the address of its fill kernel."
  (let ((g (make-gfx))
        (at (funcall put))
        (buf (present-nv-buf-gpu)))
    (flet ((step-of (what result)
             (format t "~A ~A: ~A~%" name what result)
             (let ((to (funcall put)))
               (nvw-entries read32 ring at to entries)
               (setq at to)))
           (target (address width height format)
             (setf (gfx-ref g pass width) width
                   (gfx-ref g pass height) height
                   (gfx-ref g attachment 0 address) address
                   (gfx-ref g attachment 0 pitch) 32
                   (gfx-ref g attachment 0 layout) 0
                   (gfx-ref g color-target 0 format) format)))
      (step-of "fill" (present-nv-fill-gpu buf 4 2 4 #xAABBCCDD #xFFFFFFFF))
      (step-of "fill under a mask" (present-nv-fill-gpu buf 2 1 4 #x00110022 #x00FF00FF))
      (step-of "fill 300 wide" (present-nv-fill-gpu buf 300 3 320 #x01020304 #xFFFFFFFF))
      ;; queued: three launches before one wait
      (step-of "three queued"
               (list (present-nv-compute-at fill-gpu 1 2 1 256 1 1 256 24 0 0)
                     (present-nv-compute-at fill-gpu 1 3 1 256 1 1 64 24 0 0)
                     (present-nv-compute-at fill-gpu 2 1 1 256 1 1 28 24 64 0)
                     (present-nv-sync)))
      (target #x20000 8 4 #x13000)
      (gfx-clear g 1 0 1.0 0.5 0.25 1.0 1.0 0 0 0 4 2)
      (step-of "clear" (progn (funcall clear *present* g) (mem-read 32 #x20000 :le)))
      (gfx-clear-masked g 1 0 #x5 0.0 1.0 0.0 1.0 1.0 0 0 0 2 1)
      (step-of "clear under a mask" (progn (funcall clear *present* g) (mem-read 32 #x20000 :le)))
      (target #x40000 16 4 #x13002)
      (gfx-clear g 1 0 1.0 0.0 0.0 1.0 1.0 0 0 0 4 2)
      (step-of "clear of 16 bits" (progn (funcall clear *present* g) (mem-read 32 #x40000 :le)))
      (loop for v in '(#xFF000010 #x00FF0020 #x0000FF30 #x80808040) for i from 0
            do (mem-write 32 (+ #x30000 (* i 4)) v :le))
      (step-of "blit" (list (present-nv-blit-guest #x31000 4 4 16 #x30000 2 2 8 #x13001 #x13000
                                                   0 #x8000 0 #x8000 #xFFFFFFFF)
                            (mem-read 32 #x31000 :le)))
      (target #x32000 8 8 #x13000)
      (setf (gfx-ref g blend 0 enable) 0
            (gfx-ref g blend 0 write-enable) 1
            (gfx-ref g blend 0 write-mask) #xF
            (gfx-ref g depth test) 0
            (gfx-ref g scissor 0 width) 8
            (gfx-ref g scissor 0 height) 8
            (gfx-ref g scissor 0 x) 0
            (gfx-ref g scissor 0 y) 0
            (gfx-ref g coordinates xy-fraction) 0
            (gfx-ref g coordinates uv-fraction) 0
            (gfx-ref g texture 0 enable) 0
            (gfx-ref g primitive topology) (gfx-code topology triangle-list)
            (gfx-ref g immediate count) 3
            (gfx-ref g immediate 0 x) 0 (gfx-ref g immediate 0 y) 0 (gfx-ref g immediate 0 color) #xFF0000FF
            (gfx-ref g immediate 1 x) 8 (gfx-ref g immediate 1 y) 0 (gfx-ref g immediate 1 color) #xFF00FF00
            (gfx-ref g immediate 2 x) 0 (gfx-ref g immediate 2 y) 8 (gfx-ref g immediate 2 color) #xFFFF0000)
      (step-of "triangle" (progn (funcall draw *present* g) (mem-read 32 #x32000 :le)))
      (setf (gfx-ref g primitive topology) (gfx-code topology rectangle-list)
            (gfx-ref g texture 0 enable) 1
            (gfx-ref g texture 0 layout) 0
            (gfx-ref g texture 0 address) #x30000
            (gfx-ref g texture 0 width) 2
            (gfx-ref g texture 0 height) 2
            (gfx-ref g texture 0 pitch) 8
            (gfx-ref g texture 0 format) #x13001
            (gfx-ref g immediate count) 2
            (gfx-ref g immediate 0 x) 4 (gfx-ref g immediate 0 y) 4
            (gfx-ref g immediate 0 u) 0 (gfx-ref g immediate 0 v) 0
            (gfx-ref g immediate 1 x) 8 (gfx-ref g immediate 1 y) 8
            (gfx-ref g immediate 1 u) 2 (gfx-ref g immediate 1 v) 2)
      (step-of "textured rectangle" (progn (funcall draw *present* g) (mem-read 32 (+ #x32000 144) :le)))
      ;; past the ring's sixteen places
      (step-of "six more fills"
               (loop for i from 1 to 6 collect (present-nv-fill-gpu buf i 1 8 i #xFFFFFFFF))))))
