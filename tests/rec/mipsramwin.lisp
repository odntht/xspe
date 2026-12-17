;;;; mipsramwin.lisp - differential test for MIPS RAM windows (loads only) + prefix exits + MIPS-BUS-READn.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(isel:define-guest-address-map isa.mips::r5900 isa.mips::mips-bus-read32
  :address 1 :size 2
  :windows ((:name :ram :clear #xD0000000 :mask #x01FFFFFF :align t :order :le
             :sizes (8 16 32 64 128))))

(in-package :rec)

(declaim (type u32 *mmio-reads* *mmio-last-bits* *mmio-last-addr*))
(defparameter *mmio-reads* 0)
(defparameter *mmio-last-bits* 0)
(defparameter *mmio-last-addr* 0)

(defun test-mmio-read (bits a)
  (declare (type u8 bits) (type u32 a))
  (setq *mmio-reads* (+ *mmio-reads* 1)
        *mmio-last-bits* bits
        *mmio-last-addr* a)
  (let ((tag (logior #x5A000000 (logand a #x00FFFFFF))))
    (cond ((= bits 8) (logand tag #xFF))
          ((= bits 16) (logand tag #xFFFF))
          ((= bits 32) tag)
          ((= bits 64) (logior (ash (wrap 32 (+ tag 1)) 32) tag))
          (t (logior (ash (wrap 32 (+ tag 3)) 96)
                     (ash (wrap 32 (+ tag 2)) 64)
                     (ash (wrap 32 (+ tag 1)) 32)
                     tag)))))

(isa.mips:define-mips-bus-window-readers
  :isa isa.mips::r5900
  :map isa.mips::mips-bus-read32
  :fallback test-mmio-read)

;; Instruction fetches and host test setup writes use RAM directly (00000000..01FFFFFF)
(defun isa.mips::mips-bus-fetch32 (a)
  (declare (type (unsigned-byte 32) a))
  (mem-read 32 (logand a #x01FFFFFC) :le))

(defun isa.mips::mips-bus-write32 (a v)
  (declare (type (unsigned-byte 32) a v))
  (when (= (logand a #xD0000000) 0)
    (mem-write 32 (logand a #x01FFFFFF) v :le))
  nil)

(defun rec-phys (pc)
  (declare (type u64 pc))
  (let ((p (logand pc #x01FFFFFF)))
    (if (and (= (logand pc #xD0000000) 0)
             (< p (- #x02000000 (* 4 +rec-max-insns+)))
             (= (logand pc 3) 0))
        p
        #xFFFFFFFF)))

(defun rec-fetch (addr)
  (declare (type u64 addr))
  (mem-read 32 (logand addr #x01FFFFFC) :le))

(define-rec-ram-window-read isa.mips::r5900 :prefix-exit t)

(defun rec-links-p () t)

(defmacro rec-step-body (form)
  `(let ((pc (isa.mips::mips-pc cpu)))
     (declare (type u32 pc))
     ,form
     (or (/= (isa.mips::mips-exc cpu) 0)
         (/= (isa.mips::mips-pc cpu) (wrap 32 (+ pc 4))))))

(define-entry rec-step "rec_step" (cpu insn)
  (declare (type isa.mips::mips cpu) (type u32 insn))
  (rec-step-body (isa.mips::r5900-step cpu)))

(define-mips-rec-steps :r5900 rec-step rec-step-body :pos nil :fetch nil)

(defun rec-may-run-p (cpu)
  (declare (type isa.mips::mips cpu))
  (and (= *rec-enabled* 1)
       (rec-boundary-clear-p isa.mips::mips cpu)
       (/= (rec-phys (isa.mips::mips-pc cpu)) #xFFFFFFFF)))

(define-rec-slice-steps test-cpu-steps isa.mips::mips
  :run isa.mips::r5900-run
  :step isa.mips::r5900-step
  :retired (isa.mips::mips-retired cpu))

;; ---- Test programs assembled statically -------------------------------------
(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; Program 0: in-window loads across 8/16/32/64/128 widths with live dirty GPRs
  ;; r1 = #x00200000 (RAM), r12 = #x20200000 (mirror)
  (defparameter *prog-in*
    (isa.mips::mips-assemble :r5900
      '(start
        (addiu 2 0 11)
        (addiu 3 0 22)
        (lb 4 0 1)
        (lbu 5 1 12)
        (lh 6 2 1)
        (lhu 7 4 12)
        (lw 8 8 1)
        (lwu 9 12 12)
        (ld 10 16 1)
        (lq 11 32 12)
        (addu 13 2 3)
        (addu 14 13 8)
        (break 0 0))
      #x00100000))

  ;; Out-of-window load programs (8, 16, 32, 64, 128 bits): dirty register before + after
  ;; r1 = #x10001000 (out-of-window MMIO), r2 incremented before load and read after
  (defparameter *prog-oow8*
    (isa.mips::mips-assemble :r5900 '(start (addiu 2 2 7) (lb 5 0 1) (addiu 3 2 100) (break 0 0)) #x00101000))
  (defparameter *prog-oow16*
    (isa.mips::mips-assemble :r5900 '(start (addiu 2 2 7) (lh 5 0 1) (addiu 3 2 100) (break 0 0)) #x00101100))
  (defparameter *prog-oow32*
    (isa.mips::mips-assemble :r5900 '(start (addiu 2 2 7) (lw 5 0 1) (addiu 3 2 100) (break 0 0)) #x00101200))
  (defparameter *prog-oow64*
    (isa.mips::mips-assemble :r5900 '(start (addiu 2 2 7) (ld 5 0 1) (addiu 3 2 100) (break 0 0)) #x00101300))
  (defparameter *prog-oow128*
    (isa.mips::mips-assemble :r5900 '(start (addiu 2 2 7) (lq 5 0 1) (addiu 3 2 100) (break 0 0)) #x00101400))

  ;; Misaligned in-window load: exits at prefix and traps with BadVAddr via interpreter
  ;; r1 = #x00200000, lw at +2 -> BadVAddr #x00200002, dirty r2 = 42 preserved
  (defparameter *prog-unaligned*
    (isa.mips::mips-assemble :r5900 '(start (addiu 2 0 42) (lw 5 2 1) (addiu 3 0 99) (break 0 0)) #x00102000))

  ;; Delay-slot out-of-window load: prefix exit preserves delay-slot npc/bd and branches to target
  (defparameter *prog-slot*
    (isa.mips::mips-assemble :r5900
      '(start (addiu 2 0 99) (beq 0 0 target) (lw 5 0 1) (addiu 6 0 777)
        target (addiu 6 5 1) (break 0 0))
      #x00103000))

  ;; Linked blocks exiting at prefix inside the chained second block
  ;; Block 1 at #x00104000 jumps via j target (#x00104100), block 2 has dirty r3 then oow lw then break
  (defparameter *prog-chain*
    (append
      (isa.mips::mips-assemble :r5900 '(start (addiu 2 0 10) (j #x00104100) (addiu 4 0 5)) #x00104000)
      (isa.mips::mips-assemble :r5900 '(target (addiu 3 2 20) (lw 5 0 1) (addu 6 3 5) (break 0 0)) #x00104100))))

(defmacro define-word-arrays ()
  `(progn
     ,@(loop for (sym len-sym words) in `((*w-in* +w-in-len+ ,*prog-in*)
                                          (*w-oow8* +w-oow8-len+ ,*prog-oow8*)
                                          (*w-oow16* +w-oow16-len+ ,*prog-oow16*)
                                          (*w-oow32* +w-oow32-len+ ,*prog-oow32*)
                                          (*w-oow64* +w-oow64-len+ ,*prog-oow64*)
                                          (*w-oow128* +w-oow128-len+ ,*prog-oow128*)
                                          (*w-unalign* +w-unalign-len+ ,*prog-unaligned*)
                                          (*w-slot* +w-slot-len+ ,*prog-slot*)
                                          (*w-chain* +w-chain-len+ ,*prog-chain*))
             append `((defconstant ,len-sym ,(length words))
                      (defparameter ,sym
                        (make-array ,(length words) :element-type '(unsigned-byte 32)
                                    :initial-contents ',words))))))

(define-word-arrays)

(declaim (type isa.mips::mips *cpu-ref* *cpu-rec*))
(defvar *cpu-ref* (isa.mips::make-mips))
(defvar *cpu-rec* (isa.mips::make-mips))

(defun put-words (at words from len)
  (declare (type u32 at from len) (type (simple-array u32 (*)) words))
  (dotimes (i len) (isa.mips::mips-bus-write32 (+ at (* 4 i)) (aref words (+ from i))))
  nil)

(defun init-data-ram ()
  ;; Test data at physical #x00200000..#x0020003F (note high bits of bytes for sign-extension tests)
  (mem-write 64 #x00200000 #x1234FEDC89AB7680 :le)
  (mem-write 64 #x00200008 #x80000001F00D1234 :le)
  (mem-write 64 #x00200010 #x0123456789ABCDEF :le)
  (mem-write 64 #x00200018 #x1111222233334444 :le)
  (mem-write 128 #x00200020 #xAABBCCDDEEFF00112233445566778899 :le)
  nil)

(defun init-cpu (cpu pc r1-val)
  (declare (type isa.mips::mips cpu) (type u32 pc r1-val))
  (isa.mips::mips-reset cpu pc)
  (setf (isa.mips::mips-hi cpu) 0 (isa.mips::mips-lo cpu) 0
        (isa.mips::mips-hi1 cpu) 0 (isa.mips::mips-lo1 cpu) 0
        (isa.mips::mips-sa cpu) 0 (isa.mips::mips-retired cpu) 0)
  (dotimes (i 32)
    (setf (aref (isa.mips::mips-gpr cpu) i) 0
          (aref (isa.mips::mips-gprhi cpu) i) 0))
  (setf (aref (isa.mips::mips-gpr cpu) 1) r1-val
        (aref (isa.mips::mips-gpr cpu) 12) (logior r1-val #x20000000)
        (aref (isa.mips::mips-gpr cpu) 2) 5)
  nil)

(defun run-until-stop (cpu max-steps)
  (declare (type isa.mips::mips cpu) (type u32 max-steps))
  (let ((total 0))
    (declare (type u32 total))
    (loop
      (when (or (>= total max-steps) (/= (isa.mips::mips-exc cpu) 0)) (return total))
      (setq total (+ total (test-cpu-steps cpu (- max-steps total)))))))

(defun check-same-state (name a b)
  (declare (type isa.mips::mips a b))
  (dotimes (i 32)
    (unless (and (= (aref (isa.mips::mips-gpr a) i) (aref (isa.mips::mips-gpr b) i))
                 (= (aref (isa.mips::mips-gprhi a) i) (aref (isa.mips::mips-gprhi b) i)))
      (host-write-string "FAIL ") (host-write-string name)
      (host-write-string " gpr ") (host-write-dec i) (host-newline)
      (return-from check-same-state nil)))
  (unless (and (= (isa.mips::mips-pc a) (isa.mips::mips-pc b))
               (= (isa.mips::mips-npc a) (isa.mips::mips-npc b))
               (= (isa.mips::mips-nnpc a) (isa.mips::mips-nnpc b))
               (= (isa.mips::mips-bd a) (isa.mips::mips-bd b))
               (= (isa.mips::mips-exc a) (isa.mips::mips-exc b))
               (= (aref (isa.mips::mips-cop0 a) 8) (aref (isa.mips::mips-cop0 b) 8)))
    (host-write-string "FAIL ") (host-write-string name)
    (host-write-string " ctrl pc ") (host-write-hex (isa.mips::mips-pc a) 8)
    (host-write-string "/") (host-write-hex (isa.mips::mips-pc b) 8)
    (host-write-string " exc ") (host-write-dec (isa.mips::mips-exc a))
    (host-write-string "/") (host-write-dec (isa.mips::mips-exc b)) (host-newline)
    (return-from check-same-state nil))
  t)

(defun run-diff-case (name pc r1-val words len expected-mmio expected-bits expected-addr)
  (declare (type u32 pc r1-val len expected-mmio expected-bits expected-addr)
           (type (simple-array u32 (*)) words))
  (init-data-ram)
  (put-words pc words 0 len)
  (rec-reset)
  ;; Reference arm (interpreter)
  (setq *mmio-reads* 0 *mmio-last-bits* 0 *mmio-last-addr* 0 *rec-enabled* 0)
  (init-cpu *cpu-ref* pc r1-val)
  (run-until-stop *cpu-ref* 64)
  ;; Recompiler arm
  (setq *mmio-reads* 0 *mmio-last-bits* 0 *mmio-last-addr* 0 *rec-enabled* 1)
  (init-cpu *cpu-rec* pc r1-val)
  (run-until-stop *cpu-rec* 64)
  (unless (check-same-state name *cpu-ref* *cpu-rec*)
    (return-from run-diff-case nil))
  (unless (and (= *mmio-reads* expected-mmio)
               (or (= expected-mmio 0)
                   (and (= *mmio-last-bits* expected-bits)
                        (= *mmio-last-addr* expected-addr))))
    (host-write-string "FAIL ") (host-write-string name)
    (host-write-string " mmio ") (host-write-dec *mmio-reads*)
    (host-write-string " bits ") (host-write-dec *mmio-last-bits*)
    (host-write-string " addr ") (host-write-hex *mmio-last-addr* 8) (host-newline)
    (return-from run-diff-case nil))
  t)

(define-entry main "main" ()
  (init-data-ram)
  ;; 1. Generated MIPS-BUS-READn direct check across 8/16/32/64/128
  (setq *mmio-reads* 0)
  (unless (and (= (isa.mips::mips-bus-read8 #x00200000) #x80)
               (= (isa.mips::mips-bus-read16 #x20200002) #x89AB)
               (= (isa.mips::mips-bus-read32 #x20200008) #xF00D1234)
               (= (isa.mips::mips-bus-read64 #x00200010) #x0123456789ABCDEF)
               (= (isa.mips::mips-bus-read128 #x20200020) #xAABBCCDDEEFF00112233445566778899)
               (= *mmio-reads* 0))
    (host-write-string "FAIL direct in-window bus readers") (host-newline)
    (return-from main 1))
  (unless (and (= (isa.mips::mips-bus-read32 #x10000044) #x5A000044)
               (= *mmio-reads* 1))
    (host-write-string "FAIL direct oow bus reader") (host-newline)
    (return-from main 1))
  ;; 2. Guarded in-window fast path across 8/16/32/64/128
  (unless (run-diff-case "in-window" #x00100000 #x00200000 *w-in* +w-in-len+ 0 0 0)
    (return-from main 1))
  ;; 3. Prefix-exit fallback -> MIPS-BUS-READn for 8/16/32/64/128
  (unless (and (run-diff-case "oow-8" #x00101000 #x10001000 *w-oow8* +w-oow8-len+ 1 8 #x10001000)
               (run-diff-case "oow-16" #x00101100 #x10001000 *w-oow16* +w-oow16-len+ 1 16 #x10001000)
               (run-diff-case "oow-32" #x00101200 #x10001000 *w-oow32* +w-oow32-len+ 1 32 #x10001000)
               (run-diff-case "oow-64" #x00101300 #x10001000 *w-oow64* +w-oow64-len+ 1 64 #x10001000)
               (run-diff-case "oow-128" #x00101400 #x10001000 *w-oow128* +w-oow128-len+ 1 128 #x10001000))
    (return-from main 1))
  ;; 4. Misaligned in-window load exits prefix and traps with AdEL + BadVAddr
  (unless (and (run-diff-case "unaligned" #x00102000 #x00200000 *w-unalign* +w-unalign-len+ 0 0 0)
               (= (isa.mips::mips-exc *cpu-rec*) isa.mips:+exc-adel+)
               (= (aref (isa.mips::mips-cop0 *cpu-rec*) 8) #x00200002))
    (host-write-string "FAIL unaligned trap check") (host-newline)
    (return-from main 1))
  ;; 5. Out-of-window load in delay slot
  (unless (run-diff-case "delay-slot" #x00103000 #x10001000 *w-slot* +w-slot-len+ 1 32 #x10001000)
    (return-from main 1))
  ;; 6. Chained linked-block prefix exit (fill on run 1, execute via link on run 2)
  (put-words #x00104000 *w-chain* 0 3)
  (put-words #x00104100 *w-chain* 3 (- +w-chain-len+ 3))
  (rec-reset)
  (setq *rec-enabled* 1)
  (dotimes (round 2)
    (declare (ignorable round))
    (setq *mmio-reads* 0 *mmio-last-bits* 0 *mmio-last-addr* 0)
    (init-cpu *cpu-rec* #x00104000 #x10001000)
    (run-until-stop *cpu-rec* 64)
    (unless (and (= (aref (isa.mips::mips-gpr *cpu-rec*) 3) 30)
                 (= (aref (isa.mips::mips-gpr *cpu-rec*) 5) #x5A001000)
                 (= (aref (isa.mips::mips-gpr *cpu-rec*) 6) #x5A00101E)
                 (= *mmio-reads* 1)
                 (= *mmio-last-bits* 32))
      (host-write-string "FAIL chained prefix exit") (host-newline)
      (return-from main 1)))
  (when (= (rec-linked) 0)
    (host-write-string "FAIL expected linked chain execution") (host-newline)
    (return-from main 1))
  (host-write-string "PASS") (host-newline)
  0)
