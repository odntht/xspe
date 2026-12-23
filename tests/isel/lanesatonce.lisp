;;;; lanesatonce.lisp - a lane map done on all lanes at once is the map done lane by lane (isel_lanesatonce).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; LANES-AT-ONCE (src/core/vec.lisp) makes a body out of steps, each of which takes and gives one of two kinds of
;;;; 128-bit value (its docstring): a lane's value in each lane, or a test in each lane's top bit. Here each step is
;;;; proved by SAT for every operand and every width: a value step against the VMAP it stands for, a test through the
;;;; choice of all ones it makes. A body of any depth is then right, as each of its parts is a step over values that are
;;;; such lanes themselves. Then whole bodies: those of every tile of the SPU and of VMX, and some of many steps.

(in-package :isel)

(defun lo-outside (x)
  "a part of X whose value may leave 128 bits, where C stops (a proof does not see it: what is above is masked later): a
   shift up of a value that is not masked first, or a sum that is not cut; nil when there is none"
  (labels ((width (y) (cond ((integerp y) (integer-length y)) ((and (consp y) (eq (car y) 'logand)) (reduce #'min (mapcar #'width (cdr y)))) (t 128)))
           (walk (y cut)
             (cond ((or (atom y) (eq (car y) 'declare)) nil)
                   ((member (car y) '(let let*)) (or (some (lambda (b) (walk (second b) nil)) (second y)) (some (lambda (z) (walk z nil)) (cddr y))))
                   ((or (and (eq (car y) 'ash) (> (third y) 0) (> (+ (width (second y)) (third y)) 128)) (and (member (car y) '(+ - lognot)) (not cut))) y)
                   (t (some (lambda (z) (walk z (and (eq (car y) 'wrap) (eql (second y) 128)))) (cdr y))))))
    (walk x nil)))

(defun lo-same (w body)
  "is BODY over the lanes of a, b and c the same at once as lane by lane, within 128 bits all the way? -> :proved, another
   status, or :none"
  (let* ((all (lanes-at-once w body '((a . (:reg a)) (b . (:reg b)) (c . (:reg c))))) (out (and all (lo-outside all))))
    (cond ((null all) :none)
          (out (list :leaves-128-bits out))
          (t (car (prove-same `(vmap ,w (lambda (a b c) ,body) (:reg a) (:reg b) (:reg c)) all :reg-width 128))))))

(defun lo-steps (w)
  "every form LANES-AT-ONCE has a step for, over lanes and constants"
  (let* ((ones (1- (ash 1 w))) (top (1- w)) (half (ash 1 top)) (ks (if (= w 8) (loop for k from 1 below 8 collect k) (list 1 2 (floor w 2) (- w 2) top)))
         (tests `((> a b) (< a b) (<= a b) (>= a b) (= a b) (/= a b) (= a 0) (/= 0 a) (> a ,(1- half)) (< ,half b)
                  (> (sext ,w a) (sext ,w b)) (< (sext ,w a) (sext ,w b)) (<= (sext ,w a) (sext ,w b)) (>= (sext ,w a) (sext ,w b))
                  (> (sext ,w a) ,(- half)) (< (sext ,w a) -1) (<= (sext ,w a) ,(1- half)) (>= 0 (sext ,w a))
                  ,@(loop for k in (cons 0 ks) collect `(logbitp ,k a))
                  (not (> a b)) (and (> a b) (= b c)) (or (> a b) (= b c)) (and (> a b) (/= b c) (logbitp 0 c)) (or (not (= a b)) (< c a)))))
    (append
     `(a 0 ,ones ,half (logand a b) (logior a b c) (logxor a b)
       (wrap ,w a) (wrap ,w (+ a b)) (wrap ,w (+ a b c)) (wrap ,w (+ a ,(- half))) (wrap ,w (- a b)) (wrap ,w (- a b c)) (wrap ,w (- a)) (wrap ,w (- 0 a))
       (wrap ,w (lognot a)) (wrap ,w (sext ,w a)) (wrap ,w (+ (sext ,w a) (lognot b))) (wrap ,w a)
       ,@(loop for k in ks append `((wrap ,w (ash a ,k)) (ash a ,(- k)) (wrap ,w (ash (sext ,w a) ,(- k))) (wrap ,k a) (wrap ,k (+ a b)))))
     (loop for x in tests collect `(if ,x ,ones 0))
     (loop for (p q) in `((0 ,ones) (b 0) (0 b) (b c) (,half ,(1- half))) collect `(if (> a c) ,p ,q)))))

(let ((*print-pretty* nil) (bad 0))
  (flet ((say (what w list)
           (let ((n 0) (none nil))
             (dolist (x list)
               (let ((r (lo-same w x)))
                 (cond ((eq r :proved) (incf n)) ((eq r :none) (push x none))
                       (t (incf bad) (format t "~D ~S: ~S~%" w r x)))))
             (format t "~A of ~D bits: ~D proved~@[, ~D done lane by lane~]~%" what w n (and none (length none)))
             (reverse none))))
    (dolist (w '(8 16 32 64)) (say "steps, lanes" w (lo-steps w)))
    ;; bodies as they are: each host tile's lane view over lanes alone
    (dolist (kind '(("the SPU's bodies, lanes" spu-vec-width-tiles) ("VMX's bodies, lanes" vmx-vec-width-tiles)))
      (dolist (w '(8 16))
        (let ((bodies nil))
          (dolist (tl (funcall (second kind) w))
            (when (and (<= (length (getf tl :params)) 3) (every (lambda (k) (eq k (lane-kind w))) (getf tl :okinds)))
              (pushnew (sublis (mapcar #'cons (getf tl :params) '(a b c)) (getf tl :body)) bodies :test #'equal)))
          (say (first kind) w (reverse bodies)))))
    (say "bodies of many steps, lanes" 16
         '((if (= (if (logbitp 15 b) 65535 0) a) b (if (logbitp 15 a) 32768 32767))
           (if (logbitp 15 (logand (logxor a c) (logxor b c))) (if (logbitp 15 a) 32768 32767) c)
           (wrap 16 (- (wrap 16 (- (wrap 16 (+ a b)) c)) (if (> a b) 65535 0)))
           (logior (wrap 16 (ash a 1)) (ash b -15))
           (if (or (logbitp 5 a) (logbitp 15 b) (and (= b 0) (< a 32))) 0 65535)))
    ;; what has no step stays lane by lane
    ;; a step changed by hand: carries that cross into the next lane
    (format t "a sum with no top bits kept apart: ~S~%"
            (car (prove-same '(vmap 16 (lambda (a b) (wrap 16 (+ a b))) (:reg a) (:reg b)) '(wrap 128 (+ (:reg a) (:reg b))) :reg-width 128)))
    (format t "no steps: ~S~%" (mapcar (lambda (x) (lo-same 16 x)) '((wrap 16 (* a b)) (wrap 16 (ash a (wrap 4 b))) (popcnt 16 a) (if (= (sext 16 a) b) a b))))
    (format t "~D wrong~%" bad)))
