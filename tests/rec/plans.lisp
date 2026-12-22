;; How the emitter computes a variant's plans (src/rec/gen.lisp), on plans made here with the PPU's map and
;; its 8 general scratch registers: which repeated subplans it computes once, the order of a form's operands
;; and of the writes, and no read of guest memory made twice.
(in-package :rec)

(defun op-node (op &rest children)
  (let ((tile (or (isel::x86-tile-of op) (error "no x86 tile ~S" op))))
    (list* :op op (getf tile :rkind) (getf tile :okinds) children)))

(defun form-heads (forms head)
  "the second element of every (HEAD x ...) in FORMS, in order"
  (let ((out nil))
    (labels ((walk (f) (when (consp f)
                         (if (eq (car f) head) (push (second f) out) (mapc #'walk f)))))
      (walk forms))
    (nreverse out)))

(let ((*print-pretty* nil) (isel::*prove-isa* 'isa.ppc::ppu))
  ;; 1. a rotate in the two branches of a static choice: the emitter writes one branch, so nothing repeats and
  ;;    nothing is held for the other; the same rotate before the choice and in a branch is computed once
  (let* ((rol (op-node 'isa.x86::rol.r/m64.imm8 '(:leaf (:reg isa.ppc::rs)) '(:leaf 3)))
         (exclusive (list :static '(= isa.ppc::mb 0)
                          (op-node 'isa.x86::and.r/m64.r64 rol '(:leaf 255))
                          (op-node 'isa.x86::and.r/m64.r64 rol '(:leaf 65535))))
         (on-a-path (op-node 'isa.x86::or.r/m64.r64 rol
                             (list :static '(= isa.ppc::mb 0) (op-node 'isa.x86::and.r/m64.r64 rol '(:leaf 255)) '(:leaf 0)))))
    (dolist (c (list (cons "the rotate in each branch of a static choice" exclusive)
                     (cons "the rotate before the choice and in a branch" on-a-path)))
      (let ((writes (list (cons '(:gpr isa.ppc::ra) (cdr c)))))
        (format t "~A: shared ~A, pins ~D~%" (car c)
                (if (variant-share-need writes) "yes" "no")
                (length (form-heads (gen-variant writes) 'rec-pin))))))
  ;; 1b. the rotate twice in each of the two branches: computed once in each, and held there; with one definition for
  ;;     both, the second branch computed it at each reader and held more registers than its count (the VU's MUL)
  (let* ((rol (op-node 'isa.x86::rol.r/m64.imm8 '(:leaf (:reg isa.ppc::rs)) '(:leaf 3)))
         (twice (lambda (a b) (op-node 'isa.x86::or.r/m64.r64 (op-node 'isa.x86::and.r/m64.r64 rol (list :leaf a))
                                       (op-node 'isa.x86::and.r/m64.r64 rol (list :leaf b)))))
         (writes (list (cons '(:gpr isa.ppc::ra)
                             (list :static '(= isa.ppc::mb 0) (funcall twice 255 3840) (funcall twice 15 240)))))
         (emit (gen-variant writes)))
    (format t "the rotate twice in each branch of a static choice: shared ~A, rotates ~D, pins ~D~%"
            (if (variant-share-need writes) "yes" "no")
            (count 'isa.x86::rol.r/m64.imm8 (append (form-heads emit 'rec-form-exact) (form-heads emit 'x86-form-index)))
            (length (form-heads emit 'rec-pin))))
  ;; 1c. a value is held only where a reader comes: the rotate read again in one branch of a choice alone is pinned
  ;;     under that choice, and the rotate twice in one branch and once in the other has one pin, in the first
  (let* ((rol (op-node 'isa.x86::rol.r/m64.imm8 '(:leaf (:reg isa.ppc::rs)) '(:leaf 3)))
         (and-with (lambda (c) (op-node 'isa.x86::and.r/m64.r64 rol (list :leaf c))))
         (choice '(= isa.ppc::mb 0)))
    (dolist (c (list (cons "the rotate before the choice and in a branch"
                           (op-node 'isa.x86::or.r/m64.r64 rol (list :static choice (funcall and-with 255) '(:leaf 0))))
                     (cons "the rotate twice in one branch, once in the other"
                           (list :static choice (op-node 'isa.x86::or.r/m64.r64 (funcall and-with 255) (funcall and-with 3840))
                                 (funcall and-with 15)))))
      (let ((emit (gen-variant (list (cons '(:gpr isa.ppc::ra) (cdr c))))) (under nil))
        (labels ((walk (f) (when (consp f)
                             (when (and (eq (car f) 'when) (form-heads (cddr f) 'rec-pin)) (push (second f) under))
                             (mapc #'walk f))))
          (walk emit))
        (format t "~A: pins ~D, under ~S~%" (car c) (length (form-heads emit 'rec-pin)) under))))
  ;; 1d. ten values that two writes read: six each the one before or'ed with its rotate, four rotates. The map's
  ;;     registers do not hold ten, and as trees they fit, each of the six computed twice for the next: the variant is
  ;;     written with the spill, each value once, not as the trees that fit (the PPU's fcmpu was 2543 host instructions)
  (let* ((six (let ((v '(:leaf (:reg isa.ppc::rs))))
                (loop for i from 1 to 6
                      collect (setq v (op-node 'isa.x86::or.r/m64.r64 v (op-node 'isa.x86::rol.r/m64.imm8 v (list :leaf i)))))))
         (ten (append six (loop for i from 1 to 4 collect (op-node 'isa.x86::rol.r/m64.imm8 '(:leaf (:reg isa.ppc::rb)) (list :leaf i)))))
         (writes (list (cons '(:gpr isa.ppc::ra) (reduce (lambda (a b) (op-node 'isa.x86::add.r/m64.r64 a b)) ten))
                       (cons '(:gpr isa.ppc::rt) (reduce (lambda (a b) (op-node 'isa.x86::xor.r/m64.r64 a b)) ten))))
         (*rec-gen-spill-slots* 16))
    (multiple-value-bind (order ordered fits plan) (writes-order writes)
      (declare (ignore order))
      (let ((emit (gen-variant writes)))
        (format t "ten values that two writes read: as trees they fit ~A, ~D operations, each once ~D; written ~A, ~D forms~%"
                (if (some (lambda (o) (with-operand-order (o) (writes-trees-fit-p ordered))) *operand-orders*) "yes" "no")
                (writes-op-count writes) (writes-op-count writes t)
                (cond ((not fits) "in no way") ((null plan) "as trees") ((getf (cdr plan) :spill) "with the spill") (t "shared"))
                (length (append (form-heads emit 'rec-form-exact) (form-heads emit 'x86-form-index)))))))
  ;; 1e. forty static choices, both branches of each reading the next: the count walks each choice once (a walk for
  ;;     each path to it would be 2^40)
  (let ((p '(:leaf (:reg isa.ppc::rs))))
    (dotimes (i 40)
      (setq p (list :static (list '= 'isa.ppc::rb i) (op-node 'isa.x86::rol.r/m64.imm8 p '(:leaf 1)) (op-node 'isa.x86::rol.r/m64.imm8 p '(:leaf 2)))))
    (let ((writes (list (cons '(:gpr isa.ppc::rt) p))))
      (format t "forty nested choices: ~D operations on a path as trees, each once ~D~%" (writes-op-count writes) (writes-op-count writes t))))
  ;; 2. c1 + (c2 + (... + (c9 + c10))), each constant in a register: with each form's operands in the tile's
  ;;    order every left operand is held while the rest is computed, 10 registers; the heaviest first, 2
  (let* ((chain (let ((p '(:leaf 10)))
                  (loop for c from 9 downto 1 do (setq p (op-node 'isa.x86::add.r/m64.r64 (list :leaf c) p)))
                  p))
         (writes (list (cons '(:gpr isa.ppc::rt) chain))))
    (format t "the map's general scratch registers: ~D~%" +rec-nscratch+)
    (format t "a chain of 9 additions of constants, in the tiles' order: ~D registers; the heaviest first: ~D~%"
            (with-operand-order (nil) (writes-temps writes)) (with-operand-order (:i64) (writes-temps writes)))
    (multiple-value-bind (order ordered fits) (writes-order writes)
      (declare (ignore ordered))
      (format t "it fits: ~A, in the order ~S~%" (if fits "yes" "no") order))
    (multiple-value-bind (emit count) (gen-variant writes)
      (format t "the constants loaded in the order ~{~D~^ ~}~%" (mapcar #'third (form-heads emit 'rec-const-in)))
      (format t "what the count pass says it takes: ~S~%" count)))
  ;; 3. a load of guest memory read twice on a path: as trees it would be read twice, so the variant is
  ;;    emitted shared, the load once; once in each branch of a static choice it is read once
  (let* ((load (op-node '(:mem isa.x86::movbe.r32.m32) '(:leaf (:reg isa.ppc::ra))))
         (twice (list (cons '(:gpr isa.ppc::rt)
                            (op-node 'isa.x86::or.r/m64.r64 load (op-node 'isa.x86::add.r/m64.imm32 load '(:leaf 1))))))
         (exclusive (list (cons '(:gpr isa.ppc::rt)
                                (list :static '(= isa.ppc::rb 0) load (op-node 'isa.x86::add.r/m64.imm32 load '(:leaf 1)))))))
    (format t "a load twice on a path, as trees, reads guest memory twice: ~A; emitted shared: ~A, loads ~D~%"
            (if (trees-reread-p twice) "yes" "no") (if (variant-share twice) "yes" "no")
            (length (form-heads (gen-variant twice) 'rec-x86-mem)))
    (format t "a load in each branch of a static choice, as trees, reads guest memory twice: ~A~%"
            (if (trees-reread-p exclusive) "yes" "no")))
  ;; 4. the orders of the writes tried: as given, then the writes before the stores reversed (each plan runs
  ;;    before any commit); the stores stay last
  (let ((writes (list (cons '(:gpr isa.ppc::rt) '(:leaf 1)) (cons '(:gpr isa.ppc::ra) '(:leaf 2))
                      (cons '(:store) '(:leaf 3)))))
    (format t "the write orders tried:~{ ~S~}~%" (mapcar (lambda (ws) (mapcar #'car ws)) (write-orders writes))))
  ;; 5. a scalar float form on general registers (:xmm form): each float operand moved into an XMM temporary,
  ;;    the form, the result moved back to a general register; an XMM register per float operand counted, one
  ;;    for a form of an integer operand only
  (dolist (c (list (list "FPR <- FPR + FPR, vaddsd on general registers" '(:fpr isa.ppc::frt)
                         (op-node '(:xmm isa.x86::vaddsd.xmm.xmm.xmm/m64) '(:leaf (:fpr isa.ppc::fra))
                                  '(:leaf (:fpr isa.ppc::frb))))
                   (list "FPR <- a GPR as a double toward zero, vcvtsi2sd {rz-sae}" '(:fpr isa.ppc::frt)
                         (op-node '(:xmm isa.x86::vcvtsi2sd.xmm.xmm.r64.rz-sae) '(:leaf (:reg isa.ppc::rb))))))
    (let ((writes (list (cons (second c) (third c)))))
      (format t "~A: ~D general and ~D XMM registers; forms~{ ~(~A~)~}~%" (first c)
              (writes-temps writes :i64) (writes-temps writes :v128)
              (form-heads (gen-variant writes) 'rec-form-exact))))
  ;; 6. the same XMM registers where the form's value is shared: read twice, it is computed once, in as many
  (let* ((sum (op-node '(:xmm isa.x86::vaddsd.xmm.xmm.xmm/m64) '(:leaf (:fpr isa.ppc::fra)) '(:leaf (:fpr isa.ppc::frb))))
         (writes (list (cons '(:gpr isa.ppc::rt)
                             (op-node 'isa.x86::or.r/m64.r64 sum (op-node 'isa.x86::add.r/m64.imm32 sum '(:leaf 1))))))
         (sh (variant-share-need writes)))
    (format t "a float form's value read twice: shared ~D general and ~D XMM registers, as trees ~D and ~D~%"
            (getf (cdr sh) :temps) (getf (cdr sh) :vtemps) (writes-temps writes :i64) (writes-temps writes :v128)))
  ;; 7. a variant's guards worked out: seven nested choices on a lane of a constant, the last with no plan where it
  ;;    holds, in front of them "is RA 0?". The search's guard for each path is one for each case that fails
  (let* ((fields '((isa.ppc::ra 16 5) (isa.ppc::bfa 18 3))) (lane '(lane-le 8 #xF0E1B2D3C4A59687 isa.ppc::bfa)) (p nil))
    (setq p (list :static (list '> lane #xE0) nil '(:leaf 1)))
    (dotimes (i 6) (setq p (list :static (list '= (list 'bit-at lane i) 1) (op-node 'isa.x86::rol.r/m64.imm8 p '(:leaf 1)) (op-node 'isa.x86::rol.r/m64.imm8 p '(:leaf 2)))))
    (setq p (list :static '(= isa.ppc::ra 0) p '(:leaf 2)))
    (let* ((guards (isel::plan-static-guards p)) (new (guards-worked-out guards fields)) (differ 0))
      (flet ((conses (x) (labels ((n (x) (if (consp x) (+ 1 (n (car x)) (n (cdr x))) 0))) (n x)))
             (holds (gs) (eval `(function (lambda (isa.ppc::ra isa.ppc::bfa) (declare (ignorable isa.ppc::ra isa.ppc::bfa)) (and ,@gs))))))
        (let ((a (holds guards)) (b (holds new)))
          (dotimes (ra 32) (dotimes (bfa 8) (unless (eq (not (funcall a ra bfa)) (not (funcall b ra bfa))) (incf differ)))))
        (format t "guards of nested choices: ~D of ~D conses, worked out ~D of ~D: ~(~S~); ~D of 256 values answered otherwise~%"
                (length guards) (conses guards) (length new) (conses new) new differ)
        (format t "fewer than ~D stay as they are: ~A; with a guard on what is no field: ~A~%" *variant-guards-most*
                (let ((few (subseq guards 0 9))) (if (eq (guards-worked-out few fields) few) "yes" "no"))
                (let ((more (cons '(= isel::pc 4) guards))) (if (eq (guards-worked-out more fields) more) "as they are" "changed")))))))
