;;;; spuprogrun.lisp - the programs of spuprog.lisp run in the SPU's executor beside the RSP's own step.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As a caller does it: the program gets a number of instructions that may run, few or many at random; where it stops
;;;; the RSP has made as many steps, and registers, pc and window are compared, each time. What it leaves is done by the
;;;; step: too few for a block, or an instruction of the caller's; from the middle of a block on to its end. For any other
;;;; pc without code the next piece is written, and
;;;; the local store gets what is new; a program that has no room for it leaves that to the step. All this up to the
;;;; program's BREAK, or 3,000 instructions. Then a word that the program is not made of changes, and one that it is.

(in-package :rec)

(defun spu-prog-ls (spu from to)
  "the program's bytes for the local store's addresses FROM to TO into SPU's"
  (loop for a from from below to by 4 do (isa.spu::spu-ls-store spu a 4 (mem-read 32 (+ +spu-prog-at+ +rsp-spu-head+ (- a +spu-program+))))))

(defun spu-prog-holds (k)
  "does program K hold as it is, with another word that is not its own, and with one that is"
  (let ((bits (loop for i below 32 collect (mem-read 32 (+ +spu-prog-at+ +rsp-spu-made-of+ (* 4 i))))) (answers (list (rsp-spu-holds-p +spu-prog-at+))))
    (flet ((made-of (i) (logbitp (mod i 32) (nth (floor i 32) bits))) (change (i) (mem-write 32 (+ isa.mips::+rsp-imem+ (* 4 i)) (logxor (rsp-spu-word (* 4 i)) #x10000))))
      (dolist (own '(nil t) (progn (spu-prog-load k) (equal (reverse answers) '(t t nil))))
        (let ((i (position-if (lambda (i) (eq (and (made-of i) t) own)) (loop for i from 3 below 1024 collect i)))) (when i (change (+ i 3)) (push (and (rsp-spu-holds-p +spu-prog-at+) t) answers)))))))

(defun spu-prog-run (k &key (room +spu-prog-room+) quiet)
  "program K on both sides -> T when nothing differs; said in a line, QUIET only when something does"
  (spu-prog-load k)
  (setq *spu-kit-seed* (+ 500 k))
  (let* ((cpu (isa.mips::make-mips)) (spu (isa.spu::make-spu)) (ls (isa.spu::spu-ls spu)) (total 0) (entries 0) (cost 0) (bad nil) (reasons (list 0 0 0 0)) (stepped 0) (inside 0) (tables (rsp-spu-tables #x00300000)))
    (spu-kit-fill cpu)
    (unless (= 1 (rsp-spu-program +spu-prog-at+ room)) (error "no room for a program: ~D" room))
    (dotimes (i (floor tables 4)) (isa.spu::spu-ls-store spu (+ +rsp-spu-tables+ (* 4 i)) 4 (mem-read 32 (+ #x00300000 (* 4 i)))))
    (spu-prog-ls spu +spu-program+ (mem-read 32 (+ +spu-prog-at+ +rsp-spu-used+)))
    (flet ((give () (let ((s (spu-kit-cop0-in (isa.mips::rsp-state-page cpu))) (w (isa.mips::rsp-dmem-page))) (dotimes (i 4096) (setf (aref ls i) (aref w i) (aref ls (+ +spu-state+ i)) (aref s i)))))
           (step-once () (isa.mips::rsp-step cpu) (incf total) (incf stepped)))
      (give)
      (loop
        (let* ((pc (isa.spu::spu-ls-load spu (+ +spu-state+ (rsp-spu-pc :pc)) 4)) (word (rsp-spu-word pc)) (left (if (= 0 (mod (spu-kit-random) 3)) (mod (spu-kit-random) 12) (mod (spu-kit-random) 400))))
          (when (or bad (= word +rsp-break+) (> total 3000)) (return))
          (isa.spu::spu-load-words spu (list left 0 0 0) +spu-line+)
          (isa.spu::spu-load-words spu (isa.spu::spu-assemble '((isa.spu::stop 0))) +rsp-back+)
          (setf (aref (isa.spu::spu-gpr spu) 0) (ash +rsp-back+ 96) (aref (isa.spu::spu-gpr spu) 1) (ash #x3FFE0 96))
          (isa.spu::spu-start spu +rsp-spu-entry+)
          (incf cost (isa.spu::spu-run spu 1000000)) (incf entries)
          (unless (= (logand (isa.spu::spu-pc spu) #x3FFF8) +rsp-back+) (error "program ~D did not come back: ~X" k (isa.spu::spu-pc spu)))
          (let ((why (isa.spu::spu-ls-load spu (+ +spu-line+ 4) 4)) (ran (isa.spu::spu-ls-load spu (+ +spu-line+ 8) 4)))
            (incf (nth why reasons)) (incf total ran)
            (dotimes (i ran) (isa.mips::rsp-step cpu))
            (let ((f (append (spu-kit-fields (subseq ls +spu-state+ (+ +spu-state+ 4096)) (isa.mips::rsp-state-page cpu)) (spu-kit-cop0-wrong (subseq ls +spu-state+ (+ +spu-state+ 4096))))) (w (spu-kit-window-p (subseq ls 0 4096) (isa.mips::rsp-dmem-page))))
              (when (or f w (> ran left)) (setq bad (list :at pc :given left :ran ran :why why :fields f :window w))))
            (unless bad
              (case why
                (3 (if (and (= ran 0) (rsp-spu-inside-p +spu-prog-at+ pc))
                       ;; in the middle of a block, where too few were left: on to its end
                       (let ((branch (/= 0 (rsp-spu-branch-kind (rsp-spu-word pc))))) (incf inside) (step-once) (when branch (step-once)) (give))
                     (multiple-value-bind (from to) (rsp-spu-piece +spu-prog-at+ (isa.spu::spu-ls-load spu (+ +spu-state+ (rsp-spu-pc :pc)) 4))
                     (cond ((/= to 0) (spu-prog-ls spu +spu-program+ +rsp-spu-entry+) (spu-prog-ls spu from to))
                           ((= 0 (mem-read 32 (+ +spu-prog-at+ +rsp-spu-full+))) (setq bad (list :no-piece pc)))
                           (t (loop for at = (isa.spu::spu-ls-load spu (+ +spu-state+ (rsp-spu-pc :pc)) 4)
                                    until (or (/= 0 (rsp-spu-code at)) (= +rsp-break+ (rsp-spu-word at)))
                                    do (let ((branch (/= 0 (rsp-spu-branch-kind (rsp-spu-word at))))) (step-once) (when branch (step-once))) (give)))))))
                (t ;; the caller's step, a branch with its slot; not the program's end
                 (unless (= +rsp-break+ (rsp-spu-word (isa.spu::spu-ls-load spu (+ +spu-state+ (rsp-spu-pc :pc)) 4)))
                  (let ((branch (/= 0 (rsp-spu-branch-kind (rsp-spu-word (isa.spu::spu-ls-load spu (+ +spu-state+ (rsp-spu-pc :pc)) 4)))))) (step-once) (when branch (step-once)))
                  (give)))))))))
    (unless (or bad (spu-prog-holds k)) (setq bad :holds))
    (unless (and quiet (null bad))
     (format t "program ~D: ~D instructions, ~D of them the caller's steps, ~D of those on to a block's end; ~D written of ~D words; ~D runs, ended ~D times for too few left, ~D for the caller, ~D for no code; ~D pieces; ~,1F SPU instructions for each: ~:[~S~;right~]~%"
            k total stepped inside (mem-read 32 (+ +spu-prog-at+ +rsp-spu-insns+)) (loop for i below 32 sum (logcount (mem-read 32 (+ +spu-prog-at+ +rsp-spu-made-of+ (* 4 i))))) entries (nth 1 reasons) (nth 2 reasons) (nth 3 reasons) (mem-read 32 (+ +spu-prog-at+ +rsp-spu-pieces+)) (/ cost (max 1.0 (float (- total stepped)))) (null bad) bad))
    (null bad)))

(spu-prog-main)
(let ((n (floor (length *spu-prog-words*) 80)) (right 0) (*print-pretty* nil))
  (dotimes (k n) (when (spu-prog-run k) (incf right)))
  (format t "~D of ~D programs right~%" right n)
  ;; in a room that is too small for the later pieces
  (setq right 0)
  (dotimes (k n) (when (spu-prog-run k :room (+ +rsp-spu-head+ 4096 4096) :quiet t) (incf right)))
  (format t "~D of ~D right in 4 KiB for the code~%" right n))
