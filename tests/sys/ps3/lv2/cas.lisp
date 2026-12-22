;; program D of casprg.lisp in the deterministic scheduler: four threads,
;; 500 atomic increments each, slices of 100 instructions so that slices end
;; between a lwarx and its stwcx.
(in-package :sys.ps3.lv2)

(defvar *cpu* (make-ppu))
(setq *sched-quantum* 100)
(let ((n (run-program-d *cpu* 500 10000000)))
  (format t "count ~D, stop ~D, threads ~D~%" n *sched-stop* *thr-created*))
(setq *sched-quantum* 10000)

;; with an SPU (spucas.lisp): 500 increments a PPU thread, 500 by the SPU
(setq *sched-quantum* 100)
(let ((n (run-program-e *cpu* 500 500 10000000)))
  (format t "count with the SPU ~D, stop ~D~%" n *sched-stop*))
(setq *sched-quantum* 10000)

;; with three SPUs and their marks (spuhost.lisp, F): 4 x 500 + 3 x 500
(setq *sched-quantum* 100)
(let ((n (run-program-f *cpu* 500 500 10000000)))
  (format t "count with three SPUs ~D, stop ~D~%" n *sched-stop*)
  (dotimes (k 3) (format t "mark ~8,'0X~%" (mem-read 32 (+ prog-data #x200 (* 16 k))))))
(setq *sched-quantum* 10000)

;; a thread and a SPURS task in turn (spuhost.lisp, H): 20 signals, 20 counts
(let ((n (run-program-h *cpu* 20 10000000)))
  (format t "the task's count ~D, stop ~D~%" n *sched-stop*))

;; F with a watch (spuhost.lisp, W): on SPU 0's mark, then on one word for
;; SPUs 1 and 2 (in the order the turns run here)
(setq *sched-quantum* 100)
(let ((n (run-program-fw *cpu* 100 100 10000000 #x200 #x210 #x220 #x200)))
  (format t "watched count ~D, stop ~D~%" n *sched-stop*))
(let ((n (run-program-fw *cpu* 100 100 10000000 #x200 #x230 #x230 #x230)))
  (format t "watched count, one word for two SPUs ~D, stop ~D~%" n *sched-stop*))
(setq *sched-quantum* 10000)

;; the three SPUs on a job guard's count against a thread's notifies
;; (spuhost.lisp, G): 501 - 500 + 3 x 500
(setq *sched-quantum* 100)
(let ((n (run-program-g *cpu* 500 500 10000000)))
  (format t "the guard's count with three SPUs ~D, stop ~D~%" n *sched-stop*)
  (dotimes (k 3) (format t "mark ~8,'0X~%" (mem-read 32 (+ prog-data #x200 (* 16 k))))))
(setq *sched-quantum* 10000)
;; three SPUs blocked on a channel take the decrementer's interrupt
;; (spuhost.lisp, I): 8000 ticks of the time base, about 100 us
(let ((n (run-program-i *cpu* 8000 10000000)))
  (format t "SPUs through the decrementer's interrupt ~D, stop ~D~%" n *sched-stop*)
  (dotimes (k 3) (format t "mark ~8,'0X~%" (mem-read 32 (+ prog-data #x200 (* 16 k))))))
;; an SPU waiting for its reservation to be lost, a thread storing to the
;; line (spuhost.lisp, L): 20 stores, each ends the wait
(let ((n (run-program-l *cpu* 20 10000000)))
  (format t "the waiting SPU's count ~D, stop ~D~%" n *sched-stop*))
;; a PPU thread and an SPU on distinct words of one 128-byte reservation line
;; (spuhost.lisp, N): small slices split lwarx and stwcx. around SPU putllc
(setq *sched-quantum* 3)
(let ((n (run-program-n *cpu* 40 10000000)))
  (format t "shared-line reservation rounds ~D, stop ~D~%" n *sched-stop*))
(setq *sched-quantum* 10000)
;; an SPU thread group of two threads sending events to a PPU thread
;; (sputhrprg.lisp, S): 2 x 50 events, 50 x 1000 + 50 x 2000 + 2 x 1225
(let ((n (run-program-s *cpu* 50 10000000)))
  (format t "the group's events ~D, stop ~D~%" n *sched-stop*)
  (show-program-s))
;; a value handed from one SPU thread to the next, whose own first store clears the place (sputhrprg.lisp, V): the
;; PPU signals the first at once after the start; the events' sum is 500 + 700 + 500 = 0x6A4
(let ((n (run-program-s *cpu* 1 10000000 2)))
  (format t "the events of a value handed on ~D, stop ~D~%" n *sched-stop*)
  (show-program-s))
;; the next program (P) with every SPU of the pool taken: the start returns at once, as LV2's does for a group that cannot run yet,
;; and the PPU thread gets as far as its wait for the events (stop 7, all wait); with the SPUs given back the group runs
(run-program-s *cpu* 1 0 1)
(dotimes (i spu-max) (spu-alloc spu-owner-wkl 0))
(sched-run *cpu* 10000000)
(format t "no SPU free: start ~8,'0X, stop ~D, SPU threads running ~D~%"
        (mem-read 32 (+ spus-data #x1F4)) *sched-stop* (count spt-running *spt-state*))
(dotimes (i spu-max) (spu-release i))
(sputhr-dispatch)                            ; as after the turn of an SPU whose thread ended
(sched-run *cpu* 10000000)
(format t "given back: the threads' sum ~8,'0X, stop ~D~%" (mem-read 64 (+ spus-data #xE0)) *sched-stop*)
;; the first SPU signalled before the start: it hands its value on within its first instructions
(run-program-s *cpu* 1 10000000 3)
(format t "a value handed on, the signal sent before the start: the sum ~8,'0X, stop ~D~%"
        (mem-read 64 (+ spus-data #xE0)) *sched-stop*)
;; six SPUs in a chain, the first to the last at once; and a second SPU that ends with its first instructions
(let ((r (run-program-chain *cpu* 6 10000000))) (format t "a chain of six: the statuses ~12,'0X, stop ~D~%" r *sched-stop*))
(let ((r (run-program-chain *cpu* 2 10000000))) (format t "to one that ended at once: ~4,'0X, stop ~D~%" r *sched-stop*))
;; rings of two and three, each writing to the next in its first turn
(format t "a ring of two ~4,'0X, of three ~6,'0X, stop ~D~%"
        (run-program-chain *cpu* 2 10000000 1) (run-program-chain *cpu* 3 10000000 1) *sched-stop*)
;; two PPU threads that start a group each at once
(run-program-s *cpu* 1 10000000 2 1)
(format t "two starts at once: the sums ~8,'0X ~8,'0X, stop ~D~%"
        (mem-read 64 (+ spus-data #xE0)) (mem-read 64 (+ spus-data-2 #xE0)) *sched-stop*)
;; two SPU threads through each other's local store and signal registers (sputhrprg.lisp, P): thread 0 exits with
;; 0x22 + 700 + 700 = 0x59A, thread 1 with 0x11 + 500 + 500 = 0x3F9, their sum 0x993
(let ((n (run-program-s *cpu* 1 10000000 1)))
  (format t "the peers' events ~D, stop ~D~%" n *sched-stop*)
  (show-program-s))
;; the same space one transfer at a time, from thread 0 of a group of two set up by hand (0: done, 6: MFC-REFUSED's
;; "no SPU there"): a number past the group's, an SPU of no group, the last bytes of the local store and 16 more, the
;; end of one thread's window, a register no transfer reaches, a signal of 16 bytes and one read back; then a signal
;; over an unread one, overwriting and in OR mode, and a thread that ended, on no SPU
(hle-reset)
(flet ((space (get at size) (isa.spu::mfc-spu-space (spu-cpu 0) get #x100 at size))
       (word (v)
         (dotimes (i 4)
           (setf (aref (isa.spu:spu-ls (spu-cpu 0)) (+ #x100 i)) (ldb (byte 8 (- 24 (* 8 i))) v)))))
  (format t "no group ~D~%" (space nil #xF0100000 16))
  (setf (aref *spug-num* 0) 2)
  (dotimes (i 2)
    (setf (aref *spu-owner* i) spu-owner-thread (aref *spu-tag* i) i (aref *spu-state* i) spu-running
          (aref *spt-state* i) spt-running (aref *spt-slot* i) i (aref *spt-spunum* i) i))
  (word #x11223344)
  (format t "thread 2 of two ~D, 15 ~D~%" (space nil #xF0200000 16) (space nil #xF0F00000 16))
  (format t "the end of the local store ~D, past it ~D ~D, the next window ~D~%" (space nil #xF013FFF0 16)
          (space nil #xF013FFF0 32) (space nil #xF0140000 16) (space nil #xF00FFFF0 32))
  (format t "its bytes ~X ~X~%" (aref (isa.spu:spu-ls (spu-cpu 1)) #x3FFF0) (aref (isa.spu:spu-ls (spu-cpu 1)) #x3FFF3))
  (format t "a mailbox ~D, a signal of 16 bytes ~D, a signal read ~D~%" (space nil #xF014400C 4)
          (space nil #xF0154000 16) (space t #xF015400C 4))
  (word #x10) (space nil #xF015400C 4) (word #x02)
  (format t "a signal over one unread ~D: ~X~%" (space nil #xF015400C 4) (isa.spu:spu-sig1 (spu-cpu 1)))
  (loop for a in '(#x3FFFE #x3FFFF 0 1) for b in '(#xA1 #xB2 #xC3 #xD4)
        do (setf (aref (isa.spu:spu-ls (spu-cpu 0)) a) b))
  (isa.spu::mfc-execute (spu-cpu 0) #xA0 0 4 #x3FFFE #xF015400C 0)
  (format t "an sndsig from the last 2 bytes and the first 2: ~8,'0X, error ~D~%" (isa.spu:spu-sig1 (spu-cpu 1))
          (isa.spu:spu-mfc-error (spu-cpu 0)))
  (setf (aref *spt-snr-cfg* 1) 2)
  (word #x10) (space nil #xF015C00C 4) (word #x02)
  (format t "in OR mode ~D: ~X~%" (space nil #xF015C00C 4) (isa.spu:spu-sig2 (spu-cpu 1)))
  (setf (aref *spt-state* 1) spt-ended (aref *spt-slot* 1) spu-max)
  (format t "a thread that ended: a put ~D, a signal ~D, a get ~D~%" (space nil #xF0100000 16)
          (space nil #xF015400C 4) (space t #xF0100000 16)))
(hle-reset)
;; --line-log: one line through a getllar, a putllc that stores a word, a second putllc that fails for want of a
;; reservation, a putlluc and a put of 16 bytes (one into a line without a log leaves none), then what the dump
;; says of it, and of a signal
(setq *line-log* 1)
(let ((cpu (spu-cpu 0)))
  (flet ((mfc (cmd ea size) (isa.spu::mfc-execute cpu cmd 0 size #x1000 ea 0))
         (word (at v)
           (dotimes (i 4) (setf (aref (isa.spu:spu-ls cpu) (+ #x1000 at i)) (ldb (byte 8 (- 24 (* 8 i))) v)))))
    (setf (aref *spu-state* 0) spu-parked)
    (mfc #xD0 #x40380 0) (word 8 #xABCD) (mfc #xB4 #x40380 0) (mfc #xB4 #x40380 0) (word 4 #x77) (mfc #xB0 #x40380 0)
    (word 0 #x55) (mfc #x20 #x40390 16) (mfc #x20 #x40480 16)
    (setf (aref *spu-owner* 0) spu-owner-thread (aref *spu-tag* 0) 1)
    (ll-note-signal 1 1 #x1234 spu-max)
    (ll-report)))
(setq *line-log* 0)
(hle-reset)
;; what a PPU thread sends an SPU thread (sputhrprg.lisp, M): sent back signal 1 0x222, signal 2 0x30
;; (OR), the words 1, 2, 3 and 5 (the fifth sent before the start takes the fourth's place, as on a
;; console), 6 to 9, then signal 1 0x333; the exit status their sum, 0x29
(let ((n (run-program-m *cpu* 10000000)))
  (format t "the events sent back ~D, stop ~D~%" n *sched-stop*)
  (show-program-m))
;; a kernel image (sputhrprg.lisp, K): S's ELF imported with PROTECT and cleared, one thread of LV2's copy
;; sends 500, 501, 502 and exits with 0x33
(let ((n (run-program-k *cpu* 10000000)))
  (format t "the events' sum ~D, stop ~D~%" n *sched-stop*)
  (show-program-k))
;; an SPU thread that stops on an exception (sputhrprg.lisp, X), as a console answered Amberlith's probe (HEN 4.92,
;; 2026-12-06 and 07): each of SPU ISA 1.2's five optional double instructions, which a PS3's SPU does not have,
;; and a word that is no instruction, cause 4; a halt whose condition holds, 0x400; stop 0x3FFF and stopd, 0x200;
;; a stop with a code LV2 gives no meaning, 0x800 with the code in data3. Each sends the group's EXCEPTION event,
;; source 0xFFFFFFFF53505503, data1 the group's id and the thread's, data2 the next pc (0x14) and the cause; the
;; thread stays until terminate(0x99), the join's cause 4 and status 0x99, the thread's exit status ESTAT
;; (0x8001000F) with nothing written
(dolist (x '(("dfceq" #x78614203) ("dfcgt" #x58614203) ("dfcmeq" #x79614203) ("dfcmgt" #x59614203)
             ("dftsv 0x40" #x77F00203) ("dftsv 0x7f" #x77FFC203) ("a word that is no instruction" #x00800000)
             ("heq of a register and itself" #x7B00C180) ("stop 0x3fff" #x00003FFF) ("stopd" #x28000000)
             ("stop 0x0" #x00000000) ("stop 0x50" #x00000050) ("stop 0x103" #x00000103) ("stop 0x3ffe" #x00003FFE)))
  (let ((r (run-program-x *cpu* (second x) 10000000)))
    (format t "~A: the receive ~8,'0X, stop ~D~%" (first x) r *sched-stop*)
    (show-program-x)))
;; the PPU on the local store of a thread stopped by stop 0x3fff: read, written, and each refusal
(let ((r (run-program-x *cpu* #x00003FFF 10000000)))
  (format t "the local store of a stopped thread: the receive ~8,'0X, stop ~D~%" r *sched-stop*)
  (show-program-x-ls))
;; a thread of a running group that holds no SPU (it ended, or it waits for one) has no local store here: ESTAT, said
(setf (aref *spug-state* 1) spug-running (aref *spug-num* 1) 2
      (aref *spt-state* 6) spt-ended (aref *spt-slot* 6) spu-max
      (aref *spt-state* 7) spt-ready (aref *spt-slot* 7) spu-max)
(format t "read from a thread that ended ~8,'0X, write ~8,'0X; from one waiting for an SPU ~8,'0X, write ~8,'0X~%"
        (call-lv2 "sys_spu_thread_read_ls" *cpu* (spt-id 6) #x40 (+ spus-data #x1D0) 4)
        (call-lv2 "sys_spu_thread_write_ls" *cpu* (spt-id 6) #x40 0 4)
        (call-lv2 "sys_spu_thread_read_ls" *cpu* (spt-id 7) #x40 (+ spus-data #x1D0) 4)
        (call-lv2 "sys_spu_thread_write_ls" *cpu* (spt-id 7) #x40 0 4))
(setf (aref *spug-state* 1) spug-free (aref *spug-num* 1) 0 (aref *spt-state* 6) spt-none (aref *spt-state* 7) spt-none)

;; A cooperative group shares one of its SPUs with the system. [RPCS3] lv2/sys_spu.cpp.
(hle-reset)
(let ((out #x200000) (attr #x200010))
  (guest-fill attr 16 0)
  (mem-write 32 (+ attr 8) #x20)
  (flet ((create (n) (call-lv2 "sys_spu_thread_group_create" *cpu* out n 0 attr))
         (share (id mask) (call-lv2 "sys_spu_thread_group_set_cooperative_victims" *cpu* id mask)))
    (unless (and (= (create 1) cell_einval) (= (create 6) cell_ok))
      (error "wrong cooperative SPU group size or priority check"))
    (let ((id (mem-read 32 out)) (q (obj-id (obj-new obj-equeue 1))))
      (unless (and (= (call-lv2 "sys_spu_thread_group_connect_event" *cpu* id q 4) cell_ok)
                   (= (call-lv2 "sys_spu_thread_group_connect_event" *cpu* id q 4) cell_ebusy)
                   (= (call-lv2 "sys_spu_thread_group_disconnect_event" *cpu* id 4) cell_ok)
                   (= (call-lv2 "sys_spu_thread_group_disconnect_event" *cpu* id 4) cell_enotconn))
        (error "wrong cooperative SPU event binding"))
      (unless (and (= (create 2) cell_ebusy) (= (share id #x40) cell_einval)
                   (= (share id #x21) cell_ok) (= (aref *spug-victims* (spug-find id)) #x21)
                   (= (call-lv2 "sys_spu_thread_group_destroy" *cpu* id) cell_ok)
                   (= (share id 1) cell_esrch) (= (create 2) cell_ok))
        (error "wrong cooperative SPU group lifetime or mask")))
    (mem-write 32 (+ attr 8) 0)
    (unless (and (= (create 2) cell_einval)
                 (= (call-lv2 "sys_spu_thread_group_create" *cpu* out 2 100 attr) cell_ok)
                 (= (share (mem-read 32 out) 1) cell_einval))
      (error "ordinary SPU group accepted cooperative settings"))))
