;;;; dsp.lisp - the DSP's interface: the mailboxes, the control register, ARAM and its DMA, the audio DMA's registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [DOLPHIN] Source/Core/Core/HW/DSP.cpp and .h and
;;;; HW/DSPHLE/DSPHLE.cpp, UCodes/INIT.cpp. The registers at 0C005000h, 16
;;;; bits each:
;;;;
;;;;   00, 02 the CPU's mailbox to the DSP (bit 15 of 00: not read yet)
;;;;   04, 06 the DSP's mailbox to the CPU (bit 15 of 04: mail there); a
;;;;          read of 06 takes the mail
;;;;   0A     DSPCR: RES (0), PIINT (1), HALT (2), AIDINT (3) and its mask
;;;;          (4), ARINT (5) and its mask (6), DSPINT (7) and its mask (8),
;;;;          the ARAM DMA busy (9), DSPInitCode (10), DSPInit (11); an
;;;;          interrupt bit written 1 is cleared
;;;;   12, 16, 1A  ARAM's size, mode and refresh, kept as written; the mode's
;;;;          bit 0 reads 1, the ARAM ready (libogc's aram.c waits for it before
;;;;          its first DMA; no ARAM controller's start is described)
;;;;   20/22, 24/26, 28/2A  an ARAM DMA's main memory address, ARAM address
;;;;          and count (its bit 31 the direction, 1 from ARAM); the write
;;;;          of 2A starts it
;;;;   30/32, 36, 3A  the audio DMA's start, control and length (bit 15 its
;;;;          enable), blocks left
;;;;
;;;; There is no DSP: its instructions (src/isa/gcdsp) are not run yet, so
;;;; what the DSP's ROM and the IPL's init microcode do is described here
;;;; at the level of the mailboxes, as [DOLPHIN]'s DSP HLE does: a reset
;;;; (RES) is done at once; DSPInit going from 1 to 0 starts the init
;;;; microcode, which sets DSPInitCode for 130 time base ticks and, once
;;;; HALT is clear, sends the mail #x80544348 (INITUCode::Initialize). A
;;;; mail the CPU sends is taken at once (its bit 15 cleared) and counted:
;;;; no microcode reads it, said once. ARAM (16 MiB) is kept apart from
;;;; the CPU's memory map; its addresses wrap at 16 MiB *(unverified)*. An
;;;; ARAM DMA copies at once and ends (ARINT) a core cycle per byte later
;;;; (its time is not described, a gap). The audio DMA is not described
;;;; (no audio out): enabling it is said once, and nothing is read.

(in-package :sys.gc)

