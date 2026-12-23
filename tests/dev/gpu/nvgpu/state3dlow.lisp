;; state3d.lisp's test lowered to C: every number as a factor and an operation, a million states; the tests'
;; compare functions and stencil operations, a million states
(in-package :dev.gpu.nvgpu)
(define-entry main "main" ()
  (if (= (+ (values-test) (states-test 1000000) (test-values-test) (test-states-test 1000000)
         (raster-states-test 1000000) (clip-test) (viewport-states-test 60000)
         (formats-test) (input-states-test 60000)) 0) 0 1))
