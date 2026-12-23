;;;; spukitrun.lisp - the blocks of spukit.lisp run in the SPU's executor, against the RSP's own step and genspu.lisp's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The state and the window are random, the same on both sides. Afterwards every byte of the state's pieces that the
;;;; RSP's instructions use, the pc and the npc among them, and of the window has to be the same (nnpc is nobody's
;;;; between two steps), the reason the caller's instruction and the count the block's. With one instruction too few left
;;;; nothing may change, for the other reason. The longer blocks are also compared with the program that genspu.lisp
;;;; writes of the same words, from the same start: two writers, one layout of the state.

(in-package :rec)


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
    (let ((window (copy-seq (isa.mips::rsp-dmem-page))) (state (spu-kit-cop0-in (copy-seq (isa.mips::rsp-state-page cpu)))))
      (multiple-value-bind (s w why k) (spu-kit-run state window size (1- n))
        (when (or (/= why +spu-stop-left+) (/= k 0) (spu-kit-fields s state) (spu-kit-window-p w window)) (push (list :one-too-few why k (spu-kit-fields s state)) wrong)))
      (multiple-value-bind (s w why k ran) (spu-kit-run state window size n)
        ;; (genspu.lisp's has no COP0 words here)
        (when (and (<= 2 n *spu-kit-beside*) (notany #'spu-kit-cop0-p words))
          (multiple-value-bind (os ow owhy ok) (rsp-on-spu cpu (rsp-program (append words (list +rsp-break+))) 100000)
            (unless (and (= owhy +spu-stop-caller+) (= ok n))
              (error "genspu.lisp's program stopped for ~D after ~D of ~D, at ~A" owhy ok n (string-trim '(#\Newline #\Space) (isa-listing 'isa.mips::rsp (nth ok words)))))
            (setq other (append (spu-kit-fields s os) (and (spu-kit-window-p w ow) (list "the window"))))))
        (dotimes (i n) (isa.mips::rsp-step cpu))
        (when (or (/= why +spu-stop-caller+) (/= k n)) (push (list :stopped why k) wrong))
        (let ((f (append (spu-kit-fields s (isa.mips::rsp-state-page cpu)) (spu-kit-cop0-wrong s)))) (when f (push f wrong)))
        (when (spu-kit-window-p w (isa.mips::rsp-dmem-page)) (push "the window" wrong))
        (values wrong other ran)))))

(spu-kit-main)
(let ((at 0) (blocks 0) (wrong nil) (beside 0) (others nil) (ran 0) (instructions 0) (names nil) (*print-pretty* nil))
  (dotimes (b (length *spu-kit-sizes*))
    (let ((n (aref *spu-kit-sizes* b)))
      (dotimes (i n) (pushnew (insn-name (word-insn 'isa.mips::rsp (aref *spu-kit-words* (+ at i)))) names))
      (multiple-value-bind (bad other r) (spu-kit-judge at n)
        (when (and (<= 2 n *spu-kit-beside*) (loop for i below n never (spu-kit-cop0-p (aref *spu-kit-words* (+ at i))))) (incf beside) (when other (push (list n other) others)))
        (incf blocks) (incf ran r) (incf instructions n)
        (when bad (push (list* n (insn-name (word-insn 'isa.mips::rsp (aref *spu-kit-words* at))) bad) wrong)))
      (incf at n)))
  (format t "~D blocks of ~D different instructions, ~D of the RSP's in ~D of the SPU's: ~D wrong~{~%  ~S~}~%" blocks (length names) instructions ran (length wrong) (reverse wrong))
  (format t "~D of them beside genspu.lisp's program of the same words: ~D differ~{~%  ~S~}~%" beside (length others) (reverse others))
  (format t "no emitter: ~{~(~A~)~^ ~}~%" (loop for i in (isa-insn-list 'isa.mips::rsp) unless (member (insn-name i) names) collect (insn-name i))))