(defconstant +aram-base+ #x02000000)    ; ARAM in guest memory, behind MEM1, apart from the CPU's map
(defconstant +aram-size+ #x01000000)

(declaim (type (simple-array u32 (16)) *dsp-mail-fifo*)
         (type (simple-array u16 (16)) *dsp-ac-coef*)
         (type gcdsp *dsp*)
         (type u32 *dsp-cpu-mail* *dsp-mail-latched* *dsp-pending-mail* *dsp-mails-sent* *dsp-said*
               *dsp-acsa* *dsp-acea* *dsp-acca*)
         (type u16 *dspcr* *ar-info* *ar-mode* *ar-refresh* *aid-control* *aid-left*
               *dsp-out-hi* *dsp-dscr* *dsp-dspa* *dsp-dsmah* *dsp-dsmal* *dsp-dsbl*
               *dsp-acfmt* *dsp-acpds* *dsp-acyn1* *dsp-acyn2*)
         (type u32 *ar-mm* *ar-ar* *ar-cnt* *aid-start*
               *dsp-iram-mm* *dsp-iram-len* *dsp-iram-dst*
               *dsp-dram-mm* *dsp-dram-len* *dsp-dram-dst*
               *dsp-zelda-mm* *dsp-zelda-ar*)
         (type u8 *dsp-mail-head* *dsp-mail-count* *dsp-init-mail* *dsp-mail-state* *dsp-ucode-kind*
               *dsp-init-slot* *dsp-zelda-left* *dsp-lle-active*)
         (type u64 *dsp-initcode-until*))
(defparameter *dsp* (make-gcdsp))
(defparameter *dsp-lle-active* 0)       ; 1: run isa.gcdsp guest instructions via dsp-lle-step
(defparameter *dsp-out-hi* 0)           ; DMBH latch before DMBL write pushes 32-bit mail
(defparameter *dsp-dscr* 0)             ; IFX #xFFC9: DMA control (bit 0: 1=DSP->RAM, bit 1: 1=IRAM)
(defparameter *dsp-dspa* 0)             ; IFX #xFFCD: DSP memory word address
(defparameter *dsp-dsmah* 0)            ; IFX #xFFCE: main memory physical address high 16 bits
(defparameter *dsp-dsmal* 0)            ; IFX #xFFCF: main memory physical address low 16 bits
(defparameter *dsp-dsbl* 0)             ; IFX #xFFCB: DMA byte length (write starts transfer)
(defparameter *dsp-ac-coef* (make-array 16 :element-type 'u16 :initial-element 0)) ; IFX #xFFA0..#xFFAF
(defparameter *dsp-acfmt* 0)            ; IFX #xFFD1: ARAM accelerator sample format
(defparameter *dsp-acsa* 0)             ; IFX #xFFD4/D5: ARAM accelerator start nibble address
(defparameter *dsp-acea* 0)             ; IFX #xFFD6/D7: ARAM accelerator end nibble address
(defparameter *dsp-acca* 0)             ; IFX #xFFD8/D9: ARAM accelerator current nibble address
(defparameter *dsp-acpds* 0)            ; IFX #xFFDA: ADPCM predictor/scale byte
(defparameter *dsp-acyn1* 0)            ; IFX #xFFDB: ADPCM previous sample (n-1)
(defparameter *dsp-acyn2* 0)            ; IFX #xFFDC: ADPCM previous sample (n-2)
(defparameter *dsp-mail-fifo* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *dsp-mail-head* 0)
(defparameter *dsp-mail-count* 0)
(defparameter *dsp-cpu-mail* 0)        ; the CPU's mailbox
(defparameter *dsp-mail-latched* 0)     ; last DSP->CPU mail word (low 16 bits read at #x06)
(defparameter *dsp-pending-mail* 0)     ; deferred DSP->CPU mail word delivered on ev-dsp-mail
(defparameter *dsp-init-mail* 0)       ; 1: the init microcode's mail waits for HALT clear
(defparameter *dsp-mail-state* 0)      ; 1: INIT PC; 2: AX cmdlist; 3: INIT param; 4: Zelda ARAM-DMA; 5: Zelda 1-param
(defparameter *dsp-ucode-kind* 0)      ; 0: unknown/INIT, 1: AX, 2: Zelda/JAudio, 3: CARD, 4: GBA
(defparameter *dsp-init-slot* 0)       ; 1..6: IRAM mm/len/dst, DRAM mm/len/dst
(defparameter *dsp-zelda-left* 0)      ; remaining parameter words in Zelda ARAM-DMA sequence
(defparameter *dsp-iram-mm* 0)
(defparameter *dsp-iram-len* 0)
(defparameter *dsp-iram-dst* 0)
(defparameter *dsp-dram-mm* 0)
(defparameter *dsp-dram-len* 0)
(defparameter *dsp-dram-dst* 0)
(defparameter *dsp-zelda-mm* 0)
(defparameter *dsp-zelda-ar* 0)
(defparameter *dsp-mails-sent* 0)
(defparameter *dsp-said* 0)
(defparameter *dspcr* 0)
(defparameter *dsp-initcode-until* 0)  ; the time base tick DSPInitCode clears at
(defparameter *ar-info* 0)
(defparameter *ar-mode* 0)
(defparameter *ar-refresh* 0)
(defparameter *ar-mm* 0)
(defparameter *ar-ar* 0)
(defparameter *ar-cnt* 0)
(defparameter *aid-start* 0)
(defparameter *aid-control* 0)
(defparameter *aid-left* 0)

(defun dsp-reset ()
  "the interface after power on: the DSP halted, DSPInit set ([DOLPHIN] DSPHLE::Initialize)"
  (dotimes (i 16) (setf (aref *dsp-mail-fifo* i) 0))
  (dotimes (i 16) (setf (aref *dsp-ac-coef* i) 0))
  (setq *dsp-cpu-mail* 0 *dsp-mail-head* 0 *dsp-mail-count* 0 *dsp-mail-latched* 0
        *dsp-pending-mail* 0
        *dsp-init-mail* 0 *dsp-mail-state* 0 *dsp-ucode-kind* 0 *dsp-init-slot* 0 *dsp-zelda-left* 0
        *dsp-iram-mm* 0 *dsp-iram-len* 0 *dsp-iram-dst* 0
        *dsp-dram-mm* 0 *dsp-dram-len* 0 *dsp-dram-dst* 0
        *dsp-zelda-mm* 0 *dsp-zelda-ar* 0
        *dsp-mails-sent* 0 *dsp-said* 0
        *dsp-lle-active* 0 *dsp-out-hi* 0
        *dsp-dscr* 0 *dsp-dspa* 0 *dsp-dsmah* 0 *dsp-dsmal* 0 *dsp-dsbl* 0
        *dsp-acfmt* 0 *dsp-acsa* 0 *dsp-acea* 0 *dsp-acca* 0
        *dsp-acpds* 0 *dsp-acyn1* 0 *dsp-acyn2* 0
        *dspcr* (logior #x4 #x800) *dsp-initcode-until* 0 *ar-info* 0 *ar-mode* 0 *ar-refresh* 0
        *ar-mm* 0 *ar-ar* 0 *ar-cnt* 0 *aid-start* 0 *aid-control* 0 *aid-left* 0)
  (gcdsp-reset *dsp*)
  (sched-cancel ev-aid)
  (sched-cancel ev-dsp-mail)
  nil)

(defun aid-rate ()
  "the DSP audio DMA sample rate in Hz: AICR bit 6 (AIDFR) 1 = 32 kHz, 0 = 48 kHz"
  (if (logbitp 6 *aicr*) 32000 48000))

(defun aid-block-cycles ()
  "core cycles for one 32-byte audio DMA block (8 stereo 16-bit samples; UNVERIFIED against live games)"
  (max 1 (floor (* 8 +cpu-hz+) (aid-rate))))

(defun aid-schedule ()
  "schedule the next audio DMA block completion tick (UNVERIFIED against live games)"
  (if (and (logbitp 15 *aid-control*) (> *aid-left* 0))
      (sched-in ev-aid (aid-block-cycles))
      (sched-cancel ev-aid))
  nil)

(defun dsp-update-interrupts ()
  (let ((c *dspcr*))
    (declare (type u16 c))
    (pi-set +int-dsp+ (if (or (and (logbitp 3 c) (logbitp 4 c)) (and (logbitp 5 c) (logbitp 6 c))
                              (and (logbitp 7 c) (logbitp 8 c)))
                          1 0)))
  nil)

(defun dsp-mail-push (v)
  "push 32-bit mail V into the 16-entry DSP->CPU mailbox FIFO"
  (declare (type u32 v))
  (when (< *dsp-mail-count* 16)
    (let ((tail (logand (+ *dsp-mail-head* *dsp-mail-count*) 15)))
      (setf (aref *dsp-mail-fifo* tail) v)
      (setq *dsp-mail-count* (+ *dsp-mail-count* 1))))
  nil)

(defun dsp-send-mail (v)
  "deliver 32-bit mail V from DSP to CPU FIFO and raise DSPINT (bit 7)"
  (declare (type u32 v))
  (dsp-mail-push v)
  (setq *dspcr* (logior *dspcr* #x80))
  (dsp-update-interrupts)
  nil)

(defun dsp-mail-event ()
  "deliver deferred DSP->CPU mail or re-raise DSPINT for remaining queued mail"
  (cond
    ((/= *dsp-pending-mail* 0)
     (let ((m *dsp-pending-mail*))
       (declare (type u32 m))
       (setq *dsp-pending-mail* 0)
       (dsp-send-mail m)))
    ((> *dsp-mail-count* 0)
     (setq *dspcr* (logior *dspcr* #x80))
     (dsp-update-interrupts)))
  nil)

(defun dsp-deliver-init-mail ()
  "the init microcode's mail, once the DSP runs (HALT clear)"
  (when (and (= *dsp-init-mail* 1) (not (logbitp 2 *dspcr*)))
    (setq *dsp-init-mail* 0)
    (dsp-mail-push #x80544348))
  nil)

(defun dsp-control-read ()
  (when (and (logbitp 10 *dspcr*) (>= (ppu-timebase) *dsp-initcode-until*))
    (setq *dspcr* (logandc2 *dspcr* #x400)))
  *dspcr*)

(defun dsp-control-write (v)
  (declare (type u16 v))
  (let ((old *dspcr*) (n 0))
    (declare (type u16 old n))
    ;; PIINT (bit 1) auto-clears once handled; HALT, DSPInitCode, DSPInit and the masks as
    ;; written; RES done at once; the interrupts written 1 cleared; the DMA's busy bit the machine's
    (setq n (logior (logand v (logior #x4 #x10 #x40 #x100 #x400 #x800))
                    (logandc2 (logand old (logior #x8 #x20 #x80)) (logand v (logior #x8 #x20 #x80)))
                    (logand old #x200)))
    (when (logbitp 0 v)
      (dotimes (i 16) (setf (aref *dsp-ac-coef* i) 0))
      (setq *aid-control* 0 *aid-left* 0 *dsp-mail-state* 0 *dsp-ucode-kind* 0
            *dsp-init-slot* 0 *dsp-zelda-left* 0
            *dsp-iram-mm* 0 *dsp-iram-len* 0 *dsp-iram-dst* 0
            *dsp-dram-mm* 0 *dsp-dram-len* 0 *dsp-dram-dst* 0
            *dsp-zelda-mm* 0 *dsp-zelda-ar* 0
            *dsp-mail-head* 0 *dsp-mail-count* 0 *dsp-mail-latched* 0 *dsp-pending-mail* 0
            *dsp-out-hi* 0 *dsp-dscr* 0 *dsp-dspa* 0 *dsp-dsmah* 0 *dsp-dsmal* 0 *dsp-dsbl* 0
            *dsp-acfmt* 0 *dsp-acsa* 0 *dsp-acea* 0 *dsp-acca* 0
            *dsp-acpds* 0 *dsp-acyn1* 0 *dsp-acyn2* 0)
      (gcdsp-reset *dsp*)
      (sched-cancel ev-aid)
      (sched-cancel ev-dsp-mail))
    (when (or (logbitp 0 v) (and (logbitp 11 old) (not (logbitp 11 v))))
      (setq n (logior n #x400) *dsp-initcode-until* (+ (ppu-timebase) 130))
      (when (= *dsp-lle-active* 0)
        (setq *dsp-init-mail* 1)))
    (setq *dspcr* n)
    (when (and (logbitp 1 v) (/= *dsp-lle-active* 0))
      (gcdsp-request *dsp* 7))
    (when (= *dsp-lle-active* 0)
      (dsp-deliver-init-mail))
    (dsp-update-interrupts))
  nil)

(defun dsp-ifx-dma (len)
  "execute a DSP IFX DMA transfer of LEN bytes between guest RAM and IRAM/DRAM"
  (declare (type u16 len))
  (let* ((n (ash len -1))
         (mm (logior (ash (the u32 *dsp-dsmah*) 16) (the u32 *dsp-dsmal*)))
         (dspa (logand *dsp-dspa* #x0FFF))
         (to-ram (logbitp 0 *dsp-dscr*))
         (mem (if (logbitp 1 *dsp-dscr*) (gcdsp-iram *dsp*) (gcdsp-dram *dsp*))))
    (declare (type u32 mm) (type u16 n dspa)
             (type (simple-array (unsigned-byte 16) (4096)) mem))
    (dotimes (i n)
      (let ((wi (logand (+ dspa i) #x0FFF))
            (ma (+ mm (ash i 1))))
        (declare (type u16 wi) (type u32 ma))
        (if to-ram
            (let ((w (aref mem wi)))
              (declare (type u16 w))
              (gc-write8 ma (logand (ash w -8) #xFF))
              (gc-write8 (+ ma 1) (logand w #xFF)))
            (let ((hi (gc-read8 ma))
                  (lo (gc-read8 (+ ma 1))))
              (declare (type u16 hi lo))
              (setf (aref mem wi) (logior (ash hi 8) lo)))))))
  nil)

(defun dsp-aram-read8 (byte-addr)
  "read one byte from ARAM, wrapping at +aram-size+"
  (declare (type u32 byte-addr))
  (mem-read 8 (+ +aram-base+ (logand byte-addr (- +aram-size+ 1)))))

(defun dsp-aram-write8 (byte-addr v)
  "write one byte to ARAM, wrapping at +aram-size+"
  (declare (type u32 byte-addr) (type u8 v))
  (mem-write 8 (+ +aram-base+ (logand byte-addr (- +aram-size+ 1))) v)
  nil)

(defun dsp-ac-advance (nibbles)
  "advance the 28-bit ARAM accelerator nibble address; wrap to ACSA and raise level-4 exception if past ACEA"
  (declare (type u32 nibbles))
  (setq *dsp-acca* (logand (+ *dsp-acca* nibbles) #x0FFFFFFF))
  (when (> *dsp-acca* *dsp-acea*)
    (setq *dsp-acca* *dsp-acsa*)
    (gcdsp-request *dsp* 4))
  nil)

(defun dsp-ac-read-dat2 ()
  "raw 16-bit big-endian read from ARAM at ACCA (IFX #xFFCA ACDAT2)"
  (let* ((ba (ash *dsp-acca* -1))
         (hi (dsp-aram-read8 ba))
         (lo (dsp-aram-read8 (+ ba 1))))
    (declare (type u32 ba) (type u16 hi lo))
    (dsp-ac-advance 4)
    (logior (ash hi 8) lo)))

(defun dsp-ac-read-dat ()
  "decode and return the next 16-bit sample from ARAM via ACFMT (IFX #xFFDD ACDAT)"
  (case *dsp-acfmt*
    (#x0000
     (when (= (logand *dsp-acca* #xF) 0)
       (setq *dsp-acpds* (dsp-aram-read8 (ash *dsp-acca* -1)))
       (dsp-ac-advance 2))
     (let* ((b (dsp-aram-read8 (ash *dsp-acca* -1)))
            (nib (if (logbitp 0 *dsp-acca*) (logand b #xF) (ash b -4)))
            (nib-s (sext 4 nib)))
       (declare (type u8 b nib) (type s64 nib-s))
       (dsp-ac-advance 1)
       (let* ((pds (logand *dsp-acpds* #xFF))
              (scale (logand pds #xF))
              (pred (ldb (byte 3 4) pds))
              (c0 (sext 16 (aref *dsp-ac-coef* (* pred 2))))
              (c1 (sext 16 (aref *dsp-ac-coef* (+ (* pred 2) 1))))
              (yn1 (sext 16 *dsp-acyn1*))
              (yn2 (sext 16 *dsp-acyn2*))
              (raw (+ (ash nib-s scale)
                      (ash (+ (* c0 yn1) (* c1 yn2) 1024) -11)))
              (clamped (if (< raw -32768) -32768 (if (> raw 32767) 32767 raw)))
              (out (wrap 16 clamped)))
         (declare (type u16 pds scale pred out)
                  (type s64 c0 c1 yn1 yn2 raw clamped))
         (setq *dsp-acyn2* *dsp-acyn1*
               *dsp-acyn1* out)
         out)))
    ((#x0005 #x0019)
     (let ((b (dsp-aram-read8 (ash *dsp-acca* -1))))
       (declare (type u8 b))
       (dsp-ac-advance 2)
       (wrap 16 (ash (sext 8 b) 8))))
    ((#x0006 #x000A)
     (let* ((ba (ash *dsp-acca* -1))
            (hi (dsp-aram-read8 ba))
            (lo (dsp-aram-read8 (+ ba 1))))
       (declare (type u32 ba) (type u16 hi lo))
       (dsp-ac-advance 4)
       (logior (ash hi 8) lo)))
    (t (dsp-ac-read-dat2))))

(defun dsp-ac-write-dat (v)
  "write a big-endian 16-bit word to ARAM at ACCA and advance by 4 nibbles (ACDAT / ACDAT2)"
  (declare (type u16 v))
  (let ((ba (ash *dsp-acca* -1)))
    (declare (type u32 ba))
    (dsp-aram-write8 ba (logand (ash v -8) #xFF))
    (dsp-aram-write8 (+ ba 1) (logand v #xFF))
    (dsp-ac-advance 4))
  nil)

(defun dsp-load-irom (buf bytes)
  "copy up to 4096 big-endian 16-bit words from flat guest address BUF into DSP IROM, zero-filling the rest"
  (declare (type u32 buf bytes))
  (let ((n (min (ash bytes -1) 4096))
        (irom (gcdsp-irom *dsp*)))
    (declare (type u32 n)
             (type (simple-array (unsigned-byte 16) (4096)) irom))
    (dotimes (i 4096)
      (if (< i n)
          (let* ((a (+ buf (ash i 1)))
                 (hi (mem-read 8 a))
                 (lo (mem-read 8 (+ a 1))))
            (declare (type u32 a) (type u16 hi lo))
            (setf (aref irom i) (logior (ash hi 8) lo)))
          (setf (aref irom i) 0))))
  nil)

(defun dsp-load-coef (buf bytes)
  "copy up to 2048 big-endian 16-bit words from flat guest address BUF into DSP COEF, zero-filling the rest"
  (declare (type u32 buf bytes))
  (let ((n (min (ash bytes -1) 2048))
        (coef (gcdsp-coef *dsp*)))
    (declare (type u32 n)
             (type (simple-array (unsigned-byte 16) (2048)) coef))
    (dotimes (i 2048)
      (if (< i n)
          (let* ((a (+ buf (ash i 1)))
                 (hi (mem-read 8 a))
                 (lo (mem-read 8 (+ a 1))))
            (declare (type u32 a) (type u16 hi lo))
            (setf (aref coef i) (logior (ash hi 8) lo)))
          (setf (aref coef i) 0))))
  nil)

(defun gcdsp-ifx-read (cpu a)
  "DSP hardware register read at #xFxxx (accelerator, mailboxes, and DMA registers)"
  (declare (type gcdsp cpu) (type (unsigned-byte 16) a) (ignore cpu))
  (if (and (>= a #xFFA0) (<= a #xFFAF))
      (aref *dsp-ac-coef* (- a #xFFA0))
      (case a
        (#xFFCA (dsp-ac-read-dat2))
        (#xFFC9 *dsp-dscr*)
        (#xFFCB *dsp-dsbl*)
        (#xFFCD *dsp-dspa*)
        (#xFFCE *dsp-dsmah*)
        (#xFFCF *dsp-dsmal*)
        (#xFFD1 *dsp-acfmt*)
        (#xFFD4 (logand (ash *dsp-acsa* -16) #xFFFF))
        (#xFFD5 (logand *dsp-acsa* #xFFFF))
        (#xFFD6 (logand (ash *dsp-acea* -16) #xFFFF))
        (#xFFD7 (logand *dsp-acea* #xFFFF))
        (#xFFD8 (logand (ash *dsp-acca* -16) #xFFFF))
        (#xFFD9 (logand *dsp-acca* #xFFFF))
        (#xFFDA *dsp-acpds*)
        (#xFFDB *dsp-acyn1*)
        (#xFFDC *dsp-acyn2*)
        (#xFFDD (dsp-ac-read-dat))
        (#xFFFC (if (> *dsp-mail-count* 0) #x8000 0))
        (#xFFFD 0)
        (#xFFFE (logand (ash *dsp-cpu-mail* -16) #xFFFF))
        (#xFFFF
         (let ((lo (logand *dsp-cpu-mail* #xFFFF)))
           (setq *dsp-cpu-mail* (logand *dsp-cpu-mail* #x7FFFFFFF))
           lo))
        (t 0))))

(defun gcdsp-ifx-write (cpu a v)
  "DSP hardware register write at #xFxxx (accelerator, mailboxes, DIRQ, and DMA registers)"
  (declare (type gcdsp cpu) (type (unsigned-byte 16) a v) (ignore cpu))
  (if (and (>= a #xFFA0) (<= a #xFFAF))
      (setf (aref *dsp-ac-coef* (- a #xFFA0)) v)
      (case a
        (#xFFCA (dsp-ac-write-dat v))
        (#xFFC9 (setq *dsp-dscr* v))
        (#xFFCB (setq *dsp-dsbl* v) (dsp-ifx-dma v))
        (#xFFCD (setq *dsp-dspa* v))
        (#xFFCE (setq *dsp-dsmah* v))
        (#xFFCF (setq *dsp-dsmal* v))
        (#xFFD1 (setq *dsp-acfmt* v))
        (#xFFD4 (setq *dsp-acsa* (logand (logior (ash (the u32 v) 16) (logand *dsp-acsa* #xFFFF)) #x0FFFFFFF)))
        (#xFFD5 (setq *dsp-acsa* (logand (logior (logandc2 *dsp-acsa* #xFFFF) (the u32 v)) #x0FFFFFFF)))
        (#xFFD6 (setq *dsp-acea* (logand (logior (ash (the u32 v) 16) (logand *dsp-acea* #xFFFF)) #x0FFFFFFF)))
        (#xFFD7 (setq *dsp-acea* (logand (logior (logandc2 *dsp-acea* #xFFFF) (the u32 v)) #x0FFFFFFF)))
        (#xFFD8 (setq *dsp-acca* (logand (logior (ash (the u32 v) 16) (logand *dsp-acca* #xFFFF)) #x0FFFFFFF)))
        (#xFFD9 (setq *dsp-acca* (logand (logior (logandc2 *dsp-acca* #xFFFF) (the u32 v)) #x0FFFFFFF)))
        (#xFFDA (setq *dsp-acpds* v))
        (#xFFDB (setq *dsp-acyn1* v))
        (#xFFDC (setq *dsp-acyn2* v))
        (#xFFDD (dsp-ac-write-dat v))
        (#xFFFB
         (when (logbitp 0 v)
           (setq *dspcr* (logior *dspcr* #x80))
           (dsp-update-interrupts)))
        (#xFFFC (setq *dsp-out-hi* v))
        (#xFFFD (dsp-mail-push (logior (ash (the u32 *dsp-out-hi*) 16) (the u32 v))))))
  nil)

(defun dsp-lle-step (budget)
  "run the DSP guest for up to BUDGET instructions when LLE is active and HALT is clear"
  (declare (type u32 budget))
  (if (and (/= *dsp-lle-active* 0) (= (logand *dspcr* #x04) 0))
      (gcdsp-run *dsp* budget)
      0))

(defun aram-dma ()
  "the DMA the count's write starts: at once, its end (ARINT) a cycle per byte later"
  (let* ((n (logand *ar-cnt* #x03FFFFE0)) (to-mm (logbitp 31 *ar-cnt*))
         (mm (logand *ar-mm* #x03FFFFE0)) (ar (logand *ar-ar* #x03FFFFE0)))
    (declare (type u32 n mm ar))
    (dotimes (i n)
      (let ((a (+ +aram-base+ (logand (+ ar i) (- +aram-size+ 1)))))
        (declare (type u32 a))
        (if to-mm
            (gc-write8 (+ mm i) (mem-read 8 a))
            (mem-write 8 a (gc-read8 (+ mm i))))))
    (setq *ar-cnt* (logand *ar-cnt* #x80000000) *dspcr* (logior *dspcr* #x200))
    (sched-in ev-aram (max 1 n)))
  nil)

(defun aram-dma-event ()
  (setq *dspcr* (logior (logandc2 *dspcr* #x200) #x20))
  (dsp-update-interrupts)
  nil)

(defun aid-dma-event ()
  "one 32-byte audio DMA block finished; raise AIDINT when *aid-left* hits 0 and re-arm while enabled
   (UNVERIFIED against live games)"
  (when (logbitp 15 *aid-control*)
    (when (> *aid-left* 0)
      (setq *aid-left* (- *aid-left* 1)))
    (when (= *aid-left* 0)
      (setq *dspcr* (logior *dspcr* #x8))
      (dsp-update-interrupts)
      (setq *aid-left* (logand *aid-control* #x7FFF)))
    (when (> *aid-left* 0)
      (sched-in ev-aid (aid-block-cycles))))
  nil)

(defun dsp-iram-crc32 (mm len)
  "Dolphin HashEctor over LEN bytes of guest RAM at physical address MM (capped at 8 KiB IRAM)"
  (declare (type u32 mm len))
  (let ((n (min len 8192))
        (addr (logand mm (if (= +gc-wii+ 1) #x1FFFFFFF #x03FFFFFF)))
        (crc 0))
    (declare (type u32 n addr crc))
    (dotimes (i n)
      (setq crc (logxor crc (the u32 (gc-read8 (+ addr i)))))
      (setq crc (logior (wrap 32 (ash crc 3)) (ash crc -29))))
    crc))

(defun dsp-iram-has-word16 (target)
  "return 1 if aligned 16-bit big-endian word TARGET appears in IRAM at *dsp-iram-mm* (clamped to MEM1)"
  (declare (type u16 target))
  (let* ((addr (logand *dsp-iram-mm* (if (= +gc-wii+ 1) #x1FFFFFFF #x03FFFFFF)))
         (avail (if (< addr #x01800000) (- #x01800000 addr) 0))
         (n (ash (min (min *dsp-iram-len* 8192) avail) -1))
         (found 0))
    (declare (type u32 addr avail n) (type u8 found))
    (dotimes (i n)
      (let* ((p (+ addr (ash i 1)))
             (hi (gc-read8 p))
             (lo (gc-read8 (+ p 1))))
        (declare (type u32 p) (type u16 hi lo))
        (when (= (logior (ash hi 8) lo) target)
          (setq found 1))))
    found))

(defun dsp-zelda-init-mail ()
  "choose JAudio boot-ready mail by scanning IRAM for #xF355 vs #x8888 protocol"
  (if (and (/= (dsp-iram-has-word16 #xF355) 0)
           (= (dsp-iram-has-word16 #x8888) 0))
      #xF3551111
      #x88881111))

(defun dsp-identify-ucode ()
  "classify the DSP ucode being booted from INIT loader parameters (CRC32 + size/signature fallback)"
  (if (= *dsp-iram-len* 0)
      0
      (let ((crc (dsp-iram-crc32 *dsp-iram-mm* *dsp-iram-len*)))
        (declare (type u32 crc))
        (cond
          ((or (= crc #x97A779C2) (= crc #xBACC219A)) 3) ; CARD
          ((or (= crc #x24B22038) (= crc #x3AD3B7AC) (= crc #x4BE6A5CB)
               (= crc #xE2136399) (= crc #x347112BA)) 4) ; GBA
          ((or (= crc #x6BA3B3EA) (= crc #x267FD05A) (= crc #x42F64AC4)
               (= crc #x56D36052) (= crc #x2FCDF1EC) (= crc #x6CA33A6D)
               (= crc #x6C3F6F94) (= crc #xD643001F) (= crc #x202D9F97)
               (= crc #x2D540B52) (= crc #x86840740)) 2)  ; Zelda / JAudio
          ((or (= crc #x07F88145) (= crc #x4E8A8B21) (= crc #x1D4136F3)) 1) ; AX / AXWii
          ((and (= *dsp-dram-len* 0) (<= *dsp-iram-len* #x0140)) 3)
          ((and (= *dsp-dram-len* 0) (<= *dsp-iram-len* #x0300)) 4)
          ((and (= *dsp-dram-len* 0) (>= *dsp-iram-len* #x1000)
                (or (/= (dsp-iram-has-word16 #x8888) 0)
                    (/= (dsp-iram-has-word16 #xF355) 0))) 2)
          (t 0)))))

(defun dsp-read16 (off)
  (declare (type u32 off))
  (case off
    (#x00 (ash *dsp-cpu-mail* -16))
    (#x02 (logand *dsp-cpu-mail* #xFFFF))
    (#x04 (if (> *dsp-mail-count* 0)
              (logior #x8000 (logand (ash (aref *dsp-mail-fifo* *dsp-mail-head*) -16) #x7FFF))
              (logand (ash *dsp-mail-latched* -16) #x7FFF)))
    (#x06 (if (> *dsp-mail-count* 0)
              (let ((w (aref *dsp-mail-fifo* *dsp-mail-head*)))
                (declare (type u32 w))
                (setq *dsp-mail-latched* w
                      *dsp-mail-head* (logand (+ *dsp-mail-head* 1) 15)
                      *dsp-mail-count* (- *dsp-mail-count* 1))
                (when (and (= *dsp-lle-active* 0) (= *dsp-mail-count* 0))
                  (setq *dspcr* (logandc2 *dspcr* #x80))
                  (dsp-update-interrupts))
                (when (or (> *dsp-mail-count* 0) (/= *dsp-pending-mail* 0))
                  (sched-in ev-dsp-mail 4000))
                (logand w #xFFFF))
              (logand *dsp-mail-latched* #xFFFF)))
    (#x0A (dsp-control-read))
    (#x12 *ar-info*) (#x16 (logior *ar-mode* 1)) (#x1A *ar-refresh*)
    (#x20 (ash *ar-mm* -16)) (#x22 (logand *ar-mm* #xFFFF))
    (#x24 (ash *ar-ar* -16)) (#x26 (logand *ar-ar* #xFFFF))
    (#x28 (ash *ar-cnt* -16)) (#x2A (logand *ar-cnt* #xFFFF))
    (#x30 (ash *aid-start* -16)) (#x32 (logand *aid-start* #xFFFF))
    (#x36 *aid-control*) (#x3A *aid-left*)
    (t (io-unknown +dev-dsp+ off 16 0 0) 0)))

(defun dsp-write16 (off v)
  (declare (type u32 off) (type u16 v))
  (case off
    (#x00 (setq *dsp-cpu-mail* (logior (ash v 16) (logand *dsp-cpu-mail* #xFFFF))))
    (#x02
     ;; the mail sent: latch full 32-bit word; in LLE mode keep bit 31 set until DSP reads CMBL
     (let ((m (logior (logandc2 *dsp-cpu-mail* #xFFFF) v)))
       (declare (type u32 m))
       (setq *dsp-mails-sent* (+ *dsp-mails-sent* 1))
       (if (/= *dsp-lle-active* 0)
           (setq *dsp-cpu-mail* (logior m #x80000000))
           (progn
             (setq *dsp-cpu-mail* (logand m #x7FFFFFFF))
             (when (= (logand *dsp-said* 1) 0)
               (setq *dsp-said* (logior *dsp-said* 1))
               (say 1 "dsp: the mail " (hex *dsp-cpu-mail* 8)
                    " goes to no microcode (the DSP's are not run): taken at once, each counted"))
             (when (< *dsp-mails-sent* 32)
               (say 2 "dsp: cpu->dsp mail " (hex m 8)))
             (cond
               ((= *dsp-mail-state* 1)
                (let ((crc (if (= *dsp-iram-len* 0) 0 (dsp-iram-crc32 *dsp-iram-mm* *dsp-iram-len*))))
                  (declare (type u32 crc))
                  (setq *dsp-mail-state* 0
                        *dsp-zelda-left* 0
                        *dsp-ucode-kind* (dsp-identify-ucode))
                  (say 2 "dsp: boot ucode kind=" (udec *dsp-ucode-kind*)
                       " crc=" (hex crc 8)
                       " iram=" (hex *dsp-iram-len* 4)
                       " dram=" (hex *dsp-dram-len* 4))
                  (dsp-send-mail #xDCD10000)
                  (when (= *dsp-ucode-kind* 2)
                    (setq *dsp-pending-mail* (dsp-zelda-init-mail)))
                  (setq *dsp-iram-mm* 0 *dsp-iram-len* 0 *dsp-iram-dst* 0
                        *dsp-dram-mm* 0 *dsp-dram-len* 0 *dsp-dram-dst* 0)))
               ((= *dsp-mail-state* 2)
                (setq *dsp-mail-state* 0)
                (dsp-send-mail #xDCD10002))
               ((= *dsp-mail-state* 3)
                (case *dsp-init-slot*
                  (1 (setq *dsp-iram-mm* m))
                  (2 (setq *dsp-iram-len* m))
                  (3 (setq *dsp-iram-dst* m))
                  (4 (setq *dsp-dram-mm* m))
                  (5 (setq *dsp-dram-len* m))
                  (6 (setq *dsp-dram-dst* m)))
                (setq *dsp-mail-state* 0 *dsp-init-slot* 0))
               ((= *dsp-mail-state* 4)
                (cond
                  ((= *dsp-zelda-left* 3)
                   (setq *dsp-zelda-mm* m *dsp-zelda-left* 2))
                  ((= *dsp-zelda-left* 2)
                   (setq *dsp-zelda-ar* m *dsp-zelda-left* 1))
                  (t
                   (let* ((n (logand m #x03FFFFE0))
                          (to-mm (logbitp 31 m))
                          (mm (logand *dsp-zelda-mm* (if (= +gc-wii+ 1) #x1FFFFFE0 #x03FFFFE0)))
                          (ar (logand *dsp-zelda-ar* #x03FFFFE0)))
                     (declare (type u32 n mm ar))
                     (dotimes (i n)
                       (let ((a (+ +aram-base+ (logand (+ ar i) (- +aram-size+ 1)))))
                         (declare (type u32 a))
                         (if to-mm
                             (gc-write8 (+ mm i) (mem-read 8 a))
                             (mem-write 8 a (gc-read8 (+ mm i)))))))
                   (setq *dsp-mail-state* 0 *dsp-zelda-left* 0)
                   (dsp-send-mail #xDCD10001))))
               ((= *dsp-mail-state* 5)
                (setq *dsp-mail-state* 0)
                (dsp-send-mail #xDCD10001))
               ((= m #x80F3A001)
                (setq *dsp-mail-state* 3 *dsp-init-slot* 1))
               ((= m #x80F3A002)
                (setq *dsp-mail-state* 3 *dsp-init-slot* 2))
               ((= m #x80F3C002)
                (setq *dsp-mail-state* 3 *dsp-init-slot* 3))
               ((= m #x80F3C001)
                (setq *dsp-mail-state* 3 *dsp-init-slot* 4))
               ((= m #x80F3B002)
                (setq *dsp-mail-state* 3 *dsp-init-slot* 5))
               ((= m #x80F3B001)
                (setq *dsp-mail-state* 3 *dsp-init-slot* 6))
               ((= m #x80F3D001)
                (setq *dsp-mail-state* 1))
               ((= m #xCDD10001)
                ;; MAIL_RESUME: acknowledge silently; replying #xDCD10002 causes an infinite DSPINT storm
                nil)
               ((= m #xCDD10002)
                (setq *dsp-ucode-kind* 0 *dsp-zelda-left* 0)
                (dsp-send-mail #xDCD10003))
               ((= m #xCDD10003)
                (dsp-send-mail #xDCD10004))
               ((= (logand m #xFFFF0000) #xBABE0000)
                (setq *dsp-mail-state* 2 *dsp-ucode-kind* 1))
               ((= (logand m #xFFFF0000) #xF3550000)
                (setq *dsp-ucode-kind* 2)
                (dsp-send-mail (if (= (logand m #xFFFF) 0) #xF3551111 m)))
               ((= (logand m #xFFFF0000) #x88880000)
                (setq *dsp-ucode-kind* 2)
                (dsp-send-mail (if (= (logand m #xFFFF) 0) #x88881111 m)))
               ((and (= *dsp-ucode-kind* 3) (= m #xFF000000))
                (dsp-send-mail #x00000001))
               ((and (= *dsp-ucode-kind* 4) (= m #x00000000))
                (setq *dsp-ucode-kind* 0)
                (dsp-send-mail #xDCD10003))
               ((= *dsp-ucode-kind* 2)
                (cond
                  ((or (= (logand m #xFFFF0000) #x8BF60000)
                       (= (logand m #xFFFF0000) #x00010000))
                   (setq *dsp-mail-state* 4 *dsp-zelda-left* 3))
                  ((= (logand m #xFFFF0000) #x80000000)
                   (setq *dsp-mail-state* 5))
                  (t
                   (dsp-send-mail #xDCD10001)))))))))
    (#x0A (dsp-control-write v))
    (#x12 (setq *ar-info* (logand v #x7F)))
    (#x16 (setq *ar-mode* v))
    (#x1A (setq *ar-refresh* (logand v #x7FF)))
    (#x20 (setq *ar-mm* (logior (ash (logand v #x3FF) 16) (logand *ar-mm* #xFFFF))))
    (#x22 (setq *ar-mm* (logior (logandc2 *ar-mm* #xFFFF) (logand v #xFFE0))))
    (#x24 (setq *ar-ar* (logior (ash (logand v #x3FF) 16) (logand *ar-ar* #xFFFF))))
    (#x26 (setq *ar-ar* (logior (logandc2 *ar-ar* #xFFFF) (logand v #xFFE0))))
    (#x28 (setq *ar-cnt* (logior (ash (logand v #x83FF) 16) (logand *ar-cnt* #xFFFF))))
    (#x2A (setq *ar-cnt* (logior (logandc2 *ar-cnt* #xFFFF) (logand v #xFFE0))) (aram-dma))
    (#x30 (setq *aid-start* (logior (ash (logand v (if (= +gc-wii+ 1) #x1FFF #x3FF)) 16) (logand *aid-start* #xFFFF))))
    (#x32 (setq *aid-start* (logior (logandc2 *aid-start* #xFFFF) (logand v #xFFE0))))
    (#x36
     (let ((was-en (logbitp 15 *aid-control*))
           (en (logbitp 15 v))
           (len (logand v #x7FFF)))
       (declare (type u16 len))
       (setq *aid-control* v)
       (if en
           (progn
             (when (or (not was-en) (= *aid-left* 0))
               (setq *aid-left* len))
             (when (and (> *aid-left* 0) (or (not was-en) (= (aref *ev-at* ev-aid) ev-never)))
               (aid-schedule))
             (when (= (logand *dsp-said* 2) 0)
               (setq *dsp-said* (logior *dsp-said* 2))
               (say 1 "dsp: the audio DMA (" (udec (* 32 len)) " bytes from " (hex *aid-start* 8)
                    ") is not described: no audio goes out and no block is read")))
           (sched-cancel ev-aid))))
    (t (io-unknown +dev-dsp+ off 16 1 v)))
  nil)
