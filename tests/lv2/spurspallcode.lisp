;;;; spurspallcode.lisp - what spurspall.c is made with, printed as C: one instruction of the N64's RSP at a time in an SPU's
;;;; words, the states its runs begin with, and a sum of what each must end with
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An instruction's sixteen words are rspall.lisp's, each run from eight of the +STATES+ states, and what a run must end
;;;; with is the RSP's own executor's. The sum is of the 32-bit words that the RSP can see, each times an odd number of its
;;;; own (SUM-FACTOR), so one wrong word always shows. (PRINT-ALL-STATES) is printed once, then (PRINT-ALL-INSN name) for each.
(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute) (defconstant +states+ 32) (defconstant +all-left+ 1000))
(defparameter *all-dmem-seed* 77)

(defun sum-factor (at) "the factor of the word at the byte AT of both pages" (ldb (byte 32 0) (* (+ 1 (* 2 (ash at -2))) #x9E3779B1)))
(defun sum-value (at bytes v)
  "what the value V of BYTES at AT adds to the sum"
  (if (< bytes 4)
      (* (ash v (* 8 (- 4 bytes (logand at 3)))) (sum-factor at))
      (loop for k from 0 below bytes by 4 sum (* (ldb (byte 32 (* 8 (- bytes 4 k))) v) (sum-factor (+ at k))))))
(defun state-sum (cpu places)
  (let ((s 0)) (loop for (nil at bytes) in places for v in (seen-values cpu) do (incf s (sum-value (- at #x1000) bytes v))) s))

(defun all-dmem ()
  "DMEM as each run finds it -> its 512 doublewords"
  (let ((*seed* *all-dmem-seed*) (v (make-array 512)))
    (dotimes (i 512 v) (setf (aref v i) (rnd 64)) (mem-write 64 (+ isa.mips::+rsp-dmem+ (* 8 i)) (aref v i)))))
(defun all-state (cpu s pc)
  "CPU in the state S at PC, nnpc as a step leaves it"
  (let ((*seed* (+ 1000 (* 7919 s)))) (rsp-random-registers cpu pc))
  (setf (isa.mips::mips-nnpc cpu) (isa.mips::mips-npc cpu)))

(defun print-all-states ()
  (let ((cpu (isa.mips::make-mips)))
    (all-dmem)
    (format t "/* made by tests/lv2/spurspallcode.lisp */~%")
    (flet ((bytes (page from to) (loop for i from from below to do (when (= (mod i 32) 0) (terpri)) (format t "~D," (aref page i)))))
      (format t "static const uint8_t all_dmem[4096] = {") (bytes (isa.mips::rsp-dmem-page) 0 4096) (format t "~%};~%")
      (format t "#define STATES ~Du~%static const uint8_t all_states[STATES][~D] = {" +states+
              (loop for (a . b) in isa.mips::*rsp-state-seen* sum (- b a)))
      (dotimes (s +states+)
        (all-state cpu s 0) (format t "{")
        (let ((page (isa.mips::rsp-state-page cpu))) (loop for (a . b) in isa.mips::*rsp-state-seen* do (bytes page a b)))
        (format t "},~%"))
      (format t "};~%static const uint32_t all_seen[][2] = {~{{~{~D, ~D~}}~^, ~}};~%"
              (mapcar (lambda (p) (list (car p) (cdr p))) isa.mips::*rsp-state-seen*))
      (format t "#define LEFT ~Du~%" +all-left+)
      (format t "#define AT_PC ~Du~%#define AT_NPC ~Du~%#define AT_NNPC ~Du~%" (isa.mips::rsp-state-offset 'isa.mips::pc)
              (isa.mips::rsp-state-offset 'isa.mips::npc) (isa.mips::rsp-state-offset 'isa.mips::nnpc)))))

(defun callers-word-p (word)
  "does the SPU leave WORD to the caller: BREAK, and an access to COP0 that does something"
  (or (= (logand word #xFC00003F) #xD)
      (and (= (ash word -26) 16)
           (not (member (ldb (byte 5 11) word) (third (nth (if (= (ldb (byte 5 21) word) 4) 1 0) *rsp-cells*)))))))

(defun print-all-insn (name)
  "NAME in lower case, as C has it"
  (let* ((insn (find-insn 'isa.mips::rsp (intern (string-upcase name) :isa.mips))) (imem (make-array 1024 :initial-element #xD))
         (*seed* (+ 1 (insn-match insn))) (cpu (isa.mips::make-mips)) (places (seen-places)) (dmem (all-dmem)) (dsum 0) (program nil)
         (first (mod (insn-match insn) +states+)))
    (dotimes (i 16) (setf (aref imem (* 8 i)) (rsp-random-word insn i) (aref imem (+ 1 (* 8 i))) 0))
    (dotimes (i 1024) (mem-write 32 (+ isa.mips::+rsp-imem+ (* 4 i)) (aref imem i)))
    (dotimes (j 512) (incf dsum (sum-value (* 8 j) 8 (aref dmem j))))
    (multiple-value-bind (code entry table) (spu-guest-program 'isa.mips::rsp imem (loop for i below 16 collect (* 32 i)) :cells *rsp-cells*)
      (print-words (format nil "jobs_~A" name) (coerce (spu-job-program entry) 'list))
      (let ((words (coerce code 'list)))
        (setq program (list words table entry))
        (print-words (format nil "code_~A" name) (append words (loop repeat (mod (- (length words)) 4) collect 0)))))
    (format t "static const uint32_t want_~A[] = {~%" name)
    (dotimes (i 16)
      (dotimes (s 8)
        (all-state cpu (mod (+ first (* 8 i) s) +states+) (* 32 i))
        (let ((k 0) (why 2) (sum dsum))
          (loop until (or (= k +all-left+) (callers-word-p (aref imem (ash (isa.mips::mips-pc cpu) -2)))) do (isa.mips::rsp-step cpu) (incf k))
          ;; a jump to itself never ends: how far +ALL-LEFT+ takes it is the program's to say, in whole blocks
          (when (= k +all-left+)
            (all-state cpu (mod (+ first (* 8 i) s) +states+) (* 32 i))
            (setf (values why k) (multiple-value-bind (state dmem why k) (rsp-on-spu cpu program +all-left+) (declare (ignore state dmem)) (values why k)))
            (dotimes (j k) (isa.mips::rsp-step cpu)))
          (dotimes (j 512)
            (let ((v (mem-read 64 (+ isa.mips::+rsp-dmem+ (* 8 j)))) (was (aref dmem j)))
              (unless (= v was)
                (incf sum (- (sum-value (* 8 j) 8 v) (sum-value (* 8 j) 8 was)))
                (mem-write 64 (+ isa.mips::+rsp-dmem+ (* 8 j)) was))))
          ;; and how it says it ended: 2, an instruction for the caller, after K
          (incf sum (+ (state-sum cpu places) (sum-value #x1F84 4 why) (sum-value #x1F88 4 k)))
          (format t "0x~8,'0Xu,~:[ ~;~%~]" (ldb (byte 32 0) sum) (= s 7)))))
    (format t "};~%/*ROW*/ {{\"~A\", jobs_~A, code_~A, ~D, sizeof jobs_~A, ~D, sizeof code_~A}, want_~A, ~D},~%"
            name name name +spu-jobs+ name #x3000 name name first)
    (finish-output)))
