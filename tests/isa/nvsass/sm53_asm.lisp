;; The SM53 assembler (src/isa/sm53/asm.lisp): single words against the places of Mesa's GM107 emitter
;; ([MESAGM107] nv50_ir_emit_gm107.cpp: emitInsn puts the opcode in the high word and the guard at 16-19, PT
;; where the instruction has one and 0 where emitInsn's second argument is false; emitCond5 puts the condition
;; code's test at 0, CC_TR being 15; emitField(0x14, 24, ...) a target, in bytes from the next instruction), a
;; program's layout with its scheduling words and labels, and each word listed back by the disassembler.
(in-package :isa.nvsass)

(defvar *fails* 0)

(defun want-word (what got expected)
  (format t "~36A ~16,'0X~:[  WRONG, want ~16,'0X~;~]~%" what got (= got expected) expected)
  (unless (= got expected) (incf *fails*)))

;; the words: the opcode (emitInsn's argument, the high 32 bits), the guard PT (#x7 at 16) or none, the test
;; T (#xF at 0) where emitCond5 writes it (not JCAL's: emitCAL has no emitCond5), the target or the address at
;; 20, Ra at 8 (BRX)
(want-word "exit" (sm53-assemble 'exit) #xE30000000007000F)
(want-word "sync" (sm53-assemble 'sync) #xF0F800000007000F)
(want-word "brk" (sm53-assemble 'brk) #xE34000000007000F)
(want-word "cont" (sm53-assemble 'cont) #xE35000000007000F)
(want-word "ret" (sm53-assemble 'ret) #xE32000000007000F)
(want-word "kil" (sm53-assemble 'kil) #xE33000000007000F)
(want-word "bra to itself (-8)" (sm53-assemble 'bra :target #xFFFFF8) #xE2400FFFFF87000F)
(want-word "@!P2 bra +#x100" (sm53-assemble 'bra :target #x100 :pred 2 :pred-not 1) #xE2400000100A000F)
(want-word "bra.ne (test 5)" (sm53-assemble 'bra :target 0 :cc-test 5) #xE240000000070005)
(want-word "ssy +#x20 (no guard)" (sm53-assemble 'ssy :target #x20) #xE290000002000000)
(want-word "pbk +#x40" (sm53-assemble 'pbk :target #x40) #xE2A0000004000000)
(want-word "pcnt +#x18" (sm53-assemble 'pcnt :target #x18) #xE2B0000001800000)
(want-word "cal +#x28" (sm53-assemble 'cal :target #x28) #xE260000002800000)
(want-word "pret +#x8" (sm53-assemble 'pret :target 8) #xE270000000800000)
(want-word "jmp #x1230" (sm53-assemble 'jmp :addr #x1230) #xE21000012307000F)
(want-word "jcal #x1230 (a guard, envytools)" (sm53-assemble 'jcal :addr #x1230) #xE220000123070000)
(want-word "brx r3 +#x10" (sm53-assemble 'brx :ra 3 :target #x10) #xE25000000107030F)

;; a program at #x1000, 6 instructions in 8 words: words 0 and 4 are scheduling words; the labels' addresses; a branch back to TOP
;; (#x1008) from the BRA at #x1028 is #x1008 - #x1030 = -#x28
(multiple-value-bind (words labels)
    (sm53-program '(top (mov32i :rd 1 :imm32 1) (iadd32i :rd 1 :ra 1 :imm32 1) mid (sync) (bra :target (:to top))
                    (exit) last (exit))
                  :code #x1000)
  (format t "words ~D~%" (length words))
  (dolist (l labels) (format t "label ~(~A~) ~X~%" (car l) (cdr l)))
  (want-word "word 0: a scheduling word" (aref words 0) +sm53-sched-word+)
  (want-word "word 4: a scheduling word" (aref words 4) +sm53-sched-word+)
  (want-word "bra top from #x1028" (aref words 5) (sm53-assemble 'bra :target (ldb (byte 24 0) -40)))
  (dotimes (i (length words)) (format t "~A~%" (sm53-disassemble (aref words i)))))

;; a program for a card, with its schedule: IPA's fields that are not used have to be 255
(loop for (want . fields) in '((t :mode 0 :rb 255 :rc 255) (nil :mode 0 :rb 0 :rc 255) (nil :mode 2 :rb 255) (t :mode 1 :rb 4 :rc 255))
      do (let ((why (sm53-card-check (list* 'ipa fields))))
           (format t "ipa~{ ~(~A~) ~A~}: ~:[taken~;~:*~A~]~%" fields why)
           (unless (eq (null why) want) (incf *fails*))))

(format t "~:[FAIL~;PASS~]~%" (= *fails* 0))
