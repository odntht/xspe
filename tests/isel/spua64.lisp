;;;; The SPU on the A64 table through the generic front (src/isel/front.lisp, a64vec.lisp, spua64.lisp):
;;;; its 128-bit registers in derived NEON tiles, its local store as a declared space (DEFMEM :space 18 :slot),
;;;; every covering checked on concrete samples against the SPU interpreter, proved by SAT, every emitted A64
;;;; derived tile verified through encode/decode round-trip, and mutant plans refuted.
(in-package :isel)

(defun show (what r)
  (let ((*print-pretty* nil))
    (format t "~A: ~(~A~)~%" what (car r))))

(defun spu-a64-sample-word (tl)
  (let* ((insn (find-insn 'isa.a64::a64 (getf tl :insn)))
         (w (insn-match insn))
         (fields (getf tl :fields))
         (fixed (getf tl :fixed))
         (same (getf tl :same))
         (exprs (getf tl :exprs))
         (bits (getf tl :bits))
         (vals (loop for k in (getf tl :okinds) for idx from 1
                     collect (if (consp k) 1 (+ 2 idx))))
         (by-field (loop for f in fields for v in vals collect (cons f v)))
         (set-fields nil))
    (flet ((put-field (f v)
             (let ((fi (find (symbol-name f) (insn-fields insn)
                             :key (lambda (x) (symbol-name (first x))) :test #'string=)))
               (unless fi (error "tile ~A: ~S has no field ~S" (getf tl :op) (getf tl :insn) f))
               (setq w (logior w (ash (logand v (1- (ash 1 (third fi)))) (second fi))))
               (push (symbol-name f) set-fields))))
      (when (find "RD" (insn-fields insn) :key (lambda (x) (symbol-name (first x))) :test #'string=)
        (put-field 'isa.a64::rd 1))
      (loop for (f . v) in by-field
            unless (string= (symbol-name f) "RD")
              do (unless (find (symbol-name f) exprs :key (lambda (e) (symbol-name (car e))) :test #'string=)
                   (when (find (symbol-name f) (insn-fields insn)
                               :key (lambda (x) (symbol-name (first x))) :test #'string=)
                     (put-field f v))))
      (dolist (f (rest same))
        (put-field f (cdr (assoc (first same) by-field))))
      (dolist (e exprs)
        (put-field (car e) (eval (sublis by-field (cdr e)))))
      (loop for (f . v) in fixed do (put-field f v))
      (loop for (b . v) in bits
            do (setq w (logior (logandc2 w (ash 1 b)) (ash v b))))
      (dolist (fi (insn-fields insn))
        (unless (member (symbol-name (first fi)) set-fields :test #'string=)
          (error "tile ~A: unset field ~S on ~S" (getf tl :op) (first fi) (getf tl :insn))))
      w)))

(defun spu-a64-plan-ops (plan)
  (cond ((atom plan) nil)
        ((eq (car plan) :op)
         (cons (second plan) (mapcan #'spu-a64-plan-ops (cddddr plan))))
        ((eq (car plan) :seq)
         (mapcan #'spu-a64-plan-ops (cdr plan)))
        (t nil)))

;; 1. The local store as a declared space: an A64 flat base+addr access matches the SPU's wrapping space
;;    only where the access provably stays inside the 256 KiB space (aligned quadwords or below the end).
(show "an aligned quadword load is the host's, byte-swapped"
      (prove-same '(bswap 128 (smem-read 128 (logand (:reg a) #x3FFF0) 18))
                  '(bswap 128 (a64-smem 128 (wrap 18 (logand (:reg a) #x3FFF0)) 18))))
(show "a halfword load at any address (false: it wraps at the end)"
      (prove-same '(smem-read 16 (wrap 18 (:reg a)) 18) '(a64-smem 16 (wrap 18 (:reg a)) 18)))
(show "a halfword load below the last byte"
      (prove-same '(smem-read 16 (wrap 18 (:reg a)) 18) '(a64-smem 16 (wrap 18 (:reg a)) 18)
                  :assume '(< (wrap 18 (:reg a)) #x3FFFF)))
(show "a quadword load at any address (false)"
      (prove-same '(smem-read 128 (wrap 18 (:reg a)) 18) '(a64-smem 128 (wrap 18 (:reg a)) 18)))
(show "the local store is not the flat memory (false)"
      (prove-same '(smem-read 8 (wrap 18 (:reg a)) 18) '(le-mem 8 (wrap 18 (:reg a)))))
(show "one space is not another (false)"
      (prove-same '(a64-smem 8 (wrap 18 (:reg a)) 18) '(a64-smem 8 (wrap 18 (:reg a)) :wide)))
(show "an aligned quadword store"
      (prove-store-same '(smem-write 128 (logand (:reg a) #x3FFF0) (:reg b) 18)
                        '(a64-sstore 128 (wrap 18 (logand (:reg a) #x3FFF0)) (:reg b) 18)
                        :reg-width 128))
(show "a halfword store at any address (false)"
      (prove-store-same '(smem-write 16 (wrap 18 (:reg a)) (:reg b) 18)
                        '(a64-sstore 16 (wrap 18 (:reg a)) (:reg b) 18)))
(show "a store into another space (false)"
      (prove-store-same '(smem-write 8 (wrap 18 (:reg a)) (:reg b) 18)
                        '(a64-sstore 8 (wrap 18 (:reg a)) (:reg b) :wide)))

;; 2. Every SPU instruction the derived A64 tiles cover: plan, 8 samples of the whole state against
;;    the SPU interpreter, then SAT proof of every write. The plans are the auto pair's (spua64.lisp,
;;    AUTO-PAIR-PLANS), from the build's search cache when it has them for these inputs: a warm run skips
;;    the search.
(setq *spu-a64-tilings* (spu-a64-tilings))
(print-spu-a64 8)
(print-spu-a64-proofs)
(format t "spu -> a64 with no build model (the FPSCR's flags kept, as in an lle build): ~D of ~D instructions covered~%"
        (count-if (lambda (x) (first (cdr x))) *spu-a64-tilings*) (length (isa-insn-list 'isa.spu::spu)))

;; 3. A64 encoder/decoder round-trip on every derived tile emitted across all covered SPU -> A64 plans.
(let* ((ops (sort (remove-duplicates
                   (loop for entry in *spu-a64-tilings*
                         append (loop for v in (cdr entry)
                                      append (loop for wp in (third v)
                                                   append (remove-if-not #'stringp (spu-a64-plan-ops (cdr wp))))))
                   :test #'string=)
                  #'string<))
       (all (isa-insn-list 'isa.a64::a64))
       (bad 0))
  (dolist (op ops)
    (let* ((tl (a64-tile-of op))
           (word (spu-a64-sample-word tl))
           (want (getf tl :insn))
           (matches (loop for i in all
                          when (= (logand word (insn-mask i)) (insn-match i))
                            collect i))
           (best-pop (loop for i in matches maximize (logcount (insn-mask i))))
           (winners (loop for i in matches
                          when (= (logcount (insn-mask i)) best-pop)
                            collect (insn-name i))))
      (unless (and (= (length winners) 1) (eq (first winners) want))
        (incf bad)
        (format t "ENC MISMATCH ~A word=~8,'0X want=~S winners=~S~%" op word want winners))))
  (format t "emitted A64 derived tiles: ~D unique, ~D encode/decode mismatches~%" (length ops) bad))

;; 4. Mutants: one instruction's plan proved against another's meaning must be refuted.
(dolist (m '((isa.spu::a . isa.spu::sf) (isa.spu::ah . isa.spu::a) (isa.spu::and . isa.spu::or)
             (isa.spu::xor . isa.spu::andc) (isa.spu::ai . isa.spu::sfi) (isa.spu::andi . isa.spu::andhi)
             (isa.spu::brz . isa.spu::brnz) (isa.spu::il . isa.spu::ilh) (isa.spu::rotqmbyi . isa.spu::rotqbyi)
             (isa.spu::fsmbi . isa.spu::ilh) (isa.spu::mpy . isa.spu::mpyu) (isa.spu::absdb . isa.spu::avgb)
             (isa.spu::cgt . isa.spu::clgt)))
  (let ((v (second (assoc (car m) *spu-a64-tilings*))))
    (format t "~(~A~)'s plan as ~(~A~): ~(~A~)~%" (car m) (cdr m) (car (prove-spu-a64-variant (cdr m) v)))))

(with-isel-host ((isel-host :a64))
  (let ((*prove-isa* 'isa.spu::spu))
    (dolist (entry *spu-a64-tilings*)
      (dolist (v (cdr entry))
        (let ((want (writes-shared-cost (third v) #'write-kind)))
          (assert (and (integerp (first v)) (>= (first v) 0) (= (first v) want)) ()
                  "~(~A~): variant cost ~S /= shared cost ~S" (car entry) (first v) want))))))
