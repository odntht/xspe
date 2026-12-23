;;;; spugen.lisp - genspu.lisp's programs: branches, tables, hints, what is left, and accesses that meet.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The mix of rspmix.lisp, a loop, with 0 to 249 instructions left, and random pieces full of loads and stores near each
;;;; other, both in the SPU's executor against the RSP's own step. Then a program of calls, a table and branches both ways
;;;; with its hints and without: the same end. Last, a word is read as its guest's: one of another ISA's is not the RSP's.

(in-package :rec)

(let* ((program (rsp-program (coerce isa.mips::*rsp-mix* 'list))) (bad nil) (whys nil) (most 0) (last 0) (*print-pretty* nil))
  (dotimes (left 250)
    (let ((cpu (isa.mips::rsp-mix-state (isa.mips::make-mips))))
      (multiple-value-bind (state dmem why k) (rsp-on-spu cpu program left)
        (dotimes (i k) (isa.mips::rsp-step cpu))
        (let ((s (remove "nnpc" (mapcar #'rsp-field-at (rsp-bytes-differ state (isa.mips::rsp-state-page cpu) isa.mips::*rsp-state-seen*)) :test #'string=))
              (d (rsp-bytes-differ dmem (isa.mips::rsp-dmem-page) '((0 . 4096)))))
          (pushnew why whys) (setq most (max most (if (= why 1) (- left k) 0)) last k)
          (when (or s d (> k left)) (push (list left why k (first s) (first d)) bad))))))
  (format t "the mix with 0 to 249 left: ~D ran at the end, reasons ~S, at most ~D of LEFT not used; wrong ~S~%" last (sort whys #'<) most (reverse bad)))
(let ((bad nil) (runs 0) (pool nil) (*print-pretty* nil)
      (names '("LB" "LBU" "LH" "LHU" "LW" "SB" "SH" "SW" "LBV" "LSV" "LLV" "LDV" "LQV" "LRV" "LPV" "LUV" "SBV" "SSV" "SLV" "SDV" "SQV" "SRV" "SPV" "SUV" "SHV" "SFV" "LHV" "LFV")))
  (dolist (i (isa-insn-list 'isa.mips::rsp))
    (when (member (symbol-name (insn-name i)) names :test #'string=)
      (dotimes (k 3)
        (let ((w (spu-kit-word 'isa.mips::rsp i)) (v (= (ash (insn-match i) -30) 3)))
          (when w
            (setq w (dpb (+ 1 (mod (spu-kit-random) 3)) (byte 5 21) w) w (dpb (+ 4 (mod (spu-kit-random) 8)) (byte 5 16) w)
                  w (if v (dpb (ldb (byte 7 0) (- (mod (spu-kit-random) 4) 1)) (byte 7 0) w) (dpb (ldb (byte 16 0) (- (mod (spu-kit-random) 40) 8)) (byte 16 0) w)))
            (when (spu-guest-way w 0) (push w pool)))))))
  (flet ((op (o rs rt imm) (logior (ash o 26) (ash rs 21) (ash rt 16) (ldb (byte 16 0) imm)))
         (one (l) (nth (mod (spu-kit-random) (length l)) l)))
    (setq *spu-guest* 'isa.mips::rsp)
    (let ((moves (loop for (o rs rt imm) in '((8 1 2 16) (8 1 2 -16) (8 2 3 32) (13 1 2 16) (13 2 3 48) (12 1 3 #xFFEF) (12 2 1 #xFFF0) (14 1 2 16) (8 1 1 8) (9 3 2 4080)) collect (op o rs rt imm))))
      (format t "~D words of accesses, ~D that make an address~%" (length pool) (length moves))
      (dotimes (p 40)
        (let* ((n (+ 6 (mod (spu-kit-random) 20))) (words (loop repeat n collect (if (= 0 (mod (spu-kit-random) 4)) (one moves) (one pool)))) (program (rsp-program (append words '(13)))))
          (dotimes (s 6)
            (let ((cpu (isa.mips::make-mips)))
              (spu-kit-fill cpu)
              ;; near each other, aligned in half of the runs
              (let ((b (mod (spu-kit-random) 4096)))
                (dotimes (r 3) (setf (aref (isa.mips::mips-gpr cpu) (+ 1 r)) (let ((a (+ b (* 8 (mod (spu-kit-random) 6))))) (if (evenp s) (logandc2 a 15) a)))))
              (dotimes (i 1024) (mem-write 32 (+ isa.mips:+rsp-imem+ (* 4 i)) (if (< i n) (nth i words) 13)))
              (multiple-value-bind (state dmem why k) (rsp-on-spu cpu program 1000)
                (dotimes (i k) (isa.mips::rsp-step cpu))
                (incf runs)
                (let ((f (remove "nnpc" (mapcar #'rsp-field-at (rsp-bytes-differ state (isa.mips::rsp-state-page cpu) isa.mips::*rsp-state-seen*)) :test #'string=))
                      (d (rsp-bytes-differ dmem (isa.mips::rsp-dmem-page) '((0 . 4096)))))
                  (when (or f d (/= k n)) (push (list p s why k n (first f) (first d) (format nil "~{~8,'0X~^ ~}" words)) bad))))))))))
  (format t "pieces of accesses that meet: ~D runs, wrong ~D~{~%  ~S~}~%" runs (length bad) (subseq (reverse bad) 0 (min 5 (length bad)))))

(let* ((jump (lambda (op to) (logior (ash op 26) (ash to -2)))) (branch (lambda (op rs rt by) (logior (ash op 26) (ash rs 21) (ash rt 16) (ldb (byte 16 0) by))))
       (words (list (funcall branch 9 0 1 5) ; addiu r1,r0,5
                    ;; 4: the loop: two calls, one through a register that a table's word gave, a branch on each turn's number
                    (funcall jump 3 #x30) (funcall branch 9 2 2 1) (funcall branch 9 0 3 #x40) (logior (ash 3 21) (ash 31 11) 9) (funcall branch 9 4 4 3)
                    (funcall branch 9 1 1 -1) (funcall branch 5 1 0 -7) (funcall branch 9 5 5 7) 13 0 0
                    ;; 30: a way back
                    (funcall branch 4 1 2 1) (funcall branch 9 6 6 1) (logior (ash 31 21) 8) (funcall branch 9 7 7 2)
                    ;; 40: another
                    (logior (ash 31 21) 8) (funcall branch 9 8 8 9)))
       (ends (loop for hints in '(t nil)
                   collect (let ((cpu (isa.mips::make-mips)) (imem (make-array 1024 :initial-element 0)))
                             (setq *spu-kit-seed* 3) (spu-kit-fill cpu)
                             (loop for w in words for i from 0 do (setf (aref imem i) w) (mem-write 32 (+ isa.mips:+rsp-imem+ (* 4 i)) w))
                             (multiple-value-bind (code entry table) (spu-guest-program 'isa.mips::rsp imem '(0) :hints hints)
                               (multiple-value-bind (state dmem why k) (rsp-on-spu cpu (list (coerce code 'list) table entry) 1000)
                                 (declare (ignore dmem))
                                 (dotimes (i k) (isa.mips::rsp-step cpu))
                                 (list why k (spu-kit-fields state (isa.mips::rsp-state-page cpu)) (count-if (lambda (w) (let ((i (word-insn 'isa.spu::spu w))) (and i (getf (core::insn-props i) :hint)))) (coerce code 'list)))))))))
  (format t "calls and branches: ~{with~:[out~;~] hints reason ~D after ~D, wrong ~S, ~D hints~^; ~}~%" (append (cons t (first ends)) (cons nil (second ends)))))

(let ((w (first (isa.mips::mips-assemble :rsp '((vand 1 2 3 0)) 0))))
  (flet ((writes (isa) (let ((*spu-guest* isa)) (mapcar #'car (second (spu-guest-way w 0))))))
    (format t "the word of the RSP's VAND writes ~S as the RSP's, ~S as an SPU's~%" (writes 'isa.mips::rsp) (writes 'isa.spu::spu))))
(format t "traces without a proof: ~S~%" *spu-unproved*)
