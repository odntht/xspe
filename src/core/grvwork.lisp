;;;; grvwork.lisp - the work of a grv program in core's kinds, counted while it runs: what the planner prices on every unit.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A unit (a GPU, the CPU, another GPU) can run a program (a graph, grv.lisp) when a back end lowers it there; what it
;;;; costs there is the program's own work under that unit's cost model. The work is a list ((kind . count) ...) of core's
;;;; kinds (*COST-SEM-KINDS*), the :item of GPU-SLOT-PRICE (gpuslot.lisp), so one count has a price on every model whose
;;;; ISA maps the kinds (DEFCOSTKINDS). Nothing here names a program, a unit or a pair of units.
;;;;
;;;; A node's kinds come from its declared meaning (DEFGRV-KIND's body, its constant operands put in: a division by a
;;;; constant power of two is a shift). The kinds whose meaning is not in core's operators (a load, a region's decision)
;;;; are *GRV-WORK-KINDS*'s. A node with neither is refused by name (nil, and why), never counted as nothing.
;;;;
;;;; How often a node runs depends on the program's data (a loop's turns, a branch), so it is counted: a graph evaluator
;;;; runs the program on sample items and tells a tally each node it runs (GRV-TALLY-NODE) and each item's end
;;;; (GRV-TALLY-ITEM). GRV-TALLY-RUNS gives the runs as a unit of one of three forms makes them:
;;;;   :lane     each item's own runs (a unit that runs one item at a time)
;;;;   :wave     W items in step (a GPU's wave): each node as often as the item that runs it most, times W
;;;;   :shared   a node whose runs read the same operands in every item of a block runs once for the block (a unit
;;;;             that keeps what the block's items share)
;;;; A price is the price of the samples it was counted on: say beside it which they were.
;;;;
;;;; Evaluator only (build time): it conses.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grv-node-work grv-work grv-work-total grv-tally-begin grv-tally-node grv-tally-item grv-tally-runs) :core)

  (defparameter *grv-work-kinds*
    '(;; made once for the whole dispatch or only names of values: no operation of their own
      ("const") ("param") ("group-id") ("local-id") ("state0") ("join") ("out") ("arg")
      ("load" :load) ("store" :store)
      ;; a region's decision: the predicate is a node of its own
      ("gamma" :branch) ("theta" :branch)
      ("select" :setcc) ("popcnt" :bitcnt) ("clz" :bitcnt))
    "(grv kind, core kinds...): the work of a node whose meaning core's operators do not say")

  (defun grv-node-work (x)
    "(values kinds nil): the kinds of core's vocabulary node X performs, once each; (values nil why) when its work is
     not known"
    (let* ((entry (nth (- (aref *grv-kind* x) 1) (grv-kind-list))) (name (first entry))
           (given (assoc name *grv-work-kinds* :test #'string=)))
      (if given
          (values (rest given) nil)
          (let* ((params (getf (rest entry) :params))
                 (consts (loop for p in params for k from 0
                               when (grv-const-p (grv-arg-of x k)) collect (cons p (grv-imm-of (grv-arg-of x k)))))
                 ;; the operands left are run-time values, as a lambda's parameters are to COST-SEM-KINDS
                 (kinds (cost-sem-kinds `((lambda ,(remove-if (lambda (p) (assoc p consts)) params)
                                            ,(sublis consts (getf (rest entry) :body))))
                                        32)))
            ;; the plumbing around a dearer operation is part of it, as COST-SEM-ENTRY prices an instruction
            (if kinds
                (values (or (remove :alu kinds) kinds) nil)
                (values nil (format nil "node ~D is a ~A, whose work is not known (*GRV-WORK-KINDS*)" x name)))))))

  (defun grv-node-runs (runs x)
    "how often node X does its work: a loop's decision once a turn, as often as its exit test runs"
    (if (= (aref *grv-kind* x) (grv-kind "theta"))
        (let ((test (grv-result (wrap 32 (aref *grv-imm* x)) (aref *grv-nargs* x))))
          (if (= (aref *grv-region* test) (wrap 32 (aref *grv-imm* x))) (aref runs test) (aref runs x)))
        (aref runs x)))

  (defun grv-work (runs items)
    "(values work nil), the current graph's work an item: ((kind . count) ...), its live nodes each as often as it ran
     (RUNS, a count a node) over ITEMS items; (values nil why) when a node that ran has no known work"
    (let ((out nil) (memo (make-hash-table :test 'equal)))
      (dotimes (x *grv-n*)
        (let ((n (grv-node-runs runs x)))
          (when (and (grv-live-p x) (> n 0))
            (let ((key (cons (aref *grv-kind* x)
                             (loop for k below (min 3 (aref *grv-nargs* x))
                                   collect (and (grv-const-p (grv-arg-of x k)) (grv-imm-of (grv-arg-of x k)))))))
              (multiple-value-bind (kinds hit) (gethash key memo)
                (unless hit
                  (multiple-value-bind (ks why) (grv-node-work x)
                    (when why (return-from grv-work (values nil why)))
                    (setq kinds ks)
                    (setf (gethash key memo) ks)))
                (dolist (kind kinds)
                  (let ((c (assoc kind out)))
                    (if c (incf (cdr c) n) (push (cons kind n) out)))))))))
      (values
       (sort (mapcar (lambda (c) (cons (car c) (/ (float (cdr c) 1d0) items))) out) #'string< :key (lambda (c) (symbol-name (car c))))
       nil)))

  (defun grv-work-total (work)
    "the operations an item of WORK"
    (loop for (nil . n) in work sum n))

  ;; ---- the tally: how often each node runs ---------------------------------------------------------

  (defstruct (grv-tally (:conc-name gtly-))
    (nodes 0) (wave 1) (in-wave 0) (items 0)
    count hash                          ; this item's: a node's runs, and a hash of the operands they read
    most                                ; this wave's: the most runs of an item
    lane-runs wave-runs                 ; sums over the items
    (blocks nil))                       ; block -> (runs of its first item, their hashes, same in all, runs of all)

  (defun grv-tally-begin (wave)
    "a tally of the current graph's nodes for waves of WAVE items"
    (flet ((zeros () (make-array *grv-n* :initial-element 0)))
      (make-grv-tally :nodes *grv-n* :wave wave :count (zeros) :hash (zeros) :most (zeros) :lane-runs (zeros)
                      :wave-runs (zeros) :blocks (make-hash-table :test 'eql))))

  (defun grv-tally-node (tally x value)
    "node X runs once for the current item; VALUE of an operand's node is that operand's value"
    (let ((h (aref (gtly-hash tally) x)))
      (dotimes (k (aref *grv-nargs* x))
        (setq h (logand (+ (* h 1000003) (funcall value (grv-arg-of x k)) 1) #xFFFFFFFFFFFF)))
      (setf (aref (gtly-hash tally) x) h)
      (incf (aref (gtly-count tally) x)))
    nil)

  (defun grv-tally-wave-end (tally)
    (let ((most (gtly-most tally)))
      (dotimes (x (gtly-nodes tally))
        (incf (aref (gtly-wave-runs tally) x) (* (gtly-wave tally) (aref most x)))
        (setf (aref most x) 0)))
    (setf (gtly-in-wave tally) 0)
    nil)

  (defun grv-tally-item (tally block)
    "the current item, one of BLOCK's (a number), ends; the items come in the order the waves take them"
    (let* ((n (gtly-nodes tally)) (c (gtly-count tally)) (h (gtly-hash tally)) (most (gtly-most tally))
           (b (gethash block (gtly-blocks tally))))
      (unless b
        (setq b (list (copy-seq c) (copy-seq h) (make-array n :initial-element t) (make-array n :initial-element 0)))
        (setf (gethash block (gtly-blocks tally)) b))
      (destructuring-bind (c0 h0 same all) b
        (dotimes (x n)
          (let ((k (aref c x)))
            (unless (and (= k (aref c0 x)) (= (aref h x) (aref h0 x))) (setf (aref same x) nil))
            (incf (aref all x) k)
            (incf (aref (gtly-lane-runs tally) x) k)
            (when (> k (aref most x)) (setf (aref most x) k)))
          (setf (aref c x) 0 (aref h x) 0)))
      (incf (gtly-items tally))
      (when (= (incf (gtly-in-wave tally)) (gtly-wave tally)) (grv-tally-wave-end tally)))
    nil)

  (defun grv-tally-runs (tally form)
    "each node's runs in FORM (:lane :wave :shared) over all the items, for GRV-WORK"
    (when (> (gtly-in-wave tally) 0) (grv-tally-wave-end tally))
    (ecase form
      (:lane (gtly-lane-runs tally))
      (:wave (gtly-wave-runs tally))
      (:shared
       (let ((out (make-array (gtly-nodes tally) :initial-element 0)))
         (maphash (lambda (k b)
                    (declare (ignore k))
                    (destructuring-bind (c0 h0 same all) b
                      (declare (ignore h0))
                      (dotimes (x (gtly-nodes tally))
                        (incf (aref out x) (if (aref same x) (aref c0 x) (aref all x))))))
                  (gtly-blocks tally))
         out)))))
