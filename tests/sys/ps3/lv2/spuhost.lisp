;; SPUs beside PPU threads in the host mode, after spucas.lisp: each SPU of
;; the pool on a host thread of its own (spu.lisp, "The host mode").
;;   F  three SPUs and the four PPU threads of program D add to one word of
;;      one line, the SPUs with getllar and putllc, M each, then each SPU
;;      puts its mark in a quadword of its own by DMA. The word must be
;;      4N + 3M and every mark there.
;;   H  a PPU thread and a SPURS task (spurs.lisp) in turn, K times: the
;;      thread signals the task (_cellSpursSendSignal), the task, parked in
;;      its WAIT_SIGNAL call, goes on (spu-go wakes its host thread), counts,
;;      puts the count by DMA and waits again; the thread waits for the count
;;      before its next signal. The count must be K, the task gone (EXIT).
;;   W  F with a watch (watch.lisp) on 4 bytes. On SPU 0's mark alone: one
;;      line, by SPU 0. On one word where SPUs 1 and 2 both put their marks:
;;      two lines in the order the run took, each by the SPU whose mark it
;;      shows (the host mode's check holds the machine lock with the SPU's
;;      instruction, so no other check names another writer).
;;   G  the three SPUs of F add M each to a job guard's count while a PPU
;;      thread takes N from it through cellSpursJobGuardNotify, whose
;;      read-modify-write takes the line's stripe (spu-shared-line), then
;;      waits for the marks. The count must be N + 1 - N + 3M: one write
;;      landing between a putllc's check and its store loses a step.
;;   I  three SPUs enable the decrementer's event and the interrupts, write
;;      the decrementer and block on a channel that nobody writes. The
;;      decrementer counts by the system's time base; when it passes 0 the
;;      blocked SPU takes the interrupt at LS 0, whose handler counts and
;;      sends the program on through SRR0 to put its mark. The PPU thread
;;      of G waits for the three marks, each its SPU's own plus one
;;      handler run. Nobody wakes the SPUs: the pool looks at them again.
;;   L  an SPU takes the reservation of a line (getllar), finds the line's
;;      word as it last saw it and waits on SPU_RdEventStat for the
;;      reservation to be lost, with nothing else to wake it; a PPU thread
;;      sleeps half a millisecond, stores the next count in the line with a
;;      plain store, and waits for the SPU to put that count back by DMA, K
;;      times. The SPU's count must be K: each store ends the SPU's wait.
;;   N  a PPU thread and an SPU share a 128-byte reservation line on distinct
;;      words (word 0: event, word 1: waiter), K rounds: the SPU publishes
;;      event = round via getllar/putllc and writes ack = round if waiter
;;      already held round; the PPU reserves word 1 (lwarx), checks word 0,
;;      and commits waiter = round (stwcx.) only if word 0 was still old,
;;      then waits for ack = round. An SPU putllc to word 0 between lwarx
;;      and stwcx. must break the PPU's reservation on word 1 so stwcx.
;;      retries and sees event = round instead of deadlocking on ack.
(in-package :sys.ps3.lv2)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; r3 the LS buffer (0x1000), r4 the line's EA, r5 M, r20 the mark, r21 its EA
  (defparameter *spuf-asm*
    '(f-loop
      (wrch 16 3) (il 10 0) (wrch 17 10) (wrch 18 4) (il 11 #xD0) (wrch 21 11) (rdch 12 27)   ; getllar
      (lqd 7 0 3) (il 8 1) (fsmbi 9 #xF000) (and 8 8 9) (a 7 7 8) (stqd 7 0 3)               ; word + 1
      (wrch 16 3) (wrch 17 10) (wrch 18 4) (il 11 #xB4) (wrch 21 11) (rdch 12 27)            ; putllc
      (brnz 12 f-loop)                                                                     ; lost: again
      (ai 5 5 -1) (brnz 5 f-loop)
      ;; the mark: 16 bytes from LS 0x2000 to r21, tag 0, waited for
      (ila 22 #x2000) (stqd 20 0 22) (wrch 16 22) (il 23 0) (wrch 17 23) (wrch 18 21)
      (il 23 16) (wrch 19 23) (il 23 0) (wrch 20 23) (il 23 #x20) (wrch 21 23)
      (il 23 1) (wrch 22 23) (il 23 2) (wrch 23 23) (rdch 24 24)
      (stop #x2003)))

  ;; the vector at LS 0, the program from 4: r5 the ticks, r20 the mark, r21
  ;; its EA; r3 counts the handler's runs
  (defparameter *spui-asm*
    '((br i-handler)
      (il 2 #x20) (wrch 1 2)                         ; the event mask: the decrementer
      (wrch 7 5) (wrch 2 2)                          ; the ticks; the new SPU's own underflow acknowledged
      (ila 2 i-wait) (bi 2 :rb 16)                   ; bie
      i-wait
      (rdch 9 3)                                     ; the signal register: blocks for ever
      (stop #x2004)
      i-out
      (a 20 20 3)
      (ila 22 #x2000) (stqd 20 0 22) (wrch 16 22) (il 23 0) (wrch 17 23) (wrch 18 21)
      (il 23 16) (wrch 19 23) (il 23 0) (wrch 20 23) (il 23 #x20) (wrch 21 23)
      (il 23 1) (wrch 22 23) (il 23 2) (wrch 23 23) (rdch 24 24)
      (stop #x2003)
      i-handler
      (rdch 11 0) (wrch 2 11) (ai 3 3 1) (ila 15 i-out) (wrch 14 15) (iret)))

  ;; the task: r21 the count's EA, r22 K; its system calls through LS 0xA70
  (defparameter *spuh-asm*
    '(h-top
      (il 3 2) (ila 70 #xA70) (bisl 0 70)                                                  ; WAIT_SIGNAL
      (ai 20 20 1)
      (ila 22 #x2000) (stqd 20 0 22) (wrch 16 22) (il 23 0) (wrch 17 23) (wrch 18 21)
      (il 23 16) (wrch 19 23) (il 23 0) (wrch 20 23) (il 23 #x20) (wrch 21 23)
      (il 23 1) (wrch 22 23) (il 23 2) (wrch 23 23) (rdch 24 24)
      (ai 22 22 -1) (brnz 22 h-top)
      (il 3 0) (ila 70 #xA70) (bisl 0 70)))                                                ; EXIT

  (defun hcall-in (module name)
    "call MODULE's NAME through its HLE thunk (clobbers r0, ctr, lr)"
    (let ((a (hle-thunk-address (hfn-index (find-hle-fn module name)))))
      `((lis 0 ,(ash a -16)) (ori 0 0 ,(logand a #xFFFF)) (mtctr 0) (bctrl))))

  ;; the PPU side of H: r30 the data, r28 K, r27 the signals sent
  (defparameter *ppuh-asm*
    `(main-h
      (lis 30 4) (lwz 28 #x300 30) (li 27 0)
      h-loop
      (lwz 3 #x304 30) (li 4 0) ,@(hcall-in "cellSpurs" "_cellSpursSendSignal")
      (stw 3 #x308 30)
      (addi 27 27 1)
      h-wait
      (lwz 5 #x310 30) (cmpw 5 27) (beq h-next)
      ,@(syscall 43)
      (b h-wait)
      h-next
      (cmpw 27 28) (bne h-loop)
      (li 3 0) ,@(syscall 41)))

  ;; the PPU side of G: r30 the data, r28 N, r27 the notifies made
  (defparameter *ppug-asm*
    `(main-g
      (lis 30 4) (lwz 28 #x380 30) (li 27 0)
      g-loop
      (addi 3 30 #x400) ,@(hcall-in "cellSpurs" "cellSpursJobGuardNotify")
      (addi 27 27 1) (cmpw 27 28) (bne g-loop)
      g-wait
      (lwz 5 #x200 30) (cmpwi 5 0) (beq g-yield)
      (lwz 5 #x210 30) (cmpwi 5 0) (beq g-yield)
      (lwz 5 #x220 30) (cmpwi 5 0) (bne g-done)
      g-yield
      ,@(syscall 43) (b g-wait)
      g-done
      (li 3 0) ,@(syscall 41)))

  ;; r3 the LS buffer (0x1000), r4 the line's EA, r5 K, r6 the count last seen, r21 where its count goes
  (defparameter *spul-asm*
    '((il 6 0)
      l-top
      (wrch 16 3) (il 10 0) (wrch 17 10) (wrch 18 4) (il 11 #xD0) (wrch 21 11) (rdch 12 27)   ; getllar
      (lqd 7 0 3) (ceq 8 7 6) (brz 8 l-new)
      (il 9 #x400) (wrch 1 9) (rdch 13 0) (wrch 2 13)       ; wait for SPU_EVENT_LR, acknowledge it
      (brnz 13 l-top)
      l-new
      (or 6 7 7)
      (ila 22 #x2000) (stqd 6 0 22) (wrch 16 22) (il 23 0) (wrch 17 23) (wrch 18 21)
      (il 23 16) (wrch 19 23) (il 23 0) (wrch 20 23) (il 23 #x20) (wrch 21 23)
      (il 23 1) (wrch 22 23) (il 23 2) (wrch 23 23) (rdch 24 24)
      (ceq 8 6 5) (brz 8 l-top)
      (stop #x2003)))

  ;; the PPU side of L: r30 the data, r28 K, r27 the count
  (defparameter *ppul-asm*
    `(main-l
      (lis 30 4) (lwz 28 #x500 30) (li 27 0)
      l-loop
      (li 3 500) ,@(syscall 141)
      (addi 27 27 1) (stw 27 #x580 30)
      l-wait
      (lwz 5 #x510 30) (cmpw 5 27) (beq l-next)
      ,@(syscall 43)
      (b l-wait)
      l-next
      (cmpw 27 28) (bne l-loop)
      (li 3 0) ,@(syscall 41)))

  ;; r3 LS buffer (0x1000), r4 line EA (0x40600), r5 K, r20 start EA (0x40680), r21 ack EA (0x40700)
  (defparameter *spun-asm*
    '((il 6 1)
      n-poll
      (ila 22 #x1100) (wrch 16 22) (il 23 0) (wrch 17 23) (wrch 18 20)
      (il 23 16) (wrch 19 23) (il 23 0) (wrch 20 23) (il 23 #x40) (wrch 21 23)
      (il 23 1) (wrch 22 23) (il 23 2) (wrch 23 23) (rdch 24 24)
      (lqd 14 0 22) (ceq 15 14 6) (brz 15 n-poll)
      n-ll
      (wrch 16 3) (il 10 0) (wrch 17 10) (wrch 18 4) (il 11 #xD0) (wrch 21 11) (rdch 12 27)   ; getllar
      (lqd 7 0 3) (rotqbyi 8 7 4)                                                            ; r8.w0 = word 1 (waiter)
      (fsmbi 10 #xF000) (selb 7 7 6 10) (stqd 7 0 3)                                          ; word 0 = round
      (il 10 0) (wrch 16 3) (wrch 17 10) (wrch 18 4) (il 11 #xB4) (wrch 21 11) (rdch 12 27)   ; putllc
      (brnz 12 n-ll)
      (ceq 9 8 6) (brz 9 n-next)
      (ila 22 #x2000) (stqd 6 0 22) (wrch 16 22) (il 23 0) (wrch 17 23) (wrch 18 21)
      (il 23 16) (wrch 19 23) (il 23 0) (wrch 20 23) (il 23 #x20) (wrch 21 23)
      (il 23 1) (wrch 22 23) (il 23 2) (wrch 23 23) (rdch 24 24)
      n-next
      (ai 6 6 1) (ai 5 5 -1) (brnz 5 n-poll)
      (stop #x2003)))

  ;; the PPU side of N: r30 prog-data, r28 remaining rounds, r27 current round, r29 waiter EA, r26 ack EA
  (defparameter *ppun-asm*
    `(main-n
      (lis 30 4) (lwz 28 #x684 30) (addi 29 30 #x604) (addi 26 30 #x700) (li 27 1)
      n-round
      (stw 27 #x680 30)
      n-retry
      (lwarx 5 0 29)
      (lwz 6 #x600 30)
      (cmpw 6 27) (beq n-got)
      (stwcx. 27 0 29) (bne n-retry)
      n-wait
      (lwz 7 0 26) (cmpw 7 27) (beq n-got)
      ,@(syscall 43) (b n-wait)
      n-got
      (addi 27 27 1) (addi 28 28 -1) (cmpwi 28 0) (bne n-round)
      (li 3 0) ,@(syscall 41)))

  ;; what LS 0xA70 holds: the stop the HLE answers as the task's system call
  (defparameter *spuh-call-asm* '((stop 0))))

(defmacro define-spu-words (name asm)
  `(define-words ,name ,(isa.spu:spu-assemble
                         (mapcar (lambda (x) (if (consp x) (mapcar #'spucas-sym x) (spucas-sym x))) (symbol-value asm)))))

(define-spu-words *spuf-prog* *spuf-asm*)
(define-spu-words *spuh-prog* *spuh-asm*)
(define-spu-words *spui-prog* *spui-asm*)
(define-spu-words *spuh-call* *spuh-call-asm*)
(define-spu-words *spul-prog* *spul-asm*)
(define-spu-words *spun-prog* *spun-asm*)

(defconstant ppuh-org #x28000)
(defmacro define-ppuh-program (name)
  `(define-words ,name ,(ppu-assemble *ppuh-asm* ppuh-org)))
(define-ppuh-program *ppuh-prog*)
(defmacro ppuh-label (label) (asm-label *ppuh-asm* label ppuh-org))

(defconstant ppug-org #x29000)
(defmacro define-ppug-program (name)
  `(define-words ,name ,(ppu-assemble *ppug-asm* ppug-org)))
(define-ppug-program *ppug-prog*)
(defmacro ppug-label (label) (asm-label *ppug-asm* label ppug-org))

(defconstant ppul-org #x2B000)
(defmacro define-ppul-program (name)
  `(define-words ,name ,(ppu-assemble *ppul-asm* ppul-org)))
(define-ppul-program *ppul-prog*)
(defmacro ppul-label (label) (asm-label *ppul-asm* label ppul-org))

(defconstant ppun-org #x2C000)
(defmacro define-ppun-program (name)
  `(define-words ,name ,(ppu-assemble *ppun-asm* ppun-org)))
(define-ppun-program *ppun-prog*)
(defmacro ppun-label (label) (asm-label *ppun-asm* label ppun-org))

(defun run-program-n (cpu k max)
  "program N with K rounds across distinct words of one 128-byte line -> final event word"
  (declare (type ppu cpu) (type (unsigned-byte 32) k) (type (unsigned-byte 64) max))
  (sched-program cpu (ppun-label main-n))
  (dotimes (i (length *ppun-prog*))
    (mem-write 32 (+ ppun-org (* 4 i)) (aref *ppun-prog* i)))
  (mem-write 32 (+ prog-data #x600) 0)
  (mem-write 32 (+ prog-data #x604) 0)
  (mem-write 32 (+ prog-data #x680) 0)
  (mem-write 32 (+ prog-data #x684) k)
  (mem-write 32 (+ prog-data #x700) 0)
  (let ((slot (spu-alloc spu-owner-none 0)))
    (dotimes (i (length *spun-prog*))
      (spu-ls-put32 slot (* 4 i) (aref *spun-prog* i)))
    (spu-set-reg-word slot 3 #x1000)
    (spu-set-reg-word slot 4 (+ prog-data #x600))
    (spu-set-reg-word slot 5 k)
    (spu-set-reg-word slot 20 (+ prog-data #x680))
    (spu-set-reg-word slot 21 (+ prog-data #x700))
    (spu-go slot 0))
  (sched-run cpu max)
  (mem-read 32 (+ prog-data #x600)))

(defun run-program-l (cpu k max)
  "program L with K stores, run for at most MAX instructions -> the SPU's count"
  (declare (type ppu cpu) (type (unsigned-byte 32) k) (type (unsigned-byte 64) max))
  (sched-program cpu (ppul-label main-l))
  (dotimes (i (length *ppul-prog*))
    (mem-write 32 (+ ppul-org (* 4 i)) (aref *ppul-prog* i)))
  (mem-write 32 (+ prog-data #x500) k)
  (let ((slot (spu-alloc spu-owner-none 0)))
    (dotimes (i (length *spul-prog*))
      (spu-ls-put32 slot (* 4 i) (aref *spul-prog* i)))
    (spu-set-reg-word slot 3 #x1000)
    (spu-set-reg-word slot 4 (+ prog-data #x580))
    (spu-set-reg-word slot 5 k)
    (spu-set-reg-word slot 21 (+ prog-data #x510))
    (spu-go slot 0))
  (sched-run cpu max)
  (mem-read 32 (+ prog-data #x510)))

(defun run-program-fw (cpu n m max a0 a1 a2 watch)
  "program D with N increments a PPU thread and three SPUs adding M each,
   run for at most MAX instructions -> the word; SPU k's mark at prog-data
   + Ak, a watch on the 4 bytes at prog-data + WATCH (0: none)"
  (declare (type ppu cpu) (type (unsigned-byte 32) n m a0 a1 a2 watch) (type (unsigned-byte 64) max))
  (sched-program cpu (cas-label main-d))
  (dotimes (i (length *cas-prog*))
    (mem-write 32 (+ cas-org (* 4 i)) (aref *cas-prog* i)))
  (mem-write 32 (+ prog-data #x70) (cas-label worker-d))
  (mem-write 32 (+ prog-data #x100) 0)
  (mem-write 32 (+ prog-data #x104) n)
  (dotimes (k 3)
    (let ((slot (spu-alloc spu-owner-none 0)))
      (dotimes (i (length *spuf-prog*))
        (spu-ls-put32 slot (* 4 i) (aref *spuf-prog* i)))
      (spu-set-reg-word slot 3 #x1000)
      (spu-set-reg-word slot 4 (+ prog-data #x100))
      (spu-set-reg-word slot 5 m)
      (spu-set-reg-word slot 20 (+ #x5A000000 k))
      (spu-set-reg-word slot 21 (+ prog-data (if (= k 0) a0 (if (= k 1) a1 a2))))
      (spu-go slot 0)))
  (unless (= watch 0) (watch-start (+ prog-data watch) 4))
  (sched-run cpu max)
  (setq *watch-len* 0)
  (mem-read 32 (+ prog-data #x100)))

(defun run-program-f (cpu n m max)
  "program F, the marks at prog-data 0x200, 0x210, 0x220, no watch"
  (declare (type ppu cpu) (type (unsigned-byte 32) n m) (type (unsigned-byte 64) max))
  (run-program-fw cpu n m max #x200 #x210 #x220 0))

(defun show-marks ()
  (dotimes (k 3)
    (show-word "mark" (mem-read 32 (+ prog-data #x200 (* 16 k))))))

(defconstant spuh-taskset #x48000)
(defconstant spuh-spurs #x4C000)          ; its SPURS instance, clear of the taskset's 6400 bytes

(defun run-program-h (cpu k max)
  "program H with K signals, run for at most MAX instructions -> the count"
  (declare (type ppu cpu) (type (unsigned-byte 32) k) (type (unsigned-byte 64) max))
  (sched-program cpu (ppuh-label main-h))
  (dotimes (i (length *ppuh-prog*))
    (mem-write 32 (+ ppuh-org (* 4 i)) (aref *ppuh-prog* i)))
  (mem-write 32 (+ prog-data #x300) k)
  (mem-write 32 (+ prog-data #x304) spuh-taskset)
  ;; an instance of one SPU and its taskset, made as the calls of a game make them, then task 0 running on a slot
  ;; of the pool with an SPU ID of the instance, as a launch leaves it
  (spurs-init spuh-spurs 0 0 1 0 1000 0 0 0)
  (spurs-taskset-create spuh-spurs spuh-taskset 0 0 1 0 cell-spurs-taskset-size 0)
  (let ((slot (spu-alloc spu-owner-spurs 0)))
    (setf (aref *tk-spu-id* 0) (spurs-spu-claim 0 (mem-read 32 (+ spuh-taskset ts-wid)) 8)
          (aref *tk-state* 0) tk-running (aref *tk-ts* 0) 0 (aref *tk-id* 0) 0 (aref *tk-signal* 0) 0
          (aref *tk-spu* 0) slot)
    (dotimes (i (length *spuh-prog*))
      (spu-ls-put32 slot (* 4 i) (aref *spuh-prog* i)))
    (spu-ls-put32 slot spurs-ls-syscall (aref *spuh-call* 0))
    (spu-set-reg-word slot 21 (+ prog-data #x310))
    (spu-set-reg-word slot 22 k)
    (spu-go slot 0))
  (sched-run cpu max)
  (mem-read 32 (+ prog-data #x310)))

(defun run-program-g (cpu n m max)
  "program G with N notifies and three SPUs adding M each, run for at most
   MAX instructions -> the guard's count; the marks at prog-data 0x200,
   0x210, 0x220"
  (declare (type ppu cpu) (type (unsigned-byte 32) n m) (type (unsigned-byte 64) max))
  (let ((guard (+ prog-data #x400)))
    (sched-program cpu (ppug-label main-g))
    (dotimes (i (length *ppug-prog*))
      (mem-write 32 (+ ppug-org (* 4 i)) (aref *ppug-prog* i)))
    (mem-write 32 (+ prog-data #x380) n)
    ;; above N from the start: no notify finds the count at 0
    (mem-write 32 (+ guard jg-ncount0) (+ n 1))
    (mem-write 32 (+ guard jg-ncount1) (+ n 1))
    (dotimes (k 3)
      (let ((slot (spu-alloc spu-owner-none 0)))
        (dotimes (i (length *spuf-prog*))
          (spu-ls-put32 slot (* 4 i) (aref *spuf-prog* i)))
        (spu-set-reg-word slot 3 #x1000)
        (spu-set-reg-word slot 4 guard)
        (spu-set-reg-word slot 5 m)
        (spu-set-reg-word slot 20 (+ #x5B000000 k))
        (spu-set-reg-word slot 21 (+ prog-data #x200 (* 16 k)))
        (spu-go slot 0)))
    (sched-run cpu max)
    (mem-read 32 (+ guard jg-ncount0))))

(defun run-program-i (cpu ticks max)
  "program I, the decrementer written with TICKS, run for at most MAX
   instructions -> how many SPUs stopped at the end of the program; the
   marks at prog-data 0x200, 0x210, 0x220"
  (declare (type ppu cpu) (type (unsigned-byte 32) ticks) (type (unsigned-byte 64) max))
  (let ((guard (+ prog-data #x400)) (first spu-max) (done 0))
    (declare (type (unsigned-byte 32) first done))
    (sched-program cpu (ppug-label main-g))
    (dotimes (i (length *ppug-prog*))
      (mem-write 32 (+ ppug-org (* 4 i)) (aref *ppug-prog* i)))
    ;; G's thread: one notify, then the wait for the marks
    (mem-write 32 (+ prog-data #x380) 1)
    (mem-write 32 (+ guard jg-ncount0) 2)
    (mem-write 32 (+ guard jg-ncount1) 2)
    (dotimes (k 3)
      (let ((slot (spu-alloc spu-owner-none 0)))
        (when (= k 0) (setq first slot))
        (dotimes (i (length *spui-prog*))
          (spu-ls-put32 slot (* 4 i) (aref *spui-prog* i)))
        (spu-set-reg-word slot 5 ticks)
        (spu-set-reg-word slot 20 (+ #x5C000000 (* 16 k)))
        (spu-set-reg-word slot 21 (+ prog-data #x200 (* 16 k)))
        (spu-go slot 4)))
    (sched-run cpu max)
    (dotimes (k 3)
      (when (= (isa.spu:spu-stop-code (spu-cpu (+ first k))) #x2003) (setq done (+ done 1))))
    done))
