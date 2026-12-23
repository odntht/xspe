;; state3d.lisp's test under ctil --eval: every number as a factor and an operation, 300 states
(in-package :dev.gpu.nvgpu)
(values-test)
(states-test 300)
(test-values-test)
(test-states-test 300)
(raster-states-test 300)
(clip-test)
(viewport-states-test 20)
(formats-test)
(input-states-test 20)
;; the methods may go in any order, since each only stores: dispatch.lisp stops the build at one that acts
;; (MX-STATE-ONLY-STORES). One planted in each group is found
(format t "act by themselves: ~S~%" (mx-state-acting))
(dolist (name '(set-blend-color-op set-depth-func set-depth-bias))
  (let ((*mx-method-table* *mx-method-table*))
    (mx-register-method :3d 'planted (mx-method-index :3d name) 1 nil)
    (format t "~A made to act: ~S~%" name (mx-state-acting))))
