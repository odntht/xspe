;;;; state.lisp - SPARC v7/v8/v9 architected state, register windows, condition codes, ASI and FP helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One state struct serves both sparcv8 (32-bit) and sparcv9 (64-bit) models:
;;;;   g[0..7]     Global integer registers %g0..%g7 (%g0 hardwired 0)
;;;;   w[0..127]   Circular register window file: 8 windows x 16 registers
;;;;               (%o0..%o7 and %l0..%l7 of each window; %i0..%i7 alias the
;;;;               adjacent window's %o0..%o7)
;;;;   f[0..63]    64 single-precision FP slots (%f0..%f31 singles; %f0,%f2..%f62
;;;;               doubles on v9 via bit-0 -> bit-5 register encoding)
;;;;   ccr         Condition Codes Register: xcc[7:4] (N Z V C), icc[3:0] (N Z V C)
;;;;   fsr         FP State Register: RD[31:30], fcc0[11:10], aexc[9:5], cexc[4:0],
;;;;               and v9 fcc1[33:32], fcc2[35:34], fcc3[37:36]
;;;;   y, asi, fprs, tick, cwp, window & trap state (v8 PSR/WIM/TBR, v9 PRs)

(in-package :isa.sparc)

(defconstant +sparc-nwin+ 8)
(defconstant +sparc-maxtl+ 4)

(defisa sparc :width 32 :endian :big :state sparc
  :doc "SPARC v7 / v8 (32-bit) and SPARC v9 (64-bit)")

(defstruct (sparc (:conc-name sparc-))
  (g (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (w (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (128)))
  (f (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (y 0 :type (unsigned-byte 32))
  (ccr 0 :type (unsigned-byte 8))           ; [7:4] xcc (NZVC), [3:0] icc (NZVC)
  (asi #x80 :type (unsigned-byte 8))        ; ASI_PRIMARY (#x80) at reset
  (fprs #x04 :type (unsigned-byte 8))       ; FEF(2)=1 at reset
  (fsr 0 :type (unsigned-byte 64))          ; RD[31:30], fcc0[11:10], fcc1..3[37:32], aexc[9:5], cexc[4:0]
  (tick 0 :type (unsigned-byte 64))
  ;; Register window state
  (cwp 0 :type (unsigned-byte 8))
  (cansave 6 :type (unsigned-byte 8))       ; v9: NWIN - 2 available for SAVE
  (canrestore 0 :type (unsigned-byte 8))    ; v9: 0 available for RESTORE
  (cleanwin 7 :type (unsigned-byte 8))      ; v9: NWIN - 1 clean windows
  (otherwin 0 :type (unsigned-byte 8))
  (wstate 0 :type (unsigned-byte 8))
  ;; SPARC v8 privileged state
  (psr #x000000A0 :type (unsigned-byte 32)) ; S(7)=1, ET(5)=1 at reset
  (wim 0 :type (unsigned-byte 32))
  (tbr 0 :type (unsigned-byte 32))
  ;; SPARC v9 privileged & trap-stack state
  (pstate #x0014 :type (unsigned-byte 16))  ; PEF(4)=1, PRIV(2)=1 at reset
  (tl 0 :type (unsigned-byte 8))
  (pil 0 :type (unsigned-byte 8))
  (tba 0 :type (unsigned-byte 64))
  (tpc (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (4)))
  (tnpc (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (4)))
  (tstate (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (4)))
  (tt (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))
  (ver #x0000000000000407 :type (unsigned-byte 64)) ; MAXTL=4, MAXWIN=7
  ;; Control flow & exceptions
  (pc 0 :type (unsigned-byte 64))
  (npc 0 :type (unsigned-byte 64))
  (nnpc 0 :type (unsigned-byte 64))
  (jmp 0 :type (unsigned-byte 8))
  (exc 0 :type (unsigned-byte 8))
  (trap-num 0 :type (unsigned-byte 16)))

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-privileged+ 2)
(defconstant +exc-mem-not-aligned+ 3)
(defconstant +exc-tag-overflow+ 4)
(defconstant +exc-divide-zero+ 5)
(defconstant +exc-trap+ 6)
(defconstant +exc-window-overflow+ 7)
(defconstant +exc-window-underflow+ 8)
(defconstant +exc-fp-exception+ 9)

(defexceptions sparc :place (sparc-exc cpu)
  :kinds ((:illegal +exc-illegal+)
          (:privileged +exc-privileged+)
          (:mem-not-aligned +exc-mem-not-aligned+)
          (:tag-overflow +exc-tag-overflow+)
          (:divide-zero +exc-divide-zero+)
          (:trap +exc-trap+)
          (:window-overflow +exc-window-overflow+)
          (:window-underflow +exc-window-underflow+)
          (:fp-exception +exc-fp-exception+)))

(defregs sparc
  (g :count 8 :width 64 :zero 0 :role :gpr :slot sparc-g)
  (w :count 128 :width 64 :slot sparc-w)
  (f :count 64 :width 32 :role :fpr :slot sparc-f)
  (ccr :width 8 :role :flags :codes t :slot sparc-ccr)
  (fsr :width 64 :slot sparc-fsr)
  (y :width 32 :slot sparc-y))

(defcontrol sparc :pc (sparc-pc cpu) :npc (sparc-npc cpu) :nnpc (sparc-nnpc cpu)
  :taken (sparc-jmp cpu) :delay 1 :addr-width 64 :insn-bytes 4 :rel-base :pc
  :carried ((sparc-jmp cpu)))

(defmem sparc :order :be :addr-width 64)

(defmacro sparc-load (n a) `(with-isa (sparc) (mem ,n ,a)))
(defmacro sparc-store (n a v) `(with-isa (sparc) (set-mem ,n ,a ,v)))

;;; ---- Width & address masking (sparcv8 = 32-bit, sparcv9 = 64-bit) ----------

(defmacro sparc-v9-p ()
  `(with-isa (sparc) (model-has :v9)))

(defmacro sparc-mask-val (v)
  `(if (sparc-v9-p) (wrap 64 ,v) (wrap 32 ,v)))

(defmacro sparc-mask-addr (a)
  `(if (sparc-v9-p) (wrap 64 ,a) (wrap 32 ,a)))

;;; ---- Windowed integer register file ----------------------------------------
;;;
;;; %g0..%g7 (0..7): global registers (%g0 always 0).
;;; %o0..%o7 (8..15): w[cwp * 16 + (r - 8)].
;;; %l0..%l7 (16..23): w[cwp * 16 + (r - 8)].
;;; %i0..%i7 (24..31): caller's %o0..%o7:
;;;   on v9 (SAVE increments CWP): w[((cwp - 1) mod NWIN) * 16 + (r - 24)]
;;;   on v8 (SAVE decrements CWP): w[((cwp + 1) mod NWIN) * 16 + (r - 24)]

(defun sparc-win-idx (cwp r)
  "Map windowed register R (8..31) in window CWP to index 0..127 in SPARC-W."
  (declare (type (unsigned-byte 8) cwp r))
  (if (< r 24)
      (logand (+ (ash cwp 4) (- r 8)) 127)
      (let ((prev (if (sparc-v9-p)
                      (logand (- cwp 1) 7)
                      (logand (+ cwp 1) 7))))
        (logand (+ (ash prev 4) (- r 24)) 127))))

(defun sparc-rget (cpu r)
  "Read architectural integer register R (0..31); %g0 is always 0."
  (declare (type sparc cpu) (type (unsigned-byte 8) r))
  (let ((v (cond ((= r 0) 0)
                 ((< r 8) (aref (sparc-g cpu) r))
                 (t (aref (sparc-w cpu) (sparc-win-idx (sparc-cwp cpu) r))))))
    (sparc-mask-val v)))

(defun sparc-rset (cpu r val)
  "Write VAL to architectural integer register R (0..31); writes to %g0 are discarded."
  (declare (type sparc cpu) (type (unsigned-byte 8) r) (type (unsigned-byte 64) val))
  (when (/= r 0)
    (let ((v (sparc-mask-val val)))
      (if (< r 8)
          (setf (aref (sparc-g cpu) r) v)
          (setf (aref (sparc-w cpu) (sparc-win-idx (sparc-cwp cpu) r)) v))))
  nil)

(defmacro rget (r) `(sparc-rget cpu ,r))
(defmacro rset (r v) `(sparc-rset cpu ,r (sparc-mask-val ,v)))

(defun sparc-save-window (cpu)
  "Advance to callee register window (SAVE); -> 1 on success, 0 if overflow trap raised."
  (declare (type sparc cpu))
  (if (sparc-v9-p)
      (if (= (sparc-cansave cpu) 0)
          (progn (with-isa (sparc) (raise :window-overflow)) 0)
          (progn
            (setf (sparc-cwp cpu) (logand (+ (sparc-cwp cpu) 1) 7)
                  (sparc-cansave cpu) (- (sparc-cansave cpu) 1)
                  (sparc-canrestore cpu) (+ (sparc-canrestore cpu) 1))
            1))
      (let ((ncwp (logand (- (sparc-cwp cpu) 1) 7)))
        (if (logbitp ncwp (sparc-wim cpu))
            (progn (with-isa (sparc) (raise :window-overflow)) 0)
            (progn
              (setf (sparc-cwp cpu) ncwp
                    (sparc-psr cpu) (logior (logand (sparc-psr cpu) #xFFFFFFE0) ncwp))
              1)))))

(defun sparc-restore-window (cpu)
  "Return to caller register window (RESTORE/RETURN/RETT); -> 1 on success, 0 if underflow."
  (declare (type sparc cpu))
  (if (sparc-v9-p)
      (if (= (sparc-canrestore cpu) 0)
          (progn (with-isa (sparc) (raise :window-underflow)) 0)
          (progn
            (setf (sparc-cwp cpu) (logand (- (sparc-cwp cpu) 1) 7)
                  (sparc-canrestore cpu) (- (sparc-canrestore cpu) 1)
                  (sparc-cansave cpu) (+ (sparc-cansave cpu) 1))
            1))
      (let ((ncwp (logand (+ (sparc-cwp cpu) 1) 7)))
        (if (logbitp ncwp (sparc-wim cpu))
            (progn (with-isa (sparc) (raise :window-underflow)) 0)
            (progn
              (setf (sparc-cwp cpu) ncwp
                    (sparc-psr cpu) (logior (logand (sparc-psr cpu) #xFFFFFFE0) ncwp))
              1)))))

;;; ---- Condition codes (CCR: xcc[7:4], icc[3:0] and PSR.icc on v8) -----------

(defun sparc-set-ccr (cpu icc xcc)
  "Write 4-bit ICC and 4-bit XCC (N=8 Z=4 V=2 C=1) into CCR (and PSR[23:20] on v8)."
  (declare (type sparc cpu) (type (unsigned-byte 8) icc xcc))
  (let ((i (logand icc #xF))
        (x (if (sparc-v9-p) (logand xcc #xF) 0)))
    (setf (sparc-ccr cpu) (logior (ash x 4) i))
    (unless (sparc-v9-p)
      (setf (sparc-psr cpu) (logior (logand (sparc-psr cpu) #xFF0FFFFF) (ash i 20)))))
  nil)

(defun sparc-pack-nzvc (n z v c)
  (declare (type (unsigned-byte 8) n z v c))
  (logior (ash (logand n 1) 3) (ash (logand z 1) 2) (ash (logand v 1) 1) (logand c 1)))

(defun sparc-logic-cc (cpu res)
  "Set ICC (and XCC on v9) for logical instructions: N=msb, Z=(res==0), V=0, C=0."
  (declare (type sparc cpu) (type (unsigned-byte 64) res))
  (let* ((r32 (wrap 32 res))
         (r64 (wrap 64 res))
         (icc (sparc-pack-nzvc (bit-at r32 31) (b2i (= r32 0)) 0 0))
         (xcc (sparc-pack-nzvc (bit-at r64 63) (b2i (= r64 0)) 0 0)))
    (sparc-set-ccr cpu icc xcc)))

(defun sparc-add-cc (cpu a b cin)
  "Compute A + B + CIN, update ICC/XCC, and return 64-bit masked sum."
  (declare (type sparc cpu) (type (unsigned-byte 64) a b) (type (unsigned-byte 8) cin))
  (let* ((sum (+ a b cin))
         (r32 (wrap 32 sum))
         (r64 (wrap 64 sum))
         (icc (sparc-pack-nzvc (bit-at r32 31) (b2i (= r32 0))
                               (add-overflow 32 a b cin) (carry-out 32 a b cin)))
         (xcc (sparc-pack-nzvc (bit-at r64 63) (b2i (= r64 0))
                               (add-overflow 64 a b cin) (carry-out 64 a b cin))))
    (sparc-set-ccr cpu icc xcc)
    (sparc-mask-val sum)))

(defun sparc-sub-cc (cpu a b bin)
  "Compute A - B - BIN, update ICC/XCC, and return 64-bit masked difference."
  (declare (type sparc cpu) (type (unsigned-byte 64) a b) (type (unsigned-byte 8) bin))
  (let* ((diff (wrap 64 (- a b bin)))
         (r32 (wrap 32 diff))
         (r64 (wrap 64 diff))
         (icc (sparc-pack-nzvc (bit-at r32 31) (b2i (= r32 0))
                               (sub-overflow 32 a b bin) (borrow-out 32 a b bin)))
         (xcc (sparc-pack-nzvc (bit-at r64 63) (b2i (= r64 0))
                               (sub-overflow 64 a b bin) (borrow-out 64 a b bin))))
    (sparc-set-ccr cpu icc xcc)
    (sparc-mask-val diff)))

(defun sparc-eval-icond (cond4 cc4)
  "Evaluate 4-bit SPARC integer branch condition COND4 against 4-bit NZVC field CC4 -> 0 or 1."
  (declare (type (unsigned-byte 8) cond4 cc4))
  (let* ((n (bit-at cc4 3)) (z (bit-at cc4 2)) (v (bit-at cc4 1)) (c (bit-at cc4 0))
         (nxv (logxor n v))
         (low (case (logand cond4 7)
                (0 0)                    ; N / A
                (1 z)                    ; E / NE
                (2 (logior z nxv))       ; LE / G
                (3 nxv)                  ; L / GE
                (4 (logior c z))         ; LEU / GU
                (5 c)                    ; CS / CC
                (6 n)                    ; NEG / POS
                (t v))))                 ; VS / VC
    (if (logbitp 3 cond4) (logxor 1 low) low)))

(defun sparc-get-fcc (cpu fccn)
  "Read 2-bit FCCn (0..3) from FSR: 0=E, 1=L, 2=G, 3=U."
  (declare (type sparc cpu) (type (unsigned-byte 8) fccn))
  (let ((fsr (sparc-fsr cpu)))
    (case fccn
      (0 (bit-field fsr 10 2))
      (1 (bit-field fsr 32 2))
      (2 (bit-field fsr 34 2))
      (t (bit-field fsr 36 2)))))

(defun sparc-set-fcc (cpu fccn val)
  "Write 2-bit VAL (0=E, 1=L, 2=G, 3=U) into FSR.FCCn."
  (declare (type sparc cpu) (type (unsigned-byte 8) fccn val))
  (let ((shift (case fccn (0 10) (1 32) (2 34) (t 36)))
        (v (logand val 3)))
    (setf (sparc-fsr cpu)
          (logior (logand (sparc-fsr cpu) (logxor #xFFFFFFFFFFFFFFFF (ash 3 shift)))
                  (ash v shift))))
  nil)

(defun sparc-eval-fcond (cond4 fcc2)
  "Evaluate 4-bit SPARC FP branch condition COND4 against 2-bit FCC2 (0=E,1=L,2=G,3=U) -> 0 or 1."
  (declare (type (unsigned-byte 8) cond4 fcc2))
  (let ((e (b2i (= fcc2 0))) (l (b2i (= fcc2 1)))
        (g (b2i (= fcc2 2))) (u (b2i (= fcc2 3))))
    (case (logand cond4 15)
      (0  0)
      (1  (logior l g u))         ; NE
      (2  (logior l g))           ; LG
      (3  (logior l u))           ; UL
      (4  l)                      ; L
      (5  (logior g u))           ; UG
      (6  g)                      ; G
      (7  u)                      ; U
      (8  1)                      ; A
      (9  e)                      ; E
      (10 (logior e u))           ; UE
      (11 (logior e g))           ; GE
      (12 (logior e g u))         ; UGE
      (13 (logior e l))           ; LE
      (14 (logior e l u))         ; ULE
      (t  (logior e l g)))))      ; O

(defun sparc-eval-rcond (rcond3 val)
  "Evaluate 3-bit SPARC v9 register condition RCOND3 on signed 64-bit VAL -> 0 or 1 (raises :illegal on 0/4)."
  (declare (type (unsigned-byte 8) rcond3) (type (unsigned-byte 64) val))
  (let ((sv (sext 64 val)))
    (case (logand rcond3 7)
      (1 (b2i (= sv 0)))          ; Z
      (2 (b2i (<= sv 0)))         ; LEZ
      (3 (b2i (< sv 0)))          ; LZ
      (5 (b2i (/= sv 0)))         ; NZ
      (6 (b2i (> sv 0)))          ; GZ
      (7 (b2i (>= sv 0)))         ; GEZ
      (t 0))))

(defun sparc-eval-movcc (cpu cc3 cond4)
  "Evaluate MOVcc/FMOVcc condition for 3-bit CC3 (0..3=fcc0..3, 4=icc, 6=xcc) and COND4."
  (declare (type sparc cpu) (type (unsigned-byte 8) cc3 cond4))
  (cond
    ((< cc3 4) (sparc-eval-fcond cond4 (sparc-get-fcc cpu cc3)))
    ((= cc3 4) (sparc-eval-icond cond4 (bit-field (sparc-ccr cpu) 0 4)))
    ((= cc3 6) (sparc-eval-icond cond4 (bit-field (sparc-ccr cpu) 4 4)))
    (t (with-isa (sparc) (raise :illegal)) 0)))

;;; ---- Alternate Space Identifier (ASI) memory helpers -----------------------

(defun sparc-asi-le-p (asi)
  "True for SPARC v9 little-endian ASIs (ASI_PRIMARY_LITTLE=#x88, ASI_SECONDARY_LITTLE=#x89)."
  (declare (type (unsigned-byte 8) asi))
  (or (= asi #x88) (= asi #x89)))

(defun sparc-asi-load (bits addr asi)
  "Load BITS (8, 16, 32, or 64) from ADDR under ASI (byte-swapping on little-endian ASIs)."
  (declare (type (unsigned-byte 8) bits asi) (type (unsigned-byte 64) addr))
  (let ((a (sparc-mask-addr addr)))
    (case bits
      (8  (sparc-load 8 a))
      (16 (let ((v (sparc-load 16 a))) (if (sparc-asi-le-p asi) (bswap 16 v) v)))
      (32 (let ((v (sparc-load 32 a))) (if (sparc-asi-le-p asi) (bswap 32 v) v)))
      (t  (let ((v (sparc-load 64 a))) (if (sparc-asi-le-p asi) (bswap 64 v) v))))))

(defun sparc-asi-store (bits addr val asi)
  "Store BITS (8, 16, 32, or 64) VAL to ADDR under ASI (byte-swapping on little-endian ASIs)."
  (declare (type (unsigned-byte 8) bits asi) (type (unsigned-byte 64) addr val))
  (let ((a (sparc-mask-addr addr)))
    (case bits
      (8  (sparc-store 8 a (wrap 8 val)))
      (16 (sparc-store 16 a (if (sparc-asi-le-p asi) (bswap 16 val) (wrap 16 val))))
      (32 (sparc-store 32 a (if (sparc-asi-le-p asi) (bswap 32 val) (wrap 32 val))))
      (t  (sparc-store 64 a (if (sparc-asi-le-p asi) (bswap 64 val) (wrap 64 val))))))
  nil)

;;; ---- Floating-point register file & FSR helpers ----------------------------

(defun sparc-fget-s (cpu fr)
  "Read 32-bit single-precision FP register %f0..%f31."
  (declare (type sparc cpu) (type (unsigned-byte 8) fr))
  (aref (sparc-f cpu) (logand fr 31)))

(defun sparc-fset-s (cpu fr val)
  "Write 32-bit single-precision FP register %f0..%f31."
  (declare (type sparc cpu) (type (unsigned-byte 8) fr) (type (unsigned-byte 32) val))
  (setf (aref (sparc-f cpu) (logand fr 31)) (wrap 32 val))
  nil)

(defun sparc-dreg-idx (fr)
  "Decode 5-bit SPARC double FP register field to even index 0..62 (v9 puts bit 5 in bit 0)."
  (declare (type (unsigned-byte 8) fr))
  (if (sparc-v9-p)
      (logior (logand fr #x1E) (ash (logand fr 1) 5))
      (logand fr #x1E)))

(defun sparc-fget-d (cpu fr)
  "Read 64-bit big-endian double-precision FP register (hi32 in f[idx], lo32 in f[idx+1])."
  (declare (type sparc cpu) (type (unsigned-byte 8) fr))
  (let ((idx (sparc-dreg-idx fr)))
    (logior (ash (aref (sparc-f cpu) idx) 32)
            (aref (sparc-f cpu) (+ idx 1)))))

(defun sparc-fset-d (cpu fr val)
  "Write 64-bit big-endian double-precision FP register (hi32 in f[idx], lo32 in f[idx+1])."
  (declare (type sparc cpu) (type (unsigned-byte 8) fr) (type (unsigned-byte 64) val))
  (let ((idx (sparc-dreg-idx fr)))
    (setf (aref (sparc-f cpu) idx) (bit-field val 32 32)
          (aref (sparc-f cpu) (+ idx 1)) (bit-field val 0 32)))
  nil)

(defun sparc-fp-rm (cpu)
  "Map FSR.RD[31:30] (0=RNE, 1=RTZ, 2=RUP, 3=RDN) to core's rounding code (0, 2, 3, 4)."
  (declare (type sparc cpu))
  (case (bit-field (sparc-fsr cpu) 30 2)
    (0 0) ; RNE
    (1 2) ; RTZ
    (2 3) ; RUP (+inf)
    (t 4))) ; RDN (-inf)

(defun sparc-fp-accrue (cpu cflags)
  "Update FSR.cexc[4:0] and accrue FSR.aexc[9:5] from core flags (NV=1 DZ=2 OF=4 UF=8 NX=16)."
  (declare (type sparc cpu) (type (unsigned-byte 8) cflags))
  ;; SPARC FSR exception bits: NVC(4)=16, OFC(3)=8, UFC(2)=4, DZC(1)=2, NXC(0)=1
  (let* ((cexc (logior (if (/= (logand cflags 1) 0) 16 0)  ; NV -> bit 4
                       (if (/= (logand cflags 4) 0)  8 0)  ; OF -> bit 3
                       (if (/= (logand cflags 8) 0)  4 0)  ; UF -> bit 2
                       (if (/= (logand cflags 2) 0)  2 0)  ; DZ -> bit 1
                       (if (/= (logand cflags 16) 0) 1 0))) ; NX -> bit 0
         (fsr (sparc-fsr cpu)))
    (setf (sparc-fsr cpu)
          (logior (logand fsr #xFFFFFFFFFFFFFFE0)
                  (ash cexc 5)
                  cexc)))
  nil)
