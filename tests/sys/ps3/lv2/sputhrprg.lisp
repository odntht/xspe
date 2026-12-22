;; An SPU thread group (sputhr.lisp) of two threads on the pool, after
;; spuhost.lisp:
;;   S  a PPU thread imports an SPU ELF (sys_spu_image_import, DIRECT: a
;;      COPY, a FILL and an INFO segment), makes a group of two threads of
;;      it with their own arguments, connects SPU port 1 of each and the
;;      group's RUN event to one event queue, starts the group and receives
;;      every event: the RUN, then 2K sent by the threads at once
;;      (sys_spu_thread_send_event; one that finds the queue full gets
;;      EBUSY and sends again). Each thread sends BASE + j for j below K,
;;      then exits with its own status. The PPU thread joins the group and
;;      reads both exit statuses. In the host mode both SPUs run on host
;;      threads of their own beside the PPU thread.
;;   P  S's PPU program with another SPU program: each of the two threads
;;      puts its BASE into the other's local store, sends its status to the
;;      other's signal notification register 1 (sndsig), waits for its own,
;;      reads what the other put, gets the other's BASE from its local
;;      store, says so through register 2, waits for the other to say the
;;      same, and exits with the signal and both words added; it sends the
;;      sum as its one event.
;;   V  S's PPU program, which signals thread 0 at once after the start, with
;;      SPUs that each clear a place of their local store, wait for the
;;      signal and go on: thread 0 puts its BASE at that place of thread
;;      1's, signals it and sends its BASE as its one event; thread 1 sends
;;      its own BASE and what it finds there. The PPU thread goes on for more
;;      than a slice after the signal: a thread 1 that had not begun when
;;      thread 0 was through would clear the place after.
;;   C  a chain through a group of six, the first signalled before the start:
;;      it hands its value to the last at once, that one to the one before
;;      it, and so on; each clears the place first, and adds a bit of its
;;      own. Their exit statuses are 1, 3F, 3D, 39, 31 and 21. Or a group of
;;      two whose second ends with its first instructions: the first writes
;;      to it all the same and ends (1 and 0).
;;   R  a ring: each thread clears its place, writes its bit into the
;;      next one's at once and signals it, waits for its own signal and
;;      exits with what the one before it wrote.
;; Each program's run is one, or cut into runs of *SPUS-CUT* instructions
;; (SPUS-RUN): a kit's loop stops the run each frame, and an SPU's wait
;; that is right in one run may not be when the run stops in its middle.
;;   M  what a PPU thread sends one SPU thread: before the start, two values
;;      for signal notification register 1 (overwrite: the second stays),
;;      two for register 2 in OR mode (sys_spu_thread_set_spu_cfg 2: their
;;      OR) and five words for its inbound mailbox (the fifth takes the
;;      fourth's place: four wait unread); after it, four more words, each
;;      when the last came back, and a value for register 1. The SPU sends
;;      back (throws on SPU
;;      port 1) the two signals, each word and the last signal, and exits
;;      with the sum of the words. It polls the mailbox and register 1
;;      rather than waiting on them, so that in the host mode the PPU's
;;      writes land while its code runs. Then the refusals: a thread that is
;;      not there, register 3, a configuration over 3.
;;   K  a kernel image: S's SPU ELF imported with PROTECT, then its memory
;;      cleared, so that the thread runs LV2's copy; the image's information
;;      and segments (_sys_spu_image_get_information, _get_segments); one
;;      thread of it sends three events and exits; the image closed, closed
;;      again and given to sys_spu_thread_initialize once closed. Refused
;;      first: an import of type 2, the information of a user image.
;;   X  an exception: one thread whose SPU meets a word at LS 0x10 that
;;      stops it (run-program-x puts the word in the ELF), its group's
;;      EXCEPTION event connected to a queue; the PPU thread receives the
;;      event, terminates the group with 0x99, joins it, asks the thread's
;;      exit status, destroys the group and the queue. While the thread
;;      is stopped on its SPU, and again once the group ended, it reads and
;;      writes the thread's local store (sys_spu_thread_read_ls, _write_ls):
;;      the word that stopped it and the one after, 8 bytes written and
;;      read back whole, as a byte and as two, a byte written into a word;
;;      refused: an address past the LS, a size that is none of 1, 2, 4 and
;;      8, an address the size does not divide, a thread that is not there,
;;      nowhere to read to, and a group that is not running.
(in-package :sys.ps3.lv2)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; r3 K, r4 BASE, r5 the exit status (each the low word of an argument)
  (defparameter *spus-asm*
    '((rotqbyi 3 3 4) (rotqbyi 4 4 4) (rotqbyi 5 5 4)
      (il 10 0)
      s-loop
      (a 11 4 10)
      s-send
      (wrch 28 11)                                   ; SPU_WrOutMbox: BASE + j
      (ilhu 12 #x0100) (or 12 12 10) (wrch 30 12)    ; SPU_WrOutIntrMbox: port 1, j
      (rdch 13 29)                                   ; SPU_RdInMbox: the result
      (brnz 13 s-send)
      (ai 10 10 1) (ceq 14 10 3) (brz 14 s-loop)
      (wrch 28 5) (stop #x102)))                     ; sys_spu_thread_exit

  ;; P: r4 BASE, r5 the status, r6 the other thread's space, r9 to r11 and r17 local store addresses
  (defparameter *spup-asm*
    (flet ((mfc (cmd lsa off size)
             "CMD of SIZE bytes between LSA (a register) and the other thread's space at the register OFF"
             `((wrch 16 ,lsa) (il 14 0) (wrch 17 14) (a 12 6 ,off) (wrch 18 12) (il 13 ,size) (wrch 19 13) (wrch 20 14)
               (il 14 ,cmd) (wrch 21 14))))
      `((rotqbyi 4 4 4) (rotqbyi 5 5 4)
        (ilhu 6 #xF010) (ceqi 7 4 500) (brnz 7 p-first) (ilhu 6 #xF000)
        p-first
        (ila 9 #x1000) (stqd 4 0 9)                    ; BASE, for the other to get
        (ila 10 #x1010) ,@(mfc #x20 9 10 16)           ; put it where the other reads it
        (ila 16 #x1020) (rotqbyi 15 5 4) (stqd 15 0 16) (ila 17 #x102C)
        (ilhu 18 5) (iohl 18 #x400C) ,@(mfc #xA0 17 18 4) ; sndsig: the status to its register 1
        (rdch 20 3)                                    ; SPU_RdSigNotify1
        (lqd 21 0 10)                                  ; what the other put here
        (ila 11 #x1030) ,@(mfc #x40 11 9 16) (lqd 22 0 11) ; get the other's BASE
        (ilhu 18 5) (iohl 18 #xC00C) ,@(mfc #x20 17 18 4) ; a put of a word to its register 2: done with it
        (rdch 23 4)                                    ; SPU_RdSigNotify2
        (a 24 20 21) (a 24 24 22)
        p-send
        (wrch 28 24) (ilhu 12 #x0100) (wrch 30 12) (rdch 13 29) (brnz 13 p-send)
        (wrch 28 24) (stop #x102))))

  ;; V: r4 BASE (500 thread 0's), r5 the status, r6 thread 1's space, r10 the place handed on
  (defparameter *spuv-asm*
    (flet ((put (cmd lsa off size)
             `((wrch 16 ,lsa) (il 14 0) (wrch 17 14) (a 12 6 ,off) (wrch 18 12) (il 13 ,size) (wrch 19 13) (wrch 20 14)
               (il 14 ,cmd) (wrch 21 14))))
      `((ila 10 #x1010) (il 2 0) (stqd 2 0 10)         ; the place, cleared
        (rotqbyi 4 4 4) (rotqbyi 5 5 4)
        (rdch 20 3)                                    ; SPU_RdSigNotify1
        (ilhu 6 #xF010) (ori 24 4 0)
        (ceqi 7 4 500) (brz 7 v-last)
        (ila 9 #x1000) (stqd 4 0 9) ,@(put #x20 9 10 16) ; BASE to thread 1's place
        (ila 17 #x100C) (stqd 4 0 9)
        (ilhu 18 5) (iohl 18 #x400C) ,@(put #xA0 17 18 4) ; sndsig: to its register 1
        (br v-send)
        v-last
        (lqd 21 0 10) (a 24 24 21)                     ; what thread 0 put there
        v-send
        (wrch 28 24) (ilhu 12 #x0100) (wrch 30 12) (rdch 13 29) (brnz 13 v-send)
        (wrch 28 24) (stop #x102))))

  ;; C: r4 the next thread's space (0: none), r5 the bit it adds, r6 not 0: it ends at once; r10 the place
  (defparameter *spuc-asm*
    (flet ((put (cmd lsa off size)
             `((wrch 16 ,lsa) (il 14 0) (wrch 17 14) (a 12 4 ,off) (wrch 18 12) (il 13 ,size) (wrch 19 13) (wrch 20 14)
               (il 14 ,cmd) (wrch 21 14))))
      `((rotqbyi 6 6 4) (il 21 0) (brnz 6 c-end)
        (il 2 60) c-start (ai 2 2 -1) (brnz 2 c-start) ; as long as a C program's start-up code
        (ila 10 #x1010) (il 2 0) (stqd 2 0 10)         ; the place, cleared
        (rotqbyi 4 4 4) (rotqbyi 5 5 4)
        (rdch 20 3)                                    ; SPU_RdSigNotify1
        (lqd 21 0 10) (a 21 21 5)
        (brz 4 c-end)
        (ila 9 #x1000) (stqd 21 0 9) ,@(put #x20 9 10 16)
        (ila 17 #x100C) (ilhu 18 5) (iohl 18 #x400C) ,@(put #xA0 17 18 4) ; sndsig: to its register 1
        c-end
        (wrch 28 21) (stop #x102))))

  ;; R: r4 the next thread's space, r5 its bit; r10 the place
  (defparameter *spuring-asm*
    (flet ((put (cmd lsa off size)
             `((wrch 16 ,lsa) (il 14 0) (wrch 17 14) (a 12 4 ,off) (wrch 18 12) (il 13 ,size) (wrch 19 13) (wrch 20 14)
               (il 14 ,cmd) (wrch 21 14))))
      `((il 2 60) r-start (ai 2 2 -1) (brnz 2 r-start) ; as long as a C program's start-up code
        (ila 10 #x1010) (il 2 0) (stqd 2 0 10)         ; the place, cleared
        (rotqbyi 4 4 4) (rotqbyi 5 5 4)
        (ila 9 #x1000) (stqd 5 0 9) ,@(put #x20 9 10 16)
        (ila 17 #x100C) (ilhu 18 5) (iohl 18 #x400C) ,@(put #xA0 17 18 4) ; sndsig: to its register 1
        (rdch 20 3)                                    ; SPU_RdSigNotify1
        (lqd 21 0 10) (wrch 28 21) (stop #x102))))

  ;; M: r3 K, the words to read; r12 a throw on SPU port 1; r20 the sum
  (defparameter *spum-asm*
    '((rotqbyi 3 3 4)
      (ilhu 12 #x4100)
      (rdch 10 3) (wrch 28 10) (wrch 30 12)          ; signal 1, sent back
      (rdch 11 4) (wrch 28 11) (wrch 30 12)          ; signal 2
      (il 20 0)
      m-word
      (rchcnt 14 29) (brz 14 m-word)                 ; SPU_RdInMbox polled
      (rdch 13 29) (a 20 20 13) (wrch 28 13) (wrch 30 12)
      (ai 3 3 -1) (brnz 3 m-word)
      m-sig
      (rchcnt 14 3) (brz 14 m-sig)                   ; SPU_RdSigNotify1 polled
      (rdch 10 3) (wrch 28 10) (wrch 30 12)
      (wrch 28 20) (stop #x102)))                    ; sys_spu_thread_exit with the sum

  (defun m-recv ()
    "receive an event on M's queue: its data3 at r27, r27 to the next word, r29 counts"
    `((lwz 3 #x10 30) (li 4 0) (li 5 0) ,@(syscall 130)
      (cmpwi 3 0) (bne m-fail)
      (stw 7 0 27) (addi 27 27 4) (addi 29 29 1)))

  ;; r30 the data (prog-data + 0x800, the same as S's, which never runs with it), r28 the next word
  (defparameter *ppum-asm*
    `(main-m
      (lis 30 4) (addi 30 30 #x800)
      (addi 3 30 0) (addi 4 30 #x200) (li 5 1) ,@(hcall-in "sysPrxForUser" "sys_spu_image_import")
      (stw 3 #x100 30)
      (addi 3 30 #x10) (addi 4 30 #x18) (li 5 0) (li 6 64) ,@(syscall 128)
      (addi 3 30 #x30) (li 4 1) (li 5 100) (addi 6 30 #x38) ,@(syscall 170)
      (addi 3 30 #x50) (lwz 4 #x30 30) (li 5 0) (addi 6 30 0) (addi 7 30 #x60) (addi 8 30 #x80) ,@(syscall 172)
      (lwz 3 #x50 30) (lwz 4 #x10 30) (li 5 1) (li 6 1) ,@(syscall 191)
      ;; refused: a thread that is not there (to each), signal register 3, a configuration over 3
      (li 3 0) (li 4 1) ,@(syscall 190) (stw 3 #x120 30)
      (li 3 0) (li 4 0) (li 5 1) ,@(syscall 184) (stw 3 #x124 30)
      (lwz 3 #x50 30) (li 4 2) (li 5 1) ,@(syscall 184) (stw 3 #x128 30)
      (lwz 3 #x50 30) (li 4 4) ,@(syscall 187) (stw 3 #x12C 30)
      ;; register 2 in OR mode, the configuration read back
      (lwz 3 #x50 30) (li 4 2) ,@(syscall 187) (stw 3 #x110 30)
      (lwz 3 #x50 30) (addi 4 30 #x118) ,@(syscall 188) (stw 3 #x114 30)
      ;; before the start
      (lwz 3 #x50 30) (li 4 0) (li 5 #x111) ,@(syscall 184)
      (lwz 3 #x50 30) (li 4 0) (li 5 #x222) ,@(syscall 184)
      (lwz 3 #x50 30) (li 4 1) (li 5 #x10) ,@(syscall 184)
      (lwz 3 #x50 30) (li 4 1) (li 5 #x20) ,@(syscall 184)
      (li 28 1) (addi 27 30 #x1A0)                    ; r27 where each write's result goes
      m-pre
      (lwz 3 #x50 30) (mr 4 28) ,@(syscall 190)
      (stw 3 0 27) (addi 27 27 4)
      (addi 28 28 1) (cmpwi 28 6) (bne m-pre)
      (lwz 3 #x30 30) ,@(syscall 173) (stw 3 #x104 30)
      ;; r27 where the next event's data3 goes, r29 the events received
      (addi 27 30 #x130) (li 29 0)
      m-first                                         ; the two signals, the four words kept
      ,@(m-recv) (cmpwi 29 6) (bne m-first)
      m-more
      (lwz 3 #x50 30) (mr 4 28) ,@(syscall 190)
      ,@(m-recv)
      (addi 28 28 1) (cmpwi 28 10) (bne m-more)
      (lwz 3 #x50 30) (li 4 0) (li 5 #x333) ,@(syscall 184)
      ,@(m-recv)
      (stw 29 #x1EC 30)
      (lwz 3 #x30 30) (addi 4 30 #x1E0) (addi 5 30 #x1E4) ,@(syscall 178) (stw 3 #x108 30)
      (lwz 3 #x50 30) (addi 4 30 #x1E8) ,@(syscall 165)
      (li 3 0) ,@(syscall 41)
      m-fail
      (stw 3 #x10C 30) (li 3 0) ,@(syscall 41)))

  ;; K: r30 the data (prog-data + 0x800, as S's), r27 the events' sum, r29 the events left
  (defparameter *ppuk-asm*
    `(main-k
      (lis 30 4) (addi 30 30 #x800)
      (addi 3 30 0) (addi 4 30 #x200) (li 5 2) ,@(hcall-in "sysPrxForUser" "sys_spu_image_import")
      (stw 3 #x13C 30)
      (addi 3 30 #x1C0) (addi 4 30 #x200) (li 5 1) ,@(hcall-in "sysPrxForUser" "sys_spu_image_import")
      (stw 3 #x140 30)
      (addi 3 30 #x1C0) (addi 4 30 #x1D0) (addi 5 30 #x1D4) ,@(syscall 155) (stw 3 #x144 30)
      (addi 3 30 0) (addi 4 30 #x200) (li 5 0) ,@(hcall-in "sysPrxForUser" "sys_spu_image_import")
      (stw 3 #x100 30)
      ;; the ELF's memory cleared: what runs is LV2's copy
      (li 9 0) (addi 10 30 #x200) (li 11 #x80)
      k-clear
      (stw 9 0 10) (addi 10 10 4) (addi 11 11 -1) (cmpwi 11 0) (bne k-clear)
      (addi 3 30 0) (addi 4 30 #x148) (addi 5 30 #x14C) ,@(syscall 155) (stw 3 #x104 30)
      (addi 3 30 0) (addi 4 30 #x160) (li 5 #x20) ,@(syscall 159) (stw 3 #x108 30)
      (addi 3 30 #x10) (addi 4 30 #x18) (li 5 0) (li 6 64) ,@(syscall 128)
      (addi 3 30 #x30) (li 4 1) (li 5 100) (addi 6 30 #x38) ,@(syscall 170)
      (addi 3 30 #x50) (lwz 4 #x30 30) (li 5 0) (addi 6 30 0) (addi 7 30 #x60) (addi 8 30 #x80) ,@(syscall 172)
      (stw 3 #x10C 30)
      (lwz 3 #x50 30) (lwz 4 #x10 30) (li 5 1) (li 6 1) ,@(syscall 191)
      (lwz 3 #x30 30) ,@(syscall 173) (stw 3 #x110 30)
      (lwz 29 #xC0 30) (li 27 0)
      k-recv
      (lwz 3 #x10 30) (li 4 0) (li 5 0) ,@(syscall 130)
      (cmpwi 3 0) (bne k-fail)
      (add 27 27 7) (addi 29 29 -1) (cmpwi 29 0) (bne k-recv)
      (std 27 #xE0 30)
      (lwz 3 #x30 30) (addi 4 30 #xD0) (addi 5 30 #xD4) ,@(syscall 178) (stw 3 #x114 30)
      (lwz 3 #x50 30) (addi 4 30 #xD8) ,@(syscall 165)
      (addi 3 30 0) ,@(hcall-in "sysPrxForUser" "sys_spu_image_close") (stw 3 #x118 30)
      (addi 3 30 0) ,@(hcall-in "sysPrxForUser" "sys_spu_image_close") (stw 3 #x11C 30)
      (addi 3 30 #x54) (lwz 4 #x30 30) (li 5 1) (addi 6 30 0) (addi 7 30 #x60) (addi 8 30 #x80) ,@(syscall 172)
      (stw 3 #x120 30)
      (li 3 0) ,@(syscall 41)
      k-fail
      (stw 3 #x1FC 30) (li 3 0) ,@(syscall 41)))

  ;; r30 the data (prog-data + 0x800), r29 the events left, r27 the sum of the
  ;; threads' values, r26 the RUN events, r25 the thread events
  (defparameter *ppus-asm*
    `(main-s
      (lis 30 4) (addi 30 30 #x800)
      s-begin
      (addi 3 30 0) (addi 4 30 #x200) (li 5 1) ,@(hcall-in "sysPrxForUser" "sys_spu_image_import")
      (stw 3 #x1F0 30)
      (addi 3 30 #x10) (addi 4 30 #x18) (li 5 0) (li 6 64) ,@(syscall 128)
      (addi 3 30 #x30) (li 4 2) (li 5 100) (addi 6 30 #x38) ,@(syscall 170)
      (addi 3 30 #x50) (lwz 4 #x30 30) (li 5 0) (addi 6 30 0) (addi 7 30 #x60) (addi 8 30 #x80) ,@(syscall 172)
      (addi 3 30 #x54) (lwz 4 #x30 30) (li 5 1) (addi 6 30 0) (addi 7 30 #x60) (addi 8 30 #xA0) ,@(syscall 172)
      (lwz 3 #x50 30) (lwz 4 #x10 30) (li 5 1) (li 6 1) ,@(syscall 191)
      (lwz 3 #x54 30) (lwz 4 #x10 30) (li 5 1) (li 6 1) ,@(syscall 191)
      (lwz 3 #x30 30) (lwz 4 #x10 30) (li 5 1) ,@(syscall 185)
      (lwz 5 #xF0 30) (cmpwi 5 2) (bne s-start)        ; V: the signal before the start
      (lwz 3 #x50 30) (li 4 0) (li 5 1) ,@(syscall 184)
      s-start
      (lwz 3 #x30 30) ,@(syscall 173)
      (stw 3 #x1F4 30)
      (lwz 5 #xF0 30) (cmpwi 5 1) (bne s-started)      ; V: thread 0's signal register 1
      (lwz 3 #x50 30) (li 4 0) ,@(syscall 184)
      (li 5 20000)                                     ; and on without a call, for more than a slice
      s-busy
      (addi 5 5 -1) (cmpwi 5 0) (bne s-busy)
      s-started
      (lwz 29 #xC0 30) (li 27 0) (li 26 0) (li 25 0)
      (lis 24 #x5350) (ori 24 24 #x5501)              ; the low word of the USER key
      s-recv
      (lwz 3 #x10 30) (li 4 0) (li 5 0) ,@(syscall 130)
      (cmpwi 3 0) (bne s-fail)
      (cmpw 4 24) (beq s-user)
      (addi 26 26 1) (b s-next)
      s-user
      (add 27 27 7) (addi 25 25 1)
      s-next
      (addi 29 29 -1) (cmpwi 29 0) (bne s-recv)
      (lwz 3 #x30 30) (addi 4 30 #xD0) (addi 5 30 #xD4) ,@(syscall 178)
      (stw 3 #x1F8 30)
      (lwz 3 #x50 30) (addi 4 30 #xD8) ,@(syscall 165)
      (lwz 3 #x54 30) (addi 4 30 #xDC) ,@(syscall 165)
      (std 27 #xE0 30) (stw 26 #xE8 30) (stw 25 #xEC 30)
      (li 3 0) ,@(syscall 41)
      s-fail
      (stw 3 #x1FC 30) (li 3 0) ,@(syscall 41)
      ;; two PPU threads, each with a group of its own started at once: the second's data at SPUS-DATA-2
      main-w
      (lis 29 4)
      (addi 3 29 #x60) (addi 4 29 #x70) (li 5 0) (li 6 1000) (lis 7 1) (li 8 0) (addi 9 29 #x90)
      ,@(hcall "sys_ppu_thread_create")
      (b main-s)
      main-s2
      (lis 30 4) (ori 30 30 #x8000) (b s-begin)
      ;; C: a group of the threads at 0xF4, their arguments at 0x600, their ids to 0x6C0 and exit statuses to 0x6E0
      main-chain
      (lis 30 4) (addi 30 30 #x800)
      (addi 3 30 0) (addi 4 30 #x200) (li 5 1) ,@(hcall-in "sysPrxForUser" "sys_spu_image_import")
      (addi 3 30 #x30) (lwz 4 #xF4 30) (li 5 100) (addi 6 30 #x38) ,@(syscall 170)
      (li 26 0) (addi 27 30 #x600) (addi 28 30 #x6C0)
      c-init
      (addi 3 28 0) (lwz 4 #x30 30) (addi 5 26 0) (addi 6 30 0) (addi 7 30 #x60) (addi 8 27 0) ,@(syscall 172)
      (addi 26 26 1) (addi 27 27 32) (addi 28 28 4)
      (lwz 5 #xF4 30) (cmpw 26 5) (bne c-init)
      (lwz 5 #xF8 30) (cmpwi 5 0) (bne c-quiet)        ; R: no signal of the PPU's
      (lwz 3 #x6C0 30) (li 4 0) (li 5 1) ,@(syscall 184)
      c-quiet
      (lwz 3 #x30 30) ,@(syscall 173) (stw 3 #x1F4 30)
      (lwz 3 #x30 30) (addi 4 30 #xD0) (addi 5 30 #xD4) ,@(syscall 178) (stw 3 #x1F8 30)
      (addi 28 30 #x6C0)
      c-status
      (lwz 3 0 28) (addi 4 28 #x20) ,@(syscall 165)
      (addi 28 28 4) (addi 26 26 -1) (cmpwi 26 0) (bne c-status)
      (li 3 0) ,@(syscall 41))))

(define-spu-words *spus-prog* *spus-asm*)
(define-spu-words *spup-prog* *spup-asm*)
(define-spu-words *spum-prog* *spum-asm*)
(define-spu-words *spuv-prog* *spuv-asm*)
(define-spu-words *spuc-prog* *spuc-asm*)
(define-spu-words *spuring-prog* *spuring-asm*)

(defconstant ppus-org #x2A000)
(defmacro define-ppus-program (name)
  `(define-words ,name ,(ppu-assemble *ppus-asm* ppus-org)))
(define-ppus-program *ppus-prog*)
(defmacro ppus-label (label) (asm-label *ppus-asm* label ppus-org))

(defconstant ppum-org #x2C000)
(defmacro define-ppum-program (name)
  `(define-words ,name ,(ppu-assemble *ppum-asm* ppum-org)))
(define-ppum-program *ppum-prog*)
(defmacro ppum-label (label) (asm-label *ppum-asm* label ppum-org))

(defconstant ppuk-org #x2D000)
(defmacro define-ppuk-program (name)
  `(define-words ,name ,(ppu-assemble *ppuk-asm* ppuk-org)))
(define-ppuk-program *ppuk-prog*)
(defmacro ppuk-label (label) (asm-label *ppuk-asm* label ppuk-org))

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; X's SPU: r3 to r5 zero, then the word under test at 0x10 (0 here), then sys_spu_thread_exit
  (defparameter *spux-asm*
    '((il 3 0) (il 4 0) (il 5 0) (lnop)
      (:word 0)
      (stop #x102)))

  ;; X: r30 the data (prog-data + 0x800, as S's); each call's result at 0x100 on, the event at 0x110 on
  (defparameter *ppux-asm*
    `(main-x
      (lis 30 4) (addi 30 30 #x800)
      (addi 3 30 0) (addi 4 30 #x200) (li 5 1) ,@(hcall-in "sysPrxForUser" "sys_spu_image_import")
      (stw 3 #x100 30)
      (addi 3 30 #x10) (addi 4 30 #x18) (li 5 0) (li 6 64) ,@(syscall 128)
      (addi 3 30 #x30) (li 4 1) (li 5 100) (addi 6 30 #x38) ,@(syscall 170)
      (addi 3 30 #x50) (lwz 4 #x30 30) (li 5 0) (addi 6 30 0) (addi 7 30 #x60) (addi 8 30 #x80) ,@(syscall 172)
      (lwz 3 #x30 30) (lwz 4 #x10 30) (li 5 2) ,@(syscall 185) (stw 3 #x104 30)  ; the EXCEPTION event
      (lwz 3 #x30 30) ,@(syscall 173) (stw 3 #x108 30)
      (lwz 3 #x10 30) (li 4 0) (lis 5 1) ,@(syscall 130) (stw 3 #x10C 30)       ; 65536 us at most
      (std 4 #x110 30) (std 5 #x118 30) (std 6 #x120 30) (std 7 #x128 30)
      ;; the stopped thread's local store (show-program-x-ls): each call's result at 0x144 on, what was read at 0x1A0 on
      (lwz 3 #x50 30) (li 4 #x10) (addi 5 30 #x1A0) (li 6 4) ,@(syscall 182) (stw 3 #x144 30)
      (lwz 3 #x50 30) (li 4 #x14) (addi 5 30 #x1A8) (li 6 4) ,@(syscall 182) (stw 3 #x148 30)
      (lwz 3 #x50 30) (li 4 #x40) (lis 5 #x1122) (ori 5 5 #x3344) (li 6 8) ,@(syscall 181) (stw 3 #x14C 30)
      (lwz 3 #x50 30) (li 4 #x40) (addi 5 30 #x1B0) (li 6 8) ,@(syscall 182) (stw 3 #x150 30)
      (lwz 3 #x50 30) (li 4 #x45) (addi 5 30 #x1B8) (li 6 1) ,@(syscall 182) (stw 3 #x154 30)
      (lwz 3 #x50 30) (li 4 #x46) (addi 5 30 #x1C0) (li 6 2) ,@(syscall 182) (stw 3 #x158 30)
      (lwz 3 #x50 30) (li 4 #x48) (li 5 #x5A) (li 6 1) ,@(syscall 181) (stw 3 #x15C 30)
      (lwz 3 #x50 30) (li 4 #x48) (addi 5 30 #x1C8) (li 6 4) ,@(syscall 182) (stw 3 #x160 30)
      (lwz 3 #x50 30) (lis 4 4) (addi 5 30 #x1D0) (li 6 4) ,@(syscall 182) (stw 3 #x164 30)      ; past the LS
      (lwz 3 #x50 30) (li 4 #x40) (addi 5 30 #x1D0) (li 6 3) ,@(syscall 182) (stw 3 #x168 30)    ; no size
      (lwz 3 #x50 30) (li 4 #x42) (addi 5 30 #x1D0) (li 6 4) ,@(syscall 182) (stw 3 #x16C 30)    ; not aligned
      (lwz 3 #x50 30) (li 4 #x40) (li 5 0) (li 6 16) ,@(syscall 181) (stw 3 #x170 30)            ; no size
      (li 3 #x7777) (li 4 #x40) (addi 5 30 #x1D0) (li 6 4) ,@(syscall 182) (stw 3 #x174 30)      ; no thread
      (li 3 #x7777) (li 4 #x40) (li 5 0) (li 6 4) ,@(syscall 181) (stw 3 #x178 30)
      (lwz 3 #x50 30) (li 4 #x40) (li 5 0) (li 6 4) ,@(syscall 182) (stw 3 #x17C 30)             ; nowhere to read to
      (lwz 3 #x30 30) (li 4 #x99) ,@(syscall 177) (stw 3 #x130 30)
      (lwz 3 #x30 30) (addi 4 30 #xD0) (addi 5 30 #xD4) ,@(syscall 178) (stw 3 #x134 30)
      (lwz 3 #x50 30) (li 4 #x40) (addi 5 30 #x1D8) (li 6 4) ,@(syscall 182) (stw 3 #x180 30)    ; the group not running
      (lwz 3 #x50 30) (li 4 #x40) (li 5 0) (li 6 4) ,@(syscall 181) (stw 3 #x184 30)
      (lwz 3 #x50 30) (addi 4 30 #xD8) ,@(syscall 165) (stw 3 #x138 30)
      (lwz 3 #x30 30) ,@(syscall 171) (stw 3 #x13C 30)
      (lwz 3 #x10 30) (li 4 0) ,@(syscall 129) (stw 3 #x140 30)
      (li 3 0) ,@(syscall 41))))

(define-spu-words *spux-prog* *spux-asm*)

(defconstant ppux-org #x2E000)
(defmacro define-ppux-program (name)
  `(define-words ,name ,(ppu-assemble *ppux-asm* ppux-org)))
(define-ppux-program *ppux-prog*)
(defmacro ppux-label (label) (asm-label *ppux-asm* label ppux-org))

(defconstant spus-data (+ prog-data #x800))
(defconstant spus-data-2 (+ prog-data #x8000))   ; the second PPU thread's (main-s2)

(defmacro define-spu-elf (name prog)
  `(defun ,name (elf)
     ,(format nil "the SPU ELF of ~A at ELF: one LOAD at LS 0 (the code, then 0x80 bytes of zeros) and a NOTE" prog)
     (declare (type (unsigned-byte 32) elf))
     (put-spu-elf-of elf (* 16 (ceiling (* 4 (length ,prog)) 16)))
     (dotimes (i (length ,prog))
       (mem-write 32 (+ elf #x100 (* 4 i)) (aref ,prog i)))
     nil))

(defun put-spu-elf-of (elf code)
  "an SPU ELF's headers at ELF for CODE bytes of code at file offset 0x100"
  (declare (type (unsigned-byte 32) elf code))
  (guest-fill elf (+ #x100 code) 0)
  (mem-write 32 elf #x7F454C46) (mem-write 8 (+ elf 4) 1) (mem-write 8 (+ elf 5) 2) (mem-write 8 (+ elf 6) 1)
  (mem-write 16 (+ elf 16) 2) (mem-write 16 (+ elf 18) #x17) (mem-write 32 (+ elf 20) 1)
  (mem-write 32 (+ elf 24) 0) (mem-write 32 (+ elf 28) 52) (mem-write 16 (+ elf 40) 52)
  (mem-write 16 (+ elf 42) 32) (mem-write 16 (+ elf 44) 2)
  ;; LOAD: file 0x100, LS 0, CODE bytes, CODE + 0x80 in memory
  (let ((ph (+ elf 52)))
    (mem-write 32 ph 1) (mem-write 32 (+ ph 4) #x100) (mem-write 32 (+ ph 8) 0) (mem-write 32 (+ ph 12) 0)
    (mem-write 32 (+ ph 16) code) (mem-write 32 (+ ph 20) (+ code #x80)) (mem-write 32 (+ ph 24) 7))
  ;; NOTE: file 0xC0, 0x20 bytes
  (let ((ph (+ elf 84)))
    (mem-write 32 ph 4) (mem-write 32 (+ ph 4) #xC0) (mem-write 32 (+ ph 16) #x20) (mem-write 32 (+ ph 20) #x20))
  nil)

(define-spu-elf put-spus-elf *spus-prog*)
(define-spu-elf put-spup-elf *spup-prog*)
(define-spu-elf put-spum-elf *spum-prog*)
(define-spu-elf put-spuv-elf *spuv-prog*)
(define-spu-elf put-spuc-elf *spuc-prog*)
(define-spu-elf put-spuring-elf *spuring-prog*)
(define-spu-elf put-spux-elf *spux-prog*)

(declaim (type (unsigned-byte 64) *spus-cut*))
(defparameter *spus-cut* 0 "the instructions of each run of a program of SPU threads, 0: all in one run")
(defun spus-run (cpu max)
  "the program at CPU run for at most MAX instructions, or in runs of *SPUS-CUT* until it ends"
  (declare (type ppu cpu) (type (unsigned-byte 64) max))
  (if (= *spus-cut* 0)
      (sched-run cpu max)
      (dotimes (i 1000000)
        (sched-run cpu *spus-cut*)
        (unless (= *sched-stop* sched-stop-max-steps) (return))))
  nil)

(defun run-program-s (cpu k max &optional (peers 0) (twice 0))
  "program S, each thread sending K events, run for at most MAX instructions -> the events received; with PEERS 1
   program P, and with 2 V, which send one a thread (K is 1), from 500 and 700; with 3 V, signalled before the
   start; with TWICE 1 on two PPU threads at once, a group each"
  (declare (type ppu cpu) (type (unsigned-byte 32) k peers twice) (type (unsigned-byte 64) max))
  (sched-program cpu (if (= twice 1) (ppus-label main-w) (ppus-label main-s)))
  (dotimes (i (length *ppus-prog*))
    (mem-write 32 (+ ppus-org (* 4 i)) (aref *ppus-prog* i)))
  (cond ((= peers 1) (put-spup-elf (+ spus-data #x200)))
        ((or (= peers 2) (= peers 3)) (put-spuv-elf (+ spus-data #x200)))
        (t (put-spus-elf (+ spus-data #x200))))
  (mem-write 32 (+ spus-data #xF0) (case peers (2 1) (3 2) (otherwise 0)))
  (mem-write 32 (+ spus-data #x18) sys_sync_fifo)
  (mem-write 32 (+ spus-data #x1C) sys_ppu_queue)
  ;; thread 0: K events from 1000, status 0x11; thread 1: K from 2000, 0x22
  (mem-write 64 (+ spus-data #x80) k) (mem-write 64 (+ spus-data #x88) 1000) (mem-write 64 (+ spus-data #x90) #x11)
  (mem-write 64 (+ spus-data #xA0) k) (mem-write 64 (+ spus-data #xA8) 2000) (mem-write 64 (+ spus-data #xB0) #x22)
  (when (/= peers 0) (mem-write 64 (+ spus-data #x88) 500) (mem-write 64 (+ spus-data #xA8) 700))
  (mem-write 32 (+ spus-data #xC0) (+ (* 2 k) 1))
  (mem-write 32 (+ spus-data #x1FC) 0)
  (when (= twice 1)
    (dotimes (i #x200) (mem-write 32 (+ spus-data-2 (* 4 i)) (mem-read 32 (+ spus-data (* 4 i)))))
    (mem-write 32 (+ prog-data #x70) (ppus-label main-s2)))
  (spus-run cpu max)
  (mem-read 32 (+ spus-data #xEC)))

(defun run-program-chain (cpu n max &optional (ring 0))
  "program C with N threads (6 the chain, 2 the one that ends at once), with RING 1 program R, run for at most MAX
   instructions -> the exit statuses of its threads, the first's in the low byte"
  (declare (type ppu cpu) (type (unsigned-byte 32) n ring) (type (unsigned-byte 64) max))
  (sched-program cpu (ppus-label main-chain))
  (dotimes (i (length *ppus-prog*))
    (mem-write 32 (+ ppus-org (* 4 i)) (aref *ppus-prog* i)))
  (if (= ring 1) (put-spuring-elf (+ spus-data #x200)) (put-spuc-elf (+ spus-data #x200)))
  (mem-write 32 (+ spus-data #xF4) n)
  (mem-write 32 (+ spus-data #xF8) ring)
  (dotimes (i n)
    (let ((at (+ spus-data #x600 (* 32 i))) (next (cond ((= ring 1) (mod (+ i 1) n)) ((= i 0) (- n 1)) ((= i 1) 0) (t (- i 1)))))
      (declare (type (unsigned-byte 32) at next))
      (mem-write 64 (+ at 8) (if (and (= next 0) (= ring 0)) 0 (+ #xF0000000 (* next #x100000))))
      (mem-write 64 (+ at 16) (ash 1 i))
      (mem-write 64 (+ at 24) (if (and (= n 2) (= i 1) (= ring 0)) 1 0))
      (mem-write 32 (+ spus-data #x6E0 (* 4 i)) #xEE)))
  (spus-run cpu max)
  (let ((all 0))
    (declare (type (unsigned-byte 64) all))
    (dotimes (i n) (setq all (logior all (ash (logand (mem-read 32 (+ spus-data #x6E0 (* 4 i))) #xFF) (* 8 i)))))
    all))

(defun show-program-s ()
  (show-word "import" (mem-read 32 (+ spus-data #x1F0)))
  (show-word "start" (mem-read 32 (+ spus-data #x1F4)))
  (show-word "join" (mem-read 32 (+ spus-data #x1F8)))
  (show-word "a receive that failed" (mem-read 32 (+ spus-data #x1FC)))
  (show-word "RUN events" (mem-read 32 (+ spus-data #xE8)))
  (show-word "the threads' sum" (mem-read 64 (+ spus-data #xE0)))
  (show-word "join cause" (mem-read 32 (+ spus-data #xD0)))
  (show-word "join status" (mem-read 32 (+ spus-data #xD4)))
  (show-word "exit status of thread 0" (mem-read 32 (+ spus-data #xD8)))
  (show-word "exit status of thread 1" (mem-read 32 (+ spus-data #xDC))))

(defun run-program-m (cpu max)
  "program M run for at most MAX instructions -> the events received"
  (declare (type ppu cpu) (type (unsigned-byte 64) max))
  (sched-program cpu (ppum-label main-m))
  (dotimes (i (length *ppum-prog*))
    (mem-write 32 (+ ppum-org (* 4 i)) (aref *ppum-prog* i)))
  (put-spum-elf (+ spus-data #x200))
  (mem-write 32 (+ spus-data #x18) sys_sync_fifo)
  (mem-write 32 (+ spus-data #x1C) sys_ppu_queue)
  ;; the thread reads 8 words: the four left of the five sent before the start, then four more
  (mem-write 64 (+ spus-data #x80) 8)
  (spus-run cpu max)
  (mem-read 32 (+ spus-data #x1EC)))

(defun show-program-m ()
  (show-word "import" (mem-read 32 (+ spus-data #x100)))
  (show-word "start" (mem-read 32 (+ spus-data #x104)))
  (show-word "join" (mem-read 32 (+ spus-data #x108)))
  (show-word "a receive that failed" (mem-read 32 (+ spus-data #x10C)))
  (show-word "write_spu_mb to no thread" (mem-read 32 (+ spus-data #x120)))
  (show-word "write_snr to no thread" (mem-read 32 (+ spus-data #x124)))
  (show-word "write_snr to register 3" (mem-read 32 (+ spus-data #x128)))
  (show-word "set_spu_cfg 4" (mem-read 32 (+ spus-data #x12C)))
  (show-word "set_spu_cfg 2" (mem-read 32 (+ spus-data #x110)))
  (show-word "get_spu_cfg" (mem-read 32 (+ spus-data #x114)))
  (show-word "its value" (mem-read 64 (+ spus-data #x118)))
  (dotimes (i 5)
    (show-word "a word before the start" (mem-read 32 (+ spus-data #x1A0 (* 4 i)))))
  (dotimes (i 11)
    (show-word "sent back" (mem-read 32 (+ spus-data #x130 (* 4 i)))))
  (show-word "join cause" (mem-read 32 (+ spus-data #x1E0)))
  (show-word "exit status, the words' sum" (mem-read 32 (+ spus-data #x1E8))))

(defun run-program-k (cpu max)
  "program K run for at most MAX instructions -> the events' sum"
  (declare (type ppu cpu) (type (unsigned-byte 64) max))
  (sched-program cpu (ppuk-label main-k))
  (dotimes (i (length *ppuk-prog*))
    (mem-write 32 (+ ppuk-org (* 4 i)) (aref *ppuk-prog* i)))
  (put-spus-elf (+ spus-data #x200))
  (mem-write 32 (+ spus-data #x18) sys_sync_fifo)
  (mem-write 32 (+ spus-data #x1C) sys_ppu_queue)
  ;; the thread: 3 events from 500, status 0x33
  (mem-write 64 (+ spus-data #x80) 3) (mem-write 64 (+ spus-data #x88) 500) (mem-write 64 (+ spus-data #x90) #x33)
  (mem-write 32 (+ spus-data #xC0) 3)
  (spus-run cpu max)
  (mem-read 64 (+ spus-data #xE0)))

(defun show-program-k ()
  (show-word "import of type 2" (mem-read 32 (+ spus-data #x13C)))
  (show-word "import DIRECT" (mem-read 32 (+ spus-data #x140)))
  (show-word "its information" (mem-read 32 (+ spus-data #x144)))
  (show-word "import PROTECT" (mem-read 32 (+ spus-data #x100)))
  (dotimes (i 4) (show-word "image word" (mem-read 32 (+ spus-data (* 4 i)))))
  (show-word "information" (mem-read 32 (+ spus-data #x104)))
  (show-word "entry" (mem-read 32 (+ spus-data #x148)))
  (show-word "segments" (mem-read 32 (+ spus-data #x14C)))
  (show-word "get_segments" (mem-read 32 (+ spus-data #x108)))
  (dotimes (i 3)
    (let ((seg (+ spus-data #x160 (* 24 i))))
      (show-word "segment type" (mem-read 32 seg))
      (show-word "  LS" (mem-read 32 (+ seg 4)))
      (show-word "  size" (mem-read 32 (+ seg 8)))
      ;; a COPY reads LV2's copy, not the game's ELF (cleared): 1 when its source is outside the ELF
      (when (= (mem-read 32 seg) 1)
        (let ((src (mem-read 32 (+ seg 16))))
          (show-word "  outside the ELF" (if (or (< src (+ spus-data #x200)) (>= src (+ spus-data #x400))) 1 0))))))
  (show-word "initialize" (mem-read 32 (+ spus-data #x10C)))
  (show-word "start" (mem-read 32 (+ spus-data #x110)))
  (show-word "a receive that failed" (mem-read 32 (+ spus-data #x1FC)))
  (show-word "join" (mem-read 32 (+ spus-data #x114)))
  (show-word "exit status" (mem-read 32 (+ spus-data #xD8)))
  (show-word "close" (mem-read 32 (+ spus-data #x118)))
  (show-word "close again" (mem-read 32 (+ spus-data #x11C)))
  (show-word "initialize with it closed" (mem-read 32 (+ spus-data #x120))))

(defun run-program-x (cpu word max)
  "program X, its thread's SPU meeting WORD at LS 0x10, run for at most MAX instructions -> the receive's result"
  (declare (type ppu cpu) (type (unsigned-byte 32) word) (type (unsigned-byte 64) max))
  (sched-program cpu (ppux-label main-x))
  (dotimes (i (length *ppux-prog*))
    (mem-write 32 (+ ppux-org (* 4 i)) (aref *ppux-prog* i)))
  (put-spux-elf (+ spus-data #x200))
  (mem-write 32 (+ spus-data #x310) word)            ; the ELF's code is at its offset 0x100
  (mem-write 32 (+ spus-data #x18) sys_sync_fifo)
  (mem-write 32 (+ spus-data #x1C) sys_ppu_queue)
  (dotimes (i 4) (mem-write 64 (+ spus-data #x80 (* 8 i)) 0))
  (mem-write 32 (+ spus-data #xD8) #xFFFFFFFF)       ; what the exit status call leaves when it writes nothing
  (dotimes (i 8) (mem-write 64 (+ spus-data #x1A0 (* 8 i)) #xEEEEEEEEEEEEEEEE))   ; what a refused read leaves
  (spus-run cpu max)
  (mem-read 32 (+ spus-data #x10C)))

(defun show-program-x-ls ()
  "X's calls on its stopped thread's local store: sys_spu_thread_read_ls and _write_ls"
  (show-word "read the word at 0x10" (mem-read 32 (+ spus-data #x144)))
  (show-word "  it" (mem-read 64 (+ spus-data #x1A0)))
  (show-word "read the word at 0x14" (mem-read 32 (+ spus-data #x148)))
  (show-word "  the stop 0x102" (mem-read 64 (+ spus-data #x1A8)))
  (show-word "write 8 bytes at 0x40" (mem-read 32 (+ spus-data #x14C)))
  (show-word "read them" (mem-read 32 (+ spus-data #x150)))
  (show-word "  them" (mem-read 64 (+ spus-data #x1B0)))
  (show-word "read the byte at 0x45" (mem-read 32 (+ spus-data #x154)))
  (show-word "  it" (mem-read 64 (+ spus-data #x1B8)))
  (show-word "read the two bytes at 0x46" (mem-read 32 (+ spus-data #x158)))
  (show-word "  them" (mem-read 64 (+ spus-data #x1C0)))
  (show-word "write a byte at 0x48" (mem-read 32 (+ spus-data #x15C)))
  (show-word "read the word there" (mem-read 32 (+ spus-data #x160)))
  (show-word "  it" (mem-read 64 (+ spus-data #x1C8)))
  (show-word "read at 0x40000" (mem-read 32 (+ spus-data #x164)))
  (show-word "read 3 bytes" (mem-read 32 (+ spus-data #x168)))
  (show-word "read a word at 0x42" (mem-read 32 (+ spus-data #x16C)))
  (show-word "write 16 bytes" (mem-read 32 (+ spus-data #x170)))
  (show-word "read from no thread" (mem-read 32 (+ spus-data #x174)))
  (show-word "write to no thread" (mem-read 32 (+ spus-data #x178)))
  (show-word "read to address 0" (mem-read 32 (+ spus-data #x17C)))
  (show-word "  the refused reads left" (mem-read 64 (+ spus-data #x1D0)))
  (show-word "read once the group ended" (mem-read 32 (+ spus-data #x180)))
  (show-word "  it left" (mem-read 64 (+ spus-data #x1D8)))
  (show-word "write once the group ended" (mem-read 32 (+ spus-data #x184))))

(defun show-program-x ()
  (show-word "import" (mem-read 32 (+ spus-data #x100)))
  (show-word "connect the EXCEPTION event" (mem-read 32 (+ spus-data #x104)))
  (show-word "start" (mem-read 32 (+ spus-data #x108)))
  (show-word "source" (mem-read 64 (+ spus-data #x110)))
  (show-word "data1, the group's and the thread's ids" (mem-read 64 (+ spus-data #x118)))
  (show-word "data2, the next pc and the cause" (mem-read 64 (+ spus-data #x120)))
  (show-word "data3" (mem-read 64 (+ spus-data #x128)))
  (show-word "terminate with 0x99" (mem-read 32 (+ spus-data #x130)))
  (show-word "join" (mem-read 32 (+ spus-data #x134)))
  (show-word "join cause" (mem-read 32 (+ spus-data #xD0)))
  (show-word "join status" (mem-read 32 (+ spus-data #xD4)))
  (show-word "exit status call" (mem-read 32 (+ spus-data #x138)))
  (show-word "exit status" (mem-read 32 (+ spus-data #xD8)))
  (show-word "destroy the group" (mem-read 32 (+ spus-data #x13C)))
  (show-word "destroy the queue" (mem-read 32 (+ spus-data #x140))))
