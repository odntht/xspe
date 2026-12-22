;;;; dmac.lisp - the EE's DMA controller: channels, source and destination chains, tags, interrupts; the GIF's paths.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [EEUM] ch. 6 "DMA Controller", ps2tek "EE DMAC" [PS2TEK]. Ten
;;;; channels: 0 VIF0, 1 VIF1, 2 GIF, 3 fromIPU, 4 toIPU, 5 SIF0, 6 SIF1,
;;;; 7 SIF2, 8 fromSPR, 9 toSPR, each with CHCR (DIR 0, MOD 2-3: 0 normal,
;;;; 1 chain, 2 interleave; ASP 4-5, TTE 6, TIE 7, STR 8, TAG 16-31), MADR,
;;;; QWC, TADR, ASR0/1 and SADR (the scratchpad address of 8 and 9). A
;;;; write that sets STR starts the channel when D_CTRL.DMAE is set (it is
;;;; at boot, as the console's kernel leaves it: sys.lisp's KERN-BOOT) and
;;;; D_ENABLER.CPND (bit 16) clear; a channel started while they are not
;;;; waits for them.
;;;;
;;;; Transfers run to their end at once (the EE sees them done when it
;;;; next looks: TODO, bus timing), then STR clears and D_STAT's CIS bit of
;;;; the channel is set; the EE's INT1 (Cause.IP3) is CIS & CIM /= 0
;;;; (D_STAT bits 0-9 and 16-25; writing 1 to a CIS bit clears it, to a CIM
;;;; bit toggles it). Source chain tags (128 bits; QWC 0-15, PCE 26-27, ID
;;;; 28-30, IRQ 31, ADDR 32-62, SPR 63) [EEUM] "Source Chain Tag":
;;;;
;;;;   0 refe  ADDR, QWC; then end        4 refs  as ref (stall control)
;;;;   1 cnt   after the tag; next follows 5 call  after the tag; push, next at ADDR
;;;;   2 next  after the tag; next at ADDR 6 ret   after the tag; pop, or end
;;;;   3 ref   ADDR; next follows the tag  7 end   after the tag; then end
;;;;
;;;; With TTE a VIF channel sends the tag's upper 64 bits to the VIF
;;;; first (the GIF never takes tags). IRQ with TIE stops the chain. A VIF
;;;; channel stops where its VIF stalls (a code with the interrupt bit,
;;;; vu.lisp), STR still set, MADR and QWC at the data left, and goes on
;;;; at FBRST's STC. The GIF channel stops in the same way between two
;;;; packets of PATH3 (below). An address with bit 31 (SPR) is the
;;;; scratchpad. Stall control and the MFIFO (D_CTRL STS, STD, MFD) are not
;;;; modelled yet, MFD said when set. The toIPU channel alone does not run to
;;;; its end at once: the IPU's input FIFO takes its quadwords as it has room
;;;; (ipu.lisp).

(in-package :sys.ps2)

