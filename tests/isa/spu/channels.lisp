;;;; channels.lisp - the channels and commands as facts (chan.lisp, mfc.lisp) against the executor that has them as code.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A channel that never waits counts 1 whatever the SPU does; one that waits counts 0 when what its row counts is not
;;;; there. A command that is told what its row says it takes, by the channels that carry it, moves what the row says, up
;;;; to the row's most, and ends as the row says. What the executor does at once has no order to look at.

(in-package :isa.spu)

(defun facts-count (cpu name) (spu-chcnt cpu (second (spu-channel name))))
(defun facts-issue (cpu name bit &rest values)
  (dolist (what (getf (cdddr (spu-command name)) :takes))
    (let ((row (spu-channel-for what)))
      ;; one that is not written has the row's value
      (unless (eql (getf values what) (getf (cddddr row) :else)) (spu-wrch cpu (second row) (getf values what)))))
  (spu-wrch cpu (second (spu-channel-for :command)) (spu-command-word name bit)))
(defun facts-ended (cpu how)
  "the wait of *SPU-ENDS* for HOW, tag 5 -> the count of the channel that it reads before the read, and after it"
  (let ((end (cdr (assoc how *spu-ends*))))
    (when (getf end :select) (spu-wrch cpu (second (spu-channel-for (getf end :select))) 32))
    (when (getf end :ask) (spu-wrch cpu (second (spu-channel-for (first (getf end :ask)))) (second (getf end :ask))))
    (let ((before (facts-count cpu (getf end :read)))) (spu-rdch cpu (second (spu-channel (getf end :read)))) (list before (facts-count cpu (getf end :read))))))
(defun facts-main (at n) (loop for i below n collect (mem-read 8 (+ at i))))
(defun facts-local (cpu at n) (coerce (subseq (spu-ls cpu) at (+ at n)) 'list))
(defun facts-counts (cpu names) (mapcar (lambda (n) (facts-count cpu n)) names))
(defun facts-that (access) (loop for r in *spu-channels* when (eq (third r) access) collect (first r)))

(let* ((cpu (make-spu)) (never (append (facts-that :read) (facts-that :write))) (*print-pretty* nil)
       (carried (remove nil (mapcar (lambda (r) (getf (cddddr r) :carries)) *spu-channels*))))
  (format t "~D channels, ~D that never wait; each number once ~:[NO~;yes~], each thing carried once ~:[NO~;yes~]~%" (length *spu-channels*) (length never)
          (= (length *spu-channels*) (length (remove-duplicates (mapcar #'second *spu-channels*)))) (= (length carried) (length (remove-duplicates carried))))
  (format t "one that waits says what it counts, the others nothing: ~:[NO~;yes~]~%"
          (every (lambda (r) (eq (null (getf (cddddr r) :counts)) (not (null (member (first r) never))))) *spu-channels*))
  (format t "fresh: never wait ~S; to read ~S ~S; to write ~S ~S~%" (remove-duplicates (facts-counts cpu never))
          (facts-that :read-blocks) (facts-counts cpu (facts-that :read-blocks)) (facts-that :write-blocks) (facts-counts cpu (facts-that :write-blocks)))
  (spu-wrch cpu +spu-wroutmbox+ 1) (spu-wrch cpu +spu-wroutintrmbox+ 1) (spu-write-in-mbox cpu 7) (spu-write-signal cpu 1 1)
  (format t "both outbound mailboxes written, the inbound one and signal 1 too: never wait ~S; to read ~S; to write ~S~%" (remove-duplicates (facts-counts cpu never))
          (facts-counts cpu (facts-that :read-blocks)) (facts-counts cpu (facts-that :write-blocks))))

(dotimes (i 32768) (mem-write 8 (+ #x10000 i) (logand (+ (* 7 i) (ash i -8)) 255)))
(dolist (row *spu-commands*)
  (let ((facts (cdddr row)))
    (when (getf facts :moves)
      (dolist (bit (cons nil (getf facts :may)))
        (let ((cpu (make-spu)) (n (or (getf facts :bytes) (getf facts :most))) (in (eq (first (getf facts :moves)) :main)))
          (dotimes (i 32768) (setf (aref (spu-ls cpu) (+ #x4000 i)) (logand (+ (* 5 i) 3) 255)) (mem-write 8 (+ #x20000 i) 0))
          (facts-issue cpu (first row) bit :local #x4000 :main (if in #x10000 #x20000) :main-high 0 :bytes n :tag 5)
          (let ((ended (facts-ended cpu (getf facts :ends))))
            (format t "~(~A~)~@[ with a ~(~A~)~], ~X: ~D bytes ~:[WRONG~;right~], the next ~:[WRONG~;as before~]; its end counts ~{~D, read ~D~}~%"
                    (first row) bit (spu-command-word (first row) bit) n
                    (if in (equal (facts-local cpu #x4000 n) (facts-main #x10000 n)) (equal (facts-main #x20000 n) (facts-local cpu #x4000 n)))
                    (if in (= (aref (spu-ls cpu) (+ #x4000 n)) (logand (+ (* 5 n) 3) 255)) (= (mem-read 8 (+ #x20000 n)) 0))
                    ended)))))
    (when (getf facts :most)
      (let ((cpu (make-spu)))
        (facts-issue cpu (first row) nil :local 0 :main #x10000 :main-high 0 :bytes (+ (getf facts :most) 16) :tag 5)
        (format t "~(~A~) of ~D bytes: ~:[TAKEN~;refused~]; the cost model's most is ~:[ANOTHER~;the same~]~%" (first row) (+ (getf facts :most) 16) (/= (spu-mfc-error cpu) 0)
                (= (getf facts :most) (getf (costm-props (find-cost-model 'cell-spu)) :mfc-max-dma-bytes)))))))
(format t "sync ends ~{~(~A~)~^ ~}; dsync ~{~(~A~)~^ ~}~%" (getf (insn-props (find-insn 'spu 'sync)) :ends) (getf (insn-props (find-insn 'spu 'dsync)) :ends))
