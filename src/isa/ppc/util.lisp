;;;; util.lisp - the PowerPC ISA (PPU), its register accessors and MSB-0 helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; PowerPC manuals number bits MSB-0: bit 0 of an n-bit value is its most
;;;; significant bit. The core (src/core/bits.lisp) is LSB-0; the helpers here
;;;; convert. Encoding strings are written MSB first as everywhere.
;;;;
;;;; The register width is the model's :xlen. On a 64-bit model (the Cell's
;;;; PPU, ppc64le) user code runs in 64-bit mode (MSR[SF] = 1, always), so
;;;; every GPR result, CR0 comparison and branch address is 64-bit.
;;;; Effective addresses are 64-bit too; guest main memory (mem/set-mem, in
;;;; the model's byte order) takes them modulo 2^32 (the PS3's user address
;;;; space). On a 32-bit model (the 750 family: gekko) each GPR, LR and CTR
;;;; holds its 32-bit value zero-extended (the high half always 0, as
;;;; src/isa/mips's :xlen 32 does), and CR0, CA, OV, branch addresses and
;;;; effective addresses are 32-bit: the computations [PPCISA] Book I gives
;;;; for 32-bit mode, which a 32-bit implementation has alone. The macros
;;;; XWRAP, XSEXT, XONES, XUNDEFINED, XCARRY, XOVERFLOW, GPR-VALUE,
;;;; WORD-RESULT and CMP-WIDTH below give a 64-bit model exactly the forms
;;;; it had. The ISA and its state keep the name PPU (PowerPC processor
;;;; unit) whatever the model; model/<name>.lisp has what differs between
;;;; models.
;;;;
;;;; Every macro below that touches the machine state refers to the variable
;;;; CPU, which definsn binds in every semantics body.

(in-package :isa.ppc)

(defisa ppu :width 32 :endian :big :state ppu
  :doc "PowerPC: 64-bit (PowerISA 2.02) with VMX, the model's variants (model/<name>.lisp)")

;;; (defppu name (piece...) options-and-body...) is (definsn ppu name ...)
;;; with the encoding string built from pieces: a string is copied, a list
;;; (value width) becomes width binary digits. So the extended opcodes stay
;;; readable as the decimal numbers the manuals use:
;;;   (defppu add ((31 6) "rt:5 ra:5 rb:5 oe:1" (266 9) "rc:1") ...)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ppu-enc (pieces)
    (format nil "~{~A~^ ~}"
            (mapcar (lambda (p)
                      (if (stringp p) p (format nil "~v,'0B" (second p) (first p))))
                    pieces))))

(defmacro defppu (name pieces &rest options-and-body)
  `(definsn ppu ,name ,(ppu-enc pieces) ,@options-and-body))

;;; (deffp name pieces options-and-body...): a floating-point instruction.
;;; On a model with the feature :oea it raises :cop-unusable, the FP
;;; unavailable exception, while MSR[FP] is clear ([PPC32PEM] 6.4.8),
;;; writing nothing; on the others it is DEFPPU's
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun fp-guarded (options-and-body)
    "OPTIONS-AND-BODY, its body guarded by MSR[FP] on a model with :oea (DEFFP)"
    (if (ppu-model-has :oea)
        (let ((options (loop while (and (consp (car options-and-body)) (keywordp (caar options-and-body)))
                             collect (pop options-and-body))))
          (append options
                  (list `(if (= (ldb (byte 1 13) (ppu-msr cpu)) 0) (raise :cop-unusable) (progn ,@options-and-body)))))
        options-and-body)))
