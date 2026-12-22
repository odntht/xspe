;;;; blkhash.lisp - the block table's collisions, tombstones and drop, on the PPU's table.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; block.lisp's table of blocks keyed by guest address: two keys with one
;;;; home slot (rec-home), the second probed into the next slot; the first
;;;; dropped (rec-drop, a tombstone), which a probe for the second passes
;;;; over and a probe for the first misses; the first put in again in the
;;;; slot it had; then every block dropped (rec-reset), which empties the
;;;; slots its list holds (*rec-held-at*) and no other, after which no key
;;;; is found and no tag of the table is set. Lowered to C (the kit's
;;;; table) and the same lines from ctil --eval. No block runs here: a
;;;; block is a RET, the table is what is checked.

(in-package :rec)

;; the HLE hooks of the PPU's instructions, stubbed (src/sys/ps3/lv2 defines them)
(defun lv2-syscall (cpu)
  (declare (type ppu cpu) (ignore cpu))
  nil)
(defun hle-trap (cpu index)
  (declare (type ppu cpu) (ignore cpu index))
  nil)

(defun put (key)
  "a block (a RET) of one instruction for KEY in the table -> its slot"
  (declare (type u64 key))
  (setf (aref *rec-code* 0) #xC3)
  (setq *rec-pos* 1)
  (rec-commit-block key 1 0 1))

(defun found-p (key)
  "does the table hold a block of KEY?"
  (declare (type u64 key))
  (= (host-rec-tag *rec-tag* (rec-slot key)) (wrap 64 (+ key 1))))

(defun tags-set ()
  "the slots of the whole table whose tag is not 0 (blocks and tombstones)"
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (i +rec-slots+) (unless (= (aref *rec-tag* i) 0) (setq n (+ n 1))))
    n))

(defun say (label k1 k2)
  (declare (type u64 k1 k2))
  (host-write-string label)
  (host-write-string ": first ") (host-write-string (if (found-p k1) "found" "missed"))
  (host-write-string ", second ") (host-write-string (if (found-p k2) "found" "missed"))
  (host-write-string ", held ") (host-write-udec *rec-held*)
  (host-write-string ", tags set ") (host-write-udec (tags-set))
  (host-newline))

(define-entry main "main" ()
  (rec-reset)
  (setq *rec-cleared* 0)
  ;; the second key: the next instruction address after the first's with its home slot
  (let* ((k1 #x10000) (h (rec-home k1)) (k2 (+ k1 4)))
    (declare (type u64 k1 k2) (type u32 h))
    (loop (when (= (rec-home k2) h) (return)) (setq k2 (+ k2 4)))
    (host-write-string "slots ") (host-write-udec +rec-slots+) (host-write-string ", most held ")
    (host-write-udec +rec-held-max+) (host-newline)
    (host-write-string "keys ") (host-write-hex k1 8) (host-write-string " and ") (host-write-hex k2 8)
    (host-write-string ", one home slot") (host-newline)
    (say "none put" k1 k2)
    (let* ((s1 (put k1)) (s2 (put k2)))
      (declare (type u32 s1 s2))
      (host-write-string "put both: the second ")
      (host-write-udec (logand (- s2 s1) (- +rec-slots+ 1))) (host-write-string " slot after the first, at home ")
      (host-write-udec (if (= s1 h) 1 0)) (host-newline)
      (say "both put" k1 k2)
      ;; the first dropped: its slot a tombstone, which the second's probe passes over
      (rec-drop k1)
      (host-write-string "first's slot after its drop: tag ") (host-write-udec (aref *rec-tag* s1)) (host-newline)
      (say "first dropped" k1 k2)
      (let ((s3 (put k1)))
        (declare (type u32 s3))
        (host-write-string "first put again: ")
        (host-write-udec (logand (- s3 s1) (- +rec-slots+ 1))) (host-write-string " slots after its old one")
        (host-newline))
      (say "first again" k1 k2)
      ;; every block dropped: the listed slots emptied, tombstone too
      (rec-reset)
      (host-write-string "dropped every block: slots emptied ") (host-write-udec *rec-cleared*) (host-newline)
      (say "after the drop" k1 k2)
      ;; the table works again from empty
      (put k2)
      (say "second put again" k1 k2)
      (rec-reset)
      (host-write-string "slots emptied in all ") (host-write-udec *rec-cleared*) (host-newline)
      (say "end" k1 k2))))

#-ctil (main)
