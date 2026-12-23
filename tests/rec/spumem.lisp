;;;; spumem.lisp - the RSP's loads and stores in its DMEM as programs of the SPU, at every address.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SPU reads and writes 16 aligned bytes at a time; the RSP's DMEM is 4 KiB in which an access of any size
;;;; may stand at any address and wraps at the end. Each access of src/rec/emitspu.lisp (SPU-WINDOW-LOAD,
;;;; SPU-WINDOW-STORE) runs in the SPU's executor at each of the 4096 addresses and is compared with the RSP's own
;;;; (RSP-DMEM-READ, RSP-DMEM-WRITE, src/isa/mips/rsp.lisp), the stores with the bytes around them each time and
;;;; with all of DMEM in the end.

(in-package :rec)

(defvar *seed* 1)
(defun next-byte () (setq *seed* (logand (+ (* *seed* 1103515245) 12345) #x7FFFFFFF)) (logand (ash *seed* -16) 255))
(defun next-value (bytes) (let ((v 0)) (dotimes (i bytes v) (setq v (logior (ash v 8) (next-byte))))))

(defun guest-read (bytes a)
  (ecase bytes (1 (isa.mips::rsp-dmem-read 8 a)) (2 (isa.mips::rsp-dmem-read 16 a)) (4 (isa.mips::rsp-dmem-read 32 a))
    (8 (isa.mips::rsp-dmem-read 64 a)) (16 (isa.mips::rsp-dmem-read 128 a))))
(defun guest-write (bytes a v)
  (ecase bytes (1 (isa.mips::rsp-dmem-write 8 a v)) (2 (isa.mips::rsp-dmem-write 16 a v)) (4 (isa.mips::rsp-dmem-write 32 a v))
    (8 (isa.mips::rsp-dmem-write 64 a v)) (16 (isa.mips::rsp-dmem-write 128 a v))))
(defun guest-byte (a) (mem-read 8 (+ isa.mips::+rsp-dmem+ (logand a #xFFF))))

(defvar *cpu* (isa.spu::make-spu))
(defconstant +code+ #x4000)
(defconstant +back+ #x3000)

(defun fill-both ()
  (dotimes (i 4096)
    (let ((b (next-byte))) (mem-write 8 (+ isa.mips::+rsp-dmem+ i) b) (setf (aref (isa.spu::spu-ls *cpu*) i) b))))

(defun program (access)
  "the words of ACCESS, a function that appends one access of the value `value` at the address `at`: r3 the address,
   r4 the value; and its instructions, those in line first"
  (setq *spu-code* nil *spu-cold* nil *spu-registers* (list (cons 'value 4) (cons 'at 3) (cons 'link 0)))
  (funcall access)
  (let ((line (count-if #'cdr *spu-code*)))
    (spu-do :jump 'link)
    (spu-program-end)
    (let ((words (spu-program-words +code+)))
      (isa.spu::spu-load-words *cpu* words +code+)
      (loop for (r . v) in (spu-program-constants) do (setf (aref (isa.spu::spu-gpr *cpu*) r) v))
      (list line (- (length words) line 1) (length (spu-program-constants))))))

(defun run (a v)
  "run the program at address A with the value V -> the instructions it ran, less the return"
  (setf (aref (isa.spu::spu-gpr *cpu*) 3) (ash a 96) (aref (isa.spu::spu-gpr *cpu*) 4) v (aref (isa.spu::spu-gpr *cpu*) 0) (ash +back+ 96))
  (isa.spu::spu-start *cpu* +code+)
  (let ((n (isa.spu::spu-run *cpu* 1000)))
    (unless (= (isa.spu::spu-status *cpu*) isa.spu::+spu-stopped+) (error "the program at ~X did not return" a))
    (- n 2)))

(defun in-register (bytes v)
  "V as a register holds a value of BYTES: the preferred word, the first doubleword, or all of it"
  (ash v (cond ((<= bytes 4) 96) (t (- 128 (* 8 bytes))))))
(defun of-register (bytes r) (if (<= bytes 4) (ash r -96) (ash r (- (* 8 bytes) 128))))

(defun report (what bytes sizes bad most least)
  (format t "~5A ~2D byte~:P~21T~2D instructions in line, ~2D out of line, ~D constant~:P; runs ~2D aligned, ~2D not: ~D of 4096 addresses wrong~%"
          what bytes (first sizes) (second sizes) (third sizes) least most bad))

(isa.spu::spu-load-words *cpu* (isa.spu::spu-assemble '((isa.spu::stop 0))) +back+)
(fill-both)

(let ((all 0))
  (loop for (bytes signed) in '((1 nil) (1 t) (2 nil) (2 t) (4 nil) (8 nil) (16 nil))
        do (let ((sizes (program (lambda () (spu-window-load 'value bytes signed 'at)))) (bad 0) (most 0) (least 999))
             (dotimes (a 4096)
               (let* ((n (run a 0)) (want (guest-read bytes a)) (got (of-register bytes (aref (isa.spu::spu-gpr *cpu*) 4))))
                 (when signed (setq want (ldb (byte 32 0) (sext (* 8 bytes) want))))
                 (setq most (max most n) least (min least n))
                 (unless (= got want) (incf bad))))
             (incf all bad)
             (report (if signed "load+" "load") bytes sizes bad most least)))
  (dolist (bytes '(1 2 4 8 16))
    (let ((sizes (program (lambda () (spu-window-store 'value bytes 'at)))) (bad 0) (most 0) (least 999))
      (dotimes (k 4096)
        ;; every address once, neighbours far apart, so that a stray write is not covered by the next store
        (let* ((a (logand (* k 1237) #xFFF)) (v (next-value (max 4 bytes))) (n (run a (in-register (max 4 bytes) v))))
          (setq most (max most n) least (min least n))
          (guest-write bytes a (ldb (byte (* 8 bytes) 0) v))
          (unless (loop for i from -16 below 32
                        always (= (guest-byte (+ a i)) (aref (isa.spu::spu-ls *cpu*) (logand (+ a i) #xFFF))))
            (incf bad))))
      (dotimes (i 4096) (unless (= (guest-byte i) (aref (isa.spu::spu-ls *cpu*) i)) (incf bad)))
      (incf all bad)
      (report "store" bytes sizes bad most least)))
  (when (> all 0) (error "~D differences" all)))
