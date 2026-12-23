;;;; io.lisp - SM53 attributes and system values: ALD, AST, IPA, OUT, S2R and PIXLD, for one lane.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The spaces are the lane's (state.lisp): AIN and AOUT, the input and
;;;; output attributes, a word for each 4-byte attribute address 0x000-0x3FC
;;;; ([SCARLETNX] sm53_io.sail's header: 0x60 the primitive's number, 0x64
;;;; the layer, 0x68 the viewport, 0x6c the point size, 0x70 the position,
;;;; 0x80-0x27f the generics, 0x2c0 the clip distances, 0x2f8 the instance,
;;;; 0x2fc the vertex); SV, the system registers by S2R's number; PIX, the
;;;; pixel values by PIXLD's. Which words a program reads and writes is its
;;;; header's (the SPH's IMAP and OMAP, src/dev/gpu/nvgpu/sph.lisp).
;;;;
;;;; A pixel program's AIN word is what the interpolator gives for that word
;;;; at the lane's sample, for the mode the SPH sets: the value itself for a
;;;; constant or screen-linear word, the value over w for a perspective one,
;;;; which IPA's multiply mode then multiplies by Rb (the program's 1/(1/w),
;;;; [MESAGM107] emitIPA: NV50_IR_INTERP_PERSPECTIVE is mode 1). So IPA is a
;;;; read of the space and one product, and the interpolation itself is the
;;;; draw's.
;;;;
;;;; Fields ([MESAGM107] emitALD ... emitS2R, [ENVYGM107] gm107.c;
;;;; tools/sailscaf/sm53.names; sm53_witness checks them):
;;;;
;;;;   ALD  SIZE+1 words from Ra + OFFSET (a byte address) to Rd..; OUTPUT
;;;;        reads AOUT (a control program's own outputs); RC the vertex of
;;;;        a stage between the vertex and pixel stages; PATCH a patch word
;;;;   AST  SIZE+1 words of Rd.. to AOUT at Ra + OFFSET; RC and PATCH as ALD
;;;;   IPA  the word at ATTR (IDX: Ra + ATTR), MODE 0 pass, 1 multiply, 2
;;;;        constant, 3 sc; SAMPLE 0 default, 1 centroid, 2 offset (Rc);
;;;;        SAT; PRED-D a predicate it writes
;;;;   OUT  emits (EMIT) or cuts (CUT) a geometry program's vertex
;;;;   S2R  the system register SR
;;;;   PIXLD  the value MODE (1 the coverage mask, 2 covered, 3 the offset,
;;;;        4 the centroid's offset, 5 the sample's index) at Ra + OFFSET,
;;;;        PRED-D a predicate it writes
;;;;
;;;; Not described (refused, :not-described): a vertex or patch word (RC
;;;; other than RZ, PATCH; the stages between are later), an address past
;;;; 0x3FC, IPA's sc mode and its offset sample mode, a predicate written
;;;; (PRED-D other than PT, which Mesa always writes), OUT (geometry is
;;;; later), PIXLD's value 0 and an address other than RZ + 0. The low two
;;;; bits of an address are dropped, as ScarletNX's translator drops them.
;;;;
;;;; HYPOTHESIS: IPA's IDX form reads Ra + ATTR, as Mesa's emitter writes
;;;; both; envytools prints only Ra for it, and ScarletNX reads Ra alone.
;;;; The two agree where ATTR is 0. The centroid sample mode reads AIN as
;;;; the default does: where the sample lies is the interpolator's, so the
;;;; draw gives AIN for it.

(in-package :isa.nvsass)

;;; the system registers ([ENVYGM107] sys_sr, [MESAGM107] emitSYS)
(defconstant +sr-laneid+ #x00)
(defconstant +sr-clock+ #x01)
(defconstant +sr-vertex-count+ #x10)
(defconstant +sr-invocation-id+ #x11)
(defconstant +sr-y-direction+ #x12)
(defconstant +sr-thread-kill+ #x13)
(defconstant +sr-invocation-info+ #x1d)
(defconstant +sr-tid+ #x20)
(defconstant +sr-tid-x+ #x21)
(defconstant +sr-tid-y+ #x22)
(defconstant +sr-tid-z+ #x23)
(defconstant +sr-ctaid-x+ #x25)
(defconstant +sr-ctaid-y+ #x26)
(defconstant +sr-ctaid-z+ #x27)
(defconstant +sr-eqmask+ #x38)
(defconstant +sr-ltmask+ #x39)
(defconstant +sr-lemask+ #x3a)
(defconstant +sr-gtmask+ #x3b)
(defconstant +sr-gemask+ #x3c)
(defconstant +sr-clocklo+ #x50)
(defconstant +sr-clockhi+ #x51)

;;; the words of the spaces, by a byte address (its low two bits dropped)
(defmacro ain-word (a) `(aref (sm53-ain cpu) (ash ,a -2)))
(defmacro aout-word (a) `(aref (sm53-aout cpu) (ash ,a -2)))

;; the address register RA, RZ (255) read as 0 in the description: the GPR file's slot 255 is 0
;; already (:zero), but the test on the field gives the variant with a constant address that a
;; translator maps onto its stage's interface. Only the address of ALD, AST and IPA has it: as a
;; :zero-reads of the file it gave every instruction a variant for each register field (the
;; step 9f question on RZ)
(defmacro attr-base (ra) `(if (= ,ra 255) 0 (reg gpr ,ra)))

;; BODY unless the words from byte address A to A + 4 N are past the space
(defmacro with-attr ((a n) &body body)
  `(if (> (+ ,a (* 4 ,n)) (* 4 +attr-words+))
       (raise :not-described)
       (progn ,@body)))

;;; ---- ALD, AST ([SCARLETNX] execute_ALD, execute_AST) ---------------------------
(defsm53 ald (:doc "ALD: attribute words to registers")
  (let ((a (logandc2 (wrap 32 (+ (attr-base ra) offset)) 3)) (n (+ size 1)))
    (if (or (= patch 1) (/= rc 255))
        (raise :not-described)
        (with-attr (a n)
          (dotimes (k n)
            (set-reg gpr (wrap 8 (+ rd k))
                     (if (= output 1) (aout-word (+ a (* 4 k))) (ain-word (+ a (* 4 k))))))))))

(defsm53 ast (:doc "AST: registers to output attribute words")
  (let ((a (logandc2 (wrap 32 (+ (attr-base ra) offset)) 3)) (n (+ size 1)))
    (if (or (= patch 1) (/= rc 255))
        (raise :not-described)
        (with-attr (a n)
          (dotimes (k n)
            (setf (aout-word (+ a (* 4 k))) (reg gpr (wrap 8 (+ rd k)))))))))

;;; ---- IPA ([SCARLETNX] execute_IPA) ---------------------------------------------
(defsm53 ipa (:doc "IPA: an interpolated input attribute word")
  (let ((a (logandc2 (if (= idx 1) (wrap 32 (+ (attr-base ra) attr)) attr) 3)))
    (if (or (= mode 3) (>= sample 2) (/= pred-d 7))
        (raise :not-described)
        (with-attr (a 1)
          (let ((v (ain-word a)))
            (set-reg gpr rd (gpu-sat :f32 (if (= mode 1) (fmul :f32 :rne v (reg gpr rb)) v) sat)))))))

;;; ---- OUT ([SCARLETNX] execute_OUT): a geometry program's, not described yet ----
(defsm53 out-r (:doc "OUT: a geometry program's emit or cut") (raise :not-described))
(defsm53 out-c (:doc "OUT: a geometry program's emit or cut") (raise :not-described))
(defsm53 out-i (:doc "OUT: a geometry program's emit or cut") (raise :not-described))

;;; ---- ISBERD ([SCARLETNX] execute_ISBERD) ---------------------------------------
;;; HYPOTHESIS: derived from [SCARLETNX] sm53_io.sail (unverified against GM20B hardware capture).
(defsm53 isberd (:doc "ISBERD: read from vertex stage buffer") (set-reg gpr rd (reg gpr ra)))

;;; ---- S2R ([SCARLETNX] execute_S2R) ---------------------------------------------
;; the lane's number and its masks from the lane; the others from SV
(defsm53 s2r (:doc "S2R: a system register")
  (cond ((= sr #xff) (set-reg gpr rd 0))
        ((= sr #x12) (set-reg gpr rd (ain-word #x3f8)))
        (t (let ((lane (sm53-lane cpu)))
             (set-reg gpr rd
                      (case sr
                        (#x00 lane)
                        (#x38 (ash 1 lane))
                        (#x39 (- (ash 1 lane) 1))
                        (#x3a (wrap 32 (- (ash 2 lane) 1)))
                        (#x3b (wrap 32 (lognot (- (ash 2 lane) 1))))
                        (#x3c (wrap 32 (lognot (- (ash 1 lane) 1))))
                        (t (aref (sm53-sv cpu) sr))))))))

;;; ---- PIXLD ([SCARLETNX] execute_PIXLD) -----------------------------------------
(defsm53 pixld (:doc "PIXLD: a pixel value")
  (cond ((>= mode 6) (raise :illegal))
        ((or (= mode 0) (/= ra 255) (/= offset 0) (/= pred-d 7)) (raise :not-described))
        (t (set-reg gpr rd (aref (sm53-pix cpu) mode)))))

;;; ---- VOTE, SHFL, BAR, CS2R, MEMBAR ([SCARLETNX] sm53_thread.sail) ---------

;; VOTE: single-lane ballot of the input predicate (39-41, inverted by 42) into
;; Rd, and ALL (0), ANY (1) or EQ (2) into predicate f45w3; mode 3 is not
;; described ([SCARLETNX] forms.c). HYPOTHESIS: single-lane ballot (only this
;; lane active; multi-lane warp ballots require warp-level execution)
(defsm53 vote (:doc "VOTE: warp predicate vote")
  (if (= f48w2 3)
      (raise :not-described)
      (let* ((val (pred-neg f39w3 b42))
             (own (ash 1 (sm53-lane cpu)))
             (mask (if (= val 1) own 0))
             (res (case f48w2 (0 val) (1 val) (t 1))))
        (set-pred f45w3 res)
        (set-reg gpr rd mask))))

;; SHFL: single-lane shuffle ([SCARLETNX] sm53_thread.sail LaneModel()); index
;; is rb (bits 20-27) or 5-bit immediate (b28 = 1), clamp/seg mask is register
;; bits 39-46 or 13-bit immediate f34w13 (b29 = 1). Writes valid predicate to
;; f48w3 and the source lane's Ra to Rd, or this lane's own where the source is
;; not valid or does not run the instruction. A lane stepped with no warp reads
;; its own ([SCARLETNX] sm53_thread.sail); the warp step gives the others'
;; (*SM53-SHFL-RA*, exec.lisp). SHFL.BFLY across a warp: a GTX 1050 (nvrm_sm61_hw)
(defsm53 shfl (:doc "SHFL: warp lane shuffle")
  (if (and (= b28 1) (= b29 1) (= (logand (ash f34w13 -8) #x1F) #x1C) (= (logand f34w13 3) 3)
           (or (= f30w2 0) (and (= f30w2 3) (<= (bit-field rb 0 5) 3))))
      (progn
        (set-pred f48w3 1)
        (set-reg gpr rd
                 (if (= f30w2 0)
                     (case (bit-field rb 0 2)
                       (0 (shade-quad-bcast (reg gpr ra) 0))
                       (1 (shade-quad-bcast (reg gpr ra) 1))
                       (2 (shade-quad-bcast (reg gpr ra) 2))
                       (t (shade-quad-bcast (reg gpr ra) 3)))
                     (case (bit-field rb 0 5)
                       (1 (shade-quad-swap (reg gpr ra) 0))
                       (2 (shade-quad-swap (reg gpr ra) 1))
                       (3 (shade-quad-swap (reg gpr ra) 2))
                       (t (reg gpr ra))))))
      (let* ((index (if (= b28 1) (bit-field rb 0 5) (reg gpr (logand rb 255))))
             (mask (if (= b29 1) f34w13 (reg gpr (bit-field f34w13 5 8))))
             (lane (sm53-lane cpu))
             (seg (logand (ash mask -8) #x1F))
             (min-lane (logand lane seg))
             (max-lane (logior min-lane (logand mask (logxor seg #x1F))))
             (src (case f30w2
                    (0 (logior min-lane (logand index (logxor seg #x1F))))
                    (1 (wrap 32 (- lane index)))
                    (2 (wrap 32 (+ lane index)))
                    (t (logxor lane index))))
             (valid (if (= f30w2 1)
                        (if (>= (- lane min-lane) index) 1 0)
                        (if (<= src max-lane) 1 0))))
        (set-pred f48w3 valid)
        (set-reg gpr rd (if (and (= valid 1) (= (bit-at *sm53-shfl-lanes* (logand src #x1F)) 1))
                            (aref *sm53-shfl-ra* (logand src #x1F))
                            (reg gpr ra))))))

;; BAR: barrier across the warp or workgroup ([SCARLETNX] forms.c accepts only
;; BAR.SYNC 0 for the whole workgroup: mode & #x9B = #x80, barrier 0 imm or RZ,
;; thread count 0 imm or RZ). HYPOTHESIS: single-lane sequential execution has no
;; other lanes to wait on, so BAR.SYNC 0 has no effect; other forms raise
;; :not-described
(defsm53 bar (:doc "BAR: barrier synchronization")
  (if (and (= (logand mode #x9B) #x80)
           (= ra (if (= bar-imm 1) 0 255))
           (= count (if (= count-imm 1) 0 255)))
      nil
      (raise :not-described)))

;; CS2R: 64-bit system register pair into Rd and Rd + 1 (or zero pair for
;; SRZ = 255); +sr-clocklo+ #x50 reads #x50/#x51, +sr-globaltimerlo+ #x52
;; reads #x52/#x53. HYPOTHESIS: 64-bit system values read from consecutive SV
;; slots rb and rb + 1
(defconstant +sr-globaltimerlo+ #x52)
(defconstant +sr-globaltimerhi+ #x53)
(defsm53 cs2r (:doc "CS2R: 64-bit system register read")
  (let ((lo (if (= rb 255) 0 (aref (sm53-sv cpu) rb)))
        (hi (if (= rb 255) 0 (aref (sm53-sv cpu) (+ rb 1)))))
    (set-reg gpr rd lo)
    (when (< rd 254) (set-reg gpr (+ rd 1) hi))))

;; MEMBAR: memory ordering fence (f8w2: 0 CTA, 1 GL, 2 SYS). HYPOTHESIS: memory
;; reads and writes in the single-lane model complete in order, so a fence has
;; no effect on lane state
(defsm53 membar (:doc "MEMBAR: memory ordering barrier") nil)
