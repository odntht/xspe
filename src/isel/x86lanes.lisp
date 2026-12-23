;;;; x86lanes.lisp - the dword lanes of the build class's vector forms as an isel host (:x86-lanes), for grv's back end grvx64.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The build's class (x86class.lisp) says which forms: AVX2's ymm ones, or the 128-bit VEX or legacy SSE
;;;; ones, each its own lane body (GRVX64-TILES; x86vec.lisp reads them, X86-YMM-TILES and X86-LANE-BODY),
;;;; priced by its own cost (docs/cost.md). A bool is a mask on these lanes (:bool-mask: a compare gives 0 or ~0, a
;;;; blend reads the top bit). grvrules.lisp matches each integer kind on it and proves the plan by SAT, as
;;;; it does for gen 9 (cmake/grvx64.lisp writes the file; grvx64.lisp's DEFINE-GRVX64-PLANS turns it into
;;;; the emitter's switch). The f32 kinds are not read here: grvx64.lisp declares their sequences.

(in-package :isel)

;;; ---- build time: the lanes of the forms as tiles

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grvx64-tiles))

  (defun grvx64-float-body-p (body)
    (mentions-p body '(fadd fsub fmul ffma fdiv fsqrt funord flt fle feq int-to-f fcvt-to-int fround-int fcvt)))

  (defvar *grvx64-tiles* nil)

  (defun grvx64-lane-tile (f params body lanes)
    "a dword-lane tile of form F from its PARAMS, lane BODY and LANES"
    (let ((ops (isa.x86:x86f-operands f)))
      (list :op (isa.x86:x86f-name f) :rkind :u32 :params params
            :okinds (mapcar (lambda (p) (if (x86-imm-operand-p (find p ops :key #'first))
                                            (list :imm 8 :zext) :u32))
                            params)
            :body (canon (let-inline (explicit-conditions body))) :lanes lanes)))

  (defun grvx64-tiles ()
    "the dword-lane tiles of the build class's integer forms, each form's own lane body: for :ymm those of
     X86-YMM-TILES; for a 128-bit class (:xmm-vex its VEX.128 forms, :xmm-sse its legacy SSE forms) those
     X86-LANE-BODY reads; a tile's lanes :u32, an immediate as it is"
    (or *grvx64-tiles*
        (setq *grvx64-tiles*
              (let* ((class (grvx64-class)) (ymm (eq class :ymm)) (vex (eq class :xmm-vex)) (out nil) (seen nil))
                (flet ((add (f params body)
                         (when (and params (not (grvx64-float-body-p body)) (not (and (not ymm) (member body seen :test #'equal))))
                           (push body seen)
                           (push (grvx64-lane-tile f params body (if ymm 8 4)) out))))
                  (if ymm
                      (dolist (tl (x86-ymm-tiles))
                        (let ((l (assoc 32 (getf tl :lanes))))
                          (when l (add (isa.x86::x86-form-named (getf tl :op)) (second l) (third l)))))
                      (dolist (f (isa.x86:x86-form-list))
                        (when (and (eql (isa.x86:x86f-vlen f) 128) (null (isa.x86:x86f-unread f)) (isa.x86:x86f-body f)
                                   (eq vex (char= (char (symbol-name (isa.x86:x86f-name f)) 0) #\V))
                                   (eq vex (and (member :avx (isa.x86::x86f-cpuid f)) t))
                                   (grvx64-usable-p (isa.x86:x86f-name f)))
                          (multiple-value-bind (params body) (x86-lane-body f 32) (add f params body))))))
                (nreverse out)))))

  ;; Other spellings of a kind on masks (what :bool-mask makes of it, GRV-MASK-LAMBDA), each proved equal to
  ;; it (GRV-HOST-KIND-PLANS): the cover takes a spelling whose shape its tiles have. They are identities of
  ;; the core vocabulary on 32-bit lanes: ~a is a ^ ~0, a /= b is not a = b, a < b unsigned is the signed
  ;; compare of both with the top bit flipped, a <= b is not b < a, select is a blend on the mask's top bit
  ;; (or the bits of A where the mask is ~0, B's where it is 0)
  (defun grvx64-spellings (name)
    "the other spellings of kind NAME on masks: lambda bodies over its operands"
    (let ((ones #xFFFFFFFF))
      (cond ((string= name "not") `((logxor a ,ones)))
            ((string= name "ne") `((logxor (if (= a b) ,ones 0) ,ones)))
            ((string= name "ult") `((if (> (sext 32 (logxor b #x80000000)) (sext 32 (logxor a #x80000000))) ,ones 0)))
            ((string= name "ule") `((logxor (if (> (sext 32 (logxor a #x80000000)) (sext 32 (logxor b #x80000000))) ,ones 0) ,ones)))
            ((string= name "sle") `((logxor (if (> (sext 32 a) (sext 32 b)) ,ones 0) ,ones)))
            ;; or, as a mask is 0 or ~0, b ^ ((b ^ a) & c) (SSE2: no blend)
            ((string= name "select") `((if (= (bit-field c 31 1) 0) b a) (logxor b (logand (logxor b a) c))))
            ((string= name "bnot") `((logxor a ,ones)))
            (t nil))))

  (defun grvx64-tile-cost (op kind)
    "the form's price in the build's cost model (docs/cost.md)"
    (declare (ignore kind))
    (or (isa.x86::x86-form-cost-units op) 1000))

  (defun grvx64-leaf-p (expr kind leaves)
    "a lane of an operand, or a constant (broadcast into a register)"
    (and (member kind '(:u32 :bool)) (or (member expr leaves) (integerp expr))))

  (defun grvx64-operand-value (kind x)
    (if (eq kind :u32) `(wrap 32 ,x) x))

  (register-host-bytes :x86-lanes 'isa.x86::x86 isa.x86::*x86-forms*)
  (define-isel-host :x86-lanes
    :tiles grvx64-tiles :leaf-p grvx64-leaf-p :cost grvx64-tile-cost :operand grvx64-operand-value
    :bool-mask t :partial t :spellings grvx64-spellings))
