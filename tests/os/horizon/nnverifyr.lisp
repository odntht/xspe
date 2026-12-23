;; Hooks judged by the program's own code (src/os/horizon/nn/verify.lisp): nnverify.nro (nnverify.s, made by
;; mkfix.cmake) run twice, with the judge and without. The judge names the two functions whose own code is wrong
;; on purpose, counts the calls it cannot judge by their reasons, and leaves the program with the hooks' answers:
;; the results and the memory of both runs are the same.
(in-package :os.horizon.nn)

(defparameter *results* nil)

(defun run-program (judge)
  (stage-reset)
  (kernel-reset)
  (os.horizon.ipc:ipc-reset)
  (setq *hook-verify* judge)
  (if (/= (program-load-nro (stage-nnverify-nro) +nnverify-nro-len+) fmt-ok)
      (format t "nnverify.nro did not load~%")
      (let ((res (+ (aref *mod-base* 0) (aref *mod-data* 0))))
        (format t "sites ~D, no original ~D~%" (hook-install) *hook-no-original*)
        (kernel-boot *program-entry* 0 +code-base+ 44 0)
        (kernel-run 10000000)
        (format t "stop ~D~%" *sched-stop*)
        (push (loop for i below #xC0 by 8 collect (wr64 (+ res i))) *results*))))

(ref-host-file-slurp (nnverify-nro-path))
(run-program 1)
(hook-verify-say)
(loop for name in '("strlen" "memcpy, less buf" "memset, less buf" "abs" "labs" "strcpy, less buf" "strcmp" "memset_s"
                    "strtol" "fabs" "strcat, less buf")
      for v in (first *results*)
      do (format t "~20A ~16,'0X~%" name v))
(loop for v in (nthcdr 16 (first *results*)) for i from 0 do (format t "buf + ~2D: ~16,'0X~%" (* 8 i) v))

(run-program 0)
(hook-verify-say)                       ; the judge was off: no line
(format t "without the judge: ~A~%" (if (equal (first *results*) (second *results*)) "the same" "NOT the same"))
