;;;; needs.lisp - each native emitter of a guest within the scratch registers its count pass says it takes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A block gives the scratch registers its instructions' counts leave free to its hot guest registers
;;;; (rec-choose-hot), so an emitter that holds more than its count finds none left. (define-needs-check NAME ISA
;;;; PREFIX DECODE FULL) makes (NAME), which takes each of ISA's instructions with a plan in PREFIX's emitters
;;;; (define-rec-emitters) through words made when the test is built, from a fixed seed: its fields 0 to 3 (so that
;;;; the static choices on them go both ways and registers coincide), all ones, or random. For each word it runs the
;;;; count, then the emitter twice: with no guest register held, when the registers it takes are read (*REC-NTEMP*,
;;;; *REC-NVTEMP*); and with every register its count leaves free given away, as in a full block, when none may be
;;;; taken back (gen.lisp, WITH-REC-UNDO). It says each instruction that passes its count, once; its lines hold no number
;;;; of the plans', which change with the search. Its code is thrown away: nothing runs it. Last, the instruction FULL
;;;; is emitted twice with every register held: it must be refused by name, once, and the block's state be as it was.
;;;; MOST: how many instructions' code is longer than that, a plan written the dear way (gen.lisp, VARIANTS-SPLIT-SPILLED).
;;;; NATIVE, a function of the same shape, is checked in PREFIX's dispatch's place (the MIPS glue's address and value
;;;; parts of loads and stores, which nothing takes back: FULL nil), WHAT its name in the lines.
(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun needs-words (isa samples)
    "SAMPLES words of each of ISA's instructions, in order: (word . decoder's index)"
    (let ((seed 20261222) (out nil))
      (flet ((rnd (n)
               (setq seed (mod (+ (* seed 6364136223846793005) 1442695040888963407) (expt 2 64)))
               (mod (ash seed -33) n)))
        (dolist (insn (isa-insn-list isa) (nreverse out))
          (dotimes (k samples)
            (let ((w (insn-match insn)))
              (dolist (f (insn-fields insn))
                (let ((ones (- (ash 1 (third f)) 1)))
                  (setq w (logior w (ash (logand ones (case (rnd 8) ((0 1 2 3) (rnd 4)) (4 ones) (5 1) (t (rnd (1+ ones)))))
                                         (second f))))))
              (unless (some (lambda (e) (= (logand w (car e)) (cdr e))) (core::insn-excludes insn))
                (push (cons w (insn-index insn)) out)))))))))

(defun needs-code-start ()
  "an empty code buffer and pool, and no value a glue keeps (REC-KEEP)"
  (setq *rec-pos* 0 *rec-npool* 0 *rec-nfix* 0 *rec-scold-n* 0 *rec-dirty* 0 *rec-vdirty* 0 *rec-insn-pc* #x100
        *rec-insn-index* 0 *rec-reserved* 0)
  nil)

(defun needs-block-start ()
  "an empty block's first pass, no guest register held"
  (setq *rec-counting* 1 *rec-temps-max* 0)
  (dotimes (g *rec-gprs-held*) (setf (aref *rec-uses* g) 0))
  (rec-vbegin-block)
  (rec-choose-hot)
  (needs-code-start)
  nil)

(defun needs-say-taken-back ()
  "how many instructions of the test's programs so far were taken back: 0, or a count fell short (its name was said)"
  (host-write-string "instructions taken back for want of registers ") (host-write-udec *rec-overruns*) (host-newline)
  nil)

