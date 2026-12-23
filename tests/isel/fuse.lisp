;; DAG fusion cover and demanded-bit simplification
;; (src/isel/fusecore.lisp, src/isel/fuse.lisp):
;; 1. FUSE-COVER: tree fusion, shared-node no-duplication, 3-input LUT cut,
;;    source modifier.
;; 2. FUSE-SIMPLIFY-DEMANDED: dead inner wrap elimination, (lognot k) folding,
;;    redundant mask elimination, and exact preservation of unwrapped comparisons.
(in-package :isel)
(setq *print-pretty* nil)

;; 1. FUSE-COVER invariants
(let* ((imad-f (list '(:add (:mul (:pvar 0) (:pvar 1)) (:pvar 2)) 0 1.0 3 '(0 0 0) '(0 0 0) '(0 0 0) 0 0))
       (lut3-f (list nil 3 1.0 0 nil nil nil 0 0))
       ;; Single-use a*b+c -> cost 1.0
       (g-tree (list '(:var -1 -1 -1 0 0.0 -1 0 0)
                     '(:var -1 -1 -1 0 0.0 -1 0 0)
                     '(:var -1 -1 -1 0 0.0 -1 0 0)
                     '(:mul 0 1 -1 0 1.0 -1 0 0)
                     '(:add 3 2 -1 0 1.0 -1 1 0)))
       ;; Shared a*b used by both + and ^ -> cost 3.0 (no duplication)
       (g-shared (append g-tree (list '(:xor 3 2 -1 0 1.0 -1 1 0))))
       ;; 3-input 5-op logic cone -> collapses to 1 LUT3 (cost 1.0)
       (g-lut (list '(:var -1 -1 -1 0 0.0 -1 0 0)
                    '(:var -1 -1 -1 0 0.0 -1 0 0)
                    '(:var -1 -1 -1 0 0.0 -1 0 0)
                    '(:and 0 1 -1 0 1.0 -1 0 0)
                    '(:not 2 -1 -1 0 1.0 -1 0 0)
                    '(:xor 3 4 -1 0 1.0 -1 0 0)
                    '(:and 0 2 -1 0 1.0 -1 0 0)
                    '(:or  5 6 -1 0 1.0 -1 1 0))))
  (let ((r-tree (fuse-cover g-tree (list imad-f)))
        (r-shared (fuse-cover g-shared (list imad-f)))
        (r-lut (fuse-cover g-lut (list lut3-f))))
    (format t "fuse cover imad tree: ~D (absorbed ~A)~%"
            (round (first r-tree)) (= (svref (fourth r-tree) 3) 4))
    (format t "fuse cover imad shared: ~D (unabsorbed ~A)~%"
            (round (first r-shared)) (= (svref (fourth r-shared) 3) -1))
    (format t "fuse cover lut3 cone: ~D (absorbed ~A)~%"
            (round (first r-lut)) (= (svref (fourth r-lut) 3) 7))))

;; 2. FUSE-SIMPLIFY-DEMANDED: dead inner wraps, (lognot k), redundant mask, pinned exactness
(let ((s1 (fuse-simplify-demanded '(wrap 64 (+ (wrap 64 (sext 16 si)) (:reg isa.ppc::ra)))))
      (s2 (fuse-simplify-demanded '(wrap 64 (logand (:slot lr) (wrap 64 (lognot 3))))))
      (s3 (fuse-simplify-demanded '(wrap 64 (logand (wrap 32 (logand (:reg isa.ppc::ra) 16777215)) 65535))))
      (s4 (fuse-simplify-demanded '(if (< (+ (wrap 64 (:reg isa.ppc::ra)) 1) 5) (wrap 64 (+ (wrap 64 (:reg isa.ppc::rb)) 1)) 0)))
      (s5 (fuse-simplify-demanded '(wrap 64 (ash (wrap 64 (:reg isa.ppc::ra)) -1)))))
  (format t "simplify dead-inner-wrap: ~A~%"
          (equal s1 '(wrap 64 (+ (sext 16 si) (:reg isa.ppc::ra)))))
  (format t "simplify lognot-mask: ~A~%"
          (equal s2 '(wrap 64 (logand (:slot lr) -4))))
  (format t "simplify redundant-and-wrap: ~A~%"
          (equal s3 '(wrap 64 (logand (:reg isa.ppc::ra) 65535))))
  (format t "simplify preserves-exact-cmp: ~A~%"
          (equal s4 '(if (< (+ (wrap 64 (:reg isa.ppc::ra)) 1) 5) (wrap 64 (+ (:reg isa.ppc::rb) 1)) 0)))
  (format t "simplify preserves-rshift-wrap: ~A~%"
          (equal s5 '(wrap 64 (ash (wrap 64 (:reg isa.ppc::ra)) -1)))))

;; 2b. a left shift by a field or by a register's low bits, and a sign extension as a region of its own: each form,
;;     what the pass makes of it, and SAT's word that the two are the same for every input. The last four keep all
;;     they have: a right shift, a count of unknown sign, a bit above the region, a count that is a number
(let ((*print-pretty* nil) (*field-widths* '((sh . 5) (isa.ppc::ra . 5) (isa.ppc::rb . 5)))
      (*uwidth-leaf* (guest-uwidth-leaf-for 'isa.ppc::ppu))) ; a field's width, as a search has it
  (dolist (e '((wrap 64 (sext 32 (ash (wrap 32 (:reg isa.ppc::ra)) sh)))
               (wrap 32 (ash (wrap 32 (:reg isa.ppc::ra)) (wrap 5 (:reg isa.ppc::rb))))
               (sext 16 (+ (wrap 16 (:reg isa.ppc::ra)) (ash (wrap 32 (:reg isa.ppc::rb)) sh)))
               (wrap 32 (ash (wrap 32 (:reg isa.ppc::ra)) (- sh)))
               (wrap 32 (ash (wrap 32 (:reg isa.ppc::ra)) (- 7 sh)))
               (wrap 64 (ash (wrap 32 (:reg isa.ppc::ra)) sh))
               (wrap 32 (ash (:reg isa.ppc::ra) (wrap 5 (ash (:reg isa.ppc::rb) -3))))))
    (let ((d (fuse-simplify-demanded e)))
      (format t "~(~S~)~%  ~:[-> ~(~S~), ~(~A~)~;kept~]~%" e (equal d e) d (car (prove-same e d :fields *field-widths*))))))
