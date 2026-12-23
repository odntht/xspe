;;;; ccplex.lisp - the T210's CCPLEX: four Cortex-A57s on the SoC's bus, their interrupts and timers, stepped beside the BPMP.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Four cores of src/isa/a64's a57 model, one A64 each (*CCPLEX*). A core
;;;; runs while the SoC says it may (SOC-CPU-RUNNING: out of reset in CAR's
;;;; RST_CPUG_CMPLX, its power partitions on): when it is released it starts
;;;; at a cold reset, MPIDR_EL1 8000_000nh (core n of cluster 0), RVBAR_EL3
;;;; the reset vector SB_AA64_RESET_LOW/HIGH hold (SOC-CPU-RESET-VECTOR);
;;;; held in reset again, it stops and starts over at its next release. A
;;;; core's warm reset request (RMR_EL3.RR, A64-WARM-REQ) is done when the
;;;; core then waits (WFI or WFE, as Atmosphère's loader stub does after the
;;;; request): a warm reset (A64-WARM-RESET) at RVBAR the SoC holds then.
;;;;
;;;; The bus: A64-BUS-READ8 .. A64-BUS-WRITE64 are defined again here over
;;;; the SoC's (SOC-READ, SOC-WRITE), each access with the core's number and
;;;; the access's NS attribute in *SOC-CPU* and *SOC-NS* (the GIC's banked
;;;; registers and views), both back to the BPMP's (0, secure) after it. A
;;;; 64-bit access is two 32-bit ones, low word first. The memory
;;;; controller's TrustZone carve-outs are not described: a non-secure
;;;; access reaches TZRAM and the secure carve-outs (said nowhere yet).
;;;;
;;;; Interrupts: before each step a core's IRQ and FIQ inputs are the GIC's
;;;; outputs for its CPU interface (src/dev/irq/gic); its generic timers' outputs
;;;; (A64-TIMER-LINES) drive its PPIs 29 (CNTPS), 30 (CNTP), 27 (CNTV) and 26
;;;; (CNTHP) ([GIC400TRM]'s A57 PPI map *(unverified)*), told to the GIC when
;;;; they change. The counter (A64-COUNTER) is SysCtr0's (SOC-COUNTER). SEV
;;;; sets the event register of every core (A64-SEND-EVENT), the sender's too
;;;; *(unverified: [SAILARM]'s SendEvent leaves the PEs to the system)*.
;;;; The exclusive monitors: a core's store clears the local monitor of
;;;; every other core that marks the same 64-byte granule (the A57's ERG,
;;;; CTR_EL0.ERG 4), and that sets the other core's event register: the
;;;; event the architecture sends when a global monitor is cleared (the Arm
;;;; ARM's WFE wake-up events *(unverified)*; [SAILARM] stubs.sail leaves
;;;; ClearExclusiveByAddress and SendEvent to the system); Horizon's spin
;;;; locks wait in WFE for it. So
;;;; A64-EXCL-GLOBAL keeps its default (passes): the local monitor, cleared
;;;; here, already says whether another core wrote.
;;;;
;;;; Time: CCPLEX-STEP runs one instruction of each running core; the BPMP's
;;;; loop calls it once for each instruction of its own, so the cores run at
;;;; the BPMP's rate (their 1 GHz against its 408 MHz not modelled).
;;;;
;;;; What a core cannot do yet (an A64-REFUSED reason: AArch32, a 16 or 64
;;;; KiB granule, stage 2, big-endian data) stops that core, said once with
;;;; its state.

(in-package :sys.nx.ccplex)

(defconstant +ccplex-cores+ 4)

(declaim (type (simple-array a64 (4)) *ccplex*) (type (simple-array (unsigned-byte 64) (4)) *ccplex-insns*)
         (type (simple-array (unsigned-byte 8) (4)) *ccplex-lines*)
         (type u32 *ccplex-on* *ccplex-stopped*))
(defparameter *ccplex* (let ((v (make-array 4))) (dotimes (i 4 v) (setf (aref v i) (make-a64)))))
(defparameter *ccplex-insns* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *ccplex-lines* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *ccplex-on* 0)            ; the cores running, a bit each
(defparameter *ccplex-stopped* 0)       ; the cores stopped on a refusal, a bit each
(declaim (type (simple-array (unsigned-byte 32) (256)) *ccplex-svcs*))
(defparameter *ccplex-svcs* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)) ; SVCs from EL0 by number
;; the requests waiting for their replies (--log 2): a thread's TLS and its ASID in each, 0 free
(declaim (type (simple-array (unsigned-byte 64) (32)) *ccplex-waiting*))
(defparameter *ccplex-waiting* (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0))
;; each waiting request's first receive buffer (its first B descriptor): the address and the size, 0 none
(declaim (type (simple-array (unsigned-byte 64) (32)) *ccplex-waiting-buf*))
(defparameter *ccplex-waiting-buf* (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0))
;; --log 3: each thread in an SVC (TLS, ASID, the SVC's number + 1), its result said when it is back at EL0
(declaim (type (simple-array (unsigned-byte 64) (96)) *ccplex-in-svc*))
(defparameter *ccplex-in-svc* (make-array 96 :element-type '(unsigned-byte 64) :initial-element 0))

;;; ---- the bus ---------------------------------------------------------------------------------------

(defmacro with-access ((ns) &body body)
  "BODY as an access of the current core's with security NS; the bus the BPMP's (CPU 0, secure) after it"
  `(progn (setq *soc-ns* ,ns)
          (let ((r (progn ,@body)))
            (setq *soc-ns* 0)
            r)))

(defun ccplex-snoop (pa)
  "a store of the current core at PA: the other cores' exclusives on its granule cleared, their events set"
  (declare (type u64 pa))
  (let ((g (logand pa #xFFFFFFFFFFC0)))
    (dotimes (n +ccplex-cores+)
      (let ((c (aref *ccplex* n)))
        (when (and (/= n *soc-cpu*) (= (a64-excl-on c) 1) (= (logand (a64-excl-addr c) #xFFFFFFFFFFC0) g))
          (setf (a64-excl-on c) 0 (a64-event c) 1)))))
  nil)

(defun ccplex-say-device (pa v w digits)
  "with --log 3: an access of a core at EL0 to a device (5000_0000h-7FFF_FFFFh): a driver of Horizon's
   system modules. DIGITS, the hex digits of V, give its width (2, 4 or 8: a byte, a halfword, a word)"
  (declare (type u64 pa v) (type u32 w digits))
  (when (and (>= *fmt-verbose* 3) (>= pa #x50000000) (< pa #x80000000)
             (= (a64-el (aref *ccplex* *soc-cpu*)) 0))
    (if (= w 1)
        (say 3 "nx ccplex: core " (udec *soc-cpu*) " asid " (hex (ccplex-asid (aref *ccplex* *soc-cpu*)) 4)
             " writes " (hex v digits) " to " (hex pa 8))
        (say 3 "nx ccplex: core " (udec *soc-cpu*) " asid " (hex (ccplex-asid (aref *ccplex* *soc-cpu*)) 4)
             " reads " (hex v digits) " at " (hex pa 8))))
  nil)

(defun a64-bus-read8 (pa ns)
  (declare (type u64 pa) (type u1 ns))
  (let ((v (with-access (ns) (soc-read pa 1))))
    (ccplex-say-device pa v 0 2)
    v))
(defun a64-bus-read16 (pa ns)
  (declare (type u64 pa) (type u1 ns))
  (let ((v (with-access (ns) (soc-read pa 2))))
    (ccplex-say-device pa v 0 4)
    v))
(defun a64-bus-read32 (pa ns)
  (declare (type u64 pa) (type u1 ns))
  (let ((v (with-access (ns) (soc-read pa 4))))
    (ccplex-say-device pa v 0 8)
    v))
(defun a64-bus-read64 (pa ns)
  (declare (type u64 pa) (type u1 ns))
  (with-access (ns) (logior (soc-read pa 4) (ash (soc-read (+ pa 4) 4) 32))))
(defun a64-bus-write8 (pa ns v)
  (declare (type u64 pa) (type u1 ns) (type u8 v))
  (ccplex-snoop pa) (ccplex-say-device pa v 1 2) (with-access (ns) (soc-write pa 1 v)) nil)
(defun a64-bus-write16 (pa ns v)
  (declare (type u64 pa) (type u1 ns) (type u16 v))
  (ccplex-snoop pa) (ccplex-say-device pa v 1 4) (with-access (ns) (soc-write pa 2 v)) nil)
(defun a64-bus-write32 (pa ns v)
  (declare (type u64 pa) (type u1 ns) (type u32 v))
  (ccplex-snoop pa)
  (ccplex-say-device pa v 1 8)
  (with-access (ns) (soc-write pa 4 v))
  nil)
(defun a64-bus-write64 (pa ns v)
  (declare (type u64 pa) (type u1 ns) (type u64 v))
  (ccplex-snoop pa)
  (with-access (ns)
    (soc-write pa 4 (ldb (byte 32 0) v))
    (soc-write (+ pa 4) 4 (ldb (byte 32 32) v)))
  nil)

(defun a64-counter (cpu)
  "the cores' system counter: SysCtr0's"
  (declare (type a64 cpu) (ignore cpu))
  (soc-counter))

(defun a64-send-event (cpu)
  "SEV: every core's event register set"
  (declare (type a64 cpu) (ignore cpu))
  (dotimes (n +ccplex-cores+) (setf (a64-event (aref *ccplex* n)) 1))
  nil)

;;; ---- reset and the step ----------------------------------------------------------------------------

(defun ccplex-reset ()
  "every core held, its GIC lines low"
  (setq *ccplex-on* 0 *ccplex-stopped* 0)
  (dotimes (n +ccplex-cores+) (setf (aref *ccplex-insns* n) 0 (aref *ccplex-lines* n) 0))
  (dotimes (i 256) (setf (aref *ccplex-svcs* i) 0))
  nil)

(defun ccplex-start (n)
  "core N at its cold reset: MPIDR core N of cluster 0, RVBAR the SoC's reset vector"
  (declare (type u32 n))
  (let ((c (aref *ccplex* n)))
    (setf (a64-mpidr c) (logior #x80000000 n) (a64-rvbar c) (soc-cpu-reset-vector))
    (a64-reset c)
    (setf (a64-exc c) 0)
    (say 1 "nx ccplex: core " (udec n) " starts at EL3 at " (hex (a64-pc c) 10)))
  nil)

(defun ccplex-timer-ppis (n lines)
  "core N's timer outputs LINES to its PPIs, where they changed"
  (declare (type u32 n lines))
  (let ((was (aref *ccplex-lines* n)))
    (unless (= was lines)
      (setf (aref *ccplex-lines* n) lines)
      (unless (= (ldb (byte 1 0) was) (ldb (byte 1 0) lines)) (gic-ppi *gic* n 29 (ldb (byte 1 0) lines)))
      (unless (= (ldb (byte 1 1) was) (ldb (byte 1 1) lines)) (gic-ppi *gic* n 30 (ldb (byte 1 1) lines)))
      (unless (= (ldb (byte 1 2) was) (ldb (byte 1 2) lines)) (gic-ppi *gic* n 27 (ldb (byte 1 2) lines)))
      (unless (= (ldb (byte 1 3) was) (ldb (byte 1 3) lines)) (gic-ppi *gic* n 26 (ldb (byte 1 3) lines)))))
  nil)

(defun ccplex-say-core (n)
  (declare (type u32 n))
  (let ((c (aref *ccplex* n)))
    (say 0 "nx ccplex: core " (udec n) " pc " (hex (a64-pc c) 10) " EL" (udec (a64-el c)) " wait "
         (udec (a64-wait c)) " (1 WFI, 2 WFE), " (udec (aref *ccplex-insns* n)) " instructions, x30 "
         (hex (aref (a64-x c) 30) 10))
    (say 0 "nx ccplex: core " (udec n) " ELR_EL3 " (hex (aref (a64-sr c) +sr-elr-el3+) 10)
         " ESR_EL3 " (hex (aref (a64-sr c) +sr-esr-el3+) 8) ", ELR_EL1 " (hex (aref (a64-sr c) +sr-elr-el1+) 10)
         " ESR_EL1 " (hex (aref (a64-sr c) +sr-esr-el1+) 8)))
  nil)

(defun ccplex-refused (n)
  (declare (type u32 n))
  (let ((r (a64-refused (aref *ccplex* n))))
    (cond ((= r +refused-aarch32+) (say 0 "nx ccplex: core " (udec n) " stops: AArch32 is not described"))
          ((= r +refused-granule+) (say 0 "nx ccplex: core " (udec n) " stops: a 16 or 64 KiB granule is not described"))
          ((= r +refused-stage2+) (say 0 "nx ccplex: core " (udec n) " stops: stage 2 translation is not described"))
          ((= r +refused-bigend+) (say 0 "nx ccplex: core " (udec n) " stops: big-endian data is not described"))
          (t (say 0 "nx ccplex: core " (udec n) " stops: exception " (udec (a64-exc (aref *ccplex* n)))))))
  (ccplex-say-core n)
  (setq *ccplex-stopped* (logior *ccplex-stopped* (ash 1 n)))
  nil)

(defun ccplex-say-around (c r)
  "--log 3: the 16 words from 10h below where register xR of core C points (an abort's objects)"
  (declare (type a64 c) (type u32 r))
  (let ((p (logand (- (logand (aref (a64-x c) r) #xFFFFFFFFFFFFFFFC) #x10) #xFFFFFFFFFFFFFFFF)))
    ;; a register that holds no address (below 10h, or a result code) is left out
    (dotimes (k (if (< (aref (a64-x c) r) #x10000) 0 4))
      (let ((q (+ p (* 16 k))))
        (say 3 "nx ccplex:   [x" (udec r) "] " (hex q 10) ": " (hex (ccplex-user-word c q) 8) " "
             (hex (ccplex-user-word c (+ q 4)) 8) " " (hex (ccplex-user-word c (+ q 8)) 8) " "
             (hex (ccplex-user-word c (+ q 12)) 8)))))
  nil)

(defun ccplex-say-bytes (c va n)
  "--log 2: the N bytes (a multiple of 16) from user VA of core C, 16 to a line as 4 little-endian words"
  (declare (type a64 c) (type u64 va n))
  (let ((p (logand va #xFFFFFFFFFFFFFFFC)))
    (dotimes (k (floor n 16))
      (let ((q (+ p (* 16 k))))
        (say 2 "nx ccplex:   " (hex q 10) ": " (hex (ccplex-user-word c q) 8) " " (hex (ccplex-user-word c (+ q 4)) 8) " "
             (hex (ccplex-user-word c (+ q 8)) 8) " " (hex (ccplex-user-word c (+ q 12)) 8)))))
  nil)

(defun ccplex-user-word (c va)
  "the word at user VA of core C, read as its EL0 would (its fault state kept as it was)"
  (declare (type a64 c) (type u64 va))
  (let* ((exc (a64-exc c)) (v (isa.a64::a64-read c va 4)))
    (setf (a64-exc c) exc)
    v))

(defun ccplex-ipc-raw (c tls)
  "the raw data's address (16-byte aligned, after the HIPC header, the special header and the descriptors) of
   the message in the TLS at TLS of core C"
  (declare (type a64 c) (type u64 tls))
  (let ((w0 (ccplex-user-word c tls)) (w1 (ccplex-user-word c (+ tls 4))) (off 8))
    (declare (type u64 off))
    (when (logbitp 31 w1)
      (let ((sp (ccplex-user-word c (+ tls 8))))
        (setq off (+ 12 (if (logbitp 0 sp) 8 0) (* 4 (+ (ldb (byte 4 1) sp) (ldb (byte 4 5) sp)))))))
    (setq off (+ off (* 8 (ldb (byte 4 16) w0)) (* 12 (+ (ldb (byte 4 20) w0) (ldb (byte 4 24) w0) (ldb (byte 4 28) w0)))))
    (+ tls (logand (+ off 15) (lognot 15)))))

(defun ccplex-ipc-recv-buf (c tls)
  "the first receive buffer (B descriptor) of the HIPC message in the TLS at TLS of core C: its address in the
   low 39 bits, its size above (bit 39 up); 0 when it has none"
  (declare (type a64 c) (type u64 tls))
  (let* ((w0 (ccplex-user-word c tls)) (w1 (ccplex-user-word c (+ tls 4))) (off 8))
    (declare (type u64 off))
    (when (logbitp 31 w1)
      (let ((sp (ccplex-user-word c (+ tls 8))))
        (setq off (+ 12 (if (logbitp 0 sp) 8 0) (* 4 (+ (ldb (byte 4 1) sp) (ldb (byte 4 5) sp)))))))
    (if (= (ldb (byte 4 24) w0) 0)
        0
        (let* ((d (+ tls off (* 8 (ldb (byte 4 16) w0)) (* 12 (ldb (byte 4 20) w0))))
               (size (ccplex-user-word c d)) (lo (ccplex-user-word c (+ d 4))) (w2 (ccplex-user-word c (+ d 8)))
               (addr (logior lo (ash (ldb (byte 4 28) w2) 32) (ash (ldb (byte 3 2) w2) 36)))
               (n (logior size (ash (ldb (byte 4 24) w2) 32))))
          (logior addr (ash (logand n #xFFFFFF) 39))))))

(defun ccplex-fnv (c a n)
  "FNV-1a (32-bit) over the N / 4 little-endian words from user VA A of core C, a word as 4 octets"
  (declare (type a64 c) (type u64 a n))
  (let ((h #x811C9DC5))
    (declare (type u32 h))
    (dotimes (k (floor n 4))
      (let ((w (ccplex-user-word c (+ a (* 4 k)))))
        (dotimes (j 4)
          (setq h (wrap 32 (* (logxor h (ldb (byte 8 (* 8 j)) w)) #x01000193))))))
    h))

(defun ccplex-asid (c)
  (declare (type a64 c))
  (ldb (byte 16 48) (aref (a64-sr c) +sr-ttbr0-el1+)))

(declaim (type u32 *ccplex-waiting-next*))
(defparameter *ccplex-waiting-next* 0)

(defun ccplex-wait-reply (c)
  "SendSyncRequest from the thread on core C: its reply said when the thread is back at EL0. The thread's own
   slot is taken again, else a free one, else the oldest in turn (a thread whose server never answers is left
   behind)"
  (declare (type a64 c))
  (let ((slot 16) (tid (a64-tpidrro c)) (asid (ccplex-asid c)))
    (dotimes (i 16)
      (when (and (= slot 16) (= (aref *ccplex-waiting* (* 2 i)) tid) (= (aref *ccplex-waiting* (+ (* 2 i) 1)) asid))
        (setq slot i)))
    (dotimes (i 16)
      (when (and (= slot 16) (= (aref *ccplex-waiting* (* 2 i)) 0)) (setq slot i)))
    (when (= slot 16)
      (setq slot *ccplex-waiting-next* *ccplex-waiting-next* (logand (+ *ccplex-waiting-next* 1) 15)))
    (setf (aref *ccplex-waiting* (* 2 slot)) tid (aref *ccplex-waiting* (+ (* 2 slot) 1)) asid
          (aref *ccplex-waiting-buf* slot) (ccplex-ipc-recv-buf c tid)))
  nil)

(declaim (type u32 *ccplex-in-svc-next*))
(defparameter *ccplex-in-svc-next* 0)

(defun ccplex-note-svc (c imm)
  "--log 3: the thread on core C entered SVC IMM: its result is said at its return. A thread is in one SVC
   at a time, so its own slot is taken again (one that never came back, ExitThread's, is left behind); with
   no slot free the oldest taken in turn"
  (declare (type a64 c) (type u32 imm))
  (let ((slot 32) (tid (a64-tpidrro c)) (asid (ccplex-asid c)))
    (dotimes (i 32)
      (when (and (= slot 32) (= (aref *ccplex-in-svc* (* 3 i)) tid) (= (aref *ccplex-in-svc* (+ (* 3 i) 1)) asid))
        (setq slot i)))
    (dotimes (i 32)
      (when (and (= slot 32) (= (aref *ccplex-in-svc* (* 3 i)) 0)) (setq slot i)))
    (when (= slot 32)
      (setq slot *ccplex-in-svc-next* *ccplex-in-svc-next* (logand (+ *ccplex-in-svc-next* 1) 31)))
    (setf (aref *ccplex-in-svc* (* 3 slot)) tid (aref *ccplex-in-svc* (+ (* 3 slot) 1)) asid
          (aref *ccplex-in-svc* (+ (* 3 slot) 2)) (+ imm 1)))
  nil)

(defun ccplex-note-return (n c)
  "core N (C) just went down to EL0: when its thread waits for a reply, the reply's raw words said (--log 2):
   a domain's reply has its object count, then SFCO; SFCO's word 2 the result"
  (declare (type u32 n) (type a64 c))
  (when (>= *fmt-verbose* 3)
    (dotimes (i 32)
      (when (and (/= (aref *ccplex-in-svc* (* 3 i)) 0) (= (aref *ccplex-in-svc* (* 3 i)) (a64-tpidrro c))
                 (= (aref *ccplex-in-svc* (+ (* 3 i) 1)) (ccplex-asid c)))
        (say 3 "nx ccplex: core " (udec n) " asid " (hex (ccplex-asid c) 4) " svc "
             (hex (- (aref *ccplex-in-svc* (+ (* 3 i) 2)) 1) 2) " returns x0 " (hex (aref (a64-x c) 0) 8)
             " x1 " (hex (aref (a64-x c) 1) 16))
        (setf (aref *ccplex-in-svc* (* 3 i)) 0))))
  (dotimes (i 16)
    (when (and (/= (aref *ccplex-waiting* (* 2 i)) 0) (= (aref *ccplex-waiting* (* 2 i)) (a64-tpidrro c))
               (= (aref *ccplex-waiting* (+ (* 2 i) 1)) (ccplex-asid c)))
      (setf (aref *ccplex-waiting* (* 2 i)) 0)
      (let ((raw (ccplex-ipc-raw c (a64-tpidrro c))))
        (say 2 "nx ipc: core " (udec n) " asid " (hex (ccplex-asid c) 4) " reply x0 " (hex (aref (a64-x c) 0) 8)
             " raw " (hex (ccplex-user-word c raw) 8) " " (hex (ccplex-user-word c (+ raw 4)) 8)
             " " (hex (ccplex-user-word c (+ raw 8)) 8) " " (hex (ccplex-user-word c (+ raw 12)) 8)
             " " (hex (ccplex-user-word c (+ raw 16)) 8) " " (hex (ccplex-user-word c (+ raw 20)) 8)
             " " (hex (ccplex-user-word c (+ raw 24)) 8) " " (hex (ccplex-user-word c (+ raw 28)) 8)
             " " (hex (ccplex-user-word c (+ raw 32)) 8) " " (hex (ccplex-user-word c (+ raw 36)) 8))
        ;; its receive buffer: the first 8 words, and the first 4 of its next page when it is unaligned and
        ;; crosses one (an unaligned buffer's head is a page of the kernel's, copied back at the reply)
        (let* ((b (aref *ccplex-waiting-buf* i)) (a (ldb (byte 39 0) b)) (sz (ash b -39)))
          (when (> sz 0)
            (say 2 "nx ipc: core " (udec n) " asid " (hex (ccplex-asid c) 4) " buffer " (hex a 10) " size " (hex sz 6)
                 " " (hex (ccplex-user-word c a) 8) " " (hex (ccplex-user-word c (+ a 4)) 8)
                 " " (hex (ccplex-user-word c (+ a 8)) 8) " " (hex (ccplex-user-word c (+ a 12)) 8)
                 " " (hex (ccplex-user-word c (+ a 16)) 8) " " (hex (ccplex-user-word c (+ a 20)) 8)
                 " " (hex (ccplex-user-word c (+ a 24)) 8) " " (hex (ccplex-user-word c (+ a 28)) 8))
            (let ((p (logand (+ a #x1000) #x7FFFFFF000)))
              (when (and (/= (logand a #xFFF) 0) (>= (+ a sz) (+ p 16)))
                (say 2 "nx ipc:   its page " (hex p 10) " " (hex (ccplex-user-word c p) 8) " " (hex (ccplex-user-word c (+ p 4)) 8)
                     " " (hex (ccplex-user-word c (+ p 8)) 8) " " (hex (ccplex-user-word c (+ p 12)) 8)
                     " fnv " (hex (ccplex-fnv c a (- p a)) 8) " " (hex (ccplex-fnv c p (min (- (+ a sz) p) #x8000)) 8)))))))))
  nil)

(defun ccplex-say-ipc (n c)
  "SendSyncRequest's message in the TLS of core N (C), with --log 2: its type, the CMIF command (when its
   data starts with SFCI), the data's first words after the command, the TIPC body's first words"
  (declare (type u32 n) (type a64 c))
  (let ((tls (a64-tpidrro c)))
    (let ((raw (ccplex-ipc-raw c tls)))
      (say 2 "nx ipc: core " (udec n) " asid " (hex (ldb (byte 16 48) (aref (a64-sr c) +sr-ttbr0-el1+)) 4)
           " handle " (hex (aref (a64-x c) 0) 8) " type " (hex (logand (ccplex-user-word c tls) #xFFFF) 4)
           " magic " (hex (ccplex-user-word c raw) 8) " cmd " (hex (ccplex-user-word c (+ raw 8)) 8)
           " domain cmd " (hex (ccplex-user-word c (+ raw 24)) 8) " object " (hex (ccplex-user-word c (+ raw 4)) 8) " d " (hex (ccplex-user-word c (+ raw 16)) 8) (hex (ccplex-user-word c (+ raw 20)) 8)
           " t " (hex (ccplex-user-word c (+ tls 8)) 8) (hex (ccplex-user-word c (+ tls 12)) 8))))
  nil)

(defun ccplex-note-entry (n c el)
  "core N (C) just went up from EL to a higher level: an SVC from EL0 counted (and said with --log 2),
   an SMC said with --log 2. An entry to EL1 is synchronous when the core is at VBAR_EL1 + 400h (from a
   lower level in AArch64); an interrupt leaves ESR_EL1 as it was, so ESR alone does not tell"
  (declare (type u32 n el) (type a64 c))
  (let* ((now (a64-el c))
         (sync (= (logand (wrap 64 (- (a64-pc c) (aref (a64-sr c) +sr-vbar-el1+))) #xFFFFFFFFFFFFFF80) #x400)))
    (cond ((and (= el 0) (= now 1) sync (= (ash (aref (a64-sr c) +sr-esr-el1+) -26) #x15))
           (let ((imm (logand (aref (a64-sr c) +sr-esr-el1+) #xFF)))
             (setf (aref *ccplex-svcs* imm) (+ (aref *ccplex-svcs* imm) 1))
             (when (and (= imm #x21) (>= *fmt-verbose* 2)) (ccplex-say-ipc n c) (ccplex-wait-reply c))
             (when (>= *fmt-verbose* 3) (ccplex-note-svc c imm))
             (say 2 "nx ccplex: core " (udec n) " asid " (hex (ldb (byte 16 48) (aref (a64-sr c) +sr-ttbr0-el1+)) 4)
                  " svc " (hex imm 2) " at " (hex (aref (a64-sr c) +sr-elr-el1+) 10)
                  " x0 " (hex (aref (a64-x c) 0) 16) " x1 " (hex (aref (a64-x c) 1) 16)
                  " x2 " (hex (aref (a64-x c) 2) 16) " x3 " (hex (aref (a64-x c) 3) 16))
             ;; Break: its argument buffer (x1, x2 bytes: an abort's reason and where), 64 bytes at most
             (when (and (= imm #x26) (>= *fmt-verbose* 2) (> (aref (a64-x c) 2) 0) (>= (aref (a64-x c) 1) #x10000))
               (ccplex-say-bytes c (aref (a64-x c) 1) 64))
             (when (and (= imm #x1F) (>= *fmt-verbose* 2))
               (say 2 "nx ccplex: the port's name " (hex (ccplex-user-word c (aref (a64-x c) 1)) 8)
                    (hex (ccplex-user-word c (+ (aref (a64-x c) 1) 4)) 8) " (little-endian words)"))
             (when (and (= imm #x79) (>= *fmt-verbose* 2))
               ;; CreateProcess: x1 the parameter, its name (12 bytes) at 0, its program id at 10h
               (let ((p (aref (a64-x c) 1)))
                 (say 2 "nx ccplex: CreateProcess name " (hex (ccplex-user-word c p) 8) (hex (ccplex-user-word c (+ p 4)) 8)
                      (hex (ccplex-user-word c (+ p 8)) 8) " (little-endian words) program "
                      (hex (ccplex-user-word c (+ p #x14)) 8) (hex (ccplex-user-word c (+ p #x10)) 8))))))
          ((and (= el 0) (= now 1) sync (/= (ash (aref (a64-sr c) +sr-esr-el1+) -26) #x15))
           ;; a synchronous exception from EL0 that is no SVC: an abort, say;
           ;; Atmosphère's aborts store to a magic address with the Result in x0 ([AMS] diag_assertion_impl.cpp)
           (say 2 "nx ccplex: core " (udec n) " asid " (hex (ldb (byte 16 48) (aref (a64-sr c) +sr-ttbr0-el1+)) 4)
                " EL0 exception ESR " (hex (aref (a64-sr c) +sr-esr-el1+) 8) " at " (hex (aref (a64-sr c) +sr-elr-el1+) 10)
                " FAR " (hex (aref (a64-sr c) +sr-far-el1+) 16)
                " x0 " (hex (aref (a64-x c) 0) 16) " x27 " (hex (aref (a64-x c) 27) 16) " lr " (hex (aref (a64-x c) 30) 10))
           ;; an FP/SIMD access trap (EC 07h) with x0 an address: the 64 bytes there (a message an abort builds,
           ;; its text in the words' bytes)
           (when (and (= (ash (aref (a64-sr c) +sr-esr-el1+) -26) #x07) (>= (aref (a64-x c) 0) #x10000))
             (ccplex-say-bytes c (aref (a64-x c) 0) 64))
           ;; at --log 3, every register of the thread and its TLS (TPIDRRO_EL0)
           (when (>= *fmt-verbose* 3)
             (dotimes (i 31)
               (say 3 "nx ccplex:   x" (udec i) " " (hex (aref (a64-x c) i) 16)))
             (say 3 "nx ccplex:   tpidrro " (hex (a64-tpidrro c) 16))
             ;; the data around the objects x0, x20 and x21 point at (16 words from 10h below each)
             (when (= (ash (aref (a64-sr c) +sr-esr-el1+) -26) #x24)
               (ccplex-say-around c 0) (ccplex-say-around c 20) (ccplex-say-around c 21))))
          ((and (= now 3) (= (ash (aref (a64-sr c) +sr-esr-el3+) -26) #x17))
           (say 2 "nx ccplex: core " (udec n) " smc from EL" (udec el) " x0 " (hex (aref (a64-x c) 0) 8)
                " x1 " (hex (aref (a64-x c) 1) 16) " x2 " (hex (aref (a64-x c) 2) 16)))))
  nil)

;; the watch's writes said (isa.a64's *A64-WATCH*, set by --watch and --watch-pa): how many were said
(declaim (type u64 *ccplex-watch-said*))
(defparameter *ccplex-watch-said* 0)

(defun ccplex-say-watch (n c)
  "the writes to the watched bytes core N (state C) made since the last said: pc, VA, PA, value, EL, ASID"
  (declare (type u32 n) (type a64 c))
  (loop while (/= *ccplex-watch-said* *a64-watch-n*) do
    (let ((i (* 5 (logand *ccplex-watch-said* 15))))
      (say 1 "nx ccplex: core " (udec n) " asid " (hex (ccplex-asid c) 4) " EL" (udec (a64-el c))
           " watch: pc " (hex (aref *a64-watch* i) 10) " va " (hex (aref *a64-watch* (+ i 1)) 10)
           " pa " (hex (aref *a64-watch* (+ i 2)) 10) " <- " (hex (aref *a64-watch* (+ i 3)) 16)
           " (" (udec (aref *a64-watch* (+ i 4))) " bytes) lr " (hex (aref (a64-x c) 30) 10))
      (setq *ccplex-watch-said* (wrap 64 (+ *ccplex-watch-said* 1)))))
  nil)

(defun ccplex-step ()
  "an instruction of each core the SoC lets run; a core released starts at its reset, one held stops"
  (dotimes (n +ccplex-cores+)
    (let ((c (aref *ccplex* n)))
      (when (= (flow-cpu-sync n (gic-irq *gic* n) (gic-fiq *gic* n) (a64-event c) (a64-wait c)) 1)
        (setq *ccplex-on* (logand *ccplex-on* (lognot (ash 1 n)))))
      (if (= (soc-cpu-running n) 0)
          (when (= (flow-cpu-halted-p n) 0)
            (setq *ccplex-on* (logand *ccplex-on* (lognot (ash 1 n)))))
          (progn
            (unless (logbitp n *ccplex-on*)
              (setq *ccplex-on* (logior *ccplex-on* (ash 1 n)) *ccplex-stopped* (logand *ccplex-stopped* (lognot (ash 1 n))))
              (ccplex-start n))
            (unless (logbitp n *ccplex-stopped*)
              (setq *soc-cpu* n)
              (ccplex-timer-ppis n (a64-timer-lines c))
              (setf (a64-irq c) (gic-irq *gic* n) (a64-fiq c) (gic-fiq *gic* n))
              (let ((el (a64-el c)))
                (a64-step c)
                (unless (= *ccplex-watch-said* *a64-watch-n*) (ccplex-say-watch n c))
                (unless (= (a64-el c) el)
                  (when (> (a64-el c) el) (ccplex-note-entry n c el))
                  (when (and (= (a64-el c) 0) (>= *fmt-verbose* 2)) (ccplex-note-return n c))))
              (setq *soc-cpu* 0)
              (setf (aref *ccplex-insns* n) (+ (aref *ccplex-insns* n) 1))
              (when (and (= (a64-warm-req c) 1) (/= (a64-wait c) 0))
                (setf (a64-rvbar c) (soc-cpu-reset-vector))
                (a64-warm-reset c)
                (say 1 "nx ccplex: core " (udec n) " warm reset at " (hex (a64-pc c) 10)))
              (when (/= (a64-wait c) 0)
                (flow-cpu-sync n 0 0 0 (a64-wait c)))
              (unless (= (a64-exc c) 0) (ccplex-refused n)))))))
  nil)

(defun ccplex-say-summary ()
  (dotimes (n +ccplex-cores+)
    (when (> (aref *ccplex-insns* n) 0) (ccplex-say-core n)))
  (dotimes (i 256)
    (when (> (aref *ccplex-svcs* i) 0) (say 1 "nx ccplex: svc " (hex i 2) " from EL0 " (udec (aref *ccplex-svcs* i)) " times")))
  nil)
