;;;; blkreuse.lisp - the block table under drops: a dropped block's slot is used again, on the PPU's table.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest that writes its code drops the block there and translates it again (rec-drop, rec-commit-block), time
;;;; after time. The slots that are not empty (*rec-held*) and the slots a probe reads (WALK, as rec-slot and the
;;;; host code's probe walk them) must follow the blocks alive at one time and not the drops:
;;;;   1. one block dropped and put in again 5,000 times, with another key's block behind it in the same probe
;;;;      sequence, which stays found;
;;;;   2. 1,000 blocks dropped and put in again 20 times;
;;;;   3. links to a dropped block whose slot another block takes before the run loop emptied the cells
;;;;      (rec-unlink-dropped), within the queue of drops and past its end: no cell names the new block;
;;;;   4. the table filled until it takes no more, a fifth of its blocks dropped and as many other keys put in before;
;;;;      then every block dropped, and the table used again.
;;;; Lowered to C and the same lines from ctil --eval. No block runs here: a block is a RET.

(in-package :rec)

;; the HLE hooks of the PPU's instructions, stubbed (src/sys/ps3/lv2 defines them)
(defun lv2-syscall (cpu)
  (declare (type ppu cpu) (ignore cpu))
  nil)
(defun hle-trap (cpu index)
  (declare (type ppu cpu) (ignore cpu index))
  nil)

(defun put (key)
  "a block (a RET) of one instruction for KEY in the table -> its slot, or +rec-no-room+"
  (declare (type u64 key))
  (setf (aref *rec-code* 0) #xC3)
  (setq *rec-pos* 1)
  (rec-commit-block key 1 0 1))

(defun found-p (key)
  "does the table hold a block of KEY?"
  (declare (type u64 key))
  (= (host-rec-tag *rec-tag* (rec-slot key)) (wrap 64 (+ key 1))))

(defun walk (key)
  "the slots a lookup of KEY reads: from its home to its tag or to an empty slot, that one counted"
  (declare (type u64 key))
  (let ((s (rec-home key)) (n 1))
    (declare (type u32 s n))
    (loop
      (let ((at (aref *rec-tag* s)))
        (when (or (= at (wrap 64 (+ key 1))) (= at 0)) (return n)))
      (setq s (logand (+ s 1) (- +rec-slots+ 1)) n (+ n 1)))))

(defun same-home (home nth)
  "the NTH key whose home slot is HOME: rec-home's product undone (its factor's inverse modulo 2^64), for the low
   bits that make a key of 64 bits"
  (declare (type u32 home nth))
  (let ((low 0) (n nth))
    (declare (type u64 low) (type u32 n))
    (loop
      (let ((k (wrap 64 (* (logior (ash home (- 64 +rec-slot-bits+)) low) #xF1DE83E19937733D))))
        (declare (type u64 k))
        (when (= (ash k (- (rec-slot-shift) 64)) 0)
          (when (= n 0) (return (wrap 64 (ash k (rec-slot-shift)))))
          (setq n (- n 1))))
      (setq low (+ low 1)))))

(defun seq-key (i) "the address of the I-th instruction of a guest's code" (declare (type u32 i)) (+ #x10000 (* 4 i)))

(defun say (label n)
  (declare (type u64 n))
  (host-write-string label) (host-write-udec n)
  nil)

(defun one-block ()
  (let* ((home 1234) (k1 (same-home home 0)) (k2 (same-home home 1)) (longest 0) (lost 0))
    (declare (type u32 home longest lost) (type u64 k1 k2))
    (rec-reset)
    (put k1)
    (put k2)
    (dotimes (i 5000)
      (rec-drop k1)
      (when (found-p k1) (setq lost (+ lost 1)))
      (rec-unlink-dropped)
      (put k1)
      (unless (and (found-p k1) (found-p k2)) (setq lost (+ lost 1)))
      (setq longest (max longest (walk k1) (walk k2))))
    (say "one block put in again 5000 times: slots in use " *rec-held*)
    (say ", longest probe " longest) (say ", wrong lookups " lost) (host-newline)))

(defun many-blocks ()
  (let ((longest 0) (lost 0) (first 0))
    (declare (type u32 longest lost first))
    (rec-reset)
    (dotimes (i 1000) (put (seq-key i)))
    (dotimes (i 1000) (setq first (max first (walk (seq-key i)))))
    (dotimes (r 20)
      (dotimes (i 1000) (rec-drop (seq-key i)))
      (rec-unlink-dropped)
      (dotimes (i 1000) (when (found-p (seq-key i)) (setq lost (+ lost 1))))
      ;; the other way round, so that keys of one probe sequence change places
      (dotimes (i 1000) (put (seq-key (- 999 i))))
      (dotimes (i 1000)
        (unless (found-p (seq-key i)) (setq lost (+ lost 1)))
        (setq longest (max longest (walk (seq-key i))))))
    (say "1000 blocks put in again 20 times: slots in use " *rec-held*)
    (say ", longest probe " longest) (say " (before the drops " first) (say "), wrong lookups " lost) (host-newline)))

(defun links (drops)
  "a link to a dropped block, DROPS blocks dropped in all, its slot taken before the run loop emptied the cells"
  (declare (type u32 drops))
  (let* ((k1 (same-home 77 0)) (k2 (same-home 77 1)) (klive (seq-key 5000)) (s1 0) (slive 0) (s2 0) (c1 0) (clive 0))
    (declare (type u64 k1 k2 klive) (type u32 s1 slive s2 c1 clive))
    (rec-reset)
    (setq *rec-unlinked* 0)
    (dotimes (i (- drops 1)) (put (seq-key i)))
    (setq s1 (put k1) slive (put klive) c1 (rec-new-cell) clive (rec-new-cell))
    (rec-link-fill c1 s1 k1 1)
    (rec-link-fill clive slive klive 1)
    (dotimes (i (- drops 1)) (rec-drop (seq-key i)))
    (rec-drop k1)
    (setq s2 (put k2))
    (say "links, blocks dropped " drops)
    (say ": the slot taken again " (if (= s2 s1) 1 0))
    (say ", cells emptied " *rec-unlinked*)
    (say ", the dropped block's cell names slot + 1 " (aref *rec-cell-to* c1))
    (say ", the live one's kept " (if (= (aref *rec-cell-to* clive) (+ slive 1)) 1 0))
    (say ", drops owed " *rec-unlinks-due*)
    (host-newline)
    ;; the new block's own link, and its drop, as any other's
    (rec-link-fill c1 s2 k2 1)
    (rec-drop k2)
    (rec-unlink-dropped)
    (say "  the new block linked and dropped: cell " (aref *rec-cell-to* c1))
    (say ", its slot's list " (aref *rec-slot-in-head* s2)) (host-newline)))

(defun full-table ()
  (let ((n (* 4 (floor +rec-held-max+ 5))) (fifth (floor +rec-held-max+ 5)) (lost 0) (put-in 0) (longest 0) (held 0))
    (declare (type u32 n fifth lost put-in longest held))
    (rec-reset)
    (dotimes (i n) (put (seq-key i)))
    (setq held *rec-held*)
    (dotimes (i fifth) (rec-drop (seq-key (* 4 i))))
    (rec-unlink-dropped)
    (dotimes (i fifth) (put (seq-key (+ n i))))
    (say "a table of " held) (say " blocks, " fifth) (say " dropped and as many others put in: slots in use " *rec-held*)
    (host-newline)
    ;; to the end
    (setq put-in (+ n fifth))
    (loop
      (when (or (>= put-in +rec-slots+) (= (put (seq-key put-in)) +rec-no-room+)) (return))
      (setq put-in (+ put-in 1)))
    (dotimes (i put-in)
      (let ((k (seq-key i)))
        (declare (type u64 k))
        (setq longest (max longest (walk k)))
        ;; dropped: every fourth of the first ones
        (unless (eq (found-p k) (not (and (< i (* 4 fifth)) (= (logand i 3) 0)))) (setq lost (+ lost 1)))))
    (say "full: slots in use " *rec-held*) (say " of " +rec-held-max+) (say ", blocks alive " (- put-in fifth))
    (say ", the cause " (rec-full-cause 1 0)) (say ", longest probe " longest) (say ", wrong lookups " lost)
    (host-newline)
    (rec-reset)
    (setq lost 0)
    (dotimes (i +rec-slots+) (unless (= (aref *rec-tag* i) 0) (setq lost (+ lost 1))))
    (put (seq-key 3))
    (say "every block dropped: slots left " lost) (say ", a block put in, found " (if (found-p (seq-key 3)) 1 0))
    (say ", slots in use " *rec-held*) (host-newline)))

(define-entry main "main" ()
  (one-block)
  (many-blocks)
  (links 1)
  (links 300)
  (full-table)
  (rec-reset))

#-ctil (main)