(defmacro define-needs-check (name isa prefix decode full &key (samples 32) (begin t) native (what "emitters") most)
  (let* ((words (needs-words isa samples)) (n (length words)) (names (mapcar #'insn-name (isa-insn-list isa)))
         (table (intern (format nil "*~A-WORDS*" (symbol-name name)) :rec))
         ;; the guest's context set first (none in the MIPS glue: its build has the map's)
         (begin (if begin (list (intern (format nil "~A-BEGIN" (symbol-name prefix)) :rec)) '(progn)))
         (native (or native (intern (format nil "~A-NATIVE" (symbol-name prefix)) :rec))))
    `(progn
       (declaim (type (simple-array u64 (,n)) ,table))
       (defparameter ,table (make-array ,n :element-type '(unsigned-byte 64) :initial-contents ',(mapcar #'car words)))
       (defun ,name ()
         (let ((said #xFFFFFFFF) (long-said #xFFFFFFFF) (long 0) (over 0) (tried 0) (full 0) (taken *rec-overruns*))
           (declare (type u32 said long-said long over tried full) (type u64 taken) (ignorable full long long-said))
           (dotimes (k ,n)
             (let* ((w (aref ,table k)) (insn (wrap 32 w)) (ix (,decode insn)) (nt 0) (nv 0) (ct 0) (cv 0))
               (declare (type u64 w) (type u32 insn) (type (signed-byte 32) ix) (type u8 nt nv ct cv))
               ,begin
               (needs-block-start)
               (when (and (>= ix 0) (,native insn nil))
                 (setq tried (+ tried 1) ct *rec-temps-max* cv *rec-vtemps-max*)
                 ,@(when full `((when (= ix ,(insn-index (find-insn isa full))) (setq full insn))))
                 ;; no guest register held
                 (rec-begin-insn)
                 (,native insn t)
                 (setq nt *rec-ntemp* nv *rec-nvtemp*)
                 (when (and (or (> nt ct) (> nv cv)) (/= said (wrap 32 ix)))
                   (setq said (wrap 32 ix) over (+ over 1))
                   (host-write-string "over its count: ")
                   (host-write-string
                    (case ix
                      ,@(loop for nm in names for i from 0 collect `(,i ,(string-downcase (symbol-name nm))))
                      (t "?")))
                   (host-write-string " ") (host-write-hex insn 8)
                   (host-write-string " takes ") (host-write-udec nt) (host-write-string " general and ")
                   (host-write-udec nv) (host-write-string " vector registers, counted ") (host-write-udec ct)
                   (host-write-string " and ") (host-write-udec cv)
                   (host-newline))
                 ;; every register its count leaves free held, as in a full block: used three times, each is hot
                 (,native insn nil)
                 (,native insn nil)
                 (setq *rec-counting* 0)
                 (rec-choose-hot)
                 (needs-code-start)
                 (rec-begin-insn)
                 (,native insn t)
                 ,@(when most
                     `((when (and (> *rec-pos* ,most) (/= long-said (wrap 32 ix)))
                         (setq long-said (wrap 32 ix) long (+ long 1))))))))
           (host-write-string ,(format nil "~(~A~) ~A: " isa what))
           (host-write-string (if (= tried 0) "NONE TRIED" "each instruction's words tried"))
           (host-write-string ", over their count ") (host-write-udec over)
           (host-write-string ", taken back in a full block ") (host-write-udec (wrap 64 (- *rec-overruns* taken)))
           ,@(when most
               `((host-write-string ,(format nil ", with more than ~D bytes of code " most)) (host-write-udec long)))
           (host-newline)
           ;; FULL with nothing left to take
           ,@(when full
               `(
                 (setq taken *rec-overruns*)
                 (dotimes (twice 2)
                   ,begin
                   (needs-block-start)
                   (setq *rec-pos* 64 *rec-dirty* 5 *rec-npc-set* 0 *rec-insn-pc* #x118)
                   (setq *rec-alias-scratch* (- (ash 1 +rec-nscratch+) 1)
                         *rec-valias-slots* (- (ash 1 +rec-nvscratch+) 1))
                   (rec-begin-insn)
                   (let ((written (,native full t)))
                     (host-write-string (if written "written" "refused"))
                     (host-write-string (if (and (= *rec-pos* 64) (= *rec-dirty* 5) (= *rec-vdirty* 0) (= *rec-npool* 0)
                                                 (= *rec-nfix* 0) (= *rec-undo* 0) (= *rec-overrun* 0))
                                            ", the block as it was"
                                            ", THE BLOCK CHANGED"))
                     (host-newline)))
                 (setq *rec-alias-scratch* 0 *rec-valias-slots* 0)
                 (host-write-string "taken back ") (host-write-udec (wrap 64 (- *rec-overruns* taken))) (host-newline)))
           nil)))))
