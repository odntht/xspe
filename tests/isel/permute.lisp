;;;; permute.lisp - the byte gathers and moves of src/isel/permute.lisp, read from the semantics of two hosts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For x86-64 and A64, from their tiles alone: the gather forms (no form is named), and each form's lane
;;;; tables checked against the old way, the control put in the whole body and the result byte read off it
;;;; (lanes 0, 7 and 15, every control byte). Then the control of two goals: a 128-bit byte swap, and a
;;;; quadword shifted down 3 bytes (its top bytes 0).
;;;; Then the moves by an immediate or by none, for some goals, and goals and counts read from expressions.

(in-package :isel)

(defun perm-test-fresh (body)
  "BODY with the parameters of its lane lambda renamed, so that a parameter of the tile that has the same
   name (A64's TBL reads S1 as its lane S1) is put in only where it is the tile's"
  (let ((p (vmap-parts body)))
    (if p
        (let ((new (loop for q in (second p) for i from 0 collect (intern (format nil "%LANE~D" i) :isel))))
          `(vmap ,(first p) (lambda ,new ,(sublis (mapcar #'cons (second p) new) (third p))) ,@(fourth p)))
        body)))

(defun perm-test-whole-code (gf k v)
  "the code of gather form GF's result byte K with control byte V in lane K, read off its whole body"
  (let* ((tl (first gf))
         (body (dag-subst (ash v (* 8 k)) (third gf) (perm-test-fresh (getf tl :body))))
         (b (catch 'not-lanes
              (let ((*lane-field-memo* (make-hash-table :test 'eq)))
                (simp (perm-body-byte body k (second gf)))))))
    (or (perm-code b (second gf)) +perm-other+)))

(defun perm-test-control (gf goal binding)
  (let ((c (perm-control gf goal binding))) (if c (format nil "#x~32,'0X" c) "none")))

(defun perm-test-host (name gfs)
  "print the gather forms GFS, their check and their controls"
  (let ((swap (loop for k below 16 collect (- 15 k)))
        (shift (perm-goal '(ash (wrap 128 q) -24)))
        (pack (loop for k below 16 collect (* 2 k))))
    (format t "~A: gather forms~{ ~(~A~)~}~%" name (mapcar (lambda (g) (getf (first g) :op)) gfs))
    (dolist (gf gfs)
      (format t "  ~(~A~): data ~(~{~A~^ ~}~), control ~(~A~); lanes 0, 7, 15 against the whole body: ~D of 768 differ~%"
              (getf (first gf) :op) (second gf) (third gf)
              (loop for k in '(0 7 15)
                    sum (loop for v below 256
                              count (/= (perm-test-whole-code gf k v) (svref (fourth gf) (+ (* 256 k) v))))))
      (format t "    byte swap: ~A~%    shifted down 3 bytes ~S: ~A~%    even bytes of two: ~A~%"
              (perm-test-control gf swap '(0 0)) shift (perm-test-control gf shift '(0 :zero)) (perm-test-control gf pack '(0 1))))))

;; of x86-64 the forms with SHUFB in their names (the others depend on the build CPU), and a gather of two registers
;; as VPERMI2B is one, its tile written here as only a build CPU with AVX-512 VBMI has it
(perm-test-host "x86-64" (remove-if-not (lambda (g) (search "SHUFB" (symbol-name (getf (first g) :op)))) (perm-gather-forms (x86-tiles))))
(perm-test-host "two registers"
                (perm-gather-form '(:op two-tables :rkind :v128 :params (idx a b) :okinds (:v128 :v128 :v128)
                                    :body (vmap 8 (lambda (c) (if (= (bit-field c 4 1) 1) (lane-le 8 b (bit-field c 0 4))
                                                                  (lane-le 8 a (bit-field c 0 4))))
                                           idx))))
(perm-test-host "A64" (remove-if-not (lambda (g) (eql 0 (search "tb" (getf (first g) :op)))) (perm-gather-forms (a64-neon-tiles))))

;; The moves by an immediate or by none (PERM-MOVE-FORMS), from the same tiles: for each goal, the forms that
;; give it with their binding (a goal operand, or 0) and the lowest immediate. x86-64: the SSE forms only
;; (the VEX and EVEX ones depend on the build CPU); A64: some of its permutes.
(defun perm-test-moves (name tiles keep goals)
  (let ((tiles (remove-if-not keep tiles)))
    (format t "~A: ~D move forms~%" name (length (perm-move-forms tiles)))
    (loop for (what . pairs) in goals
          for goal = (mapcar (lambda (g) (if g (+ (* 16 (car g)) (cdr g)) +perm-zero+)) pairs)
          do (format t "  ~A:~{ ~A~}~%" what
                     (or (mapcar (lambda (c) (format nil "~(~A~)~(~S~)#~D" (getf (first (first c)) :op) (second c) (third c)))
                                 (perm-move-candidates tiles goal (1+ (loop for g in pairs when g maximize (car g)))))
                         '("none"))))))

(defparameter *perm-test-goals*
  (list (cons "dword 0 splatted" (loop for k below 16 collect (cons 0 (mod k 4))))
        (cons "down 3 bytes" (loop for k below 16 collect (and (< (+ k 3) 16) (cons 0 (+ k 3)))))
        (cons "rotated 4 bytes" (loop for k below 16 collect (cons 0 (mod (+ k 4) 16))))
        (cons "quadwords swapped" (loop for k below 16 collect (cons 0 (mod (+ k 8) 16))))
        (cons "low bytes zero-extended" (loop for k below 16 collect (and (evenp k) (cons 0 (floor k 2)))))
        (cons "low bytes of two interleaved" (loop for k below 16 collect (cons (mod k 2) (floor k 2))))
        (cons "even bytes of two" (loop for k below 16 collect (cons (floor k 8) (* 2 (mod k 8)))))
        (cons "a dword put into another" (loop for k below 16 collect (if (<= 4 k 7) (cons 1 (+ k 4)) (cons 0 k))))
        (cons "a byte swap" (loop for k below 16 collect (cons 0 (- 15 k))))))

(perm-test-moves "x86-64" (x86-tiles)
                 (lambda (tl) (and (symbolp (getf tl :op)) (not (char-equal (char (symbol-name (getf tl :op)) 0) #\V))))
                 *perm-test-goals*)
(perm-test-moves "A64" (a64-neon-tiles)
                 (lambda (tl) (and (stringp (getf tl :op))
                                   (some (lambda (s) (eql 0 (search s (getf tl :op))))
                                         '("zip1-" "uzp1-" "trn1-" "ext-" "rev64-" "ushll-"))))
                 *perm-test-goals*)

;; Goals read from expressions: a lane map over the lanes' indexes from the top (VMX's merge of low halves), the
;; low halves of wider lanes (its pack), a splatted byte, and the maps of a funnel shift by each count, of its two
;; operands. Then a count as the byte that holds it: a field, a negation, the low bits of another value.
(let ((*print-pretty* nil) (*uwidth-leaf* (lambda (x) (and (consp x) (eq (car x) :reg) 128)))
      (*range-leaf* nil)
      (top (lambda (w) (loop for i below (floor 128 w) sum (ash (- (floor 128 w) 1 i) (* w i))))))
  (flet ((goal (what x) (format t "~A: ~S~%" what (multiple-value-list (perm-goal x)))))
    (goal "a merge by index from the top"
          (perm-lane-gather-bytes `(vmap 32 (lambda (l) (if (evenp l) (lane-le 32 (:reg 1) (- 3 (ash l -1))) (lane-le 32 (:reg 2) (- 3 (ash l -1)))))
                                         ,(funcall top 32))))
    (goal "a pack of wider lanes"
          (perm-lane-gather-bytes `(vmap 16 (lambda (l) (if (< l 4) (wrap 16 (lane-le 32 (:reg 1) (- 3 l))) (wrap 16 (lane-le 32 (:reg 2) (- 7 l)))))
                                         ,(funcall top 16))))
    (goal "a byte splatted" '(vsplat 8 (bit-field (:reg 1) 96 8))))
  (let ((n '(wrap 4 (:slot sa))))
    (multiple-value-bind (maps ops)
        (perm-maps-by-count `(if (= ,n 0) (:reg 1) (logior (ash (:reg 1) (- (* 8 ,n))) (ash (logand (:reg 2) (1- (ash 1 (* 8 ,n)))) (- 128 (* 8 ,n))))) n)
      (format t "a funnel shift: ~D maps of ~S, by 0 ~S, by 5 ~S~%" (length maps) ops (cdr (assoc 0 maps)) (cdr (assoc 5 maps)))))
  (dolist (n '((bit-field (ash (:reg 1) -96) 3 4) (wrap 5 (- (bit-field (:reg 1) 96 32))) (logand (+ (:slot a) (:slot b)) 15)
               (bit-field (:reg 1) 101 4)))
    (format t "count ~S: ~S~%" n (multiple-value-list (perm-count-byte n)))))