(defmacro deffp (name pieces &rest options-and-body)
  `(defppu ,name ,pieces ,@(fp-guarded options-and-body)))

;;; the register width (the header): the model's :xlen, 32 or 64

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun env-xlen (env)
    "the GPR width of the PowerPC model in scope in ENV: 32 or 64"
    (static-value '(model-value :xlen) env))
  (defun ppu-xlen ()
    "the GPR width of the build's PowerPC model, with no ISA in scope"
    (model-prop (isa-model 'ppu) :xlen))
  (defun ppu-addr-width ()
    "the control-flow address width (PC/NPC) of the build's PowerPC model:
     32 on PS3 Cell (LV2 maps process effective addresses below 4 GiB),
     otherwise the model's XLEN"
    (if (and (eq (isa-model 'ppu) 'cell)
             (eq (getf (find-model 'core::build nil) :machine) :ps3))
        32
        (ppu-xlen)))
  (defvar *ppc-bus* nil "t when a machine's memory map is under the loads, stores and fetches (bus.lisp)"))

;; v as a register value: its low XLEN bits
(defmacro xwrap (v &environment env) `(wrap ,(env-xlen env) ,v))
;; the register value v as a signed integer
(defmacro xsext (v &environment env) `(sext ,(env-xlen env) ,v))
;; a register of ones
(defmacro xones (&environment env) (1- (ash 1 (env-xlen env))))
;; a register value Book I leaves undefined
(defmacro xundefined (&environment env) `(undefined ,(env-xlen env)))
;; the carry out of, and the signed overflow of, an XLEN-bit addition a + b [+ cin]
(defmacro xcarry (&rest a-b-cin &environment env) `(carry-out ,(env-xlen env) ,@a-b-cin))
(defmacro xoverflow (&rest a-b-cin &environment env) `(add-overflow ,(env-xlen env) ,@a-b-cin))
;; v, which is a register value of a 64-bit model as it stands, cut to its low word on a 32-bit model
(defmacro gpr-value (v &environment env) (if (= (env-xlen env) 64) v `(wrap 32 ,v)))
;; the word w as the result of a word instruction whose high word Book I leaves
;; undefined: a 32-bit register has no high word
(defmacro word-result (w &environment env)
  (if (= (env-xlen env) 64) `(logior (ash (undefined 32) 32) ,w) w))
