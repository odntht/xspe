;; What GetInfo answers in a build with a smaller address space (space37.lisp, tests/sys/ounce/space38.lisp), after
;; infonx.lisp or info.lisp: every region as in the console's 39 bits, and the ASLR region's size (13 and 36) to the
;; end of the space there is, as [SCARLETNX] src/nx/memory/mem.c gives a smaller space's end
(in-package :os.horizon.kernel)
(setq *info-want*
      (mapcar (lambda (w)
                (if (member (first w) '(13 36))
                    (list (first w) (- (ash 1 (build-value :guest-space-bits 39)) #x8000000))
                    w))
              *info-want*))
