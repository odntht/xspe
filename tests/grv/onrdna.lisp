;;;; onrdna.lisp - the judge's back end RDNA: a machine's graph lowered by src/isel/grvrdna.lisp and run by RDNA's executor, no GPU needed.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after judge.lisp, src/isa/rdna with its executor, src/isel/grvrdna.lisp and the build's plans of it, and before
;;;; the machine's file. The kernel is a wave of 32 pixels in the ABI of src/isa/rdna/pm4.lisp: the eight bindings' bases,
;;;; then the parameters. Binding B lies at (B + 1) << 32, where the executor's memory has nothing: a load and a store
;;;; there are the judge's own (JUDGE-FETCH, JUDGE-PUT), so that a machine's memory of any size is read in place.

(in-package :isa.rdna)

(defun rdna-exec-mem-read32 (va)
  "the dword at VA: a binding of the judge's kernel, or the executor's memory (the kernel's arguments)"
  (declare (type u64 va))
  (if (>= va #x100000000)
      (isel::judge-fetch (wrap 32 (- (ash va -32) 1)) (wrap 32 va))
      (let ((off (rdna-exec-va-resolve va 4)))
        (if (< off 0)
            0
            (logior (aref *rdna-mem* off) (ash (aref *rdna-mem* (+ off 1)) 8) (ash (aref *rdna-mem* (+ off 2)) 16)
                    (ash (aref *rdna-mem* (+ off 3)) 24))))))
(defun rdna-exec-mem-write32 (va v)
  (declare (type u64 va) (type u32 v))
  (if (>= va #x100000000)
      (isel::judge-put (wrap 32 (- (ash va -32) 1)) (wrap 32 va) v)
      (let ((off (rdna-exec-va-resolve va 4)))
        (when (>= off 0)
          (dotimes (k 4) (setf (aref *rdna-mem* (+ off k)) (wrap 8 (ash v (- (* 8 k)))))))))
  nil)

(in-package :isel)

(defconstant +judge-rdna-args+ #x00200000)
(declaim (type isa.rdna:rdna *judge-wave*))
(defvar *judge-wave* (isa.rdna:make-rdna))

(defun judge-rdna-prepare ()
  "the graph compiled, its words the executor's program, the bindings' bases its arguments"
  (let ((n (grvrdna-compile)))
    (declare (type u32 n))
    (when (= n 0)
      (host-write-string "RDNA: the graph is refused, reason ") (host-write-udec *grvrdna-why*)
      (host-write-string ", kind ") (judge-say-kind *grvrdna-why-kind*) (host-newline)
      (return-from judge-rdna-prepare 0))
    (isa.rdna:rdna-exec-reset-mem)
    (isa.rdna:rdna-exec-set-nprog n)
    (dotimes (i n) (isa.rdna:rdna-exec-prog-put i (aref *rd-code* i)))
    (isa.rdna:rdna-exec-map-va +judge-rdna-args+ 256)
    (dotimes (b 8) (isa.rdna:rdna-exec-mem-write64 (+ +judge-rdna-args+ (* 8 b)) (ash (wrap 64 (+ b 1)) 32)))
    1))

(defun judge-rdna-line (y w)
  (declare (type u32 y w))
  (isa.rdna:rdna-exec-mem-write32 (+ +judge-rdna-args+ 64) y)
  (dotimes (gx (ash (+ w 31) -5) 1)
    (let ((status (isa.rdna:rdna-exec-dispatch-w32 *judge-wave* gx 32 +judge-rdna-args+ 500000)))
      (declare (type u32 status))
      (unless (= status isa.rdna:+rdna-exec-ended+)
        (host-write-string "RDNA: the program stopped, status ") (host-write-udec status) (host-newline)
        (return 0)))))

(define-judge-host "RDNA" :stage 1 :group 5 :prepare judge-rdna-prepare :line judge-rdna-line)