;; a compare's L field: on a 64-bit model, the doubleword compare DW when L = 1,
;; else the word compare W; a 32-bit model compares words whatever L is, as
;; the 750 does ([DOLPHIN] cmp, cmpi, cmpl, cmpli), where Book I calls L = 1
;; an invalid form
(defmacro cmp-width (l dw w &environment env)
  (if (= (env-xlen env) 64) `(if (= ,l 1) ,dw ,w) w))

;;; pending exceptions (ppu-exc), polled by the step function's caller:
;;; core's RAISE by kind (docs/norm.md, topic 3), these codes in (ppu-exc cpu)
(defconstant +exc-none+ 0)
(defconstant +exc-trap+ 1)              ; :trap, tw/td/twi/tdi condition met
(defconstant +exc-illegal+ 2)           ; :illegal, undefined or unsupported encoding
(defconstant +exc-spr+ 3)               ; :privileged, mfspr/mtspr of an unsupported SPR
(defexceptions ppu :place (ppu-exc cpu)
  :kinds ((:trap 1) (:illegal 2) (:privileged 3)))

;;; control flow (topic 4): the step sets npc to pc + 4, runs the
;;; instruction, then moves pc to npc when no exception is pending.
;;; Control-flow effective addresses are 32-bit on Cell/PS3 (:storage 64
;;; keeps the state slot u64), otherwise the model's width.
(defmacro def-ppu-control ()
  (let ((xlen (ppu-xlen))
        (aw (ppu-addr-width)))
    `(defcontrol ppu :pc (ppu-pc cpu) :npc (ppu-npc cpu) :addr-width ,aw
                 ,@(when (< aw xlen) `(:storage ,xlen))
                 :insn-bytes 4 :rel-base :pc)))
(def-ppu-control)

;;; memory (topic 8): effective addresses of the model's width, in the
;;; model's byte order (the Cell big-endian; little-endian mode is a
;;; model's, chosen at build time, not MSR[LE] at run time)
(defmacro def-ppu-memory ()
  `(defmem ppu :order (model-value :endian) :addr-width ,(ppu-xlen)))
(def-ppu-memory)

;;; results Book I leaves undefined (topic 6): (cell-choice V SOURCE OTHER) is
;;; V, what a PS3 gives (SOURCE: the [PS3AUTO] program that shows it, docs/
;;; refs.md), on the cell model, and OTHER, the result with (undefined w)
;;; where it is undefined, on a model nobody observed
(defmacro cell-choice (v source other)
  `(model-case (:cell (model-choice ,v ,source)) (t ,other)))

;; (g750-choice V SOURCE OTHER): V, what a 750 of the GameCube's, Wii's and
;; Wii U's gives (SOURCE: the [DOLPHIN] function that gives it, from the
;; console), on those models (gekko, broadway, espresso), and OTHER
;; elsewhere
(defmacro g750-choice (v source other &environment env)
  (if (member (symbol-name (isa-model (isa-in-scope env '(g750-choice)))) '("GEKKO" "BROADWAY" "ESPRESSO")
              :test #'string=)
      `(model-choice ,v ,source)
      other))

;;; MSB-0 views

;; bit i (MSB-0) of the n-bit value x
(defmacro msb-bit (n x i) `(bit-at ,x (- ,(1- n) ,i)))

;; w bits of the n-bit value x starting at MSB-0 bit i
(defmacro msb-field (n x i w) `(bit-field ,x (- ,n ,i ,w) ,w))

;; MASK(mb, me) of PowerISA Book I, 64-bit, MSB-0: ones from bit mb to bit me
;; inclusive, wrapping around when mb > me.
(defmacro ppc-mask (mb me)
  (let ((b (gensym "MB")) (e (gensym "ME")))
    `(let* ((,b ,mb) (,e ,me)
            (hi (ash #xFFFFFFFFFFFFFFFF (- ,b)))                  ; bits mb..63
            (lo (wrap 64 (ash #xFFFFFFFFFFFFFFFF (- 63 ,e)))))    ; bits 0..me
       (if (<= ,b ,e) (logand hi lo) (logior hi lo)))))

;; ROTL32(x, n) of Book I: the low word of x doubled (x[32:63] || x[32:63])
;; and rotated left by n, as 64 bits
(defmacro rotl32x (x n)
  (let ((r (gensym "R")))
    `(let ((,r (rotl 32 ,x ,n))) (logior (ash ,r 32) ,r))))

;;; register files

;; Inside the ISA the registers are core's forms ((reg gpr n), (reg0 gpr n),
;; (reg fpr n), (reg vr n), (set-reg ...); docs/norm.md, state.lisp's
;; DEFREGS). deprecated: GPR, FPR and VR stay for code outside an
;; instruction (tests, harnesses), which has no ISA in scope.
(defmacro gpr (n) `(aref (ppu-gpr cpu) ,n))
(defmacro fpr (n) `(aref (ppu-fpr cpu) ,n))
(defmacro vr (n) `(aref (ppu-vr cpu) ,n))

;;; CR: 8 fields of 4 bits, CR0 in the most significant nibble, each field
;;; LT GT EQ SO from its most significant bit down: MSB-0 conveniences over
;;; the CRF fields

;; CR bit i, MSB-0 (0 = CR0[LT])
(defmacro cr-bit (i) `(reg-field cr crb ,i))
(defmacro set-cr-bit (i v) `(set-reg-field cr (crb ,i) ,v))
(defmacro cr-field (n) `(reg-field cr crf ,n))
(defmacro set-cr-field (n v) `(set-reg-field cr (crf ,n) ,v))

;;; XER (64-bit, PowerPC layout): SO = bit 32, OV = 33, CA = 34 (MSB-0),
;;; the string byte count in bits 57..63: its fields (state.lisp)

(defmacro xer-so () `(reg-field xer so))
(defmacro xer-ov () `(reg-field xer ov))
(defmacro xer-ca () `(reg-field xer ca))
(defmacro xer-count () `(reg-field xer count))
(defmacro set-xer-ca (v) `(set-reg-field xer ca ,v))
;; OV <- v; SO <- SO | v
(defmacro set-xer-ov (v)
  (let ((o (gensym "OV")))
    `(let ((,o ,v))
       (set-reg-fields xer ov ,o so (logior (reg-field xer so) ,o)))))

;; a CR field value from a comparison: LT GT EQ, and SO copied from XER
(defmacro cmp-field (lt gt)
  (let ((l (gensym "LT")) (g (gensym "GT")))
    `(let ((,l ,lt) (,g ,gt))
       (logior (ash (b2i ,l) 3) (ash (b2i ,g) 2)
               (ash (b2i (not (or ,l ,g))) 1) (xer-so)))))

;; CR field bf <- signed / unsigned comparison of a and b
(defmacro set-cr-cmps (bf a b)
  (let ((x (gensym "A")) (y (gensym "B")))
    `(let ((,x ,a) (,y ,b)) (set-cr-field ,bf (cmp-field (< ,x ,y) (> ,x ,y))))))

;; CR0 <- the result v, signed XLEN bits, compared with 0 (record forms, Rc = 1)
(defmacro update-cr0 (v) `(set-cr-cmps 0 (xsext ,v) 0))

;; the record-form tail every Rc instruction shares
(defmacro rc-cr0 (v) `(when (= rc 1) (update-cr0 ,v)))


