;; The spill's choice (gen.lisp, SPILL-SELECT) and the exact 0-1 placement on satcore.lisp
;; (src/rec/spillsat.lisp, src/isel/placesat.lisp) with SPILL-SELECT's order as constraints: on every variant of
;; rec_spill's input and of the SPU's plans (rec_bytes_spu's), in each write and operand order, at the map's scratch
;; registers and at each count between all the keys kept in the spill area and none. The two must choose the same
;; keys, with the same needs, and fail to fit together. The SPU's plans are spuglue.lisp's (*SPU-PLANS*), the
;; search of the fixture rec_bytes_spu_search: asked again here, under this file's digest, they are searched again
(in-package :rec)
(format t "the map's scratch registers: ~D general, ~D XMM~%" +rec-nscratch+ +rec-nvscratch+)

;; rec_spill's variant (tests/rec/spill.lisp): 20 values, each read twice, past the 16 XMM
(let* ((s (loop for i below 20
                collect (op-node 'isa.x86::pand.xmm.xmm/m128
                                 (if (< i 10) '(:leaf (:reg isa.spu::ra)) '(:leaf (:reg isa.spu::rb)))
                                 (list :leaf (+ #x30000 (mod i 10))))))
       (chain (lambda (xs) (reduce (lambda (a b) (op-node 'isa.x86::por.xmm.xmm/m128 a b)) xs)))
       (r (op-node 'isa.x86::pxor.xmm.xmm/m128 (funcall chain s) (funcall chain (reverse s))))
       (v (list 0 nil (list (cons '(:gpr isa.spu::rt) r)) nil)))
  (spill-check-say "rec_spill" (spill-check-plans (list (list 'isa.spu::a v)) 'isa.spu::spu)))
(spill-check-say "SPU" (spill-check-plans *spu-plans* 'isa.spu::spu))
;; each SPU instruction emitted alone (spuglue.lisp's emitters, as rec_spuenc and rec_bytes_spu write them):
;; the scratch registers it takes are at most what gen.lisp counts for it, the spill's chosen sets included
(defun spill-sample (name)
  (isa-encode 'spu name :rt 3 :ra 4 :rb 5 :rc 6 :i7 5 :i8 9 :i10 7 :i16 #x1234 :i18 #x2345 :ca 1 :sa 2))
(destructuring-bind (n eq below above spilling spilling-above)
    (spill-peak-check (remove 'isa.spu::stqd *spu-plans* :key #'car) 'isa.spu::spu
                      (lambda (name)
                        (setq *rec-pos* 0 *rec-insn-pc* #x100 *rec-insn-index* 0)
                        (rec-begin)
                        (rec-begin-insn)
                        (unless (rec-native (spill-sample name) t) (error "~A is not native" name))
                        (rec-pool-flush)))
  (format t "SPU emitters: ~D instructions, the registers they take equal to the count ~D, below it ~D, above it ~D~%"
          n eq below above)
  (format t "SPU emitters that keep a key in the spill area: ~D, above their count ~D~%" spilling spilling-above))
