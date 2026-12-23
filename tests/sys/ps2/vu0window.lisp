;;;; vu0window.lisp - tests of VU1's registers in VU0's data memory (src/isa/vu/window.lisp), by both ways in.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A program on VU0 writes a VF and a VI of VU1 through the window, a program on VU1 computes with them and sets
;;;; its flags, and a second program on VU0 reads the results, status and MAC back through it. Then the same by the
;;;; EE's macro mode (VSQI, VLQD, VISWR, VILWR), run by the machine's loop. A quadword below the window and past 4 KiB
;;;; is VU0's own memory, as before.

(in-package :sys.ps2)

(declaim (type (unsigned-byte 32) *fails*))
(defparameter *fails* 0)

(defmacro check (label got want)
  `(let ((g ,got) (w ,want))
     (declare (type (unsigned-byte 64) g w))
     (if (= g w)
         (progn (host-write-string ,(format nil "ok ~A" label)) (host-newline))
         (progn (setq *fails* (+ *fails* 1))
                (host-write-string ,(format nil "FAIL ~A: got " label)) (host-write-hex g 8)
                (host-write-string " want ") (host-write-hex w 8) (host-newline)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun lower (name &rest fields)
    (apply #'isa-encode 'isa.vu::vu-lower (intern (symbol-name name) :isa.vu) fields))
  (defun upper (name &rest fields)
    (apply #'isa-encode 'isa.vu::vu-upper (intern (symbol-name name) :isa.vu) fields))
  ;; pairs (lower upper): no upper a NOP; the last two pairs end the program (E, and its slot)
  (defun program (&rest pairs)
    (let ((nop (upper 'nop)) (move (lower 'move :dest 0 :ft 0 :fs 0)))
      (append (loop for (l u) in pairs append (list (or l move) (or u nop)))
              (list move (logior nop #x40000000) move nop))))
  ;; quadwords of the window are 400h + N: N 0-31 VF, 32-47 VI, 48 status, 49 MAC, 50 clipping
  (defparameter *write*
    (program (list (lower 'iaddiu :it 1 :is 0 :ih 0 :il #x400))
             (list (lower 'lq :dest 15 :ft 1 :is 0 :imm 0))
             (list (lower 'iaddiu :it 5 :is 0 :ih 0 :il 7))
             (list nil) (list nil) (list nil)
             (list (lower 'sq :dest 15 :fs 1 :it 1 :imm 5))        ; VF5 of VU1
             (list (lower 'sq :dest 4 :fs 1 :it 1 :imm 8))         ; VF8.y alone
             (list (lower 'isw :dest 8 :it 5 :is 1 :imm 35))))     ; VI3 of VU1
  (defparameter *compute*
    (program (list (lower 'iaddiu :it 4 :is 3 :ih 0 :il 1) (upper 'sub :dest 15 :fd 6 :fs 5 :ft 5))
             (list nil (upper 'add :dest 15 :fd 7 :fs 5 :ft 5))))
  (defparameter *read*
    (program (list (lower 'iaddiu :it 1 :is 0 :ih 0 :il #x400))
             (list (lower 'lq :dest 15 :ft 2 :is 1 :imm 7))        ; VF7 of VU1
             (list (lower 'ilw :dest 8 :it 6 :is 1 :imm 36))       ; VI4
             (list (lower 'ilw :dest 8 :it 7 :is 1 :imm 48))       ; status
             (list (lower 'ilw :dest 8 :it 8 :is 1 :imm 49))       ; MAC
             (list nil)
             (list (lower 'sq :dest 15 :fs 2 :it 0 :imm 1))
             (list (lower 'isw :dest 8 :it 6 :is 0 :imm 2))
             (list (lower 'isw :dest 4 :it 7 :is 0 :imm 2))
             (list (lower 'isw :dest 2 :it 8 :is 0 :imm 2))
             (list (lower 'iaddiu :it 9 :is 0 :ih 0 :il #x103))    ; past 4 KiB and no window: quadword 3
             (list (lower 'isw :dest 15 :it 6 :is 9 :imm 0)))))

(defmacro put (words at)
  `(progn ,@(loop for w in (symbol-value words) for a from 0 by 4
                  collect `(ram-write32 (+ ,at ,a) ,w))))

(defconstant +org+ #x100000)
;; the results at #x200000: +0 VF7 of VU1 by VLQD, +16 VI9 by VILWR, +20 status by VILWR
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *main*
    (isa.mips:mips-assemble
     :r5900
     '((lui 16 #x20) (lq 8 32 16) (qmtc2 8 3)
       ;; VSQI and VLQD at quadword 407h: VF7
       (addiu 9 0 #x407) (ctc2 9 1) (vsqi 15 3 1) (vlqd 15 4 1) (qmfc2 10 4) (sq 10 0 16)
       ;; VISWR and VILWR of lane x at 429h, VI9, then status at 430h
       (addiu 9 0 #x429) (ctc2 9 2) (addiu 9 0 #x1234) (ctc2 9 3) (viswr.x 3 2) (vilwr.x 4 2) (cfc2 11 4) (sw 11 16 16)
       (addiu 9 0 #x430) (ctc2 9 2) (vilwr.x 5 2) (cfc2 11 5) (sw 11 20 16)
       (addiu 3 0 4) (syscall 0))                         ; Exit
     #x100000)))

(define-entry main "main" ()
  (put *main* +org+)
  (stage-reset)
  (isa.gs:gs-reset *gsm*)
  (setq *kern-log* 0 *fmt-verbose* 0)
  (kern-boot +org+ 0)
  ;; ---- VU0's programs
  (dotimes (l 4) (ram-write32 (+ +vu0-data+ (* 4 l)) (case l (0 #x3F800000) (1 #x40000000) (2 #x40400000) (t #x40800000))))
  (put *write* +vu0-micro+)
  (put *compute* +vu1-micro+)
  (put *read* (+ +vu0-micro+ #x400))
  (isa.vu:vu-run *vu0* 0)
  (check "VF5 of VU1, lanes x and y" (ldb (byte 64 0) (aref (isa.vu:vu-vf *vu1*) 5)) #x400000003F800000)
  (check "VF5 of VU1, lanes z and w" (ldb (byte 64 64) (aref (isa.vu:vu-vf *vu1*) 5)) #x4080000040400000)
  (check "VF8 of VU1: lane y alone" (ldb (byte 64 0) (aref (isa.vu:vu-vf *vu1*) 8)) #x4000000000000000)
  (check "VI3 of VU1" (aref (isa.vu:vu-vi *vu1*) 3) 7)
  (isa.vu:vu-run *vu1* 0)
  (isa.vu:vu-run *vu0* #x400)
  (check "VF7 of VU1 read back: 2 4" (+ (ram-read32 (+ +vu0-data+ 16)) (ash (the u64 (ram-read32 (+ +vu0-data+ 20))) 32))
         #x4080000040000000)
  (check "VI4 of VU1 read back" (ram-read32 (+ +vu0-data+ 32)) 8)
  (check "status read back: no flag now, zero kept" (ram-read32 (+ +vu0-data+ 36)) #x40)
  (check "MAC read back: the last FMAC's" (ram-read32 (+ +vu0-data+ 40)) (isa.vu:vu-mac *vu1*))
  (check "quadword 103h is 3, VU0's own" (ram-read32 (+ +vu0-data+ 48)) 8)
  (check "the window's reads" isa.vu:*vu-window-reads* 4)
  (check "status among them" isa.vu:*vu-window-status* 1)
  (check "its writes" isa.vu:*vu-window-writes* 3)
  ;; ---- macro mode
  (dotimes (l 4) (ram-write32 (+ #x200020 (* 4 l)) (+ #x11110000 l)))
  (ps2-run 2000000 0 #xFFFFFFFFFFFFFFFF)
  (check "stopped at the exit" *run-stop* 1)
  (check "VSQI: VF7 of VU1" (ldb (byte 64 0) (aref (isa.vu:vu-vf *vu1*) 7)) #x1111000111110000)
  (check "VLQD: read back" (ram-read32 #x20000C) #x11110003)
  (check "VISWR: VI9 of VU1" (aref (isa.vu:vu-vi *vu1*) 9) #x1234)
  (check "VILWR: read back" (ram-read32 #x200010) #x1234)
  (check "VILWR: status" (ram-read32 #x200014) #x40)
  (check "no register unknown" isa.vu:*vu-window-unknown* 0)
  (check "nothing todo or unknown" (+ *kern-todo* *kern-unknown*) 0)
  ;; ---- the EE's stores into VU1's micro memory are told to its recompiler, those beside it are not
  (setq isa.vu::*vu-micro-written* 0)
  (isa.mips::mips-bus-write32 #x1100C000 5)
  (isa.mips::mips-bus-write32 #x11007FFC 5)
  (check "a store beside micro memory is not told" isa.vu::*vu-micro-written* 0)
  (isa.mips::mips-bus-write32 #xB100BFFC 0)
  (check "a store into its last word is" isa.vu::*vu-micro-written* 1)
  ;; ---- once VU1's blocks have left status out (the weakening VU-STATUS), a read of it ends the run
  (setq *run-stop* 0 isa.vu::*vu-status-gone* 1)
  (isa.mips:vu0-window-read 49)
  (check "MAC is still read" *run-stop* 0)
  (isa.mips:vu0-window-read 48)
  (check "status is refused" *run-stop* 2)
  (host-write-string "failures ") (host-write-udec *fails*) (host-newline)
  nil)

#-ctil (main)
