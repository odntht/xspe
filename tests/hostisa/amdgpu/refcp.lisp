;;;; refcp.lisp - the command processor of the reference kernel's cards: the packets of steps.lisp, on the blocks that a
;;;; submission names, and on those of its context's card that are always valid.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.rdna)

(defvar *cp-memory* nil "((address bytes map) ...) of the submission that runs")
(defun cp-block (address)
  (or (find-if (lambda (b) (<= (first b) address (+ (first b) (second b) -4))) *cp-memory*)
      (error "refcp: ~X lies in no block of this submission" address)))
(defun cp-read (address) (let ((b (cp-block address))) (host-amdgpu-map-read32 (third b) (- address (first b)))))
(defun cp-write (address v) (let ((b (cp-block address))) (host-amdgpu-map-write32 (third b) (- address (first b)) v)))

(defun cp-card-memory (handle bytes)
  "the card's own memory, which no program maps: a number no map has"
  (let ((n (+ #x100000 handle)))
    (unless (assoc n *amdgpu-ref-maps*)
      (setf (cdr (last *amdgpu-ref-maps*)) (list (cons n (make-array bytes :element-type '(unsigned-byte 8) :initial-element 0)))))
    n))
(defun cp-listed (cards)
  "the memory of the buffers whose handles the submission's list has, and of its own card's that need no list"
  (let ((context (amdgpu-ref-get (first (amdgpu-field "drm_amdgpu_cs_in" "ctx_id")) 4))
        (handles (loop for i below (amdgpu-ref-get (+ 320 (first (amdgpu-field "drm_amdgpu_bo_list_in" "bo_number"))) 4)
                       collect (amdgpu-ref-get (+ 512 (* 8 i)) 4))))
    (loop for g in cards
          append (loop for i below +amdgpu-max-bos+
                       when (and (= (aref (amdgpu-bo-alive g) i) 1) (or (member (aref (amdgpu-bo-handle g) i) handles)
                                      (and (= (amdgpu-ctx g) context) (= (aref (amdgpu-bo-always-valid g) i) 1))))
                         collect (list (aref (amdgpu-bo-va g) i) (aref (amdgpu-bo-bytes g) i)
                                       (if (= (aref (amdgpu-bo-map g) i) 0)
                                           (cp-card-memory (aref (amdgpu-bo-handle g) i) (aref (amdgpu-bo-bytes g) i))
                                           (aref (amdgpu-bo-map g) i)))))))

(defun cp-dispatch (registers groups)
  (flet ((address (reg shift) (ash (logior (gethash reg registers) (ash (gethash (+ reg 1) registers) 32)) shift)))
    (let ((program (address #x20C 8)) (arguments (address #x240 0)) (threads (gethash #x207 registers)) (wave (make-rdna)))
      (rdna-exec-reset-mem)
      (dolist (b *cp-memory*)
        (when (<= (second b) 4096)
          (rdna-exec-map-va (first b) (second b))
          (dotimes (i (ash (second b) -2)) (rdna-exec-mem-write32 (+ (first b) (* 4 i)) (host-amdgpu-map-read32 (third b) (* 4 i))))))
      (dotimes (i 64) (rdna-exec-prog-put i (cp-read (+ program (* 4 i)))))
      (rdna-exec-set-nprog 64)
      (dotimes (x groups)
        (let ((st (if (< (rdna-gfx) 10) (rdna-exec-dispatch-w64 wave x threads arguments) (rdna-exec-dispatch-w32 wave x threads arguments))))
          (unless (= st +rdna-exec-ended+) (error "refcp: the program stopped: ~D" st))))
      (dolist (b *cp-memory*)
        (when (<= (second b) 4096)
          (dotimes (i (ash (second b) -2)) (host-amdgpu-map-write32 (third b) (* 4 i) (rdna-exec-mem-read32 (+ (first b) (* 4 i))))))))))

(defun cp-run (cards ip at bytes)
  "the packets by the numbers of the public headers, and not by *RDNA-CP-PACKETS*"
  (declare (ignore ip))
  (let ((*cp-memory* (cp-listed cards)) (registers (make-hash-table)) (end (+ at bytes)))
    (flet ((address (at) (logior (cp-read at) (ash (cp-read (+ at 4)) 32))))
      (loop while (< at end)
            do (let* ((w (cp-read at)) (n (if (= w #xFFFF1000) 0 (+ 1 (ldb (byte 14 16) w)))) (body (+ at 4)))
                 (unless (= (ldb (byte 2 30) w) 3) (error "refcp: no packet of type 3: ~X" w))
                 (ecase (ldb (byte 8 8) w)
                   (#x10)
                   (#x37 (assert (= (ldb (byte 4 8) (cp-read body)) 5)) (cp-write (address (+ body 4)) (cp-read (+ body 12))))
                   (#x46)
                   (#x50 (let ((to (address (+ body 12))) (fill (= (ldb (byte 2 29) (cp-read body)) 2)))
                           (dotimes (i (ash (ldb (byte 26 0) (cp-read (+ body 20))) -2))
                             (cp-write (+ to (* 4 i)) (if fill (cp-read (+ body 4)) (cp-read (+ (address (+ body 4)) (* 4 i))))))))
                   (#x76 (loop for i from 1 below n do (setf (gethash (+ (cp-read body) i -1) registers) (cp-read (+ body (* 4 i))))))
                   (#x15 (cp-dispatch registers (cp-read body))))
                 (setq at (+ body (* 4 n)))))
      (assert (= at end)))))
