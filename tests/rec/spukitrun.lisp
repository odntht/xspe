;;;; spukitrun.lisp - the blocks of spukit.lisp run in the SPU's executor, against the RSP's own step and genspu.lisp's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The state and the window are random, the same on both sides. Afterwards every byte of the state's pieces that the
;;;; RSP's instructions use and of the window has to be the same, but for the pc and what follows it: a straight block
;;;; leaves those to its caller. The longer blocks are also compared with the program that genspu.lisp writes of the
;;;; same words, from the same start: two writers, one layout of the state.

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
(defun spu-kit-pc-p (field) (member field '("pc" "npc" "nnpc") :test #'string=))

(defun spu-kit-differ (words size)
  "run the block just written, SIZE bytes, and WORDS on the RSP -> the fields of the state and the bytes
   of the window that differ, the SPU's instructions, and for a longer block those that differ from genspu.lisp's program"
  (let ((cpu (isa.mips::make-mips)) (spu (isa.spu::make-spu)))
    (spu-kit-fill cpu)
    (loop for w in words for a from 0 by 4 do (mem-write 32 (+ isa.mips::+rsp-imem+ a) w))
    (let ((window (isa.mips::rsp-dmem-page)) (state (isa.mips::rsp-state-page cpu)) (ls (isa.spu::spu-ls spu)))
      (dotimes (i 4096) (setf (aref ls i) (aref window i) (aref ls (+ +spu-state+ i)) (aref state i)))
      (dotimes (i size) (setf (aref ls (+ *rec-spu-at* i)) (aref *rec-code* i)))
      (isa.spu::spu-load-words spu (isa.spu::spu-assemble '((isa.spu::stop 0))) #x2FC0)
      (setf (aref (isa.spu::spu-gpr spu) 0) (ash #x2FC0 96) (aref (isa.spu::spu-gpr spu) 1) (ash #x3FFE0 96))
      (isa.spu::spu-start spu *rec-spu-at*)
      (let ((n (isa.spu::spu-run spu 1000000)) (other nil))
        (when (<= 2 (length words) *spu-kit-beside*)
          (multiple-value-bind (ostate owindow why k) (rsp-on-spu cpu (rsp-program (append words (list +rsp-break+))) 100000)
            (unless (and (= why +spu-stop-caller+) (= k (length words)))
              (error "genspu.lisp's program stopped for ~D after ~D of ~D, at ~A" why k (length words) (string-trim '(#\Newline #\Space) (isa-listing 'isa.mips::rsp (nth k words)))))
            (setq other (append (remove-if #'spu-kit-pc-p (remove-duplicates (mapcar #'rsp-field-at (rsp-bytes-differ (subseq ls +spu-state+ (+ +spu-state+ 4096)) ostate isa.mips::*rsp-state-seen*)) :test #'string=))
                                (and (rsp-bytes-differ (subseq ls 0 4096) owindow '((0 . 4096))) (list "the window"))))))
        (dolist (w words) (declare (ignore w)) (isa.mips::rsp-step cpu))
        (values (remove-if #'spu-kit-pc-p
                           (remove-duplicates (mapcar #'rsp-field-at (rsp-bytes-differ (subseq ls +spu-state+ (+ +spu-state+ 4096)) (isa.mips::rsp-state-page cpu) isa.mips::*rsp-state-seen*))
                                              :test #'string=))
                (length (rsp-bytes-differ (subseq ls 0 4096) (isa.mips::rsp-dmem-page) '((0 . 4096)))) (1- n) other)))))

(spu-kit-main)
(let ((at 0) (blocks 0) (wrong nil) (beside 0) (others nil) (ran 0) (instructions 0) (names nil) (*print-pretty* nil))
  (dotimes (b (length *spu-kit-sizes*))
    (let ((words (loop for i below (aref *spu-kit-sizes* b) collect (aref *spu-kit-words* (+ at i)))))
      (incf at (length words))
      (loop for w in words for i from 0 do (setf (aref *spu-kit-block* i) w) (pushnew (insn-name (word-insn 'isa.mips::rsp w)) names))
      (multiple-value-bind (fields bytes n other) (spu-kit-differ words (spu-kit-write (length words)))
        (when (<= 2 (length words) *spu-kit-beside*) (incf beside) (when other (push (list (length words) other) others)))
        (incf blocks) (incf ran n) (incf instructions (length words))
        (when (or fields (> bytes 0)) (push (list (length words) (insn-name (word-insn 'isa.mips::rsp (first words))) fields bytes) wrong)))))
  (format t "~D blocks of ~D different instructions, ~D of the RSP's in ~D of the SPU's: ~D wrong~{~%  ~S~}~%" blocks (length names) instructions ran (length wrong) (reverse wrong))
  (format t "~D of them beside genspu.lisp's program of the same words: ~D differ~{~%  ~S~}~%" beside (length others) (reverse others))
  (format t "no emitter: ~{~(~A~)~^ ~}~%" (loop for i in (isa-insn-list 'isa.mips::rsp) unless (member (insn-name i) names) collect (insn-name i))))
