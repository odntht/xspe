;;;; vu.lisp - host-neutral VU1 recompiler glue: blocks of micro pairs with timing worked out, local code by content, runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PS2's second guest (the first, the R5900, is mips.lisp's and
;;;; ps2.lisp's): VU1's micro programs (src/isa/vu), paired with its derived
;;;; :vu1 register map. A micro instruction is a pair, an upper (FMAC)
;;;; word and a lower one, 8 bytes, that issue together; their timing is
;;;; micro.lisp's (the pipeline's header), around each pair: VU-PAIR-ISSUE
;;;; before it (the stalls, the flags it reads, Q, P, the branch rule's window),
;;;; VU-PAIR-RETIRE after it (the flags ring, the FMAC results' cycles, E,
;;;; tpc and npc).
;;;;
;;;; A block has two ways through its pairs (the translation's header). The
;;;; fast way: the cycle each pair issues at is worked out when the block is
;;;; made, from the pairs' stalls words, as the block's first cycle plus a
;;;; constant; the block's entry tests that nothing from before the block
;;;; makes a pair wait longer. Its pairs are then the timing's stores at those
;;;; cycles and a call of the upper's and the lower's own semantics (their
;;;; bare entries, VU-REC-U/NAME and VU-REC-L/NAME: (cpu word)), decoded when
;;;; the block was made; an upper or a lower with a plan (isel's, the vux86
;;;; auto pair, proved against the same semantics) whose guards hold for its
;;;; word is that plan's code instead (VU-REC-EMIT-INSN). The slow way, else: each pair two
;;;; calls that run its whole timing as VU-STEP does,
;;;;
;;;;   VU-REC-UP/NAME (cpu w s)   the issue, then the upper NAME
;;;;   VU-REC-LO/NAME (cpu w s)   the lower NAME (or I's value: VU-REC-LO-I),
;;;;                              then the retire -> true to leave the block
;;;;
;;;; W the pair's words (lower | upper << 32), S its stalls word (micro.lisp's
;;;; VU-PAIR-STALLS) with, in bits 63 and 60-56, whether the upper's
;;;; destination register (VU-STEP's D) is kept for the lower: VU-STEP keeps
;;;; its old value for the lower and puts the upper's back after it, for every
;;;; pair; a block does it only where the lower names that register in a VF
;;;; field (fs, ft), the only pairs where it changes anything. Either way a
;;;; block leaves the state VU-STEP leaves, pair for pair, its timing
;;;; included; what it does not do is fetch, look up the decode cache and
;;;; dispatch on the two indices (the decode cache's counter, VU-DC-MISSES,
;;;; counts the interpreter's decodes alone).
;;;;
;;;; Control flow stays the pairs' own (tpc, npc and nnpc, as VU-STEP moves
;;;; them): a block leaves after a pair that ended the program or did not go
;;;; on to the next pair, and is made to end after a branch's delay slot or
;;;; the pair after an E bit.
;;;;
;;;; Its code is micro memory, which VIF1's MPG and the EE's stores write
;;;; between programs: its blocks are kept by their words (lcode.lisp's table,
;;;; one instance), and a block's words are compared with micro memory at its
;;;; first run in each program (nothing writes micro memory while one runs),
;;;; as the decode cache compares each pair's: a block whose words changed is
;;;; found again by content or made again, and no writer has to tell the
;;;; table.
;;;;
;;;; VU1 runs inside the EE's run, which may be inside an EE block (a store to
;;;; VIF1's FIFO): a VU1 block that does not fit in the code region drops no
;;;; block; the pair runs in the interpreter, and the EE's next translation
;;;; that needs room empties the region.
;;;;
;;;; (vu-rec-run cpu pc) is isa.vu:vu-run's contract. With *vu-rec-lockstep*
;;;; 1 every block is checked against the interpreter run from the same state:
;;;; every slot of the state but the decode cache's compared
;;;; (define-state-mirror), and VU1's data memory, which the block's run is
;;;; taken back from before the interpreter's (XGKICK sends nothing then,
;;;; micro.lisp's *VU-KICK-QUIET*: its packet went once); a difference is
;;;; said and counted, and the run goes on from the interpreter's state.

(in-package :rec)

;;; ---- its emitters' context -----------------------------------------------------------------

;; VU1's status is left out while no program in micro memory reads it (the weakening VU-STATUS, docs/relaxations.md):
;; its condition, which the plans made under it ask for (VU-REC-STATUS-ASK, below)
(declaim (type u8 *vu-rec-no-status* *vu-rec-untold*) (type u64 *vu-rec-flags-out*))
(defparameter *vu-rec-no-status* 0 "1: the block being translated may leave status out")
(defparameter *vu-rec-untold* 0 "1: such a block held a reader of status, so micro memory was written and nobody said so")
(defparameter *vu-rec-flags-out* 0 "uppers translated whose MAC and status nobody reads")
(eval-when (:compile-toplevel :load-toplevel :execute)
  (push '(isa.vu::vu-status . (= *vu-rec-no-status* 1)) *rec-weakening-tests*))

(define-rec-emitters :vu1 :isa isa.vu::vu-upper :prefix vu-rec :decode isa.vu::vu-decode-upper
  :plans (rec-host-tilings 'isa.vu::vu-upper 'isa.vu::vu) :native-p t)

(defmacro vu-rec-weakens-p ()
  "does a plan of this build leave status out (GEN-GUARD noted it)? A constant; nil in mle and lle"
  (and (member 'isa.vu::vu-status (core::weakenings-taken)) t))

;; the lower's, from the same auto pair (its second guest ISA); a branch's goal is its write of nnpc, as its
;; bare entry's: the fast way runs a branch's pair after its step's begin (nnpc npc + 8) and moves npc to nnpc
;; after it (guest.lisp, REC-PLANS-CONTROL-IN-STATE)
(define-rec-emitters :vu1 :isa isa.vu::vu-lower :prefix vu-rec-lower :decode isa.vu::vu-decode-lower
  :plans (rec-plans-control-in-state 'isa.vu::vu-lower (rec-host-tilings 'isa.vu::vu-lower 'isa.vu::vu))
  :native-p t)

;;; ---- its local code ------------------------------------------------------------------------

(declaim (type u32 *vu-rec-micro*))
(defparameter *vu-rec-micro* 0 "the guest address of the running VU's micro memory")

(defun vu-rec-fetch (mem addr)
  "the pair at ADDR of micro memory: lower | upper << 32 (MEM unused: micro memory is guest memory)"
  (declare (type u32 mem addr) (ignore mem))
  (let ((a (+ *vu-rec-micro* (logand addr #x3FF8))))
    (declare (type u32 a))
    (logior (mem-read 32 a :le) (ash (mem-read 32 (+ a 4) :le) 32))))

;; one instance: VU1's micro memory, 16 KiB, twice: a block that may leave status out is kept at its address with
;; bit 14 set (VU-REC-FETCH reads past it), so both ways of a program's blocks stay while its neighbours change
(defconstant +vu-rec-pc-mask+ #x3FFF)
(defconstant +vu-rec-no-status-bit+ #x4000)
(define-local-code isa.vu::vu :instances 1 :space 15 :fetch vu-rec-fetch :mem-type u32)

;;; ---- the pairs' facts, at translation ------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-rec-field-at (insn name)
    "the position of INSN's field NAME, or nil"
    (let ((f (find (symbol-name name) (insn-fields insn) :key (lambda (x) (symbol-name (first x))) :test #'string=)))
      (and f (second f))))

  (defun vu-rec-lower-vf (insn)
    "the lower INSN's VF fields: bit 0 fs (bits 15-11), bit 1 ft (bits 20-16)"
    (logior (if (eql (vu-rec-field-at insn 'fs) 11) 1 0) (if (eql (vu-rec-field-at insn 'ft) 16) 2 0)))

  (defun vu-rec-lower-names-p (insn test)
    "does a symbol of the lower INSN's semantics have a name TEST is true of?"
    (labels ((has (x) (cond ((symbolp x) (and x (funcall test (symbol-name x))))
                            ((atom x) nil)
                            (t (or (has (car x)) (has (cdr x)))))))
      (has (insn-body insn))))

  (defun vu-rec-lower-calls-p (insn)
    "does the lower INSN's semantics call a DEFCALL (a machine's hook: XGKICK, XTOP, XITOP)?"
    (labels ((has (x) (cond ((symbolp x) (and x (find-call x) t))
                            ((atom x) nil)
                            (t (or (has (car x)) (has (cdr x)))))))
      (has (insn-body insn))))

  (defun vu-rec-lower-timing (insn)
    "the timing state the lower INSN reads or writes (micro.lisp): bit 3 the branch rule's window (an integer
     op's write, SET-VIB; a branch's read, VIB), bit 4 the flags of 4 cycles before (*-SEEN), bit 5 Q's way
     and the cycle (VU-Q-ISSUE, VU-Q-LAND, VU-CYCLE), bit 7 P, its way and the cycle (MFP, EFU, VU-P-LAND)"
    (logior (if (vu-rec-lower-names-p insn (lambda (n) (or (member n '("SET-VIB" "VIB" "BRANCH-TO") :test #'string=)
                                                           (search "VI-BK" n))))
                8 0)
            (if (vu-rec-lower-names-p insn (lambda (n) (search "-SEEN" n))) 16 0)
            (if (or (vu-rec-q-p insn) (vu-rec-lower-names-p insn (lambda (n) (search "VU-CYCLE" n)))) 32 0)
            (if (vu-rec-lower-names-p insn (lambda (n) (member n '("P" "EFU" "VU-P-LAND") :test #'string=))) 128 0)))

  (defun vu-rec-q-p (insn)
    "does INSN (an upper or a lower) read or write Q, or Q's way (a symbol Q, VU-Q-ISSUE, VU-Q-LAND)?"
    (vu-rec-lower-names-p insn (lambda (n) (or (string= n "Q") (search "VU-Q" n))))))

(defmacro define-vu-rec-upper-q ()
  (let ((insns (isa-insn-list 'isa.vu::vu-upper)))
    `(progn
       (declaim (type (simple-array u8 (,(length insns))) *vu-rec-upper-q*))
       (defparameter *vu-rec-upper-q*
         (make-array ,(length insns) :element-type '(unsigned-byte 8)
                     :initial-contents ',(mapcar (lambda (i) (if (vu-rec-q-p i) 1 0)) insns))
         "1 for each upper instruction that reads Q (MULQ ADDQ ...: they do not wait for FDIV), by its decoder's
          index"))))

(define-vu-rec-upper-q)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-rec-vi-p (insn)
    "does INSN's semantics read or write a VI (micro.lisp's VI, SET-VI, VIB, SET-VIB)?"
    (vu-rec-lower-names-p insn (lambda (n) (member n '("VI" "SET-VI" "VIB" "SET-VIB") :test #'string=)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-rec-reads-status-p (insn)
    "does the lower INSN read status (FSAND, FSEQ, FSOR)?"
    (vu-rec-lower-names-p insn (lambda (n) (search "STATUS-SEEN" n))))
  (defun vu-rec-writes-mac-p (insn)
    "does the upper INSN write MAC whatever its fields and values, and so all of it (its DEFREGS' :whole)? One whose
     write stands under a test is not counted: the write before it then stays"
    (labels ((writes (x)
               (cond ((atom x) nil)
                     ((eq (car x) 'setf) (equal (second x) '(:rf isa.vu::mac)))
                     ((eq (car x) 'progn) (some #'writes (cdr x)))
                     ((member (car x) '(let let*)) (some #'writes (cddr x))))))
      (and (some #'writes (isel::insn-canon insn)) t))))

(defmacro define-vu-rec-vi-facts ()
  (flet ((table (isa var doc &optional (test #'vu-rec-vi-p))
           (let ((insns (isa-insn-list isa)))
             ;; a test that finds no instruction would leave the block's flags as they are, or status out where it is read
             (unless (or (some test insns) (eq var '*vu-rec-upper-vi*))
               (error "~S is empty, no instruction of ~S found for it: ~A" var isa doc))
             `((declaim (type (simple-array u8 (,(length insns))) ,var))
               (defparameter ,var
                 (make-array ,(length insns) :element-type '(unsigned-byte 8)
                             :initial-contents ',(mapcar (lambda (i) (if (funcall test i) 1 0)) insns))
                 ,doc)))))
    `(progn
       ,@(table 'isa.vu::vu-upper '*vu-rec-upper-vi* "1 for each upper instruction that reads or writes a VI (none)")
       ,@(table 'isa.vu::vu-lower '*vu-rec-lower-vi* "1 for each lower instruction that reads or writes a VI")
       ,@(table 'isa.vu::vu-lower '*vu-rec-lower-status* "1 for each lower instruction that reads status"
                #'vu-rec-reads-status-p)
       ,@(table 'isa.vu::vu-upper '*vu-rec-upper-mac* "1 for each upper instruction that writes MAC"
                #'vu-rec-writes-mac-p))))

(define-vu-rec-vi-facts)

(defmacro define-vu-rec-lower-facts ()
  (let ((insns (isa-insn-list 'isa.vu::vu-lower)))
    `(progn
       (declaim (type (simple-array u8 (,(length insns))) *vu-rec-lower-facts*))
       (defparameter *vu-rec-lower-facts*
         (make-array ,(length insns) :element-type '(unsigned-byte 8)
                     :initial-contents ',(mapcar (lambda (i) (logior (vu-rec-lower-vf i)
                                                                     (if (rec-branches-p i 'isa.vu::vu) 4 0)
                                                                     (if (vu-rec-lower-calls-p i) 64 0)
                                                                     (vu-rec-lower-timing i)))
                                                 insns))
         "each lower instruction's facts by its decoder's index: bit 0 a VF field fs, bit 1 a VF field ft,
          bit 2 a branch, bits 5-3 and 7 the timing state it reads or writes (VU-REC-LOWER-TIMING), bit 6 a call of a
          DEFCALL (the pair's pc and npc are then the state's: *REC-PC-EXACT*)"))))


(define-vu-rec-lower-facts)

(defun vu-rec-lower-index (w)
  "the decoder's index of the lower of pair W, or -1 (an I bit's lower is a value)"
  (declare (type u64 w))
  (if (logbitp 63 w) -1 (isa.vu::vu-decode-lower (ldb (byte 32 0) w))))

(defun vu-rec-lower-fact (w)
  "the facts of pair W's lower (none for an I bit's value)"
  (declare (type u64 w))
  (let ((li (vu-rec-lower-index w)))
    (declare (type (signed-byte 32) li))
    (if (< li 0) 0 (aref *vu-rec-lower-facts* li))))

(defun vu-rec-status-reader-p (w)
  "does pair W's lower read status?"
  (declare (type u64 w))
  (let ((li (vu-rec-lower-index w)))
    (declare (type (signed-byte 32) li))
    (and (>= li 0) (= (aref *vu-rec-lower-status* li) 1))))

(defun vu-rec-pair-word (w)
  "the S argument of pair W's calls: its stalls word, and in bits 63 and 60-56 whether and which register
   VU-STEP's keeping of the upper's destination for the lower changes anything in (the header)"
  (declare (type u64 w))
  (let* ((upper (ldb (byte 32 32) w)) (lower (ldb (byte 32 0) w))
         (ui (isa.vu::vu-decode-upper upper)) (li (vu-rec-lower-index w))
         (s (isa.vu::vu-pair-stalls (isa.vu::vu-pipe-of isa.vu::*vu-upper-pipe* ui)
                                    (isa.vu::vu-pipe-of isa.vu::*vu-lower-pipe* li) upper lower))
         (d (if (= (ldb (byte 4 2) upper) 15) (ldb (byte 5 16) upper) (ldb (byte 5 6) upper)))
         (vf (if (< li 0) 0 (aref *vu-rec-lower-facts* li)))
         (keep (and (/= d 0)
                    (or (and (logbitp 0 vf) (= (ldb (byte 5 11) lower) d))
                        (and (logbitp 1 vf) (= (ldb (byte 5 16) lower) d))))))
    (declare (type (signed-byte 32) ui li) (type u32 upper lower d) (type u8 vf) (type u64 s))
    (if keep (logior s (ash d 56) (ash 1 63)) s)))

(defun vu-rec-pair-ends-p (w)
  "is pair W one after which the next pair is the block's last (a branch: its delay slot; E: the program's last)?"
  (declare (type u64 w))
  (let ((li (vu-rec-lower-index w)))
    (declare (type (signed-byte 32) li))
    (or (logbitp 62 w) (and (>= li 0) (logbitp 2 (aref *vu-rec-lower-facts* li))))))

;;; ---- the pairs' entries -------------------------------------------------------------------

(declaim (type (unsigned-byte 128) *vu-rec-held*))
(defparameter *vu-rec-held* 0 "the upper's result, while the lower runs with the destination's old value")

(defmacro vu-rec-upper-body (fn)
  "the issue of the pair W of stalls word S, and its upper by FN, keeping its destination's old value for the
   lower where S says so (the header)"
  `(let ((upper (ldb (byte 32 32) w)))
     (declare (type u32 upper))
     (isa.vu::vu-pair-issue s)
     (if (logbitp 63 s)
         (let* ((d (ldb (byte 5 56) s)) (o (aref (isa.vu:vu-vf cpu) d)))
           (declare (type u8 d) (type (unsigned-byte 128) o))
           (,fn cpu upper)
           (setq *vu-rec-held* (aref (isa.vu:vu-vf cpu) d))
           (setf (aref (isa.vu:vu-vf cpu) d) o))
         (,fn cpu upper))
     nil))

(defmacro vu-rec-lower-body (form)
  "FORM (the lower, its word LOWER), the upper's result put back where S says so, and the retire -> true to
   leave the block: the program ended, or it did not go on to the next pair"
  `(let ((lower (ldb (byte 32 0) w)) (upper (ldb (byte 32 32) w)) (pc (isa.vu:vu-tpc cpu)))
     (declare (type u32 lower upper pc) (ignorable lower))
     ,form
     (when (logbitp 63 s) (setf (aref (isa.vu:vu-vf cpu) (ldb (byte 5 56) s)) *vu-rec-held*))
     (let ((end (isa.vu::vu-pair-retire s upper)))
       (or (= end 1) (/= (isa.vu:vu-tpc cpu) (logand (+ pc 8) (isa.vu:vu-micro-mask cpu)))))))

;; each instruction's entry with the pair's timing around it (the header's slow way), and the reference's run
;; of a pair through them
(define-rec-insn-entries isa.vu::vu-upper :prefix vu-rec-up :cname "vu_rec_up" :lambda-list (cpu w s)
  :declare ((type isa.vu:vu cpu) (type u64 w s)) :body vu-rec-upper-body :illegal isa.vu::vu-upper-illegal
  :address vu-rec-up-index-address :call vu-rec-up-call)

(defmacro vu-rec-lower-entry-body (fn)
  `(vu-rec-lower-body (,fn cpu lower)))

(define-rec-insn-entries isa.vu::vu-lower :prefix vu-rec-lo :cname "vu_rec_lo" :lambda-list (cpu w s)
  :declare ((type isa.vu:vu cpu) (type u64 w s)) :body vu-rec-lower-entry-body :illegal isa.vu::vu-lower-illegal
  :address vu-rec-lo-index-address :call vu-rec-lo-call)

;; an I bit: the lower word is I's value
(define-entry vu-rec-lo-i "vu_rec_lo_i" (cpu w s)
  (declare (type isa.vu:vu cpu) (type u64 w s))
  (vu-rec-lower-body (setf (isa.vu:vu-i cpu) lower)))

(defun vu-rec-up-address (w)
  "the entry of pair W's upper"
  (declare (type u64 w))
  (vu-rec-up-index-address (isa.vu::vu-decode-upper (ldb (byte 32 32) w))))

(defun vu-rec-lo-address (w)
  "the entry of pair W's lower"
  (declare (type u64 w))
  (if (logbitp 63 w) (entry-address vu-rec-lo-i) (vu-rec-lo-index-address (vu-rec-lower-index w))))

(defun vu-rec-pair (cpu w s)
  "pair W run by its two entries, as its block runs it -> true to leave (the reference's)"
  (declare (type isa.vu:vu cpu) (type u64 w s))
  (vu-rec-up-call (isa.vu::vu-decode-upper (ldb (byte 32 32) w)) cpu w s)
  (if (logbitp 63 w) (vu-rec-lo-i cpu w s) (vu-rec-lo-call (vu-rec-lower-index w) cpu w s)))

;;; ---- the instructions' bare entries --------------------------------------------------------
;;; A block's fast way (below) runs the timing itself and calls the instruction alone: (cpu word) -> nothing.
;;; An instruction with no semantics has none (its address 0): the block calls nothing for it.

(defmacro vu-rec-bare-body (fn)
  `(progn (,fn cpu insn) nil))

(define-rec-insn-entries isa.vu::vu-upper :prefix vu-rec-u :cname "vu_rec_u" :lambda-list (cpu insn)
  :declare ((type isa.vu:vu cpu) (type u32 insn)) :body vu-rec-bare-body :skip-empty t :address vu-rec-u-address)

(define-rec-insn-entries isa.vu::vu-lower :prefix vu-rec-l :cname "vu_rec_l" :lambda-list (cpu insn)
  :declare ((type isa.vu:vu cpu) (type u32 insn)) :body vu-rec-bare-body :skip-empty t :address vu-rec-l-address)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-rec-index-of (isa name)
    (insn-index (find-insn isa name))))

(defmacro vu-rec-fdiv-latency-form (li)
  "the cycles to Q of the lower instruction LI when it issues an FDIV result (micro.lisp: DIV SQRT 7, RSQRT
   13), else 0"
  `(let ((i ,li))
     (cond ((or (= i ,(vu-rec-index-of 'isa.vu::vu-lower 'isa.vu::div))
                (= i ,(vu-rec-index-of 'isa.vu::vu-lower 'isa.vu::sqrt))) 7)
           ((= i ,(vu-rec-index-of 'isa.vu::vu-lower 'isa.vu::rsqrt)) 13)
           (t 0))))

(defmacro define-vu-rec-efu-cycles ()
  (let ((insns (isa-insn-list 'isa.vu::vu-lower)))
    `(progn
       (declaim (type (simple-array u8 (,(length insns))) *vu-rec-efu-cycles*))
       (defparameter *vu-rec-efu-cycles*
         (make-array ,(length insns) :element-type '(unsigned-byte 8)
                     :initial-contents ',(mapcar (lambda (i) (isa.vu::vu-efu-cycles (insn-name i))) insns))
         "the cycles to P of each lower instruction, by its decoder's index: micro.lisp's *VU-EFU-CYCLES*, else 0"))))

(define-vu-rec-efu-cycles)

(defun vu-rec-efu-latency (w)
  "the cycles to P of pair W's lower when it issues an EFU result, else 0"
  (declare (type u64 w))
  (let ((li (vu-rec-lower-index w)))
    (declare (type (signed-byte 32) li))
    (if (< li 0) 0 (aref *vu-rec-efu-cycles* li))))

;; the entry that counts a block's run that took its slow way
(declaim (type u64 *vu-rec-slow*))
(defparameter *vu-rec-slow* 0 "block runs that took the slow way (their timing a pair's own)")
(define-entry vu-rec-count-slow "vu_rec_count_slow" (cpu)
  (declare (type isa.vu:vu cpu) (ignore cpu))
  (setq *vu-rec-slow* (wrap 64 (+ *vu-rec-slow* 1)))
  nil)

;;; ---- translation ---------------------------------------------------------------------------
;;; A block has two ways through its pairs. The fast way holds the pairs' timing as it is when nothing the
;;; block did not write itself makes a pair wait: each pair's issue cycle is then the block's first cycle
;;; (C0, in r12) plus a number worked out here from the stalls words (the pipeline's model, micro.lisp's
;;; VU-PAIR-READY: a lane an earlier pair of the block wrote, an FDIV or EFU result an earlier pair issued). Its
;;; entry tests that: a lane written before the block is readable by the cycle each of the first pairs that
;;; reads it issues at (one written before the block is readable at C0 + 3 at the latest, which VF-READY-MAX
;;; tells), and so is an FDIV result on its way, and an EFU one, for the first pair that waits for it. Else the slow way:
;;; each pair the two entries that run its whole timing (VU-REC-UP/, VU-REC-LO/). Either way the state after
;;; each pair is VU-STEP's, its flags ring, VF-READY, Q's and P's landing and the branch rule's window included.
;;;
;;; The block: rbx the state, r12 C0, 32 bytes of the frame the upper's destination kept for the lower (the
;;; header), and guest memory (the block's second argument) for a lower's plan. It returns the pairs run in eax.

(defconstant +vu-rec-max-pairs+ 64 "the most pairs a block holds (lcode.lisp's mask has a bit each)")

(defmacro vu-off (slot) `(slot-offset isa.vu:vu ,(intern (symbol-name slot) :isa.vu)))

(declaim (type (simple-array u64 (64)) *vu-rec-w* *vu-rec-s*)
         (type (simple-array u32 (64)) *vu-rec-t*)
         (type (simple-array (signed-byte 32) (128)) *vu-rec-ready*))
(defparameter *vu-rec-w* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0) "the block's pairs")
(defparameter *vu-rec-s* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0) "their S words")
(defparameter *vu-rec-t* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
  "the fast way: each pair's issue cycle less C0")
(defparameter *vu-rec-ready* (make-array 128 :element-type '(signed-byte 32) :initial-element 0)
  "the schedule: each lane's cycle less C0 it is readable from when the block wrote it, else -1")

(defun vu-rec-flags-to-hist (k)
  "the flags into the ring's slot (C0 + K) mod 4"
  (declare (type u32 k))
  (rec-sched-ring32-idx k 3)
  (rec-sched-ring32-store (vu-off mac) (vu-off mac-hist))
  (rec-sched-ring32-store (vu-off status) (vu-off status-hist))
  (rec-sched-ring32-store (vu-off clip) (vu-off clip-hist))
  nil)

(defun vu-rec-schedule (n)
  "the fast way's issue cycles of the block's N pairs (*vu-rec-t*), from their S words"
  (declare (type u32 n))
  (dotimes (l 128) (setf (aref *vu-rec-ready* l) -1))
  (let ((at 0) (q -1) (p -1))
    (declare (type (signed-byte 32) at q p))
    (dotimes (j n)
      (let ((s (aref *vu-rec-s* j)) (now at))
        (declare (type u64 s) (type (signed-byte 32) now))
        (dotimes (k 4)
          (let ((x (ldb (byte 9 (* 9 k)) s)))
            (declare (type u32 x))
            (unless (= x 0)
              (dotimes (l 4)
                (when (logbitp (- 3 l) x)
                  (let ((r (aref *vu-rec-ready* (+ (* 4 (ash x -4)) l))))
                    (when (> r now) (setq now r))))))))
        (when (and (logbitp 54 s) (> q now)) (setq now q))
        (when (and (logbitp 55 s) (> (- p 1) now)) (setq now (- p 1)))
        (setf (aref *vu-rec-t* j) now)
        (dotimes (k 2)
          (let ((x (ldb (byte 9 (+ 36 (* 9 k))) s)))
            (declare (type u32 x))
            (unless (= x 0)
              (dotimes (l 4)
                (when (logbitp (- 3 l) x) (setf (aref *vu-rec-ready* (+ (* 4 (ash x -4)) l)) (+ now 4)))))))
        (let ((lat (vu-rec-fdiv-latency-form (vu-rec-lower-index (aref *vu-rec-w* j)))))
          (unless (= lat 0) (setq q (+ now lat))))
        (let ((lat (vu-rec-efu-latency (aref *vu-rec-w* j))))
          (unless (= lat 0) (setq p (+ now lat))))
        (setq at (+ now 1)))))
  nil)

(declaim (type (simple-array u32 (1024)) *vu-rec-checks*) (type u32 *vu-rec-nchecks*))
(defparameter *vu-rec-checks* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
  "the ends of the entry tests' jumps to the slow way")
(defparameter *vu-rec-nchecks* 0)

(defun vu-rec-note-check (at)
  (declare (type u32 at))
  (setf (aref *vu-rec-checks* *vu-rec-nchecks*) at)
  (setq *vu-rec-nchecks* (+ *vu-rec-nchecks* 1))
  nil)

(defun vu-rec-emit-checks (n)
  "the fast way's entry tests (above), each a jump to the slow way -> the list's last jump's end (they are
   patched by VU-REC-PATCH-CHECKS); C0 in r12"
  (declare (type u32 n))
  (dotimes (l 128) (setf (aref *vu-rec-ready* l) 0))       ; 1: the block wrote the lane before
  (setq *vu-rec-nchecks* 0)
  ;; every lane written before the block readable from C0 + 3
  (vu-rec-note-check (rec-sched-cmp-base-gt (vu-off vf-ready-max) 3))
  (let ((fdiv 0) (efu 0))
    (declare (type u8 fdiv efu))
    (dotimes (j n)
      (let ((s (aref *vu-rec-s* j)) (now (aref *vu-rec-t* j)))
        (declare (type u64 s) (type u32 now))
        (when (< now 3)
          (dotimes (k 4)
            (let ((x (ldb (byte 9 (* 9 k)) s)))
              (declare (type u32 x))
              (unless (= x 0)
                (dotimes (l 4)
                  (let ((i (+ (* 4 (ash x -4)) l)))
                    (when (and (logbitp (- 3 l) x) (= (aref *vu-rec-ready* i) 0))
                      (vu-rec-note-check (rec-sched-cmp-base-gt (+ (vu-off vf-ready) (* 8 i)) now)))))))))
        ;; the first pair that waits for an FDIV result before the block issues one: one on its way is
        ;; there by then
        (when (and (= fdiv 0) (logbitp 54 s))
          (setq fdiv 1)
          (let ((skip (rec-sched-cmp-u8-ne (vu-off q-pending) 1)))
            (vu-rec-note-check (rec-sched-cmp-base-gt (vu-off q-ready) now))
            (rec-patch-rel32 skip)))
        (unless (= (vu-rec-fdiv-latency-form (vu-rec-lower-index (aref *vu-rec-w* j))) 0) (setq fdiv 1))
        ;; the EFU's the same; its pair waits for the cycle before the result lands (every EFU op's pair waits)
        (when (and (= efu 0) (logbitp 55 s))
          (setq efu 1)
          (let ((skip (rec-sched-cmp-u8-ne (vu-off p-pending) 1)))
            (vu-rec-note-check (rec-sched-cmp-base-gt (vu-off p-ready) (+ now 1)))
            (rec-patch-rel32 skip)))
        (dotimes (k 2)
          (let ((x (ldb (byte 9 (+ 36 (* 9 k))) s)))
            (declare (type u32 x))
            (unless (= x 0)
              (dotimes (l 4)
                (when (logbitp (- 3 l) x) (setf (aref *vu-rec-ready* (+ (* 4 (ash x -4)) l)) 1)))))))))
  nil)

;; the fast way keeps the state a pair's timing moves where something reads it: the block's first pair (the
;; block may be left after it), its last, and a pair whose lower reads it (its facts, VU-REC-LOWER-TIMING).
;; Between them the branch rule's window owes the cycles gone (*vu-rec-bk-owed*) and pc and npc the pairs
;; stepped (*vu-rec-pc-owed*): the pairs between are none of a branch's (a branch's delay slot is its block's
;; last pair), so each moved them on by one pair
(declaim (type u32 *vu-rec-bk-owed* *vu-rec-pc-owed*))
(defparameter *vu-rec-bk-owed* 0)
(defparameter *vu-rec-pc-owed* 0)

(defun vu-rec-emit-q-land (now)
  "Q lands if its cycle C0 + NOW has come"
  (declare (type u32 now))
  (let ((skip (rec-sched-cmp-u8-ne (vu-off q-pending) 1)))
    (let ((later (rec-sched-cmp-base-gt (vu-off q-ready) now)))
      (rec-sched-copy-u32 (vu-off q-next) (vu-off q))
      (rec-sched-store-u8 (vu-off q-pending) 0)
      (rec-patch-rel32 later)
      (rec-patch-rel32 skip)))
  nil)

(defun vu-rec-emit-p-land (by)
  "P lands if its cycle is C0 + BY or before"
  (declare (type u32 by))
  (let ((skip (rec-sched-cmp-u8-ne (vu-off p-pending) 1)))
    (let ((later (rec-sched-cmp-base-gt (vu-off p-ready) by)))
      (rec-sched-copy-u32 (vu-off p-next) (vu-off preg))
      (rec-sched-store-u8 (vu-off p-pending) 0)
      (rec-patch-rel32 later)
      (rec-patch-rel32 skip)))
  nil)

(declaim (type (simple-array u64 (2)) *vu-rec-lanes*))
(defparameter *vu-rec-lanes* (make-array 2 :element-type '(unsigned-byte 64) :initial-element 0))

;; the fast way's stores no later read can see are left out: the flags ring's slot for a cycle a later cycle of
;; the block writes again unless a pair that reads the flags (seen: VU-REC-SEEN-P) reads it first, and a lane's
;; ready cycle a later pair of the block writes again. The block's first pair keeps all of its own (the block
;; may be left after it)
(defun vu-rec-seen-p (p n)
  "does the fast way's pair P of N load the flags of 4 cycles before?"
  (declare (type u32 p n))
  (or (= p 0) (= p (- n 1)) (logbitp 4 (vu-rec-lower-fact (aref *vu-rec-w* p)))))

(defun vu-rec-hist-live-p (j c n)
  "is the flags ring's write for cycle C (less C0) of the fast way's pair J of N read before it is written again?"
  (declare (type u32 j c n))
  (or (= j 0)
      (>= (+ c 3) (aref *vu-rec-t* (- n 1)))
      (let ((r nil))
        (dotimes (p n)
          (when (and (= (aref *vu-rec-t* p) (+ c 4)) (vu-rec-seen-p p n)) (setq r t)))
        r)))

;; the flags an upper writes and nobody sees: MAC, which the next upper that writes it writes whole. Status too is then
;; dead but for its sticky bits, which the weakening VU-STATUS gives up
(defun vu-rec-mac-dead-p (j n)
  "is what the upper of the fast way's pair J of N writes to MAC written again before the flags ring takes it for a
   read (VU-REC-HIST-LIVE-P)? No later block is looked at: the block's last write stays"
  (declare (type u32 j n))
  (let ((k (+ j 1)) (dead nil) (live (vu-rec-hist-live-p j (aref *vu-rec-t* j) n)))
    (declare (type u32 k))
    (loop
      (when (or live (>= k n)) (return))
      (let* ((now (aref *vu-rec-t* k)) (c (+ (aref *vu-rec-t* (- k 1)) 1))
             (ui (isa.vu::vu-decode-upper (ldb (byte 32 32) (aref *vu-rec-w* k)))))
        (declare (type u32 now c) (type (signed-byte 32) ui))
        ;; the cycles pair K waited take the flags of before it (VU-REC-EMIT-FAST-PAIR)
        (when (> (- now c) 4) (setq c (- now 4)))
        (loop while (< c now) do
          (when (vu-rec-hist-live-p k c n) (setq live t))
          (setq c (+ c 1)))
        (when live (return))
        (when (and (>= ui 0) (= (aref *vu-rec-upper-mac* ui) 1)) (setq dead t) (return))
        (when (vu-rec-hist-live-p k now n) (setq live t))
        (setq k (+ k 1))))
    dead))

(defun vu-rec-flags-dead (j n)
  "the bits of MAC dead after the upper of pair J of N, as the plans' contracts ask (*REC-DEAD-FIELDS*). Asked only
   where status may go too: no plan leaves MAC out alone"
  (declare (type u32 j n))
  (if (and (= *vu-rec-no-status* 1) (vu-rec-mac-dead-p j n)) #xFFFFFFFF 0))

(defun vu-rec-written-later (j n)
  "the 128 lanes' bits (the stalls words' writes, VF << 2 | lane) the pairs after J of N write: 2 64-bit words in
   *vu-rec-lanes*"
  (declare (type u32 j n))
  (setf (aref *vu-rec-lanes* 0) 0 (aref *vu-rec-lanes* 1) 0)
  (loop for k from (+ j 1) below n do
    (let ((s (aref *vu-rec-s* k)))
      (declare (type u64 s))
      (dotimes (h 2)
        (let ((x (ldb (byte 9 (+ 36 (* 9 h))) s)))
          (declare (type u32 x))
          (unless (= x 0)
            (dotimes (l 4)
              (when (logbitp (- 3 l) x)
                (let ((i (+ (* 4 (ash x -4)) l)))
                  (declare (type u32 i))
                  (setf (aref *vu-rec-lanes* (ash i -6))
                        (logior (aref *vu-rec-lanes* (ash i -6)) (ash 1 (logand i 63))))))))))))
  nil)

;;; ---- the block's registers in host registers --------------------------------------------------------------
;;; The fast way holds the hot VI in the map's GPR aliases (emit.lisp's, REC-CHOOSE-HOT) and the hot VF and ACC in
;;; vector aliases (vec.lisp's 128-bit state slots: the map's :vec-files names VF, ACC is a slot), as a block of
;;; the other guests does: its plans read and write them there (gen.lisp's REC-GPR-IN, REC-VSLOT-IN ...). They are
;;; loaded past the entry's checks (the slow way reads the state), stored before each exit, and around each call
;;; that is left (a bare entry): before it the state gets what the call may read, after it the aliases what the
;;; call may have written or the call clobbered. The ABI keeps the callee-saved GPR aliases across a call, so a
;;; call of an instruction that touches no VI (an upper's, *VU-REC-UPPER-VI*) leaves those as they are; it
;;; clobbers every vector register and the caller-saved GPR alias. The frame saves the callee-saved aliases the
;;; block gives out (REC-SCHED-FRAME-BEGIN). The upper's destination kept for the lower (the header) is copied in
;;; the state, so that VF stays there for the block (REC-VSLOT-BAN).
;;;
;;; A register's alias saves a state access at each use and costs one at each stretch between calls it is used
;;; in (a load, a store): the first pass counts both (VU-REC-COUNT) and leaves the hot choice the uses less the
;;; stretches, plus 1 (REC-CHOOSE-HOT takes two at least).

(declaim (type u64 *vu-rec-native-made* *vu-rec-lower-native-made* *vu-rec-held-vi* *vu-rec-held-vec* *vu-rec-syncs*)
         (type u32 *vu-rec-kept* *vu-rec-gseg* *vu-rec-vseg*)
         (type (simple-array u8 (16)) *vu-rec-uses0* *vu-rec-gsegs*)
         (type (simple-array u32 (16)) *vu-rec-glast*)
         (type (simple-array u8 (16)) *vu-rec-vuses0* *vu-rec-vsegs*)
         (type (simple-array u32 (16)) *vu-rec-vlast*))
(defparameter *vu-rec-native-made* 0 "uppers translated to their plans")
(defparameter *vu-rec-lower-native-made* 0 "lowers translated to their plans")
(declaim (type (simple-array u64 (6)) *vu-rec-called*))
(defparameter *vu-rec-called* (make-array 6 :element-type '(unsigned-byte 64) :initial-element 0)
  "uppers (even) and lowers (odd) translated to a call of their entry: no plan or its guards fail, no room in the
   block's buffer, none in its pool")
(defparameter *vu-rec-held-vi* 0 "VI held in host registers, over the blocks made")
(defparameter *vu-rec-held-vec* 0 "VF and ACC held in host vector registers, over the blocks made")
(defparameter *vu-rec-syncs* 0 "calls of a bare entry with aliases stored or loaded around them")
(defparameter *vu-rec-kept* 0 "the block's GPR aliases a call keeps (REC-ALIASES-SAVED)")
(defparameter *vu-rec-gseg* 0 "the first pass: the stretches between calls that touch a VI")
(defparameter *vu-rec-vseg* 0 "the first pass: the stretches between calls")
(defparameter *vu-rec-uses0* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *vu-rec-gsegs* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "each VI's stretches it is used in")
(defparameter *vu-rec-glast* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *vu-rec-vuses0* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *vu-rec-vsegs* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "each 128-bit state slot's stretches it is used in")
(defparameter *vu-rec-vlast* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))

(defun vu-rec-plan-p (lower word)
  "does the upper (LOWER 0) or lower (LOWER 1) WORD have a plan whose guards hold?"
  (declare (type u8 lower) (type u32 word))
  (if (= lower 1) (vu-rec-lower-native-p word) (vu-rec-native-p word)))

(defun vu-rec-count-insn (lower word vi)
  "the first pass of the upper (LOWER 0) or lower (LOWER 1) WORD, VI 1 when it touches a VI: its plan's registers
   counted with the stretch each is used in, or its call a stretch's end"
  (declare (type u8 lower vi) (type u32 word))
  (if (vu-rec-plan-p lower word)
      (let ((nv *rec-vslot-n*))
        (declare (type u8 nv))
        (dotimes (g 16) (setf (aref *vu-rec-uses0* g) (aref *rec-uses* g)))
        (dotimes (k +rec-vslot-max+) (setf (aref *vu-rec-vuses0* k) (if (< k nv) (aref *rec-vslot-uses* k) 0)))
        (if (= lower 1) (vu-rec-lower-native word nil) (vu-rec-native word nil))
        (dotimes (g 16)
          (when (and (/= (aref *rec-uses* g) (aref *vu-rec-uses0* g)) (/= (aref *vu-rec-glast* g) *vu-rec-gseg*))
            (setf (aref *vu-rec-glast* g) *vu-rec-gseg* (aref *vu-rec-gsegs* g) (min 255 (+ (aref *vu-rec-gsegs* g) 1)))))
        (dotimes (k *rec-vslot-n*)
          (when (and (/= (aref *rec-vslot-uses* k) (aref *vu-rec-vuses0* k)) (/= (aref *vu-rec-vlast* k) *vu-rec-vseg*))
            (setf (aref *vu-rec-vlast* k) *vu-rec-vseg* (aref *vu-rec-vsegs* k) (min 255 (+ (aref *vu-rec-vsegs* k) 1))))))
      (progn (setq *vu-rec-vseg* (+ *vu-rec-vseg* 1))
             (when (= vi 1) (setq *vu-rec-gseg* (+ *vu-rec-gseg* 1)))))
  nil)

(defun vu-rec-worth (uses segs)
  "the hot choice's count of a register used USES times in SEGS stretches (the section's header)"
  (declare (type u8 uses segs))
  (if (> uses segs) (min 255 (+ 1 (- uses segs))) 0))

(defun vu-rec-count (n)
  "the first pass over the block's N pairs: the registers their plans use, the temporaries they take, the VF the
   frame copies kept in the state; then the hot registers chosen (REC-CHOOSE-HOT)"
  (declare (type u32 n))
  (dotimes (g *rec-gprs-held*) (setf (aref *rec-uses* g) 0))
  (dotimes (g 16) (setf (aref *vu-rec-gsegs* g) 0 (aref *vu-rec-glast* g) 0))
  (dotimes (k +rec-vslot-max+) (setf (aref *vu-rec-vsegs* k) 0 (aref *vu-rec-vlast* k) 0))
  (setq *rec-temps-max* 0 *rec-counting* 1 *vu-rec-gseg* 1 *vu-rec-vseg* 1)
  (rec-vbegin-block)
  (dotimes (j n)
    (let* ((w (aref *vu-rec-w* j)) (s (aref *vu-rec-s* j)) (upper (ldb (byte 32 32) w)) (lower (ldb (byte 32 0) w))
           (ui (isa.vu::vu-decode-upper upper)) (li (vu-rec-lower-index w)))
      (declare (type u64 w s) (type u32 upper lower) (type (signed-byte 32) ui li))
      (when (logbitp 63 s) (rec-vslot-ban (+ (vu-off vf) (* 16 (ldb (byte 5 56) s)))))
      (setq *rec-dead-fields* (vu-rec-flags-dead j n))
      (unless (< ui 0) (vu-rec-count-insn 0 upper (aref *vu-rec-upper-vi* ui)))
      (setq *rec-dead-fields* 0)
      (when (and (>= li 0) (not (logbitp 63 w))) (vu-rec-count-insn 1 lower (aref *vu-rec-lower-vi* li)))))
  (dotimes (g 16) (setf (aref *rec-uses* g) (vu-rec-worth (aref *rec-uses* g) (aref *vu-rec-gsegs* g))))
  (dotimes (k *rec-vslot-n*)
    (setf (aref *rec-vslot-uses* k) (vu-rec-worth (aref *rec-vslot-uses* k) (aref *vu-rec-vsegs* k))))
  (setq *rec-counting* 0)
  (rec-choose-hot)
  (setq *rec-dirty* 0 *rec-vdirty* 0 *vu-rec-kept* (rec-aliases-saved))
  (dotimes (g 16) (unless (= (aref *rec-alias* g) +no-reg+) (setq *vu-rec-held-vi* (wrap 64 (+ *vu-rec-held-vi* 1)))))
  (setq *vu-rec-held-vec* (wrap 64 (+ *vu-rec-held-vec* *rec-valias-n*)))
  nil)

(defun vu-rec-aliases-p ()
  "does the block hold a register in a host register?"
  (or (/= *rec-valias-n* 0) (let ((a nil)) (dotimes (g 16) (unless (= (aref *rec-alias* g) +no-reg+) (setq a t))) a)))

(defun vu-rec-store-gprs (all)
  "store the GPR aliases written since they were loaded: ALL 1 every one, else the ones a call clobbers; those
   stored are clean"
  (declare (type u8 all))
  (dotimes (g 16)
    (let ((a (aref *rec-alias* g)))
      (declare (type u8 a))
      (when (and (/= a +no-reg+) (or (= all 1) (not (logbitp a *vu-rec-kept*))))
        (let ((bit (ash 1 (rec-alias-slot a))))
          (declare (type u64 bit))
          (when (/= (logand *rec-dirty* bit) 0)
            (rec-store-gpr g a)
            (setq *rec-dirty* (logand *rec-dirty* (lognot bit))))))))
  nil)

(defun vu-rec-load-gprs (all)
  "load the GPR aliases from the state: ALL 1 every one, else the ones a call clobbers"
  (declare (type u8 all))
  (dotimes (g 16)
    (let ((a (aref *rec-alias* g)))
      (declare (type u8 a))
      (when (and (/= a +no-reg+) (or (= all 1) (not (logbitp a *vu-rec-kept*))))
        (rec-load-gpr a g))))
  nil)

(defun vu-rec-sync-out ()
  "before an exit: every alias written into the state, the code after the exit's test still holding them
   written (their dirty bits kept)"
  (when (vu-rec-aliases-p)
    (let ((d *rec-dirty*) (vd *rec-vdirty*))
      (declare (type u64 d) (type u32 vd))
      (rec-mov (rec-reg :context) (rec-sched-state-reg))
      (vu-rec-store-gprs 1)
      (rec-vflush-dirty)
      (setq *rec-dirty* d *rec-vdirty* vd)))
  nil)

(defun vu-rec-call-around (entry word vi)
  "the call of the bare entry ENTRY with WORD, the block's aliases around it (the section's header): VI 1 when
   the instruction touches a VI"
  (declare (type u64 entry) (type u32 word) (type u8 vi))
  (let ((sync (vu-rec-aliases-p)))
    (when sync
      (setq *vu-rec-syncs* (wrap 64 (+ *vu-rec-syncs* 1)))
      (rec-mov (rec-reg :context) (rec-sched-state-reg))
      (vu-rec-store-gprs vi)
      (rec-vflush-dirty))
    (rec-sched-call2 entry word 0)
    (when sync
      (rec-mov (rec-reg :context) (rec-sched-state-reg))
      (vu-rec-load-gprs vi)
      (rec-vload-hot)))
  nil)

(defun vu-rec-exit (k)
  "leave the fast way with K pairs run, its aliases stored"
  (declare (type u32 k))
  (vu-rec-sync-out)
  (rec-sched-exit k)
  nil)

(defconstant +vu-rec-insn-max-bytes+ 24576
  "the most code one VU instruction's plan may take: an FMAC upper's plan (four lanes of the VU's float
   arithmetic, isel's) writes up to some 18 KiB, more than +REC-INSN-MAX-BYTES+ (rec_vu1_x86 overran
   *REC-CODE* with that bound)")

(defconstant +vu-rec-code-limit+ 131072
  "the bytes of *REC-CODE* a VU1 block may take, all of it: what a block of +VU-REC-MAX-PAIRS+ pairs keeps free
   for its later pairs' calls and the slow way is 32 KiB, and 3 KiB more for each register it holds; with a plan's
   +VU-REC-INSN-MAX-BYTES+ that passes *REC-CODE-LIMIT* from the third register on, and its first pairs were
   never their plans")

(defun vu-rec-emit-insn (lower word pc rem total entry vi)
  "the upper (LOWER 0) or lower (LOWER 1) instruction WORD at PC: its plan (isel's, VU-REC-NATIVE or
   VU-REC-LOWER-NATIVE) where one's guards hold and the block's code buffer and pool have room for what it and
   the remaining REM fast / TOTAL slow pairs may add, else a call of its bare entry ENTRY (0: it has none), the
   aliases around it (VI 1: it touches a VI). The plan reads the state from the context register: rbx's, which
   the plan's scratch registers may hold (as rbp, which the block's entry keeps), and which it has back from
   there after"
  (declare (type u8 lower vi) (type u32 word pc rem total) (type u64 entry))
  (let* ((why (cond ((not (vu-rec-plan-p lower word)) 0)
                    ((> (+ *rec-pos* +vu-rec-insn-max-bytes+ (* 384 rem) (* 128 total)
                           ;; each pair's two calls may store and load every alias around them
                           (* 48 rem (+ *rec-nalias* *rec-valias-n*))
                           (* 16 (+ *rec-npool* +rec-pool-insn+)) 256)
                        +vu-rec-code-limit+)
                     2)
                    ((or (> (+ *rec-npool* +rec-pool-insn+) +rec-pool-max+)
                         (> (+ *rec-nfix* +rec-pool-insn-loads+) +rec-pool-loads+))
                     4)
                    (t 6)))
         (native (= why 6)))
    (declare (type u32 why))
    (when (and (not native) (/= entry 0))
      (setf (aref *vu-rec-called* (+ why lower)) (wrap 64 (+ (aref *vu-rec-called* (+ why lower)) 1))))
    (when native
      (setq *rec-insn-pc* pc)
      (rec-mov (rec-reg :context) (rec-sched-state-reg))
      ;; a lower's plan may read or write data memory: [membase + its address]
      (when (= lower 1) (rec-sched-membase))
      ;; false: its code was taken back (gen.lisp, WITH-REC-UNDO), and the pair calls the entry
      (setq native (if (= lower 1) (vu-rec-lower-native word t) (vu-rec-native word t))))
    (cond (native
           (if (= lower 1)
               (setq *vu-rec-lower-native-made* (wrap 64 (+ *vu-rec-lower-native-made* 1)))
               (setq *vu-rec-native-made* (wrap 64 (+ *vu-rec-native-made* 1))))
           (rec-mov (rec-sched-state-reg) (rec-reg :context)))
          ((/= entry 0) (vu-rec-call-around entry word vi))))
  nil)

(defun vu-rec-emit-fast-pair (j n w s pc)
  "the fast way's J-th pair W of N (S its S word, PC its address): the timing at its schedule's cycles
   (*vu-rec-t*), the upper's and the lower's bare entries"
  (declare (type u32 j n pc) (type u64 w s))
  (let* ((now (aref *vu-rec-t* j)) (before (if (= j 0) 0 (+ (aref *vu-rec-t* (- j 1)) 1)))
         (waited (- now before)) (upper (ldb (byte 32 32) w)) (lower (ldb (byte 32 0) w))
         (ui (isa.vu::vu-decode-upper upper)) (li (vu-rec-lower-index w)) (facts (vu-rec-lower-fact w))
         (first (= j 0)) (last (= j (- n 1)))
         (keep (logbitp 63 s)) (vfd (+ (vu-off vf) (* 16 (ldb (byte 5 56) s)))))
    (declare (type u32 now before waited upper lower vfd) (type (signed-byte 32) ui li) (type u8 facts))
    ;; ---- VU-PAIR-ISSUE
    ;; the flags ring for the cycles it waited
    (let ((c (if (> waited 4) (- now 4) before)))
      (declare (type u32 c))
      (loop while (< c now) do
        (when (vu-rec-hist-live-p j c n) (vu-rec-flags-to-hist c))
        (setq c (+ c 1))))
    ;; the flags it reads: those of 4 cycles before
    (when (or first last (logbitp 4 facts))
      (rec-sched-ring32-idx now 3)
      (rec-sched-ring32-load (vu-off mac-hist) (vu-off mac-seen))
      (rec-sched-ring32-load (vu-off status-hist) (vu-off status-seen))
      (rec-sched-ring32-load (vu-off clip-hist) (vu-off clip-seen)))
    ;; Q lands if its cycle has come: before a pair of the FDIV unit (S's bit 54) or one that reads Q
    (when (or first last (logbitp 54 s) (logbitp 5 facts) (and (>= ui 0) (= (aref *vu-rec-upper-q* ui) 1)))
      (vu-rec-emit-q-land now))
    ;; P the same: before a pair of the EFU (S's bit 55), which waited for the cycle before it, or one that reads P
    (when (or first last (logbitp 55 s) (logbitp 7 facts))
      (vu-rec-emit-p-land (if (logbitp 55 s) (+ now 1) now)))
    ;; the branch rule's window less the cycles gone
    (setq *vu-rec-bk-owed* (+ *vu-rec-bk-owed* waited 1))
    (when (or first last (logbitp 3 facts))
      (rec-sched-sat-sub-u8 (vu-off vi-bk-left) *vu-rec-bk-owed*)
      (setq *vu-rec-bk-owed* 0))
    (unless (= waited 0) (rec-sched-add-u64 (vu-off stalls) waited))
    (when (or (logbitp 5 facts) (logbitp 7 facts))
      (rec-sched-store-base (vu-off cycle) now))
    ;; pc and npc the pairs owed; step-begin: nnpc <- npc + 8
    (when (or first last (logbitp 2 facts) (logbitp 6 facts))
      (rec-sched-advance-pc (vu-off npc) (vu-off tpc) (vu-off nnpc) *vu-rec-pc-owed* +vu-rec-pc-mask+)
      (setq *vu-rec-pc-owed* 0))
    ;; ---- the upper, its destination kept for the lower where S says so (the header), the lower
    (when keep (rec-sched-copy16 0 vfd 1 0))
    (setq *rec-dead-fields* (vu-rec-flags-dead j n))
    (unless (< ui 0)
      (unless (= *rec-dead-fields* 0) (setq *vu-rec-flags-out* (wrap 64 (+ *vu-rec-flags-out* (aref *vu-rec-upper-mac* ui)))))
      (vu-rec-emit-insn 0 upper pc (- n j) n (vu-rec-u-address ui) (aref *vu-rec-upper-vi* ui)))
    (setq *rec-dead-fields* 0)
    (when keep (rec-sched-copy16 0 vfd 1 16) (rec-sched-copy16 1 0 0 vfd))
    (cond ((logbitp 63 w) (rec-sched-store-u32 (vu-off i) lower))
          ((>= li 0)
           ;; a call keeps the state's npc: a branch's goal in a delay slot (the block's first or last pair)
           (setq *rec-pc-exact* (if (or first last (logbitp 2 facts) (logbitp 6 facts)) 1 0))
           (vu-rec-emit-insn 1 lower pc (- n j) n (vu-rec-l-address li) (aref *vu-rec-lower-vi* li))
           (setq *rec-pc-exact* 0)))
    (when keep (rec-sched-copy16 1 16 0 vfd))
    ;; ---- VU-PAIR-RETIRE
    (when (vu-rec-hist-live-p j now n) (vu-rec-flags-to-hist now))
    (let ((x (logior (ldb (byte 9 36) s) (ash (ldb (byte 9 45) s) 9))))
      (declare (type u32 x))
      (unless (= x 0)
        (vu-rec-written-later (if first n j) n)
        (rec-sched-load-base (+ now 4))
        (dotimes (k 2)
          (let ((a (ldb (byte 9 (* 9 k)) x)))
            (declare (type u32 a))
            (unless (= a 0)
              (dotimes (l 4)
                (let ((i (+ (* 4 (ash a -4)) l)))
                  (declare (type u32 i))
                  (when (and (logbitp (- 3 l) a) (not (logbitp (logand i 63) (aref *vu-rec-lanes* (ash i -6)))))
                    (rec-sched-store-acc64 (+ (vu-off vf-ready) (* 8 i)))))))))
        ;; the latest ready cycle: the block's last writing pair's
        (when (and (= (aref *vu-rec-lanes* 0) 0) (= (aref *vu-rec-lanes* 1) 0))
          (rec-sched-store-acc64 (vu-off vf-ready-max)))))
    ;; the cycle, the pairs counted, step-end (tpc <- npc cut to micro memory, npc <- nnpc): where the block
    ;; may be left
    (if (or first last (logbitp 2 facts) (logbitp 6 facts))
        (rec-sched-retire-pc (vu-off npc) (vu-off tpc) (vu-off nnpc) +vu-rec-pc-mask+)
        (setq *vu-rec-pc-owed* (+ *vu-rec-pc-owed* 1)))
    (when (or first last)
      (rec-sched-store-base (vu-off cycle) (+ now 1))
      (rec-sched-add-u64 (vu-off steps) (if first 1 (- n 1)))
      ;; the pair after an E bit's ends the program
      (let ((go (rec-sched-cmp-u8-ne (vu-off running) 2)))
        (rec-sched-store-u8 (vu-off running) 0)
        (vu-rec-exit (+ j 1))
        (rec-patch-rel32 go)))
    ;; E: the next pair is the last
    (when (logbitp 62 w) (rec-sched-store-u8 (vu-off running) 2))
    ;; on to the next pair, else the block is left (the first pair's tpc: npc may not have been its pc + 8)
    (when (and first (not last))
      (let ((next (rec-sched-cmp-u32-eq (vu-off tpc) (logand (+ pc 8) +vu-rec-pc-mask+))))
        (vu-rec-exit (+ j 1))
        (rec-patch-rel32 next))))
  nil)

(defun vu-rec-emit-slow-pair (j w s)
  "the slow way's J-th pair W, S its S word: its upper's entry and its lower's, which run its timing, and the
   block left with J + 1 pairs run when the lower's says so"
  (declare (type u32 j) (type u64 w s))
  (dotimes (k 2)
    (rec-sched-call3 (if (= k 0) (vu-rec-up-address w) (vu-rec-lo-address w)) w s))
  (let ((stay (rec-sched-branch-ret-z)))
    (rec-sched-exit (+ j 1))
    (rec-patch-rel32 stay))
  nil)

(declaim (type u64 *vu-rec-pairs-made*))
(defparameter *vu-rec-pairs-made* 0 "pairs translated")

(defun vu-rec-translate (inst mem key)
  "translate the block at KEY (its address in micro memory, and +VU-REC-NO-STATUS-BIT+ where it may leave status out)
   -> its slot, or +rec-no-room+"
  (declare (type u32 inst mem key))
  (setq *vu-rec-no-status* (if (= (logand key +vu-rec-no-status-bit+) 0) 0 1))
  (let ((slot (vu-rec-translate-at inst mem key (logand key +vu-rec-pc-mask+))))
    (declare (type u32 slot))
    (setq *vu-rec-no-status* 0 *rec-dead-fields* 0 *rec-track-off* #xFFFFFFFF *rec-track-mask* 0)
    slot))

(defun vu-rec-translate-at (inst mem key pc)
  (declare (type u32 inst mem key pc))
  (setq *rec-dirty* 0 *rec-npc-set* 0)
  (setq *rec-chain* 0 *rec-cell-per-inst* 0 *rec-chain-guard* -1 *rec-call-hook-on* 0 *rec-call-hook* 0)
  ;; the plans' context (VU-REC-EMIT-INSN): VU1's, an empty pool; the registers held across the block are the
  ;; first pass's (VU-REC-COUNT)
  (vu-rec-begin)
  ;; MAC is the slot whose dead bits the plans' contracts ask for (VU-REC-FLAGS-DEAD)
  (setq *rec-track-off* (vu-off mac) *rec-track-mask* #xFFFFFFFF *rec-dead-fields* 0)
  (setq *rec-counting* 0 *rec-alias-scratch* 0 *rec-reserved* 0 *rec-npool* 0 *rec-nfix* 0
        *rec-valias-n* 0 *rec-valias-slots* 0 *rec-valias-mask* 0 *rec-vdirty* 0)
  ;; its extent: to a branch's delay slot, the pair after an E bit, or the most a block holds
  (let ((n 0) (last 0))
    (declare (type u32 n) (type u8 last))
    (loop
      (when (>= n +vu-rec-max-pairs+) (return))
      (let ((w (vu-rec-fetch mem (logand (+ pc (* 8 n)) +lcode-addr-mask+))))
        (when (and (= *vu-rec-no-status* 1) (vu-rec-status-reader-p w)) (setq *vu-rec-untold* 1))
        (setf (aref *vu-rec-w* n) w (aref *vu-rec-s* n) (vu-rec-pair-word w))
        (setq n (+ n 1))
        (when (= last 1) (return))
        (when (vu-rec-pair-ends-p w) (setq last 1))))
    (unless (= *vu-rec-untold* 0) (return-from vu-rec-translate-at +rec-no-room+))
    (vu-rec-schedule n)
    ;; the first pass: the hot registers (the block's registers' section)
    (vu-rec-count n)
    (let ((entry (rec-sched-frame-begin (vu-off cycle) *vu-rec-kept*)))
      (declare (type u32 entry))
      (vu-rec-emit-checks n)
      ;; the hot registers, past the checks: the slow way reads the state
      (when (vu-rec-aliases-p)
        (rec-mov (rec-reg :context) (rec-sched-state-reg))
        (rec-load-hot-entry))
      (setq *vu-rec-bk-owed* 0 *vu-rec-pc-owed* 0)
      (dotimes (j n)
        (vu-rec-emit-fast-pair j n (aref *vu-rec-w* j) (aref *vu-rec-s* j) (logand (+ pc (* 8 j)) +vu-rec-pc-mask+)))
      (vu-rec-exit n)
      ;; the slow way
      (dotimes (k *vu-rec-nchecks*) (rec-patch-rel32 (aref *vu-rec-checks* k)))
      (rec-sched-call1 (entry-address vu-rec-count-slow))
      (dotimes (j n) (vu-rec-emit-slow-pair j (aref *vu-rec-w* j) (aref *vu-rec-s* j)))
      (rec-sched-exit n)
      ;; the constants the plans read
      (rec-pool-flush)
      (let ((slot (lcode-commit inst mem key n entry 0)))
        (declare (type u32 slot))
        (unless (= slot +rec-no-room+) (setq *vu-rec-pairs-made* (wrap 64 (+ *vu-rec-pairs-made* n))))
        slot))))

;;; ---- finding a block ------------------------------------------------------------------------

(declaim (type u64 *vu-rec-changed* *vu-rec-no-room*))
(defparameter *vu-rec-changed* 0 "entries whose block's words were no longer micro memory's")
(defparameter *vu-rec-no-room* 0 "pairs stepped because their block did not fit in the code region")

;;; ---- the condition of the weakening VU-STATUS -------------------------------------------------
;;; Status is left out while no lower of the whole micro memory reads it: a reader may stand where no block has been
;;; yet. The answer is kept until micro memory is written again (isa.vu's *VU-MICRO-WRITTEN*: the VIF's MPG, and the
;;; machine's own ways there), and asked between programs, as micro memory does not change while one runs. A block
;;; made without status never holds a reader: where one turns up, the write was not told, and the answer is asked anew.

(declaim (type u8 *vu-rec-status-unread* *vu-rec-status-exact*) (type u64 *vu-rec-programs* *vu-rec-programs-read* *vu-rec-untold-n*))
(defparameter *vu-rec-status-unread* 0 "1: no lower in micro memory reads status, and this build may leave it out")
(defparameter *vu-rec-status-exact* 0 "1: the run keeps status (the weakening switched off)")
(defparameter *vu-rec-programs* 0 "programs run")
(defparameter *vu-rec-programs-read* 0 "those run with a reader of status in micro memory")
(defparameter *vu-rec-untold-n* 0 "writes of micro memory that brought a reader of status and were not told")

(defun vu-rec-status-ask ()
  "whether the blocks of the program about to run may leave status out (*VU-REC-STATUS-UNREAD*)"
  (when (vu-rec-weakens-p)
    (setq *vu-rec-programs* (wrap 64 (+ *vu-rec-programs* 1)))
    (unless (= isa.vu::*vu-micro-written* 0)
      (setq isa.vu::*vu-micro-written* 0)
      (let ((unread (- 1 *vu-rec-status-exact*)))
        (declare (type u8 unread))
        (dotimes (k 2048)
          (when (= unread 0) (return))
          (when (vu-rec-status-reader-p (vu-rec-fetch 0 (* 8 k))) (setq unread 0)))
        (setq *vu-rec-status-unread* unread)))
    (if (= *vu-rec-status-unread* 0)
        (setq *vu-rec-programs-read* (wrap 64 (+ *vu-rec-programs-read* 1)))
        (setq isa.vu::*vu-status-gone* 1)))
  nil)

(defun vu-rec-key (pc)
  "what the block at PC is kept under"
  (declare (type u32 pc))
  (if (= *vu-rec-status-unread* 1) (logior pc +vu-rec-no-status-bit+) pc))

(defun vu-rec-block-at (pc)
  "the slot of the block at PC (VU-REC-BLOCK-KEPT), micro memory looked through again where a reader of status
   turned up in it untold"
  (declare (type u32 pc))
  (let ((slot (vu-rec-block-kept (vu-rec-key pc))))
    (declare (type u32 slot))
    (if (= *vu-rec-untold* 0)
        slot
        (progn
          (when (= *vu-rec-untold-n* 0)
            (host-write-string "vu1: a lower at ") (host-write-hex pc 4)
            (host-write-string " or after it reads status, and no write of micro memory was told: blocks before it left status out (vu-status)")
            (host-newline))
          (setq *vu-rec-untold* 0 *vu-rec-untold-n* (wrap 64 (+ *vu-rec-untold-n* 1)) *vu-rec-status-unread* 0
                *vu-rec-changed* (wrap 64 (+ *vu-rec-changed* 1)))
          (vu-rec-block-kept pc)))))

(defun vu-rec-block-kept (pc)
  "the slot of the block whose words micro memory holds at PC (VU-REC-KEY's), translated if need be, or +lcode-none+
   when it does not fit (the header: no block is dropped from here)"
  (declare (type u32 pc))
  (let ((slot (lcode-find 0 0 pc)))
    (declare (type u32 slot))
    ;; its words compared, as the decode cache compares a pair's: no writer of micro memory tells the table
    (when (and (/= slot +lcode-none+) (not (lcode-same-p slot 0 pc)))
      (setq *vu-rec-changed* (wrap 64 (+ *vu-rec-changed* 1)))
      (lcode-bump-pages 0 (lcode-range-pages pc (* 8 (aref *lcode-len* slot))))
      (setq slot (lcode-find 0 0 pc)))
    (if (/= slot +lcode-none+)
        slot
        (progn
          (rec-lock)
          (let* ((s (lcode-find 0 0 pc))
                 (r (if (= s +lcode-none+) (vu-rec-translate 0 0 pc) s)))
            (declare (type u32 s r))
            (host-rec-unlock)
            (if (= r +rec-no-room+) +lcode-none+ r))))))

;;; ---- running --------------------------------------------------------------------------------

;; a block of VU1 code: uint32_t (*)(vu *cpu, uint8_t *mem) -> the pairs run. A Lisp runs no machine code: the
;; reference runs the block's pairs through their entries, with its exit rule
(defhost host-code-run-vu ((entry u32) (cpu isa.vu:vu)) u32
  (vu-rec-reference-run entry cpu))

(defun vu-rec-reference-run (entry cpu)
  (let* ((pc (isa.vu:vu-tpc cpu)) (slot (lcode-find 0 0 (vu-rec-key pc))) (len (aref *lcode-len* slot)) (n 0))
    (unless (= (aref *lcode-entry* slot) entry)
      (error "no VU1 block at ~X has entry ~D" pc entry))
    (loop
      (when (>= n len) (return n))
      (let ((w (vu-rec-fetch 0 (isa.vu:vu-tpc cpu))))
        (setq n (+ n 1))
        (when (vu-rec-pair cpu w (vu-rec-pair-word w)) (return n))))))

(declaim (type u8 *vu-rec-enabled* *vu-rec-lockstep*)
         (type u64 *vu-rec-checked* *vu-rec-mismatches* *vu-rec-stepped*))
(defparameter *vu-rec-enabled* 1 "0: VU1's programs run in the interpreter")
(defparameter *vu-rec-lockstep* 0 "1: every block checked against the interpreter")
(defparameter *vu-rec-checked* 0 "blocks checked against the interpreter")
(defparameter *vu-rec-mismatches* 0 "blocks whose state or data memory differed from the interpreter's")
(defparameter *vu-rec-stepped* 0 "pairs the interpreter ran in a recompiled run (no block fitted)")

(defun vu-rec-options (enabled lockstep)
  "VU1's programs through blocks (ENABLED 1) or the interpreter, and its blocks checked (LOCKSTEP 1)"
  (declare (type u8 enabled lockstep))
  (setq *vu-rec-enabled* enabled *vu-rec-lockstep* (if (= enabled 0) 0 lockstep))
  nil)

;;; ---- lockstep -------------------------------------------------------------------------------

(declaim (type isa.vu:vu *vu-rec-ref*) (type (simple-array u64 (2048)) *vu-rec-dpre* *vu-rec-dpost*))
(defparameter *vu-rec-ref* (isa.vu:make-vu) "the interpreter's state, in lockstep")
(defparameter *vu-rec-dpre* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0)
  "lockstep: data memory before the block")
(defparameter *vu-rec-dpost* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0)
  "lockstep: data memory after the block")

;; the decode cache is the interpreter's alone (the header)
(define-state-mirror vu-rec-mirror-copy vu-rec-mirror-same isa.vu:vu
  ;; the decode cache; the recompiler's spill area
  :unchecked (dc-words dc-ix dc-stalls dc-misses rec-spill))

(defun vu-rec-data-save (cpu to)
  "CPU's data memory into TO"
  (declare (type isa.vu:vu cpu) (type (simple-array u64 (2048)) to))
  (let ((base (isa.vu:vu-data-base cpu)) (n (ash (+ (isa.vu:vu-data-mask cpu) 1) -3)))
    (declare (type u32 base n))
    (dotimes (i (min n 2048)) (setf (aref to i) (mem-read 64 (+ base (* 8 i)) :le))))
  nil)

(defun vu-rec-data-load (cpu from)
  "CPU's data memory from FROM"
  (declare (type isa.vu:vu cpu) (type (simple-array u64 (2048)) from))
  (let ((base (isa.vu:vu-data-base cpu)) (n (ash (+ (isa.vu:vu-data-mask cpu) 1) -3)))
    (declare (type u32 base n))
    (dotimes (i (min n 2048)) (mem-write 64 (+ base (* 8 i)) (aref from i) :le)))
  nil)

(defun vu-rec-status-ease (cpu ref)
  "CPU, run by blocks that may have left status out, takes REF's: before the two are compared, as nobody reads it"
  (declare (type isa.vu:vu cpu ref))
  (when (and (vu-rec-weakens-p) (= *vu-rec-status-unread* 1))
    (setf (isa.vu:vu-status cpu) (isa.vu:vu-status ref) (isa.vu::vu-status-seen cpu) (isa.vu::vu-status-seen ref))
    (dotimes (i 4) (setf (aref (isa.vu::vu-status-hist cpu) i) (aref (isa.vu::vu-status-hist ref) i))))
  nil)

(defun vu-rec-check (cpu pc k)
  "lockstep: the interpreter runs the K pairs the block at PC ran, from the state and data memory before it;
   a difference is said and counted, and the run goes on from the interpreter's state"
  (declare (type isa.vu:vu cpu) (type u32 pc k))
  (let ((ref *vu-rec-ref*) (same t))
    (vu-rec-data-save cpu *vu-rec-dpost*)
    (vu-rec-data-load cpu *vu-rec-dpre*)
    (setq isa.vu::*vu-kick-quiet* 1)
    (dotimes (j k) (isa.vu:vu-step ref))
    (setq isa.vu::*vu-kick-quiet* 0)
    (setq *vu-rec-checked* (wrap 64 (+ *vu-rec-checked* 1)))
    (vu-rec-status-ease cpu ref)
    (unless (vu-rec-mirror-same cpu ref) (setq same nil))
    (let ((base (isa.vu:vu-data-base cpu)) (n (min 2048 (ash (+ (isa.vu:vu-data-mask cpu) 1) -3))))
      (declare (type u32 base n))
      (dotimes (i n)
        (unless (= (aref *vu-rec-dpost* i) (mem-read 64 (+ base (* 8 i)) :le))
          (when same
            (host-write-string "lockstep: vu1 data memory at ") (host-write-hex (* 8 i) 4)
            (host-write-string " ") (host-write-hex (aref *vu-rec-dpost* i) 16) (host-write-string " / ")
            (host-write-hex (mem-read 64 (+ base (* 8 i)) :le) 16) (host-newline))
          (setq same nil))))
    (unless same
      (host-write-string "lockstep: vu1, the block at ") (host-write-hex pc 4)
      (host-write-string ", ") (host-write-udec k) (host-write-string " pairs") (host-newline)
      (setq *vu-rec-mismatches* (wrap 64 (+ *vu-rec-mismatches* 1)))
      ;; data memory is the interpreter's already
      (vu-rec-mirror-copy cpu ref)))
  nil)

;; the blocks a program found: micro memory does not change while it runs (its pairs write data memory, and
;; nothing else runs meanwhile), so a block's words, compared at its first run in a program (VU-REC-BLOCK-AT),
;; are its words for the rest of it. Each pair's address: the program's number << 32 | the block's slot
(declaim (type (simple-array u64 (2048)) *vu-rec-found*) (type u32 *vu-rec-program*))
(defparameter *vu-rec-found* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *vu-rec-program* 0 "the program's number (0: none's)")

(defun vu-rec-program-next ()
  "a new number: the blocks found before are not this one's (on a wrap, none is)"
  (setq *vu-rec-program* (wrap 32 (+ *vu-rec-program* 1)))
  (when (= *vu-rec-program* 0)
    (dotimes (k 2048) (setf (aref *vu-rec-found* k) 0))
    (setq *vu-rec-program* 1))
  nil)

(defun vu-rec-block-found (at)
  "the slot of the block at AT, as VU-REC-BLOCK-AT, compared once in a program"
  (declare (type u32 at))
  (let* ((k (ash (logand at #x3FF8) -3)) (e (aref *vu-rec-found* k)))
    (declare (type u32 k) (type u64 e))
    (if (and (= (ash e -32) *vu-rec-program*) (= (logand at 7) 0))
        (ldb (byte 32 0) e)
        (let* ((made *vu-rec-pairs-made*) (changed *vu-rec-changed*) (slot (vu-rec-block-at at)))
          (declare (type u64 made changed) (type u32 slot))
          ;; a block made may have taken an older one's slot, one dropped may be gone: the program's found
          ;; blocks are found again
          (unless (and (= made *vu-rec-pairs-made*) (= changed *vu-rec-changed*)) (vu-rec-program-next))
          (unless (= slot +lcode-none+)
            (setf (aref *vu-rec-found* k) (logior (ash *vu-rec-program* 32) slot)))
          slot))))

(defun vu-rec-run (cpu pc)
  "isa.vu:vu-run's contract with recompiled blocks: the program at PC (bytes) to its end"
  (declare (type isa.vu:vu cpu) (type u32 pc))
  (isa.vu::vu-program-begin pc)
  (setq *vu-rec-micro* (isa.vu:vu-micro-base cpu))
  (vu-rec-status-ask)
  (vu-rec-program-next)
  (let ((ran 0))
    (declare (type u32 ran))
    (loop
      (when (or (= (isa.vu:vu-running cpu) 0) (>= ran isa.vu::+vu-program-max+)) (return))
      (let* ((at (isa.vu:vu-tpc cpu)) (slot (vu-rec-block-found at)))
        (declare (type u32 at slot))
        (if (and (/= slot +lcode-none+) (<= (aref *lcode-len* slot) (- isa.vu::+vu-program-max+ ran)))
            (progn
              (when (= *vu-rec-lockstep* 1)
                (vu-rec-mirror-copy *vu-rec-ref* cpu)
                (vu-rec-data-save cpu *vu-rec-dpre*))
              (let ((k (host-code-run-vu (aref *lcode-entry* slot) cpu)))
                (declare (type u32 k))
                (lcode-count-run slot k)
                (when (= *vu-rec-lockstep* 1) (vu-rec-check cpu at k))
                (setq ran (+ ran k))))
            (progn
              (when (= slot +lcode-none+) (setq *vu-rec-no-room* (wrap 64 (+ *vu-rec-no-room* 1))))
              (setq *vu-rec-stepped* (wrap 64 (+ *vu-rec-stepped* 1)))
              (isa.vu:vu-step cpu)
              (setq ran (+ ran 1)))))))
  (isa.vu::vu-program-end))

(defun vu-rec-say-ways ()
  "how the uppers and the lowers were translated: as their plans, or called and why (*VU-REC-CALLED*)"
  (host-write-string "uppers as their plans ") (host-write-udec *vu-rec-native-made*)
  (host-write-string ", lowers as theirs ") (host-write-udec *vu-rec-lower-native-made*)
  (dotimes (k 3)
    (cond ((= k 0) (host-write-string "; called: no plan "))
          ((= k 1) (host-write-string ", no room in the buffer "))
          (t (host-write-string ", none in the pool ")))
    (host-write-udec (aref *vu-rec-called* (* 2 k))) (host-write-string " and ")
    (host-write-udec (aref *vu-rec-called* (+ (* 2 k) 1))))
  (host-newline)
  nil)

(defun vu-rec-summary ()
  "VU1's recompiler counts, after the run's summary"
  (unless (= *vu-rec-enabled* 0)
    (host-write-string "rec: vu1 blocks ") (host-write-udec *lcode-blocks*)
    (host-write-string " (") (host-write-udec *vu-rec-pairs-made*) (host-write-string " pairs), found by content ")
    (host-write-udec (lcode-found)) (host-write-string ", words changed ") (host-write-udec *vu-rec-changed*)
    (host-write-string "; ran ") (host-write-udec (lcode-entered)) (host-write-string " blocks, ")
    (host-write-udec (lcode-ran)) (host-write-string " pairs, ") (host-write-udec *vu-rec-slow*)
    (host-write-string " blocks the slow way; stepped ") (host-write-udec *vu-rec-stepped*)
    (host-write-string " (no room ") (host-write-udec *vu-rec-no-room*) (host-write-string ")")
    (host-newline)
    (host-write-string "rec: vu1 ") (vu-rec-say-ways)
    (when (vu-rec-weakens-p)
      (host-write-string "rec: vu1 without status (vu-status): ") (host-write-udec *vu-rec-flags-out*)
      (host-write-string " uppers; programs ") (host-write-udec *vu-rec-programs*)
      (host-write-string ", with a reader in micro memory ") (host-write-udec *vu-rec-programs-read*)
      (host-write-string ", readers untold ") (host-write-udec *vu-rec-untold-n*) (host-newline))
    (unless (= *vu-rec-lockstep* 0)
      (host-write-string "run: vu1 lockstep: blocks checked ") (host-write-udec *vu-rec-checked*)
      (host-write-string ", mismatches ") (host-write-udec *vu-rec-mismatches*) (host-newline)))
  nil)

;;; ---- the PS2's VU1, when the machine is in the build (src/sys/ps2/vu.lisp) ---------------------

(defmacro define-vu1-rec-hooks ()
  (let ((run (and (find-package :sys.ps2) (find-symbol "VU1-RUN" :sys.ps2))))
    (when (and run (fboundp run))
      `(defun ,run (u pc)
         (declare (type isa.vu:vu u) (type u32 pc))
         (if (= *vu-rec-enabled* 0)
             (isa.vu:vu-run u pc)
             (vu-rec-run u pc))))))

(define-vu1-rec-hooks)
