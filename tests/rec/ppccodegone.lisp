;; PPU recompiler code-cache invalidation (src/rec/ppc.lisp, src/rec/block.lisp)
;; and lwarx/stwcx./mfocrf/bctrl lock-free queue parity against the interpreter.
;;
;; Lowered to C (lowcmp.cmake) the blocks are real x86-64 code; ECL runs the
;; reference (rec-reference-run), so both agree on:
;;   1. Chained blocks across a reclaimed PRX address: without os-code-gone the
;;      stale block/link still runs; with os-code-gone, sched-step calls
;;      rec-drop-stale and runs the replacement code cleanly.
;;   2. A lock-free lwarx/stwcx./mfocrf/bctrl dequeue loop (including a failed
;;      stwcx. with XER[SO]=1): recompiled matches interpreted bit-for-bit.
;;   3. Unloading one routine at a PRX slot address (os-code-gone) and loading
;;      the lock-free queue routine at the exact same address: sched-step runs
;;      the new routine with zero exceptions and exact state parity.
;;   4. A program that writes its own code (each turn another addi, then dcbst,
;;      sync, icbi, isync and the calls): in a line of its own, called through
;;      ctr, and in the line of the loop that writes it, called by bl, whose
;;      exits link with no key test. Each turn runs the new word, the blocks of
;;      other lines stay, and an icbi of a line no block holds drops nothing.
;;   5. A line and the OS (os-code-gone) told before one drop, in both orders:
;;      every block goes. A line alone: the blocks of other lines stay.
;;   6. Translations under way: a line marks those whose block may reach it and
;;      no other; one past the places there are is done again for any line.
(in-package :rec)

;; the HLE hooks, stubbed (src/sys/ps3/lv2 defines the real ones)
(defun lv2-syscall (cpu)
  (declare (type ppu cpu))
  (setf (aref (ppu-gpr cpu) 3) (wrap 64 (+ (aref (ppu-gpr cpu) 3) 1000))))
(defun hle-trap (cpu index)
  (declare (type ppu cpu) (ignore index))
  (setf (ppu-npc cpu) (ppu-lr cpu)))

