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
