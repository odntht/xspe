;; Hooks judged by the program's own code, lowered to C (lower_horizon_nnverify): nnverify.nro run once with the judge,
;; as a kit runs it with --hook-verify. The judge's lines, the results and the buffer are those of the evaluated run
;; (nnverifyr.lisp, horizon_nnverify_run).
(in-package :os.horizon.nn)

(define-entry main "main" ()
  (host-wmem-reserve +aspace-bits+)
  (stage-reset)
  (kernel-reset)
  (os.horizon.ipc:ipc-reset)
  (setq *hook-verify* 1)
  (if (/= (program-load-nro (stage-nnverify-nro) +nnverify-nro-len+) fmt-ok)
      (say 0 "nnverify.nro did not load")
      (let ((res (+ (aref *mod-base* 0) (aref *mod-data* 0))) (sites (hook-install)))
        (declare (type (unsigned-byte 64) res) (type (unsigned-byte 32) sites))
        (say 0 "sites " (udec sites) ", no original " (udec *hook-no-original*))
        (kernel-boot *program-entry* 0 +code-base+ 44 0)
        (kernel-run 10000000)
        (say 0 "stop " (udec *sched-stop*))
        (hook-verify-say)
        (dotimes (i 24)
          (say 0 "res + " (hex (* i 8) 2) ": " (hex (wr64 (+ res (* i 8))) 16))))))
