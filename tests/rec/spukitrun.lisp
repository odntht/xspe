;;;; spukitrun.lisp - the blocks of spukit.lisp run in the SPU's executor, against the RSP's own step and genspu.lisp's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The state and the window are random, the same on both sides. Afterwards every byte of the state's pieces that the
;;;; RSP's instructions use, the pc and the npc among them, and of the window has to be the same (nnpc is nobody's
;;;; between two steps), the reason the caller's instruction and the count the block's. With one instruction too few left
;;;; nothing may change, for the other reason. The longer blocks are also compared with the program that genspu.lisp
;;;; writes of the same words, from the same start: two writers, one layout of the state.

(in-package :rec)


(defun spu-kit-fill (cpu)
  "random registers in CPU and random bytes in the window"
  (flet ((word () (logior (ash (spu-kit-random) 16) (spu-kit-random)))
         (vector () (let ((v 0)) (dotimes (k 8 v) (setq v (logior (ash v 16) (if (= 0 (mod (spu-kit-random) 4)) (nth (mod (spu-kit-random) 5) '(0 #x8000 #x7FFF #xFFFF 1)) (spu-kit-random))))))))
    (dotimes (i 1024) (mem-write 32 (+ isa.mips::+rsp-dmem+ (* 4 i)) (word)))
    (dotimes (r 32)
      (setf (aref (isa.mips::mips-gpr cpu) r) (if (= r 0) 0 (word)) (aref (isa.mips::mips-rspvr cpu) r) (vector)))
    (setf (isa.mips::mips-rspacch cpu) (vector) (isa.mips::mips-rspaccm cpu) (vector) (isa.mips::mips-rspaccl cpu) (vector)
          (isa.mips::mips-rspvco cpu) (spu-kit-random) (isa.mips::mips-rspvcc cpu) (spu-kit-random) (isa.mips::mips-rspvce cpu) (logand 255 (spu-kit-random))
          (isa.mips::mips-rspdivin cpu) (spu-kit-random) (isa.mips::mips-rspdivout cpu) (spu-kit-random) (isa.mips::mips-rspdph cpu) (logand 1 (spu-kit-random)))
    (isa.mips::rsp-set-pc cpu 0)))

(defconstant +rsp-break+ 13)

(defun spu-kit-fields (a b)
  "the names of the state's fields in which the pages A and B differ"
  (remove "nnpc" (remove-duplicates (mapcar #'rsp-field-at (rsp-bytes-differ a b isa.mips::*rsp-state-seen*)) :test #'string=) :test #'string=))
(defun spu-kit-window-p (a b) (and (rsp-bytes-differ a b '((0 . 4096))) t))

(defun spu-kit-run (state window size left)
  "the block of SIZE bytes from STATE and WINDOW with LEFT instructions left -> both pages after it, the reason, the count, the SPU's instructions"
  (let* ((spu (isa.spu::make-spu)) (ls (isa.spu::spu-ls spu)))
    (dotimes (i 4096) (setf (aref ls i) (aref window i) (aref ls (+ +spu-state+ i)) (aref state i)))
    (dotimes (i (floor size 4)) (isa.spu::spu-ls-store spu (+ +spu-program+ (* 4 i)) 4 (mem-read 32 (+ +spu-kit-to+ (* 4 i)))))
    (isa.spu::spu-load-words spu (list left 0 0 0) +spu-line+)
    (isa.spu::spu-load-words spu (isa.spu::spu-assemble '((isa.spu::stop 0))) +rsp-back+)
    (setf (aref (isa.spu::spu-gpr spu) 0) (ash +rsp-back+ 96) (aref (isa.spu::spu-gpr spu) 1) (ash #x3FFE0 96))
    (isa.spu::spu-start spu +spu-program+)
    (let ((n (isa.spu::spu-run spu 1000000)))
      (unless (= (logand (isa.spu::spu-pc spu) #x3FFF8) +rsp-back+) (error "a block did not come back: ~X" (isa.spu::spu-pc spu)))
      (values (subseq ls +spu-state+ (+ +spu-state+ 4096)) (subseq ls 0 4096)
              (isa.spu::spu-ls-load spu (+ +spu-line+ 4) 4) (isa.spu::spu-ls-load spu (+ +spu-line+ 8) 4) (1- n)))))

(defun spu-kit-judge (at n)
  "the N words from AT on -> what is wrong with their block, what differs from genspu.lisp's, the SPU's instructions"
  (let* ((cpu (isa.mips::make-mips)) (words (loop for i below n collect (aref *spu-kit-words* (+ at i)))) (wrong nil) (other nil) (size (spu-kit-write at n 0)))
    (spu-kit-fill cpu)
    (let ((window (copy-seq (isa.mips::rsp-dmem-page))) (state (copy-seq (isa.mips::rsp-state-page cpu))))
      (multiple-value-bind (s w why k) (spu-kit-run state window size (1- n))
        (when (or (/= why +spu-stop-left+) (/= k 0) (spu-kit-fields s state) (spu-kit-window-p w window)) (push (list :one-too-few why k (spu-kit-fields s state)) wrong)))
      (multiple-value-bind (s w why k ran) (spu-kit-run state window size n)
        (when (<= 2 n *spu-kit-beside*)
          (multiple-value-bind (os ow owhy ok) (rsp-on-spu cpu (rsp-program (append words (list +rsp-break+))) 100000)
            (unless (and (= owhy +spu-stop-caller+) (= ok n))
              (error "genspu.lisp's program stopped for ~D after ~D of ~D, at ~A" owhy ok n (string-trim '(#\Newline #\Space) (isa-listing 'isa.mips::rsp (nth ok words)))))
            (setq other (append (spu-kit-fields s os) (and (spu-kit-window-p w ow) (list "the window"))))))
        (dotimes (i n) (isa.mips::rsp-step cpu))
        (when (or (/= why +spu-stop-caller+) (/= k n)) (push (list :stopped why k) wrong))
        (let ((f (spu-kit-fields s (isa.mips::rsp-state-page cpu)))) (when f (push f wrong)))
        (when (spu-kit-window-p w (isa.mips::rsp-dmem-page)) (push "the window" wrong))
        (values wrong other ran)))))

(spu-kit-main)
(let ((at 0) (blocks 0) (wrong nil) (beside 0) (others nil) (ran 0) (instructions 0) (names nil) (*print-pretty* nil))
  (dotimes (b (length *spu-kit-sizes*))
    (let ((n (aref *spu-kit-sizes* b)))
      (dotimes (i n) (pushnew (insn-name (word-insn 'isa.mips::rsp (aref *spu-kit-words* (+ at i)))) names))
      (multiple-value-bind (bad other r) (spu-kit-judge at n)
        (when (<= 2 n *spu-kit-beside*) (incf beside) (when other (push (list n other) others)))
        (incf blocks) (incf ran r) (incf instructions n)
        (when bad (push (list* n (insn-name (word-insn 'isa.mips::rsp (aref *spu-kit-words* at))) bad) wrong)))
      (incf at n)))
  (format t "~D blocks of ~D different instructions, ~D of the RSP's in ~D of the SPU's: ~D wrong~{~%  ~S~}~%" blocks (length names) instructions ran (length wrong) (reverse wrong))
  (format t "~D of them beside genspu.lisp's program of the same words: ~D differ~{~%  ~S~}~%" beside (length others) (reverse others))
  (format t "no emitter: ~{~(~A~)~^ ~}~%" (loop for i in (isa-insn-list 'isa.mips::rsp) unless (member (insn-name i) names) collect (insn-name i))))
