;;;; dev.lisp - the PS1's devices on hand-made cases: interrupts, timers, DMA, the CD-ROM, SIO, the SPU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case drives a device through its ports (the bus functions the CPU
;;;; uses) and the machine's clock, and prints what [PSXSPX] says should be
;;;; there; tests/golden/ps1_dev.out holds the output.

(in-package :sys.ps1)

(defun say-hex (what v)
  "WHAT and V (a number or a list of them) in hexadecimal"
  (format t "~A:~{ ~X~}~%" what (if (listp v) v (list v))))

(defun advance (cycles)
  "the machine's clock CYCLES on, its events run"
  (setq *now* (+ *now* cycles))
  (run-events))

(defun dev-main ()
  (ps1-reset)
  (setf (aref (mips-cop0 *cpu*) 12) #x40000401)
  ;; ---- the interrupt controller: I_STAT and I_MASK drive Cause.IP2
  (irq-raise +irq-vblank+)
  (say-hex "I_STAT after IRQ0, Cause.IP2 masked" (list *i-stat* (bit-at (aref (mips-cop0 *cpu*) 13) 10)))
  (mips-bus-write32 #x1F801074 1)
  (let ((now (bit-at (aref (mips-cop0 *cpu*) 13) 10)))
    (advance 64)
    (say-hex "I_MASK 1: Cause.IP2 at once, and 64 cycles after the rise" (list now (bit-at (aref (mips-cop0 *cpu*) 13) 10))))
  (mips-bus-write32 #x1F801070 #xFFFFFFFE)
  (say-hex "acknowledged: I_STAT, Cause.IP2" (list *i-stat* (bit-at (aref (mips-cop0 *cpu*) 13) 10)))
  ;; ---- timer 2, system clock, IRQ at target 100, repeat, reset at target
  (mips-bus-write32 #x1F801128 100)
  (mips-bus-write32 #x1F801124 #x58)            ; ZRET, IRQ on target, repeat
  (advance 60)
  (say-hex "timer 2 after 60 cycles" (mips-bus-read32 #x1F801120))
  (advance 50)
  (say-hex "after 110: count (110 - 101), IRQ6, mode bits 10-12" (list (mips-bus-read32 #x1F801120)
                                                                         (bit-at *i-stat* 6)
                                                                         (bit-field (mips-bus-read32 #x1F801124) 10 3)))
  (say-hex "mode read again: bit 11 cleared by the read" (bit-field (mips-bus-read32 #x1F801124) 10 3))
  (mips-bus-write32 #x1F801124 #x200)           ; system clock / 8, free running
  (advance 800)
  (say-hex "timer 2 / 8 after 800 cycles" (mips-bus-read32 #x1F801120))
  ;; ---- timer 1 in synchronisation mode 1 at the hblank clock ([PSXSPX] "Timers": "Reset counter to 0000h at
  ;; Vblank(s)"): it restarts where the vblank starts (line 240), once a frame, so at line 100 of the next frame it
  ;; holds the hblanks since: 23 of the vblank's lines and 100
  (mips-bus-write32 #x1F801114 #x103)           ; synchronisation on, mode 1, the hblank clock
  (loop repeat 12000 until (= *line* 240) do (advance 100))
  (loop repeat 12000 until (= *line* 100) do (advance 100))
  (say-hex "timer 1, synchronisation mode 1: at line 100, the hblanks since the vblank's start (7B)"
           (mips-bus-read32 #x1F801110))
  (mips-bus-write32 #x1F801114 0)
  ;; ---- DMA6 (OTC): 8 entries ending at 1000h, the last the end marker
  (mips-bus-write32 #x1F8010F0 #x08000000)
  (mips-bus-write32 #x1F8010F4 #x00C00000)      ; channel 6's IRQ, master enable
  (mips-bus-write32 #x1F8010E0 #x80001000)
  (mips-bus-write32 #x1F8010E4 8)
  (mips-bus-write32 #x1F8010E8 #x11000002)
  (say-hex "OTC at 1000h, FFCh, FE4h" (list (ram-read32 #x1000) (ram-read32 #xFFC) (ram-read32 #xFE4)))
  (say-hex "CHCR.24 after the start: a burst is complete" (bit-at (mips-bus-read32 #x1F8010E8) 24))
  (advance 100)
  (say-hex "CHCR after; DICR flag 30 and 31; IRQ3" (list (bit-at (mips-bus-read32 #x1F8010E8) 24)
                                                         (bit-field (mips-bus-read32 #x1F8010F4) 30 2) (bit-at *i-stat* 3)))
  ;; ---- narrower stores to the DMA ports ([PSXSPX] "Unpredictable Things"): a byte or a halfword stored to DICR is
  ;; a full write of the word, the value in its lane (libcd turns a channel's interrupt off by storing DICR's byte
  ;; 2); a channel's LEN takes just the bytes stored
  (mips-bus-write32 #x1F8010F4 #x7F000000)      ; the flags cleared
  (mips-bus-write32 #x1F801070 #xFFFFFFF7)      ; IRQ3 acknowledged
  (bus-store8 #x1F8010F6 #x80)                     ; byte 2: the master enable alone, channel 6 off
  (say-hex "DICR after a byte store of 80h to its byte 2" (mips-bus-read32 #x1F8010F4))
  (mips-bus-write32 #x1F8010E0 #x80001000)
  (mips-bus-write32 #x1F8010E4 8)
  (mips-bus-write32 #x1F8010E8 #x11000002)
  (advance 100)
  (say-hex "OTC again with channel 6 off: CHCR, DICR flag 30 and 31, IRQ3"
           (list (bit-at (mips-bus-read32 #x1F8010E8) 24) (bit-field (mips-bus-read32 #x1F8010F4) 30 2) (bit-at *i-stat* 3)))
  (bus-store16 #x1F8010F6 #x00C0)                  ; the upper half: channel 6 and the master enable again
  (say-hex "DICR after a halfword store of C0h to its upper half" (mips-bus-read32 #x1F8010F4))
  (mips-bus-write32 #x1F8010E4 #x12345678)
  (bus-store8 #x1F8010E5 #xAB)
  (bus-store16 #x1F8010E6 #xCDEF)
  (say-hex "LEN 12345678h after a byte ABh at its byte 1 and a halfword CDEFh at its upper half" (mips-bus-read32 #x1F8010E4))
  ;; ---- the CD-ROM controller without a disc: GetStat answers, Setloc fails (INT5 80h)
  (bus-store8 #x1F801800 1)
  (bus-store8 #x1F801802 #x1F)             ; HINTMSK
  (bus-store8 #x1F801800 0)
  (bus-store8 #x1F801801 1)                ; GetStat
  (say-hex "HSTS while busy (bit 7)" (bit-at (mips-bus-read8 #x1F801800) 7))
  (advance 60000)
  (bus-store8 #x1F801800 1)
  (say-hex "HINTSTS INT3, IRQ2" (list (logand (mips-bus-read8 #x1F801803) 7) (bit-at *i-stat* 2)))
  (say-hex "response stat (no motor)" (mips-bus-read8 #x1F801801))
  (bus-store8 #x1F801803 7)                ; acknowledge
  (bus-store8 #x1F801800 0)
  (bus-store8 #x1F801802 0) (bus-store8 #x1F801802 2) (bus-store8 #x1F801802 0)
  (bus-store8 #x1F801801 2)                ; Setloc 00:02:00
  (advance 60000)
  (bus-store8 #x1F801800 1)
  (say-hex "Setloc without a disc: INT5, stat, error" (list (logand (mips-bus-read8 #x1F801803) 7)
                                                            (mips-bus-read8 #x1F801801) (mips-bus-read8 #x1F801801)))
  (bus-store8 #x1F801803 7)
  ;; ---- where a read's sectors go ([PSXSPX] "Data/ADPCM Sector Filtering/Delivery"): 2 the XA decoder, 1 the CPU,
  ;; 0 nowhere; submode 64h is real-time audio, 0 and 80h (the end of file) data
  (setq *cd-mode* #xE8 *cd-filter-file* 1 *cd-filter-chan* 13)
  (say-hex "E8h, filter 1/13: audio 1/13, audio 1/5, data 1/0, data 1/0 EOF"
           (list (cd-route 1 #x64 1 13) (cd-route 1 #x64 1 5) (cd-route 1 0 1 0) (cd-route 1 #x80 1 0)))
  (setq *cd-if* 1)
  (say-hex "an INT1 pending: data 1/0, data 1/13" (list (cd-route 1 0 1 0) (cd-route 1 8 1 13)))
  (setq *cd-if* 0 *cd-mode* 8)
  (say-hex "08h, no ADPCM: audio 1/13, data 2/0" (list (cd-route 1 #x64 1 13) (cd-route 1 8 2 0)))
  (setq *cd-mode* #x40)
  (say-hex "40h, ADPCM without the filter: audio 1/5, a Mode 1 sector" (list (cd-route 1 #x64 1 5) (cd-route 0 #x64 1 5)))
  (setq *cd-mode* 0)
  (say-hex "00h: audio 1/5" (cd-route 1 #x64 1 5))
  ;; ---- the sector buffer ([PSXSPX] "CDROM Incoming Data"): each Data Request (HCHPCTL bit 7) takes the sector
  ;; INT1 delivered last, also with BFRD left at 1 (libcd's sector reads write 80h alone); for the same sector
  ;; the buffer goes on where it is
  (dotimes (i 2352) (mem-write 8 (+ *cd-sector* i) (logand i #xFF)))
  (cd-take-sector *cd-sector*)
  (bus-store8 #x1F801800 0)
  (bus-store8 #x1F801803 #x80)
  (say-hex "Data Request: RDDATA bytes 0 and 1 (the sector's from 18h)"
           (list (mips-bus-read8 #x1F801802) (mips-bus-read8 #x1F801802)))
  (dotimes (i 2352) (mem-write 8 (+ *cd-sector* i) (logand (+ i #x40) #xFF)))
  (cd-take-sector *cd-sector*)
  (bus-store8 #x1F801803 #x80)
  (say-hex "the next sector, BFRD still 1: RDDATA byte 0" (mips-bus-read8 #x1F801802))
  (bus-store8 #x1F801803 #x80)
  (say-hex "a Data Request again, no sector since: byte 1" (mips-bus-read8 #x1F801802))
  (dotimes (i #x7FE) (mips-bus-read8 #x1F801802))
  (bus-store8 #x1F801803 #x80)
  (say-hex "the sector read out, a Data Request again: byte 0 of it" (mips-bus-read8 #x1F801802))
  (bus-store8 #x1F801803 0)
  ;; ---- CD-DA with Setmode's report (bit 2): a position report (INT1) every 10th sector, for as long as the track
  ;; plays (300 sectors here: past 255, the report count's old limit)
  (setq *cd-mode* 4 *cd-npend* 0 *cd-report-n* 0)
  (let ((reports 0))
    (dotimes (i 300)
      (setq *cd-state* 3 *cd-lba* 150 *cd-npend* 0)
      (cd-sector-event)
      (when (and (> *cd-npend* 0) (= (aref *cd-pend-type* 0) 1)) (incf reports)))
    (say-hex "CD-DA, report on: INT1 reports in 300 sectors, the count to the next (a byte)" (list reports *cd-report-n*)))
  ;; the drive turns on while the CPU overruns a sector's cycle: 100 cycles late each time, four sectors still come at
  ;; four periods from the first one's cycle
  (let ((now *now*) (first (+ *now* 1000)))
    (setq *cd-mode* 0 *cd-state* 2 *cd-lba* 150 *cd-ack-at* ev-never *cd-next-sector* first)
    (dotimes (i 4)
      (setq *cd-npend* 0 *now* (+ *cd-next-sector* 100))
      (cdrom-event))
    (say-hex "a read, four sectors each seen 100 cycles late: the fifth's cycle from the first's, four periods"
             (list (- *cd-next-sector* first) (* 4 (cd-read-period 2))))
    (setq *now* now *cd-next-sector* ev-never)
    (sched-cancel ev-cdrom))
  (setq *cd-mode* 0 *cd-state* 0 *cd-npend* 0 *cd-if* 0)
  ;; ---- a read without a new Setloc ([PSXSPX] "Seek Commands"): paused, it starts again at the sector it delivered
  ;; last; with a Setloc it seeks there; reading, it goes on; after SeekL it starts at the seek's sector
  (setq *disc-open* 1 *cd-state* 0 *cd-mode* 0 *cd-npend* 0 *cd-if* 0)
  (flet ((command (c &rest params)
           (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F)   ; acknowledge what came before
           (bus-store8 #x1F801800 0)
           (dolist (p params) (bus-store8 #x1F801802 p))
           (bus-store8 #x1F801801 c)
           (advance 60000)))
    (command 2 #x00 #x20 #x00)                    ; Setloc 00:20:00, sector 1500
    (command 6)                                   ; ReadN
    (say-hex "ReadN after Setloc 00:20:00: the sector it reads first" *cd-lba*)
    (command 9)                                   ; Pause
    (advance 3000000)
    (setq *cd-lba* 1000)                          ; the head: sector 999 delivered last
    (command 6)
    (say-hex "paused, ReadN without a Setloc: it starts at the sector delivered last" *cd-lba*)
    (let ((at *cd-lba*))
      (command 6)
      (say-hex "reading, ReadN again: it goes on (the head moved on, not back)" (if (>= *cd-lba* at) 1 0)))
    (command 9)
    (advance 3000000)
    (command 2 #x00 #x20 #x00)                    ; Setloc 00:20:00, sector 1500
    (command #x15)                                ; SeekL
    (advance 300000)
    (command #x1B)                                ; ReadS without a new Setloc
    (say-hex "SeekL to 00:20:00, then ReadS: the sector it reads first, Setloc's" *cd-lba*))
  (setq *disc-open* 0 *cd-state* 0 *cd-next-sector* ev-never *cd-npend* 0 *cd-if* 0)
  (sched-at ev-cdrom ev-never)
  ;; ---- interrupts in the order they fall due: GetStat sent while Init's second response (INT2, 81102 cycles after
  ;; its INT3) is still to come gets its INT3 at its own time, before that INT2 (a program that reads GetTN and
  ;; GetTD right after Init took Init's INT2 for GetTN's answer, and each answer after for the command before it)
  (flet ((ack () (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F) (bus-store8 #x1F801800 0))
         (int-type () (bus-store8 #x1F801800 1) (prog1 (logand (mips-bus-read8 #x1F801803) 7) (bus-store8 #x1F801800 0))))
    (ack)
    (bus-store8 #x1F801801 #x0A)                  ; Init
    (advance 81200)
    (let ((init3 (int-type)))
      (ack)
      (bus-store8 #x1F801801 #x01)                ; GetStat
      (advance 53000)
      (let ((stat3 (int-type)))
        (ack)
        (advance 40000)
        (say-hex "Init, then GetStat before Init's INT2: the interrupts in turn (3 3 2)" (list init3 stat3 (int-type)))))
    ;; ---- Init aborts every command ([PSXSPX] "Init"): the INT2 a Pause of a read still owes (1185415 cycles on)
    ;; goes, so none comes after Init's own (a program that paused, then sent Init, took that late INT2 for its next
    ;; Setloc's answer and sent SeekL before the Setloc ran)
    (setq *disc-open* 1 *cd-state* 2 *cd-mode* #x80 *cd-npend* 0 *cd-if* 0 *cd-int-free-at* 0)
    (ack)
    (bus-store8 #x1F801801 #x09)                  ; Pause
    (advance 60000)
    (let ((pause3 (int-type)))
      (ack)
      (bus-store8 #x1F801801 #x0A)                ; Init
      (advance 81200)
      (let ((init3 (int-type)))
        (ack)
        (advance 81200)
        (let ((init2 (int-type)))
          (ack)
          (advance 1200000)
          (say-hex "Pause while reading, then Init: Pause's INT3, Init's INT3 and INT2, nothing after (3 3 2 0)"
                   (list pause3 init3 init2 (int-type))))))
    ;; ---- Pause's second response stays when another command follows ([PSXSPX] "BUSYSTS flag"); Stop's goes
    (dolist (c '(#x09 #x08))
      (setq *cd-state* 2 *cd-mode* 0 *cd-motor* 1 *cd-npend* 0 *cd-if* 0 *cd-int-free-at* 0)
      (ack)
      (bus-store8 #x1F801801 c)
      (advance 60000)
      (let ((first (int-type)))
        (ack)
        (bus-store8 #x1F801801 #x01)              ; GetStat
        (advance 60000)
        (let ((stat3 (int-type)))
          (ack)
          (advance 14000000)
          (say-hex (if (= c 9) "Pause while reading, then GetStat: its INT3, GetStat's, Pause's INT2 (3 3 2)"
                       "Stop while reading, then GetStat: its INT3, GetStat's, no INT2 (3 3 0)")
                   (list first stat3 (int-type)))))))
  ;; ---- Pause's second response at [PSXSPX]'s measured averages ("Response Timings"): 010BD93h cycles after its
  ;; first while reading at double speed, 021181Ch at single speed, 0001DF2h when the drive is already paused
  (flet ((ack () (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F) (bus-store8 #x1F801800 0))
         (int-type () (bus-store8 #x1F801800 1) (prog1 (logand (mips-bus-read8 #x1F801803) 7) (bus-store8 #x1F801800 0))))
    (dolist (c (list (list #x80 2 #x10BD93) (list 0 2 #x21181C) (list 0 0 #x1DF2)))
      (destructuring-bind (mode state due) c
        (setq *cd-mode* mode *cd-state* state *cd-npend* 0 *cd-if* 0 *cd-int-free-at* 0)
        (ack)
        (bus-store8 #x1F801801 #x09)              ; Pause
        (advance cd-ack-delay)                    ; its INT3
        (let ((first (int-type)))
          (ack)
          (advance (- due 1))
          (let ((before (int-type)))
            (advance 1)
            (say-hex (format nil "Pause, mode ~2,'0X, ~A: INT3, nothing 1 cycle before ~X, then INT2"
                             mode (if (= state 2) "reading" "paused") due)
                     (list first before (int-type))))))))
  ;; ---- a program that pauses a read, then starts another (A(43h) Exec), whose crt0 clears a BSS of 71778h bytes
  ;; over the first's interrupt handler before it masks interrupts (I_MASK = 0): the clear and the mask, run on the
  ;; CPU at its cost of an instruction, end before the Pause's INT2, as on a console; an INT2 sooner would enter the
  ;; cleared handler. The loop is the crt0's: sw, addiu, sltu, bnez and its slot, 5 instructions a word.
  (let ((code #x80010000) (words (list #x3C028008 #x3C03800F #x34631778         ; v0 = 80080000h, v1 = 800F1778h
                                         #xAC400000 #x24420004 #x0043082B #x1420FFFC 0 ; the clear
                                         #x3C011F80 #xA4201074                   ; I_MASK = 0
                                         #x1000FFFF 0)))                         ; here for ever
    (loop for w in words for i from 0 do (mips-bus-write32 (+ code (* 4 i)) w))
    (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F) (bus-store8 #x1F801800 0)
    (setq *cd-state* 2 *cd-mode* #x80 *cd-npend* 0 *cd-if* 0 *cd-int-free-at* 0)
    (bus-store8 #x1F801801 #x09)                  ; Pause, then the new program
    (setf (aref (mips-cop0 *cpu*) 12) 0)          ; interrupts off: the run reads the queue, takes none
    (mips-bus-write32 #xFFFE0130 #x0001E988)      ; the instruction cache on, as the BIOS leaves it
    (mips-reset *cpu* code)
;; the run stops at the first event past the limit, a little later than the mask: the measure errs late
    (setq *insn-limit* (+ *insns* 3 (* 5 (floor #x71778 4)) 2) *ps1-stop* 0)
    (ps1-run)
    (setq *insn-limit* 0 *ps1-stop* 0)
    (let ((int2 ev-never))
      (dotimes (i *cd-npend*)
        (when (= (aref *cd-pend-type* i) 2) (setq int2 (aref *cd-pend-at* i))))
      (say-hex "Pause, then a 71778h-byte BSS clear and the I_MASK write on the CPU: there, and before Pause's INT2 (1 1)"
               (list (if (>= (mips-pc *cpu*) (+ code 40)) 1 0) (if (< *now* int2) 1 0)))))
  ;; ---- the R3000A's cost of an instruction (bus.lisp FETCH-CYCLES): a loop of 63 (its count's decrement, 60 NOPs,
  ;; the branch and its slot) run once from an empty instruction cache (each of its 16 lines' 4 words refilled at a
  ;; cycle a word on top), once from the cache (1 an instruction), once through KSEG1 (7: RAM's 1 and 6 waitstates)
  (let ((code #x80020000))
    (mips-bus-write32 code #x2484FFFF)                       ; addiu a0, a0, -1
    (dotimes (i 60) (mips-bus-write32 (+ code 4 (* 4 i)) 0)) ; nop
    (mips-bus-write32 (+ code 244) #x1480FFC2)               ; bnez a0, back to the decrement
    (mips-bus-write32 (+ code 248) 0)
    (flet ((pass (at)
             (setf (aref (mips-gpr *cpu*) 4) 1)
             (mips-reset *cpu* at)
             (let ((t0 *now*))
               (loop repeat 63 do (ps1-cpu-step *cpu*))
               (- *now* t0))))
      (r3k-icache-flush *itag*)
      (let* ((cold (pass code)) (warm (pass code)) (uncached (pass (+ code #x20000000))))
        (say-hex "63 instructions from an empty cache, from the cache, through KSEG1 (7F 3F 1B9)"
                 (list cold warm uncached)))))
  ;; ---- a load's wait beyond its instruction's cycle (bus.lisp LOAD-CYCLES), from the cache: a loop of 63 (the
  ;; decrement, 30 loads of a word each with an add of its register, the branch and its slot) at the scratchpad (63:
  ;; none), RAM (243: 6 a load), the BIOS ROM through KSEG1 with the BIOS's Delay/Size 0013243Fh and COM_DELAY
  ;; 00031125h (903: 28) and I_STAT (123: 2); and 4 stores and 56 NOPs to RAM (63: a store waits for nothing). The
  ;; two loops sit on lines 00h and 40h of the cache, apart
  (let ((code #x80024000) (stores #x80024400))
    (mips-bus-write32 #x1F801010 #x0013243F)
    (mips-bus-write32 #x1F801020 #x00031125)
    (mips-bus-write32 code #x2484FFFF)                        ; addiu a0, a0, -1
    (dotimes (i 30)
      (mips-bus-write32 (+ code 4 (* 8 i)) #x8CA80000)        ; lw t0, 0(a1)
      (mips-bus-write32 (+ code 8 (* 8 i)) #x01284821))       ; addu t1, t1, t0
    (mips-bus-write32 (+ code 244) #x1480FFC2)                ; bnez a0, back to the decrement
    (mips-bus-write32 (+ code 248) 0)
    (mips-bus-write32 stores #x2484FFFF)
    (dotimes (i 4) (mips-bus-write32 (+ stores 4 (* 4 i)) (logior #xACA40000 (* 4 i))))   ; sw a0, 4i(a1)
    (dotimes (i 56) (mips-bus-write32 (+ stores 20 (* 4 i)) 0))
    (mips-bus-write32 (+ stores 244) #x1480FFC2)
    (mips-bus-write32 (+ stores 248) 0)
    (flet ((pass (at where)
             (setf (aref (mips-gpr *cpu*) 4) 1 (aref (mips-gpr *cpu*) 5) where)
             (mips-reset *cpu* at)
             (let ((t0 *now*))
               (loop repeat 63 do (ps1-cpu-step *cpu*))
               (- *now* t0))))
      (pass code #x1F800000)
      (pass stores #x80026000)
      (say-hex "63 instructions with 30 loads from the scratchpad, RAM, the BIOS ROM, I_STAT (3F F3 387 7B)"
               (list (pass code #x1F800000) (pass code #x80026000) (pass code #xBFC00000) (pass code #x1F801070)))
      (say-hex "63 instructions with 4 stores to RAM (3F)" (list (pass stores #x80026000)))
      ;; the first loop (63 NOPs and its count) fetched from the BIOS ROM through KSEG1: each instruction the ROM's
      ;; access time, 29, its own cycle in it as in a load (1827)
      (dotimes (i 63) (ram-write32 (+ #x1FC7F000 (* 4 i)) (mips-bus-read32 (+ #x80020000 (* 4 i)))))
      (say-hex "63 instructions fetched from the BIOS ROM through KSEG1 (723)" (list (pass #xBFC7F000 0)))))
  ;; ---- the multiplier's and the GTE's waits (isa timing3k.lisp, sched.lisp PS1-CPU-STEP), from the cache: a loop of
  ;; 63, the decrement, 30 of an operation each followed by a read of its result, the branch and its slot: MULTU with
  ;; rs 123h, 12345h, 12345678h then MFLO (243: a 6-cycle wait, 333: 9, 453: 13), DIVU (1143: 36), RTPS then MFC2
  ;; (513: 15), NCCT (1233: 39); and MULTU, 6 NOPs, MFLO and MULTU, 2 NOPs, MFLO (8 each: no wait, a wait of 4)
  (let ((code #x80028000) (short #x80029000))
    (setf (aref (mips-cop0 *cpu*) 12) #x40000000)            ; COP2 usable, interrupts off
    (flet ((loop-of (op read)
             (mips-bus-write32 code #x2484FFFF)              ; addiu a0, a0, -1
             (dotimes (i 30)
               (mips-bus-write32 (+ code 4 (* 8 i)) op)
               (mips-bus-write32 (+ code 8 (* 8 i)) read))
             (mips-bus-write32 (+ code 244) #x1480FFC2)      ; bnez a0, back to the decrement
             (mips-bus-write32 (+ code 248) 0))
           (run (at n rs rt)
             (setf (aref (mips-gpr *cpu*) 4) 1 (aref (mips-gpr *cpu*) 5) rs (aref (mips-gpr *cpu*) 6) rt)
             (mips-reset *cpu* at)
             (let ((t0 *now*))
               (loop repeat n do (ps1-cpu-step *cpu*))
               (- *now* t0))))
      (let ((got nil))
        (dolist (c (list (list #x00A60019 #x00004012 #x123) (list #x00A60019 #x00004012 #x12345)
                         (list #x00A60019 #x00004012 #x12345678) (list #x00A6001B #x00004012 #x12345678)
                         (list #x4A180001 #x48083800 0) (list #x4B18043F #x48083800 0)))
          (loop-of (first c) (second c))
          (run code 63 (third c) #x12345678)                ; the loop's lines in the cache
          (push (run code 63 (third c) #x12345678) got))
        (say-hex "30 MULTU (rs 123h, 12345h, 12345678h), DIVU, RTPS, NCCT, each read at once (F3 14D 1C5 477 201 4D1)"
                 (reverse got)))
      (mips-bus-write32 short #x00A60019)                     ; multu a1, a2
      (dotimes (i 6) (mips-bus-write32 (+ short 4 (* 4 i)) 0))
      (mips-bus-write32 (+ short 28) #x00004012)              ; mflo t0
      (mips-bus-write32 (+ short 32) #x00A60019)
      (dotimes (i 2) (mips-bus-write32 (+ short 36 (* 4 i)) 0))
      (mips-bus-write32 (+ short 44) #x00004012)
      (run short 12 #x123 1)
      (say-hex "MULTU, 6 NOPs, MFLO; MULTU, 2 NOPs, MFLO (8 8)"
               (list (run short 8 #x123 1) (- (run short 12 #x123 1) (run short 8 #x123 1))))))
  ;; ---- a DMA burst lets the CPU run from its cache (dma.lisp DMA-KICK, bus.lisp DMA-WAIT): a store that starts an
  ;; OTC burst of 2000h words (8192 cycles), 65 passes of the 63-instruction loop from the cache (4095), then a load
  ;; of I_STAT, which waits for the burst's end, and a NOP: 8196 cycles, where a CPU stopped for the burst takes 12292
  (let ((code #x8002A000))
    (mips-bus-write32 #x1F8010F0 (logior (mips-bus-read32 #x1F8010F0) #x08000000))   ; DPCR: channel 6
    (mips-bus-write32 code #xAD0910E8)                        ; sw t1, 10E8h(t0): D6_CHCR, the burst
    (mips-bus-write32 (+ code 4) #x2484FFFF)                  ; addiu a0, a0, -1
    (dotimes (i 60) (mips-bus-write32 (+ code 8 (* 4 i)) 0))
    (mips-bus-write32 (+ code 248) #x1480FFC2)                ; bnez a0, back to the decrement
    (mips-bus-write32 (+ code 252) 0)
    (mips-bus-write32 (+ code 256) #x8D0B1070)                ; lw t3, 1070h(t0): I_STAT
    (mips-bus-write32 (+ code 260) 0)
    (flet ((burst ()
             (mips-bus-write32 #x1F8010E0 #x0011FFFC)          ; D6_MADR
             (mips-bus-write32 #x1F8010E4 #x2000)              ; D6_BCR
             (setf (aref (mips-gpr *cpu*) 4) 65 (aref (mips-gpr *cpu*) 8) #x1F800000
                   (aref (mips-gpr *cpu*) 9) #x11000002)
             (mips-reset *cpu* code)
             (let ((t0 *now*))
               (loop repeat 4098 do (ps1-cpu-step *cpu*))
               (- *now* t0))))
      (burst)
      (say-hex "an OTC burst of 2000h words, 4095 instructions from the cache, a load of a port (2004)"
               (list (burst)))))
  ;; ---- --cd-read-speed: a double-speed data read's sector period over 2, 4 or 8 (its index 1 to 3); the console's
  ;; with XA-ADPCM (Setmode bit 6), CD-DA (bit 0), at single speed, after a real-time sector and in a play; at max (4)
  ;; the next sector 2000 cycles after the program read the last one's 800h bytes
  (say-hex "--cd-read-speed 1, 2, 4, 8: a double-speed data read's sector period"
           (loop for s from 0 to 3 collect (progn (setq *cd-read-speed* s *cd-mode* #x80 *cd-last-rt* 0) (cd-read-period 2))))
  (say-hex "at 8: XA-ADPCM, CD-DA, single speed, after a real-time sector, a play: the console's period"
           (list (progn (setq *cd-read-speed* 3 *cd-mode* #xC0) (cd-read-period 2))
                 (progn (setq *cd-mode* #x81) (cd-read-period 2))
                 (progn (setq *cd-mode* 0) (cd-read-period 2))
                 (progn (setq *cd-mode* #x80 *cd-last-rt* 1) (cd-read-period 2))
                 (progn (setq *cd-last-rt* 0) (cd-read-period 3))))
  (setq *cd-read-speed* 4 *cd-mode* #x80 *cd-last-rt* 0 *cd-state* 0 *cd-npend* 0 *cd-if* 0 *cd-int-free-at* 0)
  (flet ((command (c &rest params)
           (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F) (bus-store8 #x1F801800 0)
           (dolist (p params) (bus-store8 #x1F801802 p))
           (bus-store8 #x1F801801 c)
           (advance 60000)))
    (command 2 #x00 #x20 #x00)                    ; Setloc 00:20:00
    (command 6)                                   ; ReadN
    (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F) (bus-store8 #x1F801800 0)   ; its INT3
    (loop repeat 2000 until (= (logand *cd-if* 7) 1) do (advance 1000))
    (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F) (bus-store8 #x1F801800 0)
    (bus-store8 #x1F801803 #x80)                  ; BFRD
    (let ((before (- *cd-next-sector* *now*)))
      (dotimes (i #x800) (mips-bus-read8 #x1F801802))
      (say-hex "max: the next sector more than 2000 cycles on before the data is read (1), and after it"
               (list (if (> before 2000) 1 0) (- *cd-next-sector* *now*))))
    ;; at 8, a Pause sent right after a sector, its next one due 28224 cycles on and the Pause executing 50401 on:
    ;; that sector waits for the command, which stops the read, so none comes
    (setq *cd-read-speed* 3)
    (loop repeat 2000 until (= (logand *cd-if* 7) 1) do (advance 1000))
    (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F) (bus-store8 #x1F801800 0)
    (let ((n *cd-ready-n*))
      (bus-store8 #x1F801801 #x09)                ; Pause
      (loop repeat 60 do (advance 1000))          ; by steps, so a sector due first runs first
      (say-hex "at 8, a Pause sent after a sector: sectors that came before it executed, the drive's state then (0 0)"
               (list (- *cd-ready-n* n) *cd-state*))))
  (setq *cd-read-speed* 0)
  (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F) (bus-store8 #x1F801800 0)
  (setq *disc-open* 0 *cd-state* 0 *cd-mode* 0 *cd-motor* 1 *cd-next-sector* ev-never *cd-npend* 0 *cd-if* 0)
  (sched-at ev-cdrom ev-never)
  ;; ---- DMA4 into the SPU takes the access time of the SPU's Delay/Size register ([PSXSPX] "Memory Control"): 15
  ;; cycles a word with the BIOS's 200931E1h and COM_DELAY 00031125h, so 100h words in blocks of 10h end 3840 cycles
  ;; on; an 8-bit bus with the write delay's field at 3 (00000003h), a first access of 7 and three of 6: 25 a word
  (mips-bus-write32 #x1F8010F0 (logior (mips-bus-read32 #x1F8010F0) #x80000))   ; DPCR: DMA4 on
  (dolist (c (list (list #x200931E1 3840) (list #x00000003 6400)))
    (destructuring-bind (delay end) c
      (mips-bus-write32 #x1F801014 delay) (mips-bus-write32 #x1F801020 #x00031125)
      (mips-bus-write32 #x1F8010C0 #x10000)       ; MADR
      (mips-bus-write32 #x1F8010C4 #x00100010)    ; BCR: 10h blocks of 10h words
      (mips-bus-write32 #x1F8010C8 #x01000201)    ; CHCR: into the device, SyncMode 1, start
      (advance (- end 1))
      (let ((busy (bit-at (mips-bus-read32 #x1F8010C8) 24)))
        (advance 1)
        (say-hex (format nil "DMA4 into the SPU, 100h words, Delay/Size ~8,'0X: busy 1 cycle before ~X, then done"
                         delay end)
                 (list busy (bit-at (mips-bus-read32 #x1F8010C8) 24))))))
  ;; ---- DMA0 into the MDEC follows its data-in request ([PSXSPX] "MDEC Status Register", DREQ0): a count of 0
  ;; blocks (10000h) moves the command's parameters and stops there, busy, until the next command
  (mips-bus-write32 #x1F801824 #x80000000)
  (mips-bus-write32 #x1F801824 #x60000000)
  ;; a channel started again before its last transfer's end event: libpress's DecDCTReset sends the quant table,
  ;; then at once the scale table, each a block
  (dotimes (i 32) (ram-write32 (+ #x21000 (* 4 i)) #x02020202) (ram-write32 (+ #x21080 (* 4 i)) #x5A825A82))
  (mips-bus-write32 #x1F8010F0 (logior (mips-bus-read32 #x1F8010F0) 8))
  (dolist (tbl '((#x40000001 #x80021000) (#x60000000 #x80021080)))
    (mips-bus-write32 #x1F801820 (first tbl))
    (mips-bus-write32 #x1F801080 (second tbl))
    (mips-bus-write32 #x1F801084 #x00010020)
    (mips-bus-write32 #x1F801088 #x01000201))
  (say-hex "both tables taken: the MDEC waits for no word, a quant entry, a scale entry"
           (list *mdec-need* (aref *mdec-iq* 5) (logand (aref *mdec-scale* 7) #xFFFF)))
  ;; each word a block: DC 0, then the end code FE00h; six a macroblock, 3Ch words ten of them
  (dotimes (i #x100) (ram-write32 (+ #x20000 (* 4 i)) #xFE000000))
  (mips-bus-write32 #x1F801820 #x3000003C)      ; decode, 24 bits, 3Ch parameter words
  (mips-bus-write32 #x1F801080 #x80020000)
  (mips-bus-write32 #x1F801084 #x00000020)      ; 20h words a block, a count of 0
  (mips-bus-write32 #x1F801088 #x01000201)
  (advance 100)
  (say-hex "MDEC: output words (10 macroblocks); DMA0 still busy, its MADR (2 blocks on)"
           (list *mdec-out-n* (bit-at (mips-bus-read32 #x1F801088) 24) (mips-bus-read32 #x1F801080)))
  (loop while (/= *mdec-out-n* 0) do (mips-bus-read32 #x1F801820))
  (mips-bus-write32 #x1F801820 #x3000003C)      ; the next command: the transfer goes on
  (advance 100)
  (say-hex "the next command: output words, MADR (2 more blocks)" (list *mdec-out-n* (mips-bus-read32 #x1F801080)))
  ;; status bit 29 stays set while the decode's output is not read out ([PSXSPX] "Command Busy ... processing")
  (let ((busy-full (bit-at (mips-bus-read32 #x1F801824) 29)))
    (dotimes (i #x3C0) (mips-bus-read32 #x1F801820))
    (let ((busy-half (bit-at (mips-bus-read32 #x1F801824) 29)))
      (loop while (/= *mdec-out-n* 0) do (mips-bus-read32 #x1F801820))
      (say-hex "MDEC busy (status bit 29): output all there, half read, all read"
               (list busy-full busy-half (bit-at (mips-bus-read32 #x1F801824) 29)))))
  ;; with the output read out and no command, nothing moves: a DPCR write (it tries every channel, as each
  ;; DecDCTout of libpress does) leaves the word after the parameters, here a decode of FFFFh words, in RAM
  (loop while (/= *mdec-out-n* 0) do (mips-bus-read32 #x1F801820))
  (ram-write32 #x20200 #x3000FFFF)
  (mips-bus-write32 #x1F8010F0 (mips-bus-read32 #x1F8010F0))
  (advance 100)
  (say-hex "read out, then DPCR written: MADR, words waiting, output words, DREQ0 (status bit 28)"
           (list (mips-bus-read32 #x1F801080) *mdec-need* *mdec-out-n* (bit-at (mips-bus-read32 #x1F801824) 28)))
  (mips-bus-write32 #x1F801088 0)
  ;; DMA1 takes the decoder's time: 512 cycles for each block of 8 x 8, whatever a pixel's size
  (mips-bus-write32 #x1F8010F0 (logior (mips-bus-read32 #x1F8010F0) #x80))
  (say-hex "DMA1's cycles for a block at 4 and at 8 bits, for a macroblock at 24 and at 15"
           (loop for (command blocks words) in '((#x20000001 1 8) (#x28000001 1 16) (#x30000006 6 192) (#x38000006 6 128))
                 collect (progn
                           (mips-bus-write32 #x1F801820 command)
                           (dotimes (i blocks) (mips-bus-write32 #x1F801820 #xFE000000))
                           (mips-bus-write32 #x1F801090 #x80030000)
                           (mips-bus-write32 #x1F801094 (logior #x10000 words))
                           (mips-bus-write32 #x1F801098 #x01000200)
                           (let ((c (- (aref *dma-done-at* 1) *now*))) (advance c) c))))
  ;; a decode past the out FIFO's end says what it dropped: 192 words of one macroblock, 72 of them taken
  (setq *mdec-out-n* (- 131072 72) *mdec-out-pos* 0)
  (mips-bus-write32 #x1F801820 #x30000006)
  (dotimes (i 6) (mips-bus-write32 #x1F801820 #xFE000000))
  (say-hex "a full out FIFO: its words" *mdec-out-n*)
  (setq *mdec-out-n* 0 *mdec-out-pos* 0)
  ;; ---- the next interrupt waits 2000 cycles after an acknowledge: MotorOn's INT2, due while its INT3 is
  ;; unacknowledged, comes then, so a handler that clears I_STAT after HINTSTS sees it as a new edge
  (setq *disc-open* 1 *cd-state* 0 *cd-npend* 0 *cd-if* 0 *cd-int-free-at* 0)
  (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F)
  (bus-store8 #x1F801800 0) (bus-store8 #x1F801801 7)     ; MotorOn
  (advance 200000)                                         ; its INT3
  (advance 100000)                                         ; and its INT2 due behind it
  (let ((first (logand *cd-if* 7)))
    (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 7)
    (let ((at-once (logand *cd-if* 7)))
      (advance 1999)
      (let ((before (logand *cd-if* 7)))
        (advance 1)
        (say-hex "MotorOn: its INT, then after the acknowledge at once, 1999 cycles on, 2000 on"
                 (list first at-once before (logand *cd-if* 7))))))
  (bus-store8 #x1F801800 1) (bus-store8 #x1F801803 #x1F)
  (setq *disc-open* 0 *cd-state* 0 *cd-next-sector* ev-never *cd-npend* 0 *cd-if* 0)
  (sched-at ev-cdrom ev-never)
  ;; ---- SIO0: the pad's sequence 01h 42h 00h 00h 00h -> FFh 41h 5Ah switches
  (bus-store16 #x1F80104A #x40)            ; reset
  (bus-store16 #x1F80104E #x88)
  (bus-store16 #x1F80104A #x1003)          ; TX enable, DTR (port 1), DSR IRQ
  (let ((answers 0))
    (dolist (b '(1 #x42 0 0 0))
      (bus-store8 #x1F801040 b)
      (advance 2000)
      (setq answers (logior (ash answers 8) (mips-bus-read8 #x1F801040))))
    (say-hex "pad answers (nothing pressed: switches FFFFh)" answers))
  ;; the analog pad's config mode ([PSXSPX] "Controllers - Configuration Commands"): 43h 01h enters it, 45h
  ;; gives the type and the LED, 44h 01h turns analog on, 43h 00h leaves it; then 42h answers 73h and the sticks
  (flet ((transfer (bytes)
           (bus-store16 #x1F80104A 0) (bus-store16 #x1F80104A #x1003)
           (let ((got '()))
             (dolist (b bytes)
               (bus-store8 #x1F801040 b)
               (advance 2000)
               (push (mips-bus-read8 #x1F801040) got))
             (reverse got))))
    (say-hex "43h 01h (enter config), as 42h" (transfer '(1 #x43 0 1 0)))
    (say-hex "45h in config mode: F3h 5Ah type 01h, 02h, LED 0, 02h 01h 00h" (transfer '(1 #x45 0 0 0 0 0 0 0)))
    (say-hex "46h 01h: 01h 01h 01h 14h" (transfer '(1 #x46 0 1 0 0 0 0 0)))
    (say-hex "44h 01h 03h (analog, locked)" (transfer '(1 #x44 0 1 3 0 0 0 0)))
    (say-hex "43h 00h (leave config)" (transfer '(1 #x43 0 0 0 0 0 0 0)))
    (say-hex "42h in analog mode: 73h 5Ah switches, sticks" (transfer '(1 #x42 0 0 0 0 0 0 0))))
  (say-hex "SIO IRQ7 raised by the acknowledgements, SR.9" (list (bit-at *i-stat* 7) (bit-at (mips-bus-read16 #x1F801044) 9)))
;; ---- a memory card in slot 1 (blank): read frame 0 ("MC"), write frame 5, read it back
  (card-insert 0)
  (flet ((xfer (bytes)
           (let ((out nil))
             (bus-store16 #x1F80104A 0)            ; deselected: a new sequence
             (bus-store16 #x1F80104A #x1003)
             (dolist (b bytes)
               (bus-store8 #x1F801040 b)
               (advance 2000)
               (push (mips-bus-read8 #x1F801040) out))
             (bus-store16 #x1F80104A 0)
             (nreverse out))))
    (let ((r (xfer (append '(#x81 #x52 0 0 0 0 0 0 0 0) (make-list 130 :initial-element 0)))))
      (say-hex "card read frame 0: FLAG ID1 ID2, ack, the data's first bytes, end byte"
               (list (nth 1 r) (nth 2 r) (nth 3 r) (nth 6 r) (nth 7 r) (nth 10 r) (nth 11 r) (nth 139 r))))
    (let* ((data (loop for i below 128 collect (logand (* i 7) #xFF)))
           (chk (reduce #'logxor data :initial-value (logxor 0 5)))
           (r (xfer (append (list #x81 #x57 0 0 0 5) data (list chk 0 0 0)))))
      (say-hex "card write frame 5: ack, end byte (47h good)" (list (nth 135 r) (nth 136 r) (nth 137 r))))
    (let ((r (xfer (append '(#x81 #x52 0 0 0 5 0 0 0 0) (make-list 130 :initial-element 0)))))
      (say-hex "read back frame 5: FLAG (no longer new), data 1 2, checksum" (list (nth 1 r) (nth 11 r) (nth 12 r) (nth 138 r)))))
  ;; ---- the SPU: an ADPCM block written by the FIFO, keyed on
  (bus-store16 #x1F801DAC 4)
  (bus-store16 #x1F801DAA #xC000)          ; on, unmuted, transfers stopped
  (bus-store16 #x1F801DA6 #x200)           ; byte 1000h
  ;; a block: shift 0 filter 0, loop end + repeat (flags 3), samples 7 -8 alternating
  (bus-store16 #x1F801DA8 #x0300)
  (dotimes (k 7) (bus-store16 #x1F801DA8 #x8787))
  (say-hex "SPU RAM at 1000h" (list (aref *spu-ram* #x1000) (aref *spu-ram* #x1001) (aref *spu-ram* #x1002)))
  (bus-store16 #x1F801C06 #x200)           ; voice 0 start 1000h
  (bus-store16 #x1F801C04 #x1000)          ; 44100 Hz
  (bus-store16 #x1F801C08 #x0000)          ; attack linear, fastest
  (bus-store16 #x1F801C0A #x0000)
  (bus-store16 #x1F801C00 #x3FFF)
  (bus-store16 #x1F801C02 #x3FFF)
  (bus-store16 #x1F801D88 1)               ; key on
  (advance (* 768 40))
  (say-hex "voice 0's ENVX after 40 samples, ENDX" (list (mips-bus-read16 #x1F801C0C) (mips-bus-read16 #x1F801D9C)))
  (say-hex "decoded samples 0 1 (7 << 12, -8 << 12)" (list (logand (aref (spuv-buf *spu-voices*) 3) #xFFFF) (logand (aref (spuv-buf *spu-voices*) 4) #xFFFF)))
  ;; ---- reverb: voice 0 into a work area at 40000h, written with ATTR.7
  (bus-store16 #x1F801DA2 #x8000)          ; ESA 40000h
  (dolist (rv '((#x1DD4 #x100) (#x1DD6 #x200) (#x1DE4 #x300) (#x1DE6 #x400) (#x1DD8 #x80) (#x1DDA #x180)
                (#x1DC4 #x4000) (#x1DC6 #x4000) (#x1DFC #x7FFF) (#x1DFE #x7FFF) (#x1D84 #x7FFF) (#x1D86 #x7FFF)))
    (bus-store16 (+ #x1F800000 (first rv)) (second rv)))
  (bus-store16 #x1F801D98 1)               ; EON voice 0
  (bus-store16 #x1F801DAA #xC080)          ; reverb master enable
  (bus-store16 #x1F801D88 1)
  (advance (* 768 3000))
  (let ((n 0))
    (loop for a from #x40000 below #x80000 do (unless (= (aref *spu-ram* a) 0) (setq n (+ n 1))))
    (say-hex "reverb: work area bytes written (non-zero), output non-zero" (list (if (> n 100) 1 0)
                                                                                 (if (/= *rv-outl* 0) 1 0))))
  ;; ---- the GPU's drawing time ([BEETLEPSX] DrawTimeAvail, two units a CPU cycle) holds GPUSTAT.26 low: a 640x480
  ;; GP0(02h) fill 46 + 480 * (640/8 + 9) = 42766 units, 21383 cycles; a 16x16 rectangle 16 + 16 * 16 = 272, 136
  ;; cycles; a quad outside the drawing area only its setup, 82 + 46 flat, 82 + 450 + 46 + 450 Gouraud and textured;
  ;; GP1(01h) ends the time
  (let ((gs (lambda () (bit-at (mips-bus-read32 #x1F801814) 26)))
        (gp0 (lambda (&rest ws) (dolist (w ws) (mips-bus-write32 #x1F801810 w)))))
    (funcall gp0 #xE3000000 #xE407FFFF)           ; the drawing area: all of VRAM
    (say-hex "GPUSTAT.26 before drawing" (funcall gs))
    (let ((t0 *now*))
      (funcall gp0 #x02000000 0 #x01E00280)
      (say-hex "a 640x480 fill: GPUSTAT.26, cycles to its end" (list (funcall gs) (- *gpu-busy-until* t0))))
    (advance 21382)
    (say-hex "1 cycle before the end" (funcall gs))
    (advance 1)
    (say-hex "at the end" (funcall gs))
    (let ((t0 *now*))
      (funcall gp0 #x78FFFFFF #x00100010)
      (say-hex "a 16x16 rectangle: cycles" (- *gpu-busy-until* t0)))
    (advance 200)
    (let ((t0 *now*))
      (funcall gp0 #x28FFFFFF #xFF9C0000 #xFF9C0010 #xFFA00000 #xFFA00010)    ; y -100 and -96: no row drawn
      (say-hex "a flat quad above the area: cycles" (- *gpu-busy-until* t0)))
    (advance 100)
    (let ((t0 *now*))
      (funcall gp0 #x3CFFFFFF #xFF9C0000 0 #x00FF0000 #xFF9C0010 #x00000000 #x00FFFFFF #xFFA00000 0
               #x00FFFFFF #xFFA00010 0)
      (say-hex "a Gouraud textured quad above the area: cycles" (- *gpu-busy-until* t0))
      (mips-bus-write32 #x1F801814 #x01000000)
      (say-hex "GP1(01h): GPUSTAT.26 at once" (funcall gs))))
  ;; ---- a loop polling I_STAT for the vblank with its interrupt enabled, the handler acknowledging it: with a
  ;; rise's latency (IRQ-RAISE) the read sees the bit and the interrupt follows it, so the loop sees every rise
  (ps1-reset)
  ;; at 80h: lui k0,1F80h; addiu k1,zero,-2; sw k1,1070h(k0); addiu s1,s1,1; mfc0 k0,EPC; nop; jr k0; rfe
  (loop for w in '(#x3C1A1F80 #x241BFFFE #xAF5B1070 #x26310001 #x401A7000 #x00000000 #x03400008 #x42000010)
        for i from 0 do (ram-write32 (+ #x80 (* 4 i)) w))
  ;; at 10000h: lui t0,1F80h; lw t1,1070h(t0); nop; andi t1,t1,1; beq t1,zero,-4; nop; addiu s0,s0,1; b -7; nop
  (loop for w in '(#x3C081F80 #x8D091070 #x00000000 #x31290001 #x1120FFFC #x00000000 #x26100001 #x1000FFF9 #x00000000)
        for i from 0 do (ram-write32 (+ #x10000 (* 4 i)) w))
  (mips-reset *cpu* #x80010000)
  (setf (aref (mips-cop0 *cpu*) 12) #x401)      ; IEc, IM2
  (mips-bus-write32 #x1F801074 1)               ; I_MASK: the vblank
  (setq *frame-limit* 10)
  (ps1-run)
  (say-hex "10 frames polled: vblanks, rises the loop saw, interrupts the handler took"
           (list *vblanks* (aref (mips-gpr *cpu*) 16) (aref (mips-gpr *cpu*) 17)))
  (setq *frame-limit* 0 *ps1-stop* 0)
  nil)

(dev-main)
