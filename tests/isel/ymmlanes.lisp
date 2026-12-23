;;;; ymmlanes.lisp - a plan of lanes on ymm registers (tile.lisp's VEC-WIDE-PLAN, x86vec.lisp's X86-YMM-TILES; isel_ymmlanes).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each integer form with a ymm one of its lanes: the smallest wide plan there is, its operands widened from an xmm's
;;;; lanes of half the width, the form once, the result narrowed, proved by SAT to be the form's lane body on each lane.
;;;; Then two lane maps the cover chooses for: one too short to pay for the way into a ymm and out, and one that is
;;;; not. Last, what holds a wrong table back: a widening form said to widen other lanes than it does makes a
;;;; plan as before, and the proof refuses it.

(in-package :isel)

(defun yl-plan (op okinds w)
  "the wide plan of the form OP on lanes of 2*W bits over A, B and C (an immediate: 3), or nil"
  (let* ((w2 (* 2 w)) (names (loop for k in okinds for v in '(a b c) when (lane-kind-width k) collect v))
         (lane (list* :op op (lane-kind w2) okinds
                      (loop for k in okinds for v in '(a b c) collect (list :leaf (if (lane-kind-width k) v 3))))))
    (with-isel-host ((isel-host :x86))
      (vec-wide-plan w lane (loop for v in names collect (cons v `(:leaf (:reg ,v)))) (x86-vec-width-tiles w2) (x86-ymm-tiles) *tile-cost*))))

(defun yl-says (plan guest)
  "is PLAN's value GUEST? -> :proved or another status"
  (car (prove-same guest (host-plan-expr plan (isel-host :x86)) :reg-width 128)))

(let ((*print-pretty* nil) (host (isel-host :x86)))
  (dolist (w '(8 16 32))
    (let ((seen nil) (proved 0) (other nil) (none nil))
      (dolist (tl (x86-vec-width-tiles (* 2 w)))
        (let ((op (getf tl :op)) (body (getf tl :body)))
          (unless (or (member op seen) (getf tl :finite) (getf tl :exact) (> (length (getf tl :params)) 3)
                      (notevery (lambda (k) (or (lane-kind-width k) (and (consp k) (eq (car k) :imm)))) (getf tl :okinds)))
            (push op seen)
            (let* ((plan (yl-plan op (getf tl :okinds) w)) (vars (loop for p in (getf tl :params) for v in '(a b c) collect (cons p v)))
                   (regs (loop for k in (getf tl :okinds) for v in '(a b c) when (lane-kind-width k) collect v))
                   (lane (sublis (loop for (p . v) in vars collect (cons p (if (member v regs) v 3))) body)))
              (if (null plan)
                  (push op none)
                  (let ((r (yl-says plan `(vmap ,w (lambda ,regs (wrap ,w ,lane)) ,@(mapcar (lambda (v) `(:reg ,v)) regs)))))
                    (if (eq r :proved) (incf proved) (push (list op r) other))))))))
      (format t "lanes of ~D bits in a ymm: ~D forms proved~@[, others ~(~S~)~]~@[; no ymm form: ~(~{~A~^ ~}~)~]~%"
              (* 2 w) proved (reverse other) (sort (mapcar #'symbol-name none) #'string<))))
  ;; the mean of two lanes, and six steps in a chain, each with a sum of more bits than a lane
  (let* ((one '(wrap 32 (ash (+ a b) -1))) (long 'a))
    (dotimes (k 6) (setq long `(wrap 32 (ash (+ (ash ,long 7) ,(if (evenp k) 'a 'b)) -5))))
    (with-isel-host (host)
      (dolist (body (list one long))
        (let ((guest `(vmap 32 (lambda (a b) ,body) (:reg a) (:reg b)))
              (*uwidth-leaf* (lambda (x) (and (consp x) (eq (car x) :reg) 128))))
          (multiple-value-bind (c plan) (cover (simp guest) :v128 '((:reg a) (:reg b)) (make-hash-table :test 'equal))
            (format t "~:[six steps~;one mean~]: cost ~D, ~:[xmm~;ymm~], ~S~%" (eq body one) c
                    (search ":V256" (format nil "~S" plan)) (yl-says plan guest)))))))
  ;; VPMOVZXWD said to widen lanes of 32 bits: as cheap as VPMOVZXDQ, and first
  (let* ((tiles (x86-ymm-tiles)) (op 'isa.x86::vpaddq.xmm.xmm.xmm/m128)
         (wrong (append (loop for tl in tiles when (eql (getf tl :widens) 16) collect (list* :widens 32 tl)) tiles))
         (*x86-made-tiles* (list (list* :ymm (cons isa.x86::*x86-form-list* (isa.x86:x86-host-features)) wrong)))
         (plan (yl-plan op '(:lane64 :lane64) 32)))
    (format t "a wrong widening: ~S~%" (yl-says plan '(vmap 32 (lambda (a b) (wrap 32 (+ a b))) (:reg a) (:reg b))))))

;; a kit asks for the tile of a form its plans name, with no list of tiles made: the list's own, and none is made for it
(let* ((op 'isa.x86::vpternlogd.ymm.ymm.ymm/m256.imm8) (tl (find op (x86-ymm-tiles) :key (lambda (x) (getf x :op))))
       (*x86-tiles* nil) (*x86-plan-tiles* nil) (*x86-made-tiles* nil) (alone (x86-tile-of op)))
  (format t "a tile alone: ~A, lists made for it: ~D~%"
          (if (and (equal (getf tl :lanes) (getf alone :lanes)) (equal (getf tl :okinds) (getf alone :okinds))) "the list's" "ANOTHER")
          (length *x86-made-tiles*)))
