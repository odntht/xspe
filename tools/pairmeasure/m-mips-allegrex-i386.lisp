;;;; t2lib.lisp - measurement only (not for the tree): a hand pair's plans against the auto pair's.
(in-package :isel)

(defun t2-assume-key (assume)
  (sort (mapcar (lambda (a) (format nil "~(~S~)" a)) assume) #'string<))

(defun t2-min-cost (variants)
  (if variants (reduce #'min variants :key #'first) nil))

(defun t2-auto (title isa host-key &key names (part 0) (parts 1))
  "the auto pair's (plans . refusals) of ISA on HOST-KEY, as DEFINE-AUTO-PAIR would search them"
  (let ((what (format nil "~(~A~) -> ~(~A~), every instruction" (symbol-name isa) (symbol-name host-key))))
    (multiple-value-bind (r us)
        (timed (auto-pair-plans what isa (isel-host host-key) :part part :parts parts :names names))
      (format t "~A: auto search ~D s~%" title (round us 1000000))
      (print-auto-pair title isa (car r) (cdr r) :part part :parts parts)
      r)))

(defun t2-compare (title hand auto refusals &key (hand-key #'identity))
  "HAND and AUTO ((name variant ...) ...), each variant (cost guards writes assume): which hand plans the
   auto pair keeps, loses, prices dearer"
  (let* ((hand (loop for x in hand for e = (funcall hand-key x) when (cdr e) collect e))
         (auto (loop for x in auto when (cdr x) collect x))
         (lost nil) (gained nil) (same 0) (cheaper nil) (dearer nil) (missing nil) (common 0)
         (hmin-sum 0) (amin-sum 0) (insn-cheaper 0) (insn-dearer 0) (insn-same 0))
    (dolist (h hand)
      (let ((a (assoc (first h) auto)))
        (if (null a)
            (push (list (first h) (t2-min-cost (cdr h))
                        (second (assoc (first h) refusals)))
                  lost)
            (let ((hm (t2-min-cost (cdr h))) (am (t2-min-cost (cdr a))))
              (incf common)
              (incf hmin-sum hm) (incf amin-sum am)
              (cond ((< am hm) (incf insn-cheaper)) ((> am hm) (incf insn-dearer)) (t (incf insn-same)))
              (dolist (hv (cdr h))
                (let ((av (find (t2-assume-key (fourth hv)) (cdr a)
                                :key (lambda (v) (t2-assume-key (fourth v))) :test #'equal)))
                  (cond ((null av) (push (list (first h) (first hv) (fourth hv) am) missing))
                        ((< (first av) (first hv)) (push (list (first h) (first hv) (first av)) cheaper))
                        ((> (first av) (first hv)) (push (list (first h) (first hv) (first av)) dearer))
                        (t (incf same)))))))))
    (dolist (a auto)
      (unless (assoc (first a) hand) (push (list (first a) (t2-min-cost (cdr a))) gained)))
    (format t "~&== ~A~%" title)
    (format t "hand: ~D instructions planned (~D variants); auto: ~D planned (~D variants)~%"
            (length hand) (reduce #'+ hand :key (lambda (x) (length (cdr x))))
            (length auto) (reduce #'+ auto :key (lambda (x) (length (cdr x)))))
    (format t "hand instructions the auto pair plans: ~D of ~D; lost ~D; auto gains ~D~%"
            common (length hand) (length lost) (length gained))
    (format t "per instruction (cheapest variant): ~D same, ~D cheaper, ~D dearer; sum hand ~D auto ~D~%"
            insn-same insn-cheaper insn-dearer hmin-sum amin-sum)
    (format t "per hand variant (same assumption): ~D same cost, ~D cheaper, ~D dearer, ~D with no auto variant~%"
            same (length cheaper) (length dearer) (length missing))
    (format t "lost:~%")
    (dolist (l (reverse lost))
      (format t "  ~(~A~) [~A]: ~A~%" (first l) (second l) (or (third l) "(no refusal: searched by no part?)")))
    (format t "dearer variants:~%")
    (dolist (d (reverse dearer)) (format t "  ~(~A~) ~D -> ~D~%" (first d) (second d) (third d)))
    (format t "cheaper variants:~%")
    (dolist (d (reverse cheaper)) (format t "  ~(~A~) ~D -> ~D~%" (first d) (second d) (third d)))
    (format t "hand variants with no auto variant of the same assumption:~%")
    (dolist (m (reverse missing))
      (format t "  ~(~A~) [~D] ~(~S~)~@[ (auto's cheapest ~D)~]~%" (first m) (second m) (third m) (fourth m)))
    (format t "gained:~{ ~(~A~)~}~%" (mapcar #'first (reverse gained)))
    (format t "== end ~A~%" title)
    (finish-output)))
(defun t2-branch-alone (auto key)
  "AUTO's variants priced on their (:branch ...) write alone, as the recompiler takes it (MIPS-AUTO-BRANCH-VARIANTS:
   the link is the glue's); a variant with no such write as it is"
  (loop for (name . vs) in auto
        collect (cons name
                      (loop for v in vs
                            for b = (find :branch (third v) :key #'caar)
                            collect (if b
                                        (list* (plan-cost-with-host (cdr b) (write-kind (car b)) (isel-host key)) (cdr v))
                                        v)))))
(defun t2-mips (title key model)
  (let* ((alu (loop for r in (mips-rec-variants key model)
                    when (mips-rec-covered-p r)
                      collect (cons (first r) (remove-if #'mips-noop-variant-p (second r)))))
         (alu-traps (loop for r in (mips-rec-variants key model) when (and (mips-rec-covered-p r) (third r)) collect (first r)))
         (br (loop for r in (mips-rec-branch-variants key model) when (second r) collect (cons (first r) (second r))))
         (ld (loop for r in (ignore-errors (mips-rec-load-variants key model)) when (and (third r) (fourth r)) collect (first r)))
         (st (loop for r in (ignore-errors (mips-rec-store-variants key model)) when (and (third r) (fourth r)) collect (first r)))
         (win (loop for r in (ignore-errors (mips-rec-window-variants key model)) collect (first r))))
    (format t "~A hand: ~D one-result (~D with traps:~{ ~(~A~)~}), ~D branch conditions, ~D loads, ~D stores, ~D window accesses~%"
            title (length alu) (length alu-traps) alu-traps (length br) (length ld) (length st) (length win))
    (let ((r (t2-auto (format nil "~A (auto)" title) model key)))
      (t2-compare (format nil "~A one-result" title) alu (car r) (cdr r))
      (t2-compare (format nil "~A branch conditions" title) br (t2-branch-alone (car r) key) (cdr r))
      (format t "~A hand loads/stores/windows the auto pair plans:~%" title)
      (dolist (n (append ld st win))
        (let ((a (assoc n (car r))))
          (format t "  ~(~A~): ~:[no plan (~A)~;~D variants, cheapest ~D~]~%" n a
                  (if a (length (cdr a)) (second (assoc n (cdr r)))) (and a (t2-min-cost (cdr a)))))))))
(t2-mips "allegrex -> i386" :i386 'isa.mips::allegrex)
