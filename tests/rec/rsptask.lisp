;;;; rsptask.lisp - a whole task of microcode, from its first instruction to its BREAK, run on an SPU and judged by a kit's RSP.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A task is (number kind instructions start end events), START and END as a piece's (rsppiece.lisp), both with IMEM. An
;;;; event is one access of the RSP to COP0, in order: (n pc write-p register value . moved), N the instructions before it,
;;;; MOVED the doublewords of SP memory after a DMA, ((address . value) ...). A build of its own writes them while a game
;;;; runs; they are the game's and stay out of the tree.
;;;;
;;;; The SPU runs to the next access that is the caller's. TASK-JUDGE asks that it is the one the kit's RSP made, after as
;;;; many instructions, with the same value and the same words of COP0; then it does the access as the kit's machine did: a
;;;; DMA into SP memory brings MOVED, one out of it must find MOVED there. New code in IMEM is another program.

(in-package :rec)

(defvar *task-programs* nil "((IMEM's words entries program) ...)")
(defvar *task-run* nil
  "nil, or called for each run of the SPU with its program, the local store's first 12 KiB before it, and as it left them
   its state's page and its DMEM")

(defun imem-words ()
  (let ((v (make-array 1024))) (dotimes (i 1024 v) (setf (aref v i) (mem-read 32 (+ isa.mips::+rsp-imem+ (* 4 i)))))))

(defun task-program (pc again)
  "the program of what is in IMEM now, made for a start at PC; AGAIN: the one that is there has no code for PC"
  (let* ((imem (imem-words)) (known (assoc imem *task-programs* :test #'equalp)))
    (if (and known (not again))
        (third known)
        (let ((entries (cons pc (second known))))
          (multiple-value-bind (code entry table) (spu-guest-program 'isa.mips::rsp imem entries :cells *rsp-cells* :hints *rsp-hints*)
            (let ((p (list (coerce code 'list) table entry)))
              (format t "  new code, from~{ ~3,'0X~}: ~D bytes of the local store~%" entries (* 4 (length code))) (finish-output)
              (setq *task-programs* (cons (list imem entries p) (remove known *task-programs*)))
              p))))))

(defun event-caller-p (e)
  "is the event E an access that the SPU leaves to the caller?"
  (let ((write (third e)) (r (fourth e)))
    (not (member r (third (nth write *rsp-cells*))))))

(defun event-done (cpu e)
  "what the machine did for the access E, whose instruction has run or need not: a value read, a DMA into SP memory"
  (destructuring-bind (at pc write r value . moved) e
    (declare (ignore at))
    (let ((rt (ldb (byte 5 16) (mem-read 32 (+ isa.mips::+rsp-imem+ pc)))))
      (cond ((= write 0) (unless (= rt 0) (setf (aref (isa.mips::mips-gpr cpu) rt) value)))
            ((= r 2) (loop for (a . x) in moved do (mem-write 64 (+ isa.mips::+rsp-dmem+ a) x)))))))

(defun task-judge (task)
  "TASK on both sides -> T when the SPU's side made the same accesses and ends as the kit's RSP did"
  (destructuring-bind (number kind n start end events) task
    (let ((cpu (piece-put (isa.mips::make-mips) start)) (want (isa.mips::make-mips)) (ran 0) (native 0) (cost 0) (stops 0) (steps nil) (again nil)
          (cells (make-array 16 :initial-element 0)) (bad nil))
      (flet ((fail (what &rest args) (push (apply #'format nil what args) bad)))
        (loop with before = nil until (or bad (>= ran n)) do
          ;; the words of COP0 that the RSP reads before its next access for the caller, as the machine answered them
          (loop for e in events until (event-caller-p e)
                do (when (= (third e) 0) (setf (aref cells (fourth e)) (fifth e))))
          (multiple-value-bind (state dmem why k spent)
              (rsp-on-spu cpu (task-program (isa.mips::mips-pc cpu) again) (- n ran)
                          (lambda (ls)
                            (dotimes (r 16)
                              (dotimes (b 4) (setf (aref ls (+ #x2F00 (* 4 r) b)) (ldb (byte 8 (* 8 (- 3 b))) (aref cells r)))))
                            (when *task-run* (setq before (subseq ls 0 #x3000)))))
            (when *task-run* (funcall *task-run* (task-program (isa.mips::mips-pc cpu) nil) before state dmem))
            (piece-take cpu state dmem)
            (incf ran k) (incf native k) (incf cost spent) (incf stops)
            (when (and again (= why 3) (= k 0)) (fail "no code for ~3,'0X, though it was asked for" (isa.mips::mips-pc cpu)))
            (setq again (= why 3))
            (dotimes (r 16) (setf (aref cells r) (let ((v 0)) (dotimes (b 4 v) (setq v (logior (ash v 8) (aref state (+ #xF00 (* 4 r) b))))))))
            ;; what the SPU answered itself
            (loop while (and events (< (first (first events)) ran)) do (pop events))
            (when (and (< ran n) (not again) (not bad))
              (let* ((e (first events)) (pc (isa.mips::mips-pc cpu)) (word (mem-read 32 (+ isa.mips::+rsp-imem+ pc)))
                     (rt (ldb (byte 5 16) word)) (cop0 (= (ash word -26) 16)))
                (cond ((not (and (= why 2) cop0))
                       ;; no way of its own on the SPU: the RSP's own executor
                       (let* ((name (piece-name word)) (s (assoc name steps :test #'string=)))
                         (if s (incf (cdr s)) (push (cons name 1) steps))
                         ;; an access in a branch's slot is among them
                         (loop do (isa.mips::rsp-step cpu)
                                  (when (and events (= (first (first events)) ran)) (event-done cpu (pop events)))
                                  (incf ran)
                               until (or (>= ran n) (= (isa.mips::mips-bd cpu) 0)))))
                      ((or (null e) (/= (first e) ran) (/= (second e) pc))
                       (fail "after ~D at ~3,'0X it stops for ~8,'0X, and the RSP's next access is ~S" ran pc word (and e (subseq e 0 5))))
                      (t
                       (pop events)
                       (destructuring-bind (at epc write r value . moved) e
                         (declare (ignore at epc))
                         (when (= write 1)
                           (let ((v (ldb (byte 32 0) (aref (isa.mips::mips-gpr cpu) rt))))
                             (unless (= v value) (fail "after ~D at ~3,'0X it writes ~8,'0X to register ~D, not ~8,'0X" ran pc v r value))
                             (setf (aref cells r) value)
                             (when (= r 3)
                               (loop for (a . x) in moved
                                     do (unless (or bad (= (mem-read 64 (+ isa.mips::+rsp-dmem+ a)) x))
                                          (fail "after ~D the DMA at ~3,'0X takes ~16,'0X from ~3,'0X, not ~16,'0X" ran pc
                                                (mem-read 64 (+ isa.mips::+rsp-dmem+ a)) a x)))))))
                       (event-done cpu e)
                       (incf ran)
                       (isa.mips::rsp-set-pc cpu (logand (+ pc 4) #xFFC))))))))
        (unless bad
          (let ((state (isa.mips::rsp-state-page cpu)) (dmem (isa.mips::rsp-dmem-page)) (imem (imem-words)))
            (piece-put want end)
            ;; nnpc is nobody's between two steps: a step sets it to npc + 4 before anything reads it (isa/mips/exec.lisp)
            (let ((s (remove-if (lambda (at) (equal (rsp-field-at at) "nnpc"))
                                (rsp-bytes-differ state (isa.mips::rsp-state-page want) isa.mips::*rsp-state-seen*)))
                  (d (rsp-bytes-differ dmem (isa.mips::rsp-dmem-page) '((0 . 4096)))))
              (when s (fail "the state at the end: ~{~A~^, ~}" (remove-duplicates (mapcar #'rsp-field-at s) :test #'string=)))
              (when d (fail "~D bytes of DMEM at the end, from ~3,'0X" (length d) (first d)))
              (unless (equalp imem (imem-words)) (fail "IMEM at the end")))))
        (format t "task ~D, ~:[another kind~;graphics~], ~D instructions: ~D on the SPU (~,2F %), ~D stops, ~D of the SPU's own~%"
                number (= kind 1) n native (/ (* 100.0 native) n) stops cost)
        (when steps (format t "  not on the SPU:~{ ~A~}~%" (mapcar (lambda (e) (format nil "~A ~D" (car e) (cdr e))) steps)))
        (format t "  ~:[right to the last byte~;~:*~{~A~^; ~}~]~%" bad)
        (finish-output)
        (null bad)))))
