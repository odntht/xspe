;; The SPU as the recompiler's guest, as far as one instruction needs: the
;; glue rec_spuvec (the code run) and rec_spuenc (the bytes decoded) share.
;; Its emitters are isel's plans of the instructions it covers on the x86-64
;; table (isel_spux86). While isel has no plan for stqd, one store is
;; written here so that the space's emitter is checked all the same, on
;; stqd's word: rt's 16 bytes as the host has them, stored at the local
;; store address in ra's preferred word masked to a quadword. That is not
;; stqd's meaning; it is one (:smem form) store with its address computed.
;; With a plan of isel's for stqd (*real-store*) the tests run that instead,
;; against the interpreter.
(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (use-package :isa.spu :rec))

;;; ---- the SPU as the recompiler's guest, as far as one instruction needs ----------

(define-rec-space spu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (unless (boundp 'isel::*spu-glue-tilings*)
    (set 'isel::*spu-glue-tilings* nil))
  (defparameter *spu-glue-ready*
    (or (and (symbol-value 'isel::*spu-glue-tilings*) t)
        (isel:run-sharded-plans
         (list (list :key "spux86" :what "SPU -> x86-64" :isa 'isa.spu::spu :parts 4
                     :var 'isel::*spu-glue-tilings*
                     :search (lambda (part parts)
                               (isel:auto-pair-search 'isa.spu::spu :x86 :part part :parts parts))))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (when *spu-glue-ready*
    (defun op-node (op &rest children)
      (let ((tile (or (isel::x86-tile-of op) (error "no x86 tile ~S" op))))
        (list* :op op (getf tile :rkind) (getf tile :okinds) children)))

    (defparameter *store-variant*
      (list 0 nil
            (list (cons '(:store)
                        (op-node '(:smem isa.x86::movdqu.xmm/m128.xmm)
                                 '(:leaf (:reg isa.spu::rt))
                                 (op-node 'isa.x86::and.r/m64.imm32
                                          (op-node 'isa.x86::extractps.reg/m32.xmm.imm8 '(:leaf (:reg isa.spu::ra)) '(:leaf 3))
                                          '(:leaf #x3FFF0))
                                 '(:leaf 18))))
            nil)
      "the store written for this test (the header)")

    (defparameter *spu-plans* (rec-space-strip-filter-plans 'isa.spu::spu (symbol-value 'isel::*spu-glue-tilings*))
      "isel's SPU plans, kept once here (either by spufloat.lisp/spudouble.lisp or by run-sharded-plans)")

    (defparameter *real-store* (and (cdr (assoc 'isa.spu::stqd *spu-plans*)) t)
      "does isel cover stqd?")

    (defparameter *unfit*
      (loop for x in *spu-plans*
            when (and (cdr x) (notany (fits-on 'isa.spu::spu) (cdr x))) collect (car x))
      "the instructions isel covers whose plans fit the scratch registers in no variant: not native")

    (defparameter *tilings*
      (append (remove-if-not (lambda (x) (rec-say-unfit (find-insn 'spu (car x)) (cdr x))) *spu-plans*)
              (and (not *real-store*) (list (list 'isa.spu::stqd *store-variant*))))
      "the instructions with an emitter here, each with its variants")))


;; the interpreter's step a variant's fallback calls (gen.lisp's SEEDED-EMIT: the FPSCR's rounding modes
;; not the seed's): the word run as SPU-STEP runs it, 0 (it goes on to the next one)
(when *spu-glue-ready*
  (define-entry spu-glue-step "spu_glue_step" (cpu insn)
    (declare (type spu cpu) (type u32 insn))
    (with-isa (spu)
      (step-begin)
      (spu-execute cpu insn)
      (step-end))
    0)

  (defun rec-step-address (insn)
    (declare (type u32 insn) (ignore insn))
    (entry-address spu-glue-step))

  (define-rec-emitters :spu :isa spu :prefix rec :decode spu-decode :plans *tilings*))
