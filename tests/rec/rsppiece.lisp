;;;; rsppiece.lisp - a piece of microcode between two events, run on an SPU and judged by where a kit's RSP came out.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A piece is (number kind instructions start end), START and END lists of (at a b c d), four doublewords each: at 000h
;;;; the scalars, 200h the pc's and the delay slot's state, 300h the vectors, 500h the accumulator, 520h its low slice and
;;;; the flags, 1000h DMEM, and in START 2000h IMEM. A build of its own writes them while a game runs; they are the game's
;;;; and stay out of the tree.
;;;;
;;;; An instruction that is for the caller (src/rec/genspu.lisp) is done by the RSP's own executor, with its delay slot,
;;;; and the SPU goes on behind it: PIECE-JUDGE says how many of the piece's instructions ran on the SPU, and which did not.

(in-package :rec)

(defun piece-put (cpu lines)
  "LINES into CPU, DMEM and IMEM"
  (dolist (l lines)
    (destructuring-bind (at . w) l
      (flet ((wide (k) (logior (ash (nth k w) 64) (nth (1+ k) w))))
        (cond ((< at #x200) (dotimes (i 4) (setf (aref (isa.mips::mips-gpr cpu) (+ (floor at 8) i)) (nth i w))))
              ((= at #x200)
               (let ((f (fourth w)))
                 (setf (isa.mips::mips-pc cpu) (first w) (isa.mips::mips-npc cpu) (second w) (isa.mips::mips-nnpc cpu) (third w)
                       (isa.mips::mips-bd cpu) (ldb (byte 8 0) f) (isa.mips::mips-jmp cpu) (ldb (byte 8 8) f)
                       (isa.mips::mips-ldr cpu) (ldb (byte 8 16) f))))
              ((< at #x500) (let ((r (floor (- at #x300) 16)))
                              (setf (aref (isa.mips::mips-rspvr cpu) r) (wide 0) (aref (isa.mips::mips-rspvr cpu) (1+ r)) (wide 2))))
              ((= at #x500) (setf (isa.mips::mips-rspacch cpu) (wide 0) (isa.mips::mips-rspaccm cpu) (wide 2)))
              ((= at #x520)
               (let ((f (third w)) (d (fourth w)))
                 (setf (isa.mips::mips-rspaccl cpu) (wide 0) (isa.mips::mips-rspvco cpu) (ldb (byte 16 0) f)
                       (isa.mips::mips-rspvcc cpu) (ldb (byte 16 16) f) (isa.mips::mips-rspvce cpu) (ldb (byte 8 32) f)
                       (isa.mips::mips-rspdivin cpu) (ldb (byte 16 0) d) (isa.mips::mips-rspdivout cpu) (ldb (byte 16 16) d)
                       (isa.mips::mips-rspdph cpu) (ldb (byte 8 32) d))))
              (t (dotimes (i 4) (mem-write 64 (+ isa.mips::+rsp-dmem+ (- at #x1000) (* 8 i)) (nth i w))))))))
  cpu)

(defun piece-take (cpu state dmem)
  "the pages STATE (what the RSP sees of it) and DMEM, from the SPU, into CPU and DMEM"
  (loop for (name at bytes n) in isa.mips::*rsp-state-offsets*
        when (some (lambda (p) (and (<= (car p) at) (< at (cdr p)))) isa.mips::*rsp-state-seen*)
          do (flet ((get-at (a) (let ((v 0)) (dotimes (i bytes v) (setq v (logior (ash v 8) (aref state (+ a i))))))))
               (let ((slot (intern (format nil "MIPS-~A" name) :isa.mips)))
                 (if n
                     (let ((arr (funcall (symbol-function slot) cpu))) (dotimes (k n) (setf (aref arr k) (get-at (+ at (* k bytes))))))
                     (funcall (fdefinition (list 'setf slot)) (get-at at) cpu)))))
  (dotimes (i 4096) (mem-write 8 (+ isa.mips::+rsp-dmem+ i) (aref dmem i))))

(defun piece-name (word)
  (let ((i (word-insn 'isa.mips::rsp word))) (if i (string-downcase (symbol-name (insn-name i))) "?")))

(defparameter *rsp-cells*
  '((isa.mips::rsp-cop0-read  #x2F00 (0 1 2 3 4 5 6 8 9 10 11 12 13 14 15))
    (isa.mips::rsp-cop0-write #x2F00 (0 1 5 6 8 10 11 12 13 14 15)))
  "the registers of COP0 that are a word of the local store: only a DMA's start, the status, the semaphore and the end of
   the RDP's list are the caller's")

(defvar *rsp-hints* t "are the branches hinted?")

(defun piece-judge (piece)
  "PIECE on both sides -> T when the SPU's side ends as the kit's RSP did"
  (destructuring-bind (number kind n start end) piece
    (let* ((cpu (piece-put (isa.mips::make-mips) start)) (want (isa.mips::make-mips)) (first-pc (isa.mips::mips-pc cpu))
           (imem (let ((v (make-array 1024))) (dotimes (i 1024 v) (setf (aref v i) (mem-read 32 (+ isa.mips::+rsp-imem+ (* 4 i)))))))
           (program (multiple-value-bind (code entry table) (spu-guest-program 'isa.mips::rsp imem (list first-pc) :cells *rsp-cells* :hints *rsp-hints*)
                      (list (coerce code 'list) table entry)))
           (ran 0) (native 0) (cost 0) (left-out nil))
      (loop while (< ran n) do
        (multiple-value-bind (state dmem why k spent) (rsp-on-spu cpu program (- n ran))
          (piece-take cpu state dmem)
          (incf ran k) (incf native k) (incf cost spent)
          (when (< ran n)
            (when (= why 1) (error "piece ~D: it stopped for want of instructions with ~D left" number (- n ran)))
            (let* ((word (aref imem (ash (isa.mips::mips-pc cpu) -2))) (name (if (= why 3) "no code" (piece-name word)))
                   (e (assoc name left-out :test #'string=)))
              (loop do (isa.mips::rsp-step cpu) (incf ran) (if e (incf (cdr e)) (progn (setq e (cons name 1)) (push e left-out)))
                    ;; a piece may end between a branch and its slot
                    until (or (>= ran n) (= (isa.mips::mips-bd cpu) 0)))))))
      (let ((state (isa.mips::rsp-state-page cpu)) (dmem (isa.mips::rsp-dmem-page)))
        (piece-put want end)
        (let ((s (rsp-bytes-differ state (isa.mips::rsp-state-page want) isa.mips::*rsp-state-seen*))
              (d (rsp-bytes-differ dmem (isa.mips::rsp-dmem-page) '((0 . 4096)))))
          (format t "piece ~D, ~:[graphics~;another kind~], ~D instructions from ~3,'0X: ~D on the SPU (~D %) in ~D of its own; ~D bytes of the state differ, ~D of DMEM~%"
                  number (= kind 1) n first-pc native (floor (* 100 native) n) cost (length s) (length d))
          (when s (format t "  the state: ~{~A~^, ~}~%" (remove-duplicates (mapcar #'rsp-field-at s) :test #'string=)))
          (when left-out (format t "  not on the SPU:~{ ~A~}~%" (mapcar (lambda (e) (format nil "~A ~D" (car e) (cdr e))) (sort left-out #'> :key #'cdr))))
          (and (null s) (null d)))))))
