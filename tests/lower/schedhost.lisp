;; the scheduler's programs of tests/sys/ps3/lv2/schedprg.lisp lowered to C
;; in the host mode (tests/sched/hostmode.lisp): each PPU thread a host
;; thread, the HLE under the machine lock (src/core/sched/host.lisp). The host
;; decides the interleaving, so only what every interleaving gives is
;; printed: how the run ended and what the threads computed.
(in-package :sys.ps3.lv2)

(defvar *cpu* (make-ppu))
(declaim (type ppu *cpu*))

(defun show-stop ()
  (host-write-string "stop ")
  (host-write-dec *sched-stop*)
  (host-write-string " threads ")
  (host-write-udec *thr-created*)
  (host-newline))

(defmacro count-bad (label times form)
  "how many of TIMES times FORM is not true"
  `(let ((bad 0))
     (declare (type (unsigned-byte 32) bad))
     (dotimes (i ,times) (unless ,form (setq bad (+ bad 1))))
     (show-word ,label bad)))

(defun show-spu-threads (cut k)
  "the programs of SPU threads, their runs cut into CUT instructions (0: not), S's threads sending K events each"
  (declare (type (unsigned-byte 32) cut k))
  (setq *spus-cut* cut)
  (show-word "programs of SPU threads, their runs cut into" cut)
  ;; S: two threads that send K events each to a PPU thread at once: K x 1000 + K x 2000 + K x (K - 1)
  (show-word "the group's events" (run-program-s *cpu* k 100000000))
  (show-stop)
  (show-program-s)
  ;; V: a value handed on, 500 + 700 + 500
  (count-bad "values handed on and lost" 20
             (progn (run-program-s *cpu* 1 100000000 2) (= (mem-read 64 (+ spus-data #xE0)) #x6A4)))
  (count-bad "lost with the signal sent before the start" 20
             (progn (run-program-s *cpu* 1 100000000 3) (= (mem-read 64 (+ spus-data #xE0)) #x6A4)))
  (count-bad "lost with two starts at once" 20
             (progn (run-program-s *cpu* 1 100000000 2 1)
                    (and (= (mem-read 64 (+ spus-data #xE0)) #x6A4) (= (mem-read 64 (+ spus-data-2 #xE0)) #x6A4))))
  ;; C: a chain through six, the first to the last at once; R: each to the next in its first turn; C to one that ends
  (count-bad "chains of six that lost a value" 40 (= (run-program-chain *cpu* 6 100000000) #x2131393D3F01))
  (count-bad "rings of two that lost a value" 40 (= (run-program-chain *cpu* 2 100000000 1) #x0102))
  (count-bad "rings of three that lost a value" 40 (= (run-program-chain *cpu* 3 100000000 1) #x020104))
  (count-bad "writes to one that ends at once that went wrong" 5 (= (run-program-chain *cpu* 2 100000000) #x0001))
  ;; M: what a PPU thread sends one SPU thread, which polls for it on its host thread
  (show-word "the events sent back" (run-program-m *cpu* 100000000))
  (show-stop)
  (show-program-m)
  nil)

(define-entry main "main" ()
  (sched-program *cpu* (prog-label main-a))
  (sched-run *cpu* 100000000)
  (show-stop)
  (show-word "join" (mem-read 32 (+ prog-data #x80)))
  (show-word "sum" (mem-read 64 (+ prog-data #x68)))
  (sched-program *cpu* (prog-label main-b))
  (sched-run *cpu* 100000000)
  (show-stop)
  (show-word "sum" (mem-read 64 (+ prog-data #x20)))
  (show-word "last receive" (mem-read 32 (+ prog-data #x48)))
  (show-word "sources" (mem-read 32 (+ prog-data #x4C)))
  (show-word "slept 3 ms at least"
             (if (>= (- (mem-read 64 (+ prog-data #x38)) (mem-read 64 (+ prog-data #x30))) 3000) 1 0))
  (sched-program *cpu* (prog-label main-c))
  (sched-run *cpu* 100000000)
  (show-stop)
  (show-word "count" (mem-read 32 (+ prog-data #x54)))
  (show-word "workers' sum" (+ (mem-read 64 (+ prog-data #x78)) (mem-read 64 (+ prog-data #x80))))
  ;; D (casprg.lisp): four threads, 20000 increments each with lwarx and
  ;; stwcx. in parallel: none lost (the ppc-cas switch)
  (show-word "atomic count" (run-program-d *cpu* 20000 100000000))
  (show-stop)
  ;; E (spucas.lisp): the same and an SPU with 20000 increments by getllar
  ;; and putllc on the same line: none lost (the line's stripe, spu-cas)
  (show-word "atomic count with the SPU" (run-program-e *cpu* 20000 20000 100000000))
  (show-stop)
  ;; F (spuhost.lisp): three SPUs, each on its host thread, with the four
  ;; threads on the line, then a mark each by DMA
  (show-word "atomic count with three SPUs" (run-program-f *cpu* 20000 20000 100000000))
  (show-stop)
  (show-marks)
  ;; H (spuhost.lisp): a thread signals a SPURS task 1000 times, waiting for
  ;; its count each time: every signal wakes the task's host thread
  (show-word "the task's count" (run-program-h *cpu* 1000 100000000))
  (show-stop)
  ;; W (spuhost.lisp): F with a watch, on SPU 0's mark alone, then on one
  ;; word two SPUs put their marks on (those two lines are lowcmp's MEMBERS:
  ;; any order, each by the SPU whose mark it shows)
  (show-word "watched count" (run-program-fw *cpu* 1000 1000 100000000 #x200 #x210 #x220 #x200))
  (show-stop)
  (show-word "watched count, one word for two SPUs" (run-program-fw *cpu* 1000 1000 100000000 #x200 #x230 #x230 #x230))
  (show-stop)
  ;; G (spuhost.lisp): the three SPUs on a job guard's count while a
  ;; thread notifies it 20000 times: 20001 - 20000 + 60000
  (show-word "the guard's count with three SPUs" (run-program-g *cpu* 20000 20000 100000000))
  (show-stop)
  (show-marks)
  ;; I (spuhost.lisp): three SPUs blocked on a channel take the
  ;; decrementer's interrupt, 80000 ticks (about a millisecond) after
  ;; they wrote it; nobody wakes them
  (show-word "SPUs through the decrementer's interrupt" (run-program-i *cpu* 80000 100000000))
  (show-stop)
  (show-marks)
  ;; L (spuhost.lisp): an SPU waits for the reservation of a line to be
  ;; lost, a thread stores to the line 50 times half a millisecond apart
  ;; and waits for the SPU's count each time: every store ends the wait
  (show-word "the waiting SPU's count" (run-program-l *cpu* 50 100000000))
  (show-stop)
  ;; N (spuhost.lisp): a PPU thread and an SPU on distinct words of one
  ;; 128-byte reservation line, 2000 rounds: SPU putllc to word 0 breaks
  ;; the PPU's reservation on word 1 so no waiter misses its wakeup
  (show-word "shared-line reservation rounds" (run-program-n *cpu* 2000 100000000))
  (show-stop)
  ;; the programs of SPU threads (sputhrprg.lisp), each SPU on its host thread: in one run, then in runs of 50
  ;; instructions, as a kit's loop stops the run
  (show-spu-threads 0 2000)
  (show-spu-threads 50 200)
  (setq *spus-cut* 0)
  ;; X (schedprg.lisp): a thread's illegal word while main spins: the stop is that thread's (its id, its
  ;; exception, the word), though main ran last
  (sched-program *cpu* (prog-label main-x))
  (sched-run *cpu* 100000000)
  (show-stop)
  (show-word "the stop's thread is the one that faulted"
             (if (= (ppu-thread-id (sched-stop-thread)) (mem-read 64 (+ prog-data #x60))) 1 0))
  (show-word "its exception" (ppu-exc (sched-stop-cpu)))
  (show-word "the word at its pc" (sched-stop-insn)))