(defun dma-ch-base (ch)
  "the physical address of channel CH's registers"
  (declare (type (unsigned-byte 8) ch))
  (case ch (0 #x10008000) (1 #x10009000) (2 #x1000A000) (3 #x1000B000) (4 #x1000B400)
        (5 #x1000C000) (6 #x1000C400) (7 #x1000C800) (8 #x1000D000) (t #x1000D400)))

(defun dma-ch-of (p)
  "the channel whose registers include physical P, or 255"
  (declare (type (unsigned-byte 32) p))
  (let ((b (logand p #xFFFFFC00)))
    (case b (#x10008000 0) (#x10009000 1) (#x1000A000 2) (#x1000B000 3) (#x1000B400 4)
          (#x1000C000 5) (#x1000C400 6) (#x1000C800 7) (#x1000D000 8) (#x1000D400 9) (t 255))))

(defmacro dreg (ch off) `(io-reg (+ (dma-ch-base ,ch) ,off)))
(defmacro d-chcr (ch) `(dreg ,ch #x00))
(defmacro d-madr (ch) `(dreg ,ch #x10))
(defmacro d-qwc (ch) `(dreg ,ch #x20))
(defmacro d-tadr (ch) `(dreg ,ch #x30))
(defmacro d-sadr (ch) `(dreg ,ch #x80))
(defmacro d-ctrl () `(io-reg #x1000E000))
(defmacro d-stat () `(io-reg #x1000E010))

(declaim (type (unsigned-byte 64) *dma-qwords*) (type (unsigned-byte 32) *dma-busy*))
(defparameter *dma-qwords* 0)          ; quadwords moved, for the summary
(defparameter *dma-busy* 0)            ; channels running (bits): a write of STR then does not start again
(declaim (type (unsigned-byte 8) *gif-said*))
(defparameter *gif-said* 0)            ; what was said already (bits)
(defmacro gif-say-once (bit &rest items)
  `(when (= (logand *gif-said* ,bit) 0)
     (setq *gif-said* (logior *gif-said* ,bit))
     (say 1 ,@items)))
(declaim (type (unsigned-byte 32) *dma-chain-last*))
(defparameter *dma-chain-last* 0)      ; channels (bits) stopped (DMA-STOPPED-P) in the data of their chain's last tag

(defun dma-flat (addr)
  "the flat address of DMA address ADDR: the scratchpad (bit 31) or RAM"
  (declare (type (unsigned-byte 32) addr))
  (if (logbitp 31 addr)
      (+ +spr-flat+ (logand addr #x3FF0))
      (logand addr (- +ram-size+ 16))))

(defmacro qword-lo (a) `(bswap 64 (mem-read 64 ,a)))
(defmacro qword-hi (a) `(bswap 64 (mem-read 64 (+ ,a 8))))

(defun dma-sink (ch lo hi)
  "a quadword to channel CH's peripheral"
  (declare (type (unsigned-byte 8) ch) (type (unsigned-byte 64) lo hi))
  (case ch
    (0 (vif-fifo-qword 0 lo hi))
    (1 (vif-fifo-qword 1 lo hi))
    (2 (gif-path-qword 3 lo hi))
    (9 (let ((a (+ +spr-flat+ (logand (d-sadr 9) #x3FF0))))
         (mem-write 64 a (bswap 64 lo)) (mem-write 64 (+ a 8) (bswap 64 hi))
         (setf (d-sadr 9) (logand (+ (d-sadr 9) 16) #x3FF0))))
    (t nil))
  nil)

(defun dma-stopped-p (ch)
  "what channel CH feeds takes no quadword now: a stalled VIF (vu.lisp), or the GIF where PATH3 may start no packet"
  (declare (type (unsigned-byte 8) ch))
  (cond ((<= ch 1) (vif-stalled-p ch))
        ((= ch 2) (path3-held-p))
        (t nil)))

(defun dma-send (ch)
  "channel CH's QWC quadwords from MADR to its peripheral, MADR and QWC following them, until they are sent or
   what it feeds takes no more (DMA-STOPPED-P) -> 1 when sent"
  (declare (type (unsigned-byte 8) ch))
  (loop
    (let ((qwc (d-qwc ch)))
      (declare (type (unsigned-byte 32) qwc))
      (when (= qwc 0) (return 1))
      (when (dma-stopped-p ch) (return 0))
      (let* ((madr (d-madr ch)) (f (dma-flat madr)) (done 0))
        (declare (type (unsigned-byte 32) madr done) (type (unsigned-byte 64) f))
        ;; a trace says each quadword (GIF-PATH-QWORD)
        (when (and (= ch 2) (not (gif-tracing-p)))
          (let ((rem (if (logbitp 31 madr)
                         (ash (- #x4000 (logand madr #x3FF0)) -4)
                         (ash (- +ram-size+ (logand madr (- +ram-size+ 16))) -4))))
            (declare (type (unsigned-byte 32) rem))
            (when (> rem 0)
              (setq done (gif-image-bulk *gif3* *gsm* f (min qwc rem))))))
        (if (> done 0)
            (progn
              (setf (d-madr ch) (wrap 32 (+ madr (ash done 4)))
                    (d-qwc ch) (- qwc done))
              (path3-sent done)
              (setq *dma-qwords* (+ *dma-qwords* done)))
            (let ((lo (qword-lo f)) (hi (qword-hi f)))
              (dma-sink ch lo hi)
              (setf (d-madr ch) (wrap 32 (+ madr 16))
                    (d-qwc ch) (- qwc 1))
              (case ch
                (1 (unless (and (= lo 0) (= hi 0)) (path3-vif1-took)))        ; four NOPs are no work
                (2 (path3-sent 1)))
              (setq *dma-qwords* (+ *dma-qwords* 1))))))))

(defun dma-source-chain (ch)
  "run channel CH's source chain from TADR: each tag sets MADR and QWC to its data and TADR to the next tag (or
   leaves it at an end), then the data go -> 0 at the chain's end, 1 at an IRQ tag with TIE, 2 when what the
   channel feeds takes no more (the tag's data left in MADR and QWC; *DMA-CHAIN-LAST* says the chain ends after them)"
  (declare (type (unsigned-byte 8) ch))
  (let ((tte (logbitp 6 (d-chcr ch))) (tie (logbitp 7 (d-chcr ch))) (n 0))
    (declare (type (unsigned-byte 32) n))
    (loop
      (when (> n 1000000) (return 0))
      (setq n (+ n 1))
      (let* ((tadr (d-tadr ch)) (f (dma-flat tadr)) (lo (qword-lo f)) (hi (qword-hi f))
             (qwc (ldb (byte 16 0) lo)) (id (ldb (byte 3 28) lo)) (irq (logbitp 31 lo))
             (addr (ldb (byte 32 32) lo)) (after (wrap 32 (+ tadr 16))) (data after) (next tadr) (end nil))
        (declare (type (unsigned-byte 32) tadr qwc id addr after data next))
        (setf (d-chcr ch) (dpb (ldb (byte 16 16) lo) (byte 16 16) (d-chcr ch)))
        (case id
          (0 (setq data addr next after end t))                                   ; refe
          (1 (setq next (wrap 32 (+ after (* 16 qwc)))))                          ; cnt
          (2 (setq next addr))                                                    ; next
          ((3 4) (setq data addr next after))                                     ; ref, refs
          (5 (let ((asp (ldb (byte 2 4) (d-chcr ch))))                            ; call
               (if (>= asp 2)
                   (setq end t)
                   (progn
                     (setf (dreg ch (+ #x40 (* #x10 asp))) (wrap 32 (+ after (* 16 qwc)))
                           (d-chcr ch) (dpb (+ asp 1) (byte 2 4) (d-chcr ch)))
                     (setq next addr)))))
          (6 (let ((asp (ldb (byte 2 4) (d-chcr ch))))                            ; ret
               (if (= asp 0)
                   (setq end t)
                   (progn
                     (setf (d-chcr ch) (dpb (- asp 1) (byte 2 4) (d-chcr ch)))
                     (setq next (dreg ch (+ #x40 (* #x10 (- asp 1)))))))))
          (t (setq end t)))                                                       ; end
        (setf (d-madr ch) data (d-qwc ch) qwc (d-tadr ch) next)
        (when (and tte (<= ch 1))
          (vif-fifo-word ch (ldb (byte 32 0) hi))
          (vif-fifo-word ch (ldb (byte 32 32) hi)))
        (when (and tte (= ch 9))
          (dma-sink 9 lo hi))
        (let ((last (or end (and irq tie))))
          (when (or (= (dma-send ch) 0) (and (not last) (dma-stopped-p ch)))
            (setq *dma-chain-last* (if last (logior *dma-chain-last* (ash 1 ch))
                                       (logand *dma-chain-last* (lognot (ash 1 ch)))))
            (return 2)))
        (when (and irq tie) (return 1))
        (when end (return 0))))))

(defun dma-run (ch)
  "run channel CH to its end -> 1, or 0 when what it feeds takes no more (it goes on at the stall's cancel, or when
   PATH3 may)"
  (declare (type (unsigned-byte 8) ch))
  (let* ((chcr (d-chcr ch)) (mode (ldb (byte 2 2) chcr)) (from-memory (logbitp 0 chcr)) (done 1))
    (declare (type (unsigned-byte 32) done))
    (case ch
      ((0 1 2 9)
       (if (and (= ch 1) (not from-memory))
           ;; VIF1 to memory: the GS's local -> host transfer through the VIF1 FIFO
           (let ((a (d-madr 1)))
             (dotimes (i (d-qwc 1))
               (let ((f (dma-flat a)))
                 (mem-write 64 f (bswap 64 (gs-xfer-read *gsm*)))
                 (mem-write 64 (+ f 8) (bswap 64 (gs-xfer-read *gsm*))))
               (setq a (wrap 32 (+ a 16))))
             (setf (d-madr 1) a (d-qwc 1) 0))
           ;; the quadwords left at MADR (normal mode, a chain's current tag, or what a stall left), then the
           ;; chain's next tags unless the tag they came from was its last
           (cond ((= (dma-send ch) 0) (setq done 0))
                 ((/= mode 1))
                 ((logbitp ch *dma-chain-last*)
                  (setq *dma-chain-last* (logand *dma-chain-last* (lognot (ash 1 ch)))))
                 ((= (dma-source-chain ch) 2) (setq done 0)))))
      (8 ;; fromSPR, normal mode: SADR to MADR
       (let ((a (d-madr 8)))
         (dotimes (i (d-qwc 8))
           (let ((s (+ +spr-flat+ (logand (d-sadr 8) #x3FF0))) (f (dma-flat a)))
             (mem-write 64 f (mem-read 64 s)) (mem-write 64 (+ f 8) (mem-read 64 (+ s 8)))
             (setf (d-sadr 8) (logand (+ (d-sadr 8) 16) #x3FF0)))
           (setq a (wrap 32 (+ a 16))))
         (setf (d-madr 8) a (d-qwc 8) 0)))
      (t (setf (d-qwc ch) 0)))
    done))

(defun dma-enabled-p ()
  (and (logbitp 0 (d-ctrl)) (not (logbitp 16 (io-reg #x1000F590)))))

(defun dma-start (ch)
  "start channel CH if the DMAC lets it, and the GIF's channel if PATH3 is not held: run it, then STR clears
   and its CIS is set; the toIPU channel goes on as the IPU takes its quadwords"
  (declare (type (unsigned-byte 8) ch))
  (when (and (dma-enabled-p) (not (logbitp ch *dma-busy*)) (not (and (= ch 2) (path3-held-p))))
    (cond
      ;; toIPU moves a quadword at a time, as the IPU's input FIFO takes them, and fromIPU as the IPU has output;
      ;; each ends there (ipu.lisp)
      ((= ch 4) (ipu-dma-start))
      ((= ch 3) (ipu-dma-out-start))
      ;; a VIF channel stopped by its VIF's stall keeps STR until the stall's cancel (DMA-VIF-RESUME), the GIF's
      ;; stopped between two packets until PATH3 may go on
      (t (setq *dma-busy* (logior *dma-busy* (ash 1 ch)))
         (let ((done (dma-run ch)))
           (setq *dma-busy* (logand *dma-busy* (lognot (ash 1 ch))))
           (when (= done 1)
             (setf (d-chcr ch) (logand (d-chcr ch) (lognot #x100)))
             (setf (d-stat) (logior (d-stat) (ash 1 ch)))
             (dmac-cpcond0)))
         (when (= ch 1) (path3-flush)))))
  nil)

(defun dma-vif-resume (n)
  "VIF N's stall cancelled: its channel (0 or 1), stopped there with STR set, goes on"
  (declare (type (unsigned-byte 8) n))
  (when (logbitp 8 (d-chcr n))
    (dma-start n))
  nil)

(defun dmac-kick-all ()
  "start the channels whose STR is set and that waited for the DMAC"
  (dotimes (ch 10)
    (when (logbitp 8 (d-chcr ch))
      (dma-start ch)))
  nil)

(defun dmac-reg-read (p)
  (declare (type (unsigned-byte 32) p))
  (io-reg p))

(defun dmac-reg-write (p v)
  (declare (type (unsigned-byte 32) p v))
  (cond ((= p #x1000E010)              ; D_STAT: CIS write 1 clears, CIM write 1 toggles
         (setf (d-stat) (logxor (logand (d-stat) (lognot (logand v #xFFFF))) (logand v #xFFFF0000))))
        ((= p #x1000E000)
         (setf (d-ctrl) v)
         (when (>= (ldb (byte 2 2) v) 2)
           (gif-say-once 1 "dmac: D_CTRL's MFD " (udec (ldb (byte 2 2) v))
                         " (2 VIF1, 3 GIF): the MFIFO is not modelled, the channel runs as a plain chain (said once)"))
         (dmac-kick-all))
        (t
         (setf (io-reg p) v)
         (when (= p #x1000B400) (ipu-dma-chcr-write))
         (let ((ch (dma-ch-of p)))
           (when (and (/= ch 255) (= (logand p #xFF) 0) (logbitp 8 v))
             (dma-start ch)))))
  (dmac-cpcond0)
  nil)

(defun dmac-cpcond0 ()
  "the EE's CPCOND0, which BC0T and BC0F test, from the DMAC: 1 when every channel D_PCR's CPC selects (bits
   0-9) has its D_STAT CIS set ([EEUM] \"D_PCR\"; PCSX2's COP0.cpp)"
  (setf (mips-cpcond0 *ee*)
        (if (= (logand (logior (d-stat) (lognot (io-reg #x1000E020))) #x3FF) #x3FF) 1 0))
  nil)

(defun dmac-interrupt-p ()
  "the DMAC's INT1: a channel's CIS with its CIM (or the bus error, BEIS bit 15)"
  (/= (logand (d-stat) (ash (d-stat) -16) #x63FF) 0))

;;; ---- the GIF: three paths into the GS ------------------------------------------------------
;;; PATH1 (VU1's XGKICK), PATH2 (VIF1's DIRECT/DIRECTHL) and PATH3 (DMA
;;; channel 2, or the GIF FIFO) each have their packet state; as transfers
;;; run to their end, one path's packets are never cut by another's.
;;; PATH3 is masked by GIF_MODE's M3R (bit 0) or by VIF1's MSKPATH3 (GIF_STAT's
;;; M3P, bit 1) [EEUM] "GIF_STAT", "MSKPATH3": the GIF takes no PATH3 data
;;; while masked, so a GIF channel started then waits, and starts when the mask
;;; goes: at GIF_MODE's write, or at VIF1's MSKPATH3 code that takes it away,
;;; inside the VIF1 transfer that carries it and before the codes after it
;;; ([PCSX2] Vif_Codes.cpp vifCode_MSKPATH3 calls gifInterrupt there). A game
;;; unmasks, waits with FLUSHA and draws with the textures PATH3 uploaded: run
;;; at the transfer's end, the uploads came after the draws that used them.
;;; A mask holds PATH3 between packets only: the one in progress goes to its
;;; end, the tag with EOP ([PCSX2] Gif_Unit.h Path3Masked; [PS2TEK]
;;; "MSKPATH3": the mask is applied to the next data block). A game's
;;; textures for a frame may be more than local memory has room for: it cuts
;;; them into packets for two buffers in turn, and VIF1's stream takes the mask
;;; away and sets it again at once, so that one packet fills one buffer beside
;;; the draws with the other's textures, and waits with FLUSHA before the next.
;;; The GIF channel stops there, STR set and no CIS (PATH3-HELD-P).
;;;
;;; Each MSKPATH3 0 lets one packet go at once. How many more go while VIF1
;;; leaves PATH3 unmasked is a matter of bus time, which is not modelled. OUR
;;; MODEL, from no source: the DMAC serves both channels in turn, so the next
;;; packet goes when VIF1 has taken as many quadwords as PATH3 sent, NOPs not
;;; counted (*PATH3-LEAD*). A mask that only NOPs part from its MSKPATH3 0 so
;;; lets one packet go, however many they are. What would refute it: a console
;;; that sends two short packets in a window of NOPs, or a program that draws
;;; in a window, without FLUSHA, with textures of a packet this holds back.
;;; VIF1's FLUSHA waits for all an unmasked PATH3 has to send ([PS2TEK]
;;; "FLUSHA"), and goes on when PATH3 is masked; what is left at the end of
;;; VIF1's transfer goes then (PATH3-FLUSH).
;;;
;;; Not modelled, each said once when a program meets it: GIF_MODE's M3R
;;; cleared by the EE with the channel waiting lets it run to its end before
;;; the EE's next instruction, so a mask the EE sets again holds nothing back
;;; ([PS2TEK] "GIF_MODE" has M3R apply when the GIF's DMA ends, [PCSX2] at the
;;; packet's end, as MSKPATH3); and intermittent mode (GIF_MODE's IMT), where
;;; PATH1 and PATH2 may cut PATH3's IMAGE data every 8 quadwords. A PATH3
;;; packet goes whole here: the same picture, unless what cuts it writes the
;;; transfer's registers or draws with what it is filling.
;;;
;;; While PATH3 is masked the DMAC fills the GIF's FIFO (16 quadwords) and
;;; stalls: GIF_STAT says the waiting request (P3Q, bit 6) and the FIFO's
;;; count (FQC, bits 24-28), the quadwords the channel has to send up to 16
;;; (games wait for it before they start VIF1's side). The EE's own writes to
;;; the GIF FIFO still go through while masked (TODO: they wait on the
;;; console).

(declaim (type (unsigned-byte 1) *m3p*))
(defparameter *m3p* 0)                  ; VIF1's MSKPATH3

(defun path3-masked-p ()
  (or (logbitp 0 (io-reg #x10003010)) (= *m3p* 1)))

(declaim (type (unsigned-byte 1) *path3-beside*) (type (unsigned-byte 32) *path3-lead*))
(defparameter *path3-beside* 0)         ; 1: PATH3 goes on beside the VIF1 transfer that unmasked it
(defparameter *path3-lead* 0)           ; then the quadwords it sent that VIF1 has not matched yet

(defun path3-held-p ()
  "PATH3 starts no packet now: it is between two, and masked or ahead of VIF1"
  (and (gif-idle-p *gif3*)
       (or (path3-masked-p) (and (= *path3-beside* 1) (> *path3-lead* 0)))))

(defun path3-unmasked ()
  "the mask went: the GIF channel that waited for it goes on"
  (when (and (not (path3-masked-p)) (logbitp 8 (d-chcr 2)))
    (dma-start 2))
  nil)

(defun path3-beside-vif1 ()
  "VIF1's MSKPATH3 took its mask away: PATH3 sends a packet, the next ones as VIF1 takes its quadwords"
  (setq *path3-beside* 1 *path3-lead* 0)
  (path3-unmasked)
  nil)

(defun path3-flush ()
  "VIF1 waits for PATH3, or has no more to take: what an unmasked PATH3 still has to send goes"
  (setq *path3-beside* 0 *path3-lead* 0)
  (path3-unmasked)
  nil)

(defun path3-sent (n)
  "the GIF channel sent N quadwords"
  (declare (type (unsigned-byte 32) n))
  (when (= *path3-beside* 1)
    (setq *path3-lead* (wrap 32 (+ *path3-lead* n))))
  nil)

(defun path3-vif1-took ()
  "VIF1's channel sent a quadword: PATH3's lead is one less, and when it is gone its next packet goes"
  (when (> *path3-lead* 0)
    (setq *path3-lead* (- *path3-lead* 1))
    (when (= *path3-lead* 0)
      (path3-unmasked)))
  nil)

(declaim (type (simple-array (unsigned-byte 8) (1)) *gif-dummy*))
(defparameter *gif-dummy* (make-array 1 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *gif1* (make-gif))
(defvar *gif2* (make-gif))
(defvar *gif3* (make-gif))

(defun gif-path-qword (path lo hi)
  "a quadword on PATH (1, 2, 3) into the GS"
  (declare (type (unsigned-byte 8) path) (type (unsigned-byte 64) lo hi))
  (when (gif-tracing-p) (gif-traced path lo hi))
  (case path
    (1 (gif-qword *gif1* *gsm* lo hi))
    (2 (gif-qword *gif2* *gsm* lo hi))
    (t (gif-qword *gif3* *gsm* lo hi)))
  nil)

(defun gif-channel-qwords (limit)
  "the quadwords the GIF channel has still to send, up to LIMIT: those left at MADR, then in chain mode its
   tags' from TADR on (cnt, next, ref, refs, call and ret followed, a channel stopped inside a call from CHCR's
   ASP and its return addresses; refe and end the last, an IRQ tag with TIE too), read without running it"
  (declare (type (unsigned-byte 32) limit))
  (let ((n (d-qwc 2)) (tadr (d-tadr 2)) (ret0 (dreg 2 #x40)) (ret1 (dreg 2 #x50))
        (depth (min 2 (ldb (byte 2 4) (d-chcr 2)))) (tags 0))
    (declare (type (unsigned-byte 32) n tadr ret0 ret1 depth tags))
    (when (and (= (ldb (byte 2 2) (d-chcr 2)) 1) (not (logbitp 2 *dma-chain-last*)))
      (loop while (and (< n limit) (< tags 64)) do
        (let* ((lo (qword-lo (dma-flat tadr))) (qwc (ldb (byte 16 0) lo)) (id (ldb (byte 3 28) lo))
               (addr (ldb (byte 31 32) lo)) (after (wrap 32 (+ tadr 16 (* 16 qwc)))))
          (setq n (+ n qwc) tags (+ tags 1))
          (when (and (logbitp 31 lo) (logbitp 7 (d-chcr 2))) (return))
          (case id
            (1 (setq tadr after))
            (2 (setq tadr addr))
            ((3 4) (setq tadr (wrap 32 (+ tadr 16))))
            (5 (if (= depth 0) (setq ret0 after) (setq ret1 after))
               (setq depth (min 2 (+ depth 1)) tadr addr))
            (6 (if (= depth 0)
                   (return)
                   (progn (setq tadr (if (= depth 2) ret1 ret0) depth (- depth 1)))))
            (t (return))))))
    (min n limit)))

(defun gif-stat ()
  "GIF_STAT: M3R and IMT from GIF_MODE, M3P from VIF1's MSKPATH3; with the GIF channel waiting for the mask, P3Q and
   the FIFO's count (FQC); else idle (transfers run to their end)"
  (logior (logand (io-reg #x10003010) 5) (ash *m3p* 1)
          (if (and (path3-masked-p) (logbitp 8 (d-chcr 2)))
              (logior #x40 (ash (gif-channel-qwords 16) 24))
              0)))

(defun gif-reg-write (p v)
  (declare (type (unsigned-byte 32) p v))
  (when (and (= p #x10003010) (logbitp 0 (io-reg p)) (not (logbitp 0 v)) (= *m3p* 0) (logbitp 8 (d-chcr 2)))
    (gif-say-once 4 "gif: GIF_MODE's M3R cleared with the GIF channel waiting: the channel runs to its end at once, "
                  "so a mask set again holds none of its packets back (said once)"))
  (setf (io-reg p) v)
  (when (and (= p #x10003000) (logbitp 0 v))
    (gif-reset *gif1*) (gif-reset *gif2*) (gif-reset *gif3*))
  (when (= p #x10003010)
    (when (logbitp 2 v)
      (gif-say-once 2 "gif: GIF_MODE's IMT: intermittent mode is not modelled, a PATH3 packet goes whole (said once)"))
    (path3-unmasked))
  nil)