(defconstant +org+ #x10000)
(defconstant +slot+ #x10100)
(defconstant +cb+ #x10200)
(defconstant +stop+ #x10300)
(defconstant +data+ #x40000)

(defmacro define-progs ()
  (let* ((caller (ppu-assemble `((b ,(- +slot+ +org+))) +org+))
         (prx1 (ppu-assemble '((li 3 5) (addi 4 3 10) (li 27 #xBAD) (blr)) +slot+))
         (prx2 (ppu-assemble '((li 3 7) (addi 4 3 20) (li 27 #x123) (blr)) +slot+))
         ;; Callback at +cb+: r20 += r3; r21 += 1; blr
         (cb (ppu-assemble '((add 20 20 3) (addi 21 21 1) (blr)) +cb+))
         ;; Lock-free queue dequeue loop (at +slot+):
         ;;   r31 = queue head pointer address (+data+)
         ;;   r20 = payload sum, r21 = callback count, r22 = last mfocrf CR0
         ;;   First tests an unmatched stwcx. (no reservation) with XER[SO]=1 so
         ;;   CR0 must become {LT=0, GT=0, EQ=0, SO=1} (0x1 in CR0, bit 3 set),
         ;;   leaving the head word intact, then drains the 3-node work queue
         ;;   via lwarx / stwcx. / mfocrf / mtctr / bctrl.
         (lfq (ppu-assemble
               `((mflr 26)
                 ;; unmatched stwcx. (reservation not valid): must NOT store, CR0 = 0x1 (SO=1)
                 (li 8 #xDEAD)
                 (stwcx. 8 0 31)
                 (mfocrf 23 #x80)
                 (beq fail_unmatched)
                 retry
                 (lwarx 9 0 31)
                 (cmpwi 9 0)
                 (beq done)
                 (lwz 10 0 9)
                 (stwcx. 10 0 31)
                 (mfocrf 22 #x80)
                 (bne retry)
                 (lwz 3 8 9)
                 (lwz 12 4 9)
                 (mtctr 12)
                 (bctrl)
                 (b retry)
                 fail_unmatched
                 (li 20 -1)
                 done
                 (mtlr 26)
                 (blr))
               +slot+))
         ;; r29 = the word to write, r30 = the turns; r20 adds up what the calls return
         (smc (ppu-assemble
               `((mflr 26) (li 20 0) (b loop)
                 near (addi 3 3 0) (blr)
                 loop
                 (lis 6 #x3863) (or 6 6 30) (stw 6 0 29)
                 (dcbst 0 29) (sync) (icbi 0 29) (sync) (isync)
                 (li 3 100) (mtctr 29) (bctrl) (add 20 20 3)
                 (li 3 1000) (bl near) (add 20 20 3)
                 (li 3 200) (mtctr 29) (bctrl) (add 20 20 3)
                 (addi 30 30 -1) (cmpwi 30 0) (bne loop)
                 (icbi 0 31)
                 (mtlr 26) (blr))
               +org+))
         (far (ppu-assemble '((addi 3 3 0) (blr)) +slot+)))
    `(progn
       (declaim (type (simple-array u32 (,(length caller))) *caller*)
                (type (simple-array u32 (,(length prx1))) *prx1*)
                (type (simple-array u32 (,(length prx2))) *prx2*)
                (type (simple-array u32 (,(length cb))) *cb*)
                (type (simple-array u32 (,(length lfq))) *lfq*)
                (type (simple-array u32 (,(length smc))) *smc*)
                (type (simple-array u32 (,(length far))) *far*))
       (defparameter *caller* (make-array ,(length caller) :element-type '(unsigned-byte 32) :initial-contents ',caller))
       (defparameter *prx1* (make-array ,(length prx1) :element-type '(unsigned-byte 32) :initial-contents ',prx1))
       (defparameter *prx2* (make-array ,(length prx2) :element-type '(unsigned-byte 32) :initial-contents ',prx2))
       (defparameter *cb* (make-array ,(length cb) :element-type '(unsigned-byte 32) :initial-contents ',cb))
       (defparameter *lfq* (make-array ,(length lfq) :element-type '(unsigned-byte 32) :initial-contents ',lfq))
       (defparameter *smc* (make-array ,(length smc) :element-type '(unsigned-byte 32) :initial-contents ',smc))
       (defparameter *far* (make-array ,(length far) :element-type '(unsigned-byte 32) :initial-contents ',far)))))

(define-progs)

(declaim (type ppu *a* *b*))
(defvar *a* (make-ppu))
(defvar *b* (make-ppu))

(defmacro write-words (addr arr)
  (let ((a (gensym "A")) (i (gensym "I")))
    `(let ((,a ,addr))
       (declare (type u32 ,a))
       (dotimes (,i (length ,arr))
         (mem-write 32 (+ ,a (* 4 ,i)) (aref ,arr ,i))))))

(defun reset-cpu (cpu pc)
  (declare (type ppu cpu) (type u64 pc))
  (dotimes (i 32)
    (setf (aref (ppu-gpr cpu) i) 0
          (aref (ppu-fpr cpu) i) 0
          (aref (ppu-vr cpu) i) 0))
  (setf (ppu-cr cpu) 0
        (ppu-xer cpu) #x80000000          ; SO=1 to verify stwcx. propagates XER[SO] into CR0[SO]
        (ppu-ctr cpu) 0
        (ppu-lr cpu) +stop+
        (ppu-pc cpu) pc
        (ppu-npc cpu) 0
        (ppu-reserve-addr cpu) 0
        (ppu-reserve-valid cpu) 0
        (ppu-reserve-data cpu) 0
        (ppu-exc cpu) 0
        (ppu-fpscr cpu) 0
        (ppu-vscr cpu) 0)
  (setf (aref (ppu-gpr cpu) 31) +data+))

(defun init-queue ()
  "3-node singly-linked work queue at +data+: payloads 11, 22, 33 -> sum 66, count 3"
  (dotimes (i 32) (mem-write 32 (+ +data+ (* 4 i)) 0))
  (let ((n0 (+ +data+ #x20)) (n1 (+ +data+ #x40)) (n2 (+ +data+ #x60)))
    (mem-write 32 +data+ n0)
    (mem-write 32 n0 n1) (mem-write 32 (+ n0 4) +cb+) (mem-write 32 (+ n0 8) 11)
    (mem-write 32 n1 n2) (mem-write 32 (+ n1 4) +cb+) (mem-write 32 (+ n1 8) 22)
    (mem-write 32 n2 0)  (mem-write 32 (+ n2 4) +cb+) (mem-write 32 (+ n2 8) 33)))

(defun same-p (a b)
  (declare (type ppu a b))
  (let ((ok t))
    (dotimes (i 32)
      (unless (= (aref (ppu-gpr a) i) (aref (ppu-gpr b) i))
        (setq ok nil)
        (host-write-string " r") (host-write-dec i) (host-write-string " ")
        (host-write-hex (aref (ppu-gpr a) i) 16) (host-write-string "/")
        (host-write-hex (aref (ppu-gpr b) i) 16)))
    (and ok (= (ppu-cr a) (ppu-cr b)) (= (ppu-xer a) (ppu-xer b))
         (= (ppu-ctr a) (ppu-ctr b)) (= (ppu-lr a) (ppu-lr b))
         (= (ppu-pc a) (ppu-pc b)) (= (ppu-exc a) (ppu-exc b)))))

(defun sched-run-until-stop (cpu)
  "run CPU through LV2's SCHED-STEP until pc reaches +stop+ or an exception fires"
  (declare (type ppu cpu))
  (let ((total 0))
    (declare (type u32 total))
    (loop
      (when (or (= (ppu-pc cpu) +stop+) (/= (ppu-exc cpu) 0) (>= total 10000)) (return total))
      (setq total (+ total (sys.ps3.lv2::sched-step cpu 200))))))

;; 1. Chained blocks across a reclaimed address: +org+ branches to +slot+.
;;    Running twice populates the link cell from +org+ to +slot+.
;;    Then +slot+ is overwritten with PRX 2. With gone=0 the stale block/link
;;    still runs (r3=5, r4=15); with gone=1 os-code-gone drops it (r3=7, r4=27).
(defun code-gone-one (gone)
  (declare (type u8 gone))
  (rec-reset)
  (setq *rec-stale* 0)
  (write-words +org+ *caller*)
  (write-words +slot+ *prx1*)
  (mem-write 32 +stop+ 0)
  (reset-cpu *b* +org+)
  (sched-run-until-stop *b*)
  (reset-cpu *b* +org+)
  (sched-run-until-stop *b*)
  (let ((first-r3 (aref (ppu-gpr *b*) 3)) (first-r4 (aref (ppu-gpr *b*) 4)))
    (declare (type u64 first-r3 first-r4))
    (write-words +slot+ *prx2*)
    (when (= gone 1) (sys.ps3.lv2::os-code-gone +slot+ #x1000))
    (reset-cpu *b* +org+)
    (sched-run-until-stop *b*)
    (host-write-string "reclaimed slot, os-code-gone ") (host-write-dec gone)
    (host-write-string ": r3 ") (host-write-udec first-r3) (host-write-string " then ")
    (host-write-udec (aref (ppu-gpr *b*) 3)) (host-write-string ", r4 ")
    (host-write-udec first-r4) (host-write-string " then ")
    (host-write-udec (aref (ppu-gpr *b*) 4))
    (host-newline)))

;; 2. Lock-free lwarx/stwcx./mfocrf/bctrl queue parity: interpreted vs recompiled.
(defun run-lockfree-parity ()
  (write-words +slot+ *lfq*)
  (write-words +cb+ *cb*)
  (mem-write 32 +stop+ 0)
  (init-queue)
  (reset-cpu *a* +slot+)
  (let ((na (ppu-run *a* +stop+ 10000)) (ha (mem-read 32 +data+)))
    (init-queue)
    (reset-cpu *b* +slot+)
    (rec-reset)
    (let ((nb (rec-run *b* +stop+ 10000)) (hb (mem-read 32 +data+)))
      (host-write-string "lock-free lwarx/stwcx./mfocrf/bctrl: ") (host-write-udec na)
      (host-write-string " steps, sum ") (host-write-udec (aref (ppu-gpr *a*) 20))
      (host-write-string ", count ") (host-write-udec (aref (ppu-gpr *a*) 21))
      (host-write-string ", cr0-fail ") (host-write-hex (aref (ppu-gpr *a*) 23) 8)
      (host-write-string ", cr0-ok ") (host-write-hex (aref (ppu-gpr *a*) 22) 8)
      (host-write-string ", head ") (host-write-udec ha)
      (host-write-string (if (and (= na nb) (= ha hb) (same-p *a* *b*)) " same" " DIFFER"))
      (host-newline))))

;; 3. PRX unload/reload into the exact same reclaimed address (+slot+):
;;    PRX 1 runs first via chained caller -> +slot+; then PRX 1 is unloaded
;;    (os-code-gone) and the lock-free queue routine (PRX 2) loads at +slot+.
;;    sched-step must execute PRX 2 with zero exceptions and match ppu-run.
(defun run-prx-reload-lockfree ()
  (rec-reset)
  (setq *rec-stale* 0)
  (write-words +org+ *caller*)
  (write-words +slot+ *prx1*)
  (write-words +cb+ *cb*)
  (mem-write 32 +stop+ 0)
  ;; warm both blocks and the link cell with PRX 1
  (reset-cpu *b* +org+)
  (sched-run-until-stop *b*)
  (reset-cpu *b* +org+)
  (sched-run-until-stop *b*)
  ;; unload PRX 1, load PRX 2 (lock-free work queue) at the same address
  (sys.ps3.lv2::os-code-gone +slot+ #x1000)
  (write-words +slot+ *lfq*)
  (init-queue)
  (reset-cpu *a* +org+)
  (ppu-run *a* +stop+ 10000)
  (let ((ha (mem-read 32 +data+)))
    (init-queue)
    (reset-cpu *b* +org+)
    ;; sched-step stops on the illegal word 0 at +stop+, setting exc; compare against ppu-run to +stop+
    (let ((nb (sched-run-until-stop *b*)) (hb (mem-read 32 +data+)))
      ;; clear the +stop+ sentinel exception so same-p compares the state reached at +stop+
      (when (and (= (ppu-pc *b*) +stop+) (= (ppu-exc *b*) 1))
        (setf (ppu-exc *b*) 0))
      (host-write-string "prx reload into lock-free queue: ") (host-write-udec nb)
      (host-write-string " steps, sum ") (host-write-udec (aref (ppu-gpr *b*) 20))
      (host-write-string ", count ") (host-write-udec (aref (ppu-gpr *b*) 21))
      (host-write-string ", head ") (host-write-udec hb)
      (host-write-string (if (and (= ha hb) (same-p *a* *b*)) " same" " DIFFER"))
      (host-newline))))

;; 4. Self-modifying code: interpreted vs recompiled, the word written at WHERE.
(defun smc-load (where)
  (declare (type u32 where))
  (write-words +org+ *smc*)
  (write-words +slot+ *far*)
  (mem-write 32 +stop+ 0)
  where)

(defun run-smc (label where)
  (declare (type u32 where))
  (smc-load where)
  (reset-cpu *a* +org+)
  (setf (aref (ppu-gpr *a*) 29) where (aref (ppu-gpr *a*) 30) 5)
  (ppu-run *a* +stop+ 10000)
  (smc-load where)
  (rec-reset)
  (reset-cpu *b* +org+)
  (setf (aref (ppu-gpr *b*) 29) where (aref (ppu-gpr *b*) 30) 5)
  (let ((gone *rec-lines-gone*) (resets *rec-gen*))
    (declare (type u64 gone) (type u32 resets))
    (sched-run-until-stop *b*)
    (when (and (= (ppu-pc *b*) +stop+) (= (ppu-exc *b*) 1))
      (setf (ppu-exc *b*) 0))
    (host-write-string label)
    (host-write-string ": sum ") (host-write-udec (aref (ppu-gpr *a*) 20))
    (host-write-string ", lines dropped ") (host-write-udec (- *rec-lines-gone* gone))
    (host-write-string ", whole drops ") (host-write-udec (- *rec-gen* resets))
    (host-write-string (if (same-p *a* *b*) " same" " DIFFER"))
    (host-newline)))

;; 5. Who is told first makes no difference: the blocks of +org+ stay only when the line of +slot+ came alone.
(defun gone-order (label line os-first os-last)
  (declare (type u32 line os-first os-last))
  (smc-load +slot+)
  (rec-reset)
  (reset-cpu *b* +org+)
  (setf (aref (ppu-gpr *b*) 29) +slot+ (aref (ppu-gpr *b*) 30) 2)
  (sched-run-until-stop *b*)
  (unless (= *rec-stale* 0) (rec-drop-stale))
  (rec-lookup +org+) (rec-lookup +slot+)
  (when (= os-first 1) (sys.ps3.lv2::os-code-gone #x90000 #x1000))
  (when (= line 1) (rec-code-line-gone +slot+))
  (when (= os-last 1) (sys.ps3.lv2::os-code-gone #x90000 #x1000))
  (rec-drop-stale)
  (host-write-string label)
  (host-write-string (if (= (host-rec-tag *rec-tag* (rec-slot +org+)) (+ +org+ 1)) ": another line's block stays" ": another line's block goes"))
  (host-write-string (if (= (host-rec-tag *rec-tag* (rec-slot +slot+)) (+ +slot+ 1)) ", its own stays" ", its own goes"))
  (host-newline))

;; 6. A translation of the block at PC with the line of EA told of meanwhile: is it done again?
(defun made-while (pc ea)
  (declare (type u64 pc ea))
  (let ((place (rec-making pc)))
    (declare (type u64 place))
    (rec-code-line-gone ea)
    (rec-lock)
    (let ((again (rec-made pc place)))
      (host-rec-unlock)
      again)))

(defun run-making ()
  (rec-reset)
  (host-write-string "a translation, done again when a line is told of: its own ")
  (host-write-udec (made-while +slot+ +slot+))
  (host-write-string ", the last it can reach ")
  (host-write-udec (made-while +slot+ (+ +slot+ (* 4 (- +rec-max-insns+ 1)))))
  (host-write-string ", the one after ")
  (host-write-udec (made-while +slot+ (+ +slot+ (* 4 +rec-max-insns+) 127)))
  (host-write-string ", the one before ")
  (host-write-udec (made-while +slot+ (- +slot+ 1)))
  (host-newline)
  (dotimes (i +rec-made-max+) (rec-making +org+))
  (host-write-string "with every place taken: a far line ")
  (host-write-udec (made-while +slot+ #x90000))
  (rec-lock)
  (let ((marked 0))
    (declare (type u32 marked))
    (dotimes (i +rec-made-max+) (setq marked (+ marked (rec-made +org+ i))))
    (host-rec-unlock)
    (host-write-string ", of those with a place ") (host-write-udec marked))
  (host-write-string ", then with one free ")
  (host-write-udec (made-while +slot+ #x90000))
  (host-newline)
  (rec-reset)
  (setq *rec-stale* 0 *rec-gone-all* 0 *rec-gone-n* 0))

(define-entry main "main" ()
  (run-smc "a word written in a line of its own" +slot+)
  (run-smc "a word written in the line of its writer" (+ +org+ 12))
  (gone-order "a line told of" 1 0 0)
  (gone-order "the OS, then a line" 1 1 0)
  (gone-order "a line, then the OS" 1 0 1)
  (run-making)
  (code-gone-one 0)
  (code-gone-one 1)
  (run-lockfree-parity)
  (run-prx-reload-lockfree))

#-ctil (main)
