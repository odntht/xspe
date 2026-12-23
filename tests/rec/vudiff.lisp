;; The PS2's VU1 recompiled against interpreted (src/rec/ps2x86.lisp): micro
;; programs run by isa.vu:vu-run and by vu-rec-run from the same state must
;; end in the same state, every slot compared but the decode cache's
;; (define-state-mirror), data memory and the cycles included. Lowered to C
;; the blocks are real x86-64 (each pair two direct calls of its entries).
;;
;; The programs (made when the test is built, from a fixed seed): random
;; pairs of an upper (every FMAC family, the ACC forms, OPMULA OPMSUB CLIP
;; ITOF FTOI ABS NOP, I bits) and a lower (loads and stores, the integer ops,
;; the flag reads, FDIV and WAITQ, MOVE MR32 MTIR MFIR, R, the EFU), their
;; registers drawn from a few, so that a pair's lower often names its
;; upper's destination (VU-STEP's keeping of it), in a loop whose IBNE and
;; delay slot end a block, then an E bit and its last pair. An upper or a lower with a plan (isel's, the vux86
;; auto pair) whose guards hold is its plan's code in a block's fast way: the lockstep compares it with the
;; interpreter too. Each runs with
;; the recompiler, then again with every block checked in lockstep; then
;; each program is written over the last at the same address (no write told:
;; the blocks are compared by their words), and run again.
;;
;; Built twice: rec_vu1_x86 with no build model, exact; rec_vu1_flags as an hle build (vuflags.lisp), whose blocks
;; leave status out while no lower in micro memory reads it (the weakening VU-STATUS). There no program's lower reads
;; status, every fourth one has a reader past its end, which never runs and keeps status all the same, and status is
;; compared only where it was kept.
(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *seed* 20261211)
  (defun lcg (n)
    "a deterministic pseudo-random integer below N (the same in every Lisp)"
    (setq *seed* (mod (+ (* *seed* 6364136223846793005) 1442695040888963407) (expt 2 64)))
    (mod (ash *seed* -33) n))
  (defun pick (list) (nth (lcg (length list)) list))

  (defun vu-upper-word ()
    "a random upper word: its registers among vf0-vf6, no I or E bit"
    (let ((dest (+ 1 (lcg 15))) (ft (lcg 7)) (fs (lcg 7)))
      (if (< (lcg 3) 1)
          ;; the second table: op 1111xx, bits 10-6 its opcode (ADDA.. MSUBA, OPMULA, NOP, CLIP, ITOF FTOI ABS)
          (logior (ash dest 21) (ash ft 16) (ash fs 11) (ash (lcg 12) 6) 60 (lcg 4))
          (logior (ash dest 21) (ash ft 16) (ash fs 11) (ash (lcg 7) 6) (lcg 48)))))

  (defun vu-lower-ok-p (w)
    "a lower word the programs take: an instruction, no branch, no XGKICK XTOP XITOP, and no write of vi1
     (the loop's counter)"
    (let ((i (isa.vu::vu-decode-lower w)))
      (and (>= i 0)
           (let* ((insn (nth i (isa-insn-list 'isa.vu::vu-lower))) (name (symbol-name (insn-name insn))))
             (and (not (rec-branches-p insn 'isa.vu::vu))
                  (not (and (vu-rec-weakens-p) (vu-rec-reads-status-p insn)))
                  (not (member name '("XGKICK" "XTOP" "XITOP") :test #'string=))
                  ;; the VI fields it writes or steps: it, id, and is of LQI LQD
                  (every (lambda (f)
                           (not (and (member (symbol-name (first f)) '("IT" "ID" "IS") :test #'string=)
                                     (= (ldb (byte (third f) (second f)) w) 1))))
                         (insn-fields insn)))))))

  (defun vu-lower-word ()
    "a random lower word: its VF registers among vf0-vf6, its VI ones among vi0-vi7 (no FCEQ FCAND FCOR: they
     write vi1)"
    (loop
      (let* ((op (pick '(#x00 #x01 #x04 #x05 #x08 #x09 #x11 #x14 #x15 #x16 #x17
                         #x18 #x1A #x1B #x1C #x40 #x40 #x40 #x40 #x40 #x40)))
             (w (logior (ash op 25) (ash (+ 1 (lcg 15)) 21) (ash (lcg 7) 16) (ash (lcg 7) 11)
                        (if (= op #x40)
                            (pick (list (logior (ash (lcg 7) 6) (pick '(#x30 #x31 #x32 #x34 #x35)))
                                        (logior (ash (+ 12 (lcg 20)) 6) #x3C (lcg 4))))
                            (logior (ash (lcg 2) 10) (lcg 64))))))
        (when (vu-lower-ok-p w) (return w)))))

  (defun vu-pair (&optional (lower (vu-lower-word)))
    (let ((u (vu-upper-word)))
      ;; an I bit now and then: the lower word is I's value
      (if (< (lcg 12) 1)
          (list (logior #x3F800000 (lcg #x800000)) (logior u (ash 1 31)))
          (list lower u))))

  (defconstant +lnop+ #x804002F5 "IOR vi0, vi0, vi0")
  (defconstant +unop+ #x000002FF "NOP")

  (defun vu-program ()
    "a random program's pairs: vi1 the loop's count, a loop of random pairs closed by ISUBIU and IBNE with
     a random delay slot, random pairs after it, the E bit's pair and its last"
    (let ((body (+ 2 (lcg 20))) (tail (lcg 6)) (pairs nil))
      (push (list (logior (ash 8 25) (ash 1 16) (+ 2 (lcg 3))) (vu-upper-word)) pairs) ; iaddiu vi1, vi0, n
      (dotimes (k body) (push (vu-pair) pairs))
      (push (list (logior (ash 9 25) (ash 1 16) (ash 1 11) 1) (vu-upper-word)) pairs)  ; isubiu vi1, vi1, 1
      ;; ibne vi1, vi0 back to the loop's first pair (from the delay slot: imm11 pairs)
      (push (list (logior (ash #x29 25) (ash 1 11) (ldb (byte 11 0) (- (+ body 2)))) (vu-upper-word)) pairs)
      (push (vu-pair) pairs)
      (dotimes (k tail) (push (vu-pair) pairs))
      (push (list (vu-lower-word) (logior (vu-upper-word) (ash 1 30))) pairs)
      (push (vu-pair) pairs)
      (push (list +lnop+ +unop+) pairs)
      (let ((words nil))
        (dolist (p (reverse pairs)) (push (logior (first p) (ash (second p) 32)) words))
        (nreverse words))))

  (defun vu-link-call-program ()
    "a BAL back (it writes vi15, the link) whose delay slot is an XTOP (a DEFCALL whose result is vi2), then
     pairs past it: the link, the call's result and the branch's goal must all land in VI as the interpreter
     has them (a kit with the MIPS glue once wrote VU1's VI at the MIPS GPRs' offsets, in VF)"
    (mapcar (lambda (p) (logior (first p) (ash (second p) 32)))
            (list (list (logior (ash #x20 25) 3) +unop+)                                  ; b to the 5th pair
                  (list +lnop+ +unop+)                                                  ; its slot
                  (list (logior (ash 8 25) (ash 4 16) 5) (logior +unop+ (ash 1 30)))    ; iaddiu vi4, vi0, 5; E
                  (list (logior (ash 8 25) (ash 5 16) 9) +unop+)                        ; iaddiu vi5, vi0, 9: last
                  (list (logior (ash #x21 25) (ash 15 16) (ldb (byte 11 0) -3)) +unop+) ; bal vi15 back to the 3rd
                  (list (logior (ash #x40 25) (ash 2 16) (ash #x1A 6) #x3C) +unop+)     ; xtop vi2 (its slot)
                  (list (logior (ash 8 25) (ash 3 16) 7) +unop+)                        ; iaddiu vi3, vi0, 7: skipped
                  (list +lnop+ +unop+)))))


(defconstant +nprogs+ 44 "40 random programs, the link's, the delay slot's, the full block's and the EFU's below")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-delay-call-program ()
    "a taken B whose delay slot is an XGKICK (a DEFCALL): the call must leave the branch's goal in npc
     (rec/emit.lisp's *REC-PC-EXACT*), else the pair after the slot, which writes vi2, runs"
    (mapcar (lambda (p) (logior (first p) (ash (second p) 32)))
            (list (list (logior (ash 8 25) (ash 1 16) 2) +unop+)                       ; iaddiu vi1, vi0, 2
                  (list (logior (ash #x20 25) 2) +unop+)                               ; b to the 5th pair
                  (list (logior (ash #x40 25) (ash 1 11) (ash 27 6) 60) +unop+)        ; xgkick vi1 (its slot)
                  (list (logior (ash 8 25) (ash 2 16) 7) +unop+)                       ; iaddiu vi2, vi0, 7
                  (list (logior (ash 8 25) (ash 3 16) 5) (logior +unop+ (ash 1 30)))   ; iaddiu vi3, vi0, 5; E
                  (list +lnop+ +unop+))))

  (defun vu-full-block-program ()
    "MULs in a block that holds eight VF, each used three times: the block gives every register the MUL's count
     leaves free to a VF, so its emitter may take no more than that count (gen.lisp; one that took 11 with 7
     counted found none and stopped the run)"
    (mapcar (lambda (p) (logior (first p) (ash (second p) 32)))
            (append (loop for k below 8
                          collect (flet ((r (i) (+ 1 (mod i 8))))
                                    (list +lnop+
                                          ;; mul.xyzw vf(k), vf(k+1), vf(k+2)
                                          (logior (ash 15 21) (ash (r (+ k 2)) 16) (ash (r (+ k 1)) 11) (ash (r k) 6) #x2A))))
                    (list (list +lnop+ (logior +unop+ (ash 1 30))) (list +lnop+ +unop+))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-efu-program ()
    "two ERSQRTs under way and no WAITP, in a loop: each MFP reads the P of the ERSQRT before the last one, as a
     game's reflection coordinates do; one's result is still on its way when the loop's block is entered again"
    (flet ((ersqrt (fs fsf) (list (logior (ash #x40 25) (ash fsf 21) (ash fs 11) (ash 30 6) #x3D) +unop+))
           (mfp (ft) (list (logior (ash #x40 25) (ash 8 21) (ash ft 16) (ash 25 6) #x3C) +unop+))
           (nops (n) (loop repeat n collect (list +lnop+ +unop+))))
      (mapcar (lambda (p) (logior (first p) (ash (second p) 32)))
              (append (list (list (logior (ash 8 25) (ash 1 16) 3) +unop+))                  ; iaddiu vi1, vi0, 3
                      (list (ersqrt 2 0)) (nops 16) (list (ersqrt 3 1)) (nops 6) (list (mfp 4)) (nops 9)
                      (list (ersqrt 4 0)) (list (mfp 5)) (nops 3)
                      (list (list (logior (ash 9 25) (ash 1 16) (ash 1 11) 1) +unop+)         ; isubiu vi1, vi1, 1
                            (list +lnop+ +unop+)
                            (list (logior (ash #x29 25) (ash 1 11) (ldb (byte 11 0) -42)) +unop+) ; ibne vi1, vi0, the loop
                            (mfp 6)                                                         ; its slot
                            (list +lnop+ (logior +unop+ (ash 1 30))) (mfp 7)))))))

(defmacro define-vu-programs ()
  (let* ((progs (append (loop repeat (- +nprogs+ 4) collect (vu-program))
                        (list (vu-link-call-program) (vu-delay-call-program) (vu-full-block-program) (vu-efu-program))))
         (all (apply #'append progs)))
    `(progn
       (declaim (type (simple-array u64 (,(length all))) *prog-words*)
                (type (simple-array u32 (,(1+ +nprogs+))) *prog-at*))
       (defparameter *prog-words* (make-array ,(length all) :element-type '(unsigned-byte 64) :initial-contents ',all))
       (defparameter *prog-at* (make-array ,(1+ +nprogs+) :element-type '(unsigned-byte 32)
                                           :initial-contents ',(let ((a 0) (r (list 0)))
                                                                 (dolist (p progs) (incf a (length p)) (push a r))
                                                                 (nreverse r)))))))

(define-vu-programs)

(defconstant +micro+ #x8000)
(defconstant +data+ #xC000)

(defparameter *a* (isa.vu:make-vu :id 1 :micro-base +micro+ :micro-mask #x3FFF :data-base +data+ :data-mask #x3FFF))
(defparameter *b* (isa.vu:make-vu :id 1 :micro-base +micro+ :micro-mask #x3FFF :data-base +data+ :data-mask #x3FFF))
(declaim (type (simple-array u64 (2048)) *d0* *da*))
(defparameter *d0* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *da* (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0))

(declaim (type u64 *rnd*))
(defparameter *rnd* 88172645463325252)
(defun rnd ()
  "xorshift64"
  (let ((x *rnd*))
    (declare (type u64 x))
    (setq x (logxor x (wrap 64 (ash x 13)))) (setq x (logxor x (ash x -7))) (setq x (logxor x (wrap 64 (ash x 17))))
    (setq *rnd* x)
    x))

(defun rnd-float ()
  "a lane: mostly floats of modest size, sometimes a zero, a denormal, a huge one or +-MAX"
  (let ((r (rnd)))
    (declare (type u64 r))
    (case (logand r 15)
      (0 0) (1 #x80000000) (2 (logand (ash r -8) #x007FFFFF)) (3 #x7F7FFFFF) (4 #xFF7FFFFF)
      (5 (logior (logand (ash r -8) #x807FFFFF) #x7E800000))
      (t (logior (logand (ash r -8) #x807FFFFF) (ash (+ 120 (logand (ash r -40) 15)) 23))))))

(declaim (type u8 *told*))
(defparameter *told* 1 "1: a program's words are told to the recompiler (*VU-MICRO-WRITTEN*), as the VIF's MPG does")

(defun put-program (k)
  "program K at the start of micro memory (the words as the guest's, its lower first)"
  (let ((at (aref *prog-at* k)))
    (dotimes (j (- (aref *prog-at* (+ k 1)) at))
      (let ((w (aref *prog-words* (+ at j))))
        (mem-write 32 (+ +micro+ (* 8 j)) (ldb (byte 32 0) w) :le)
        (mem-write 32 (+ +micro+ (* 8 j) 4) (ldb (byte 32 32) w) :le))))
  (when (vu-rec-weakens-p)
    ;; every fourth program's reader, at the end of micro memory: fsand vi1, 0; the others' NOP
    (mem-write 32 (+ +micro+ #x3FF0) (if (= (logand k 3) 3) (logior (ash #x16 25) (ash 1 16)) +lnop+) :le)
    (mem-write 32 (+ +micro+ #x3FF4) +unop+ :le)
    (when (= *told* 1) (setq isa.vu::*vu-micro-written* 1)))
  nil)

(defun start-state ()
  "*a*: random registers; data memory random (kept in *d0*)"
  (let ((u *a*))
    (dotimes (r 32)
      (setf (aref (isa.vu:vu-vf u) r)
            (logior (rnd-float) (ash (rnd-float) 32) (ash (rnd-float) 64) (ash (rnd-float) 96))))
    (setf (isa.vu:vu-acc u) (logior (rnd-float) (ash (rnd-float) 32) (ash (rnd-float) 64) (ash (rnd-float) 96)))
    (dotimes (i 16) (setf (aref (isa.vu:vu-vi u) i) (if (= i 0) 0 (logand (rnd) #x3FF))))
    (setf (isa.vu:vu-q u) (rnd-float) (isa.vu:vu-i u) (rnd-float) (isa.vu:vu-r u) (logior #x3F800000 (logand (rnd) #x7FFFFF))
          (isa.vu:vu-mac u) (logand (rnd) #xFFFF) (isa.vu:vu-status u) (logand (rnd) #xFFF)
          (isa.vu:vu-clip u) (logand (rnd) #xFFFFFF))
    ;; half the programs start with the pipeline busy: lanes, Q and P on their way, so a block's first pairs
    ;; may wait (its slow way)
    (when (logbitp 0 (rnd))
      (setf (isa.vu::vu-cycle u) 16)
      (dotimes (i 4)
        (setf (aref (isa.vu::vu-mac-hist u) i) (logand (rnd) #xFFFF) (aref (isa.vu::vu-status-hist u) i) (logand (rnd) #xFFF)
              (aref (isa.vu::vu-clip-hist u) i) (logand (rnd) #xFFFFFF)))
      (dotimes (i 128)
        (when (= (logand (rnd) 7) 0)
          (let ((at (+ 13 (logand (rnd) 7))))
            (setf (aref (isa.vu::vu-vf-ready u) i) at)
            (when (> at (isa.vu::vu-vf-ready-max u)) (setf (isa.vu::vu-vf-ready-max u) at)))))
      (when (logbitp 0 (rnd))
        (setf (isa.vu::vu-q-pending u) 1 (isa.vu::vu-q-ready u) (+ 12 (logand (rnd) 15)) (isa.vu::vu-q-next u) (rnd-float)))
      (when (logbitp 0 (rnd))
        (setf (isa.vu::vu-p-pending u) 1 (isa.vu::vu-p-ready u) (+ 12 (logand (rnd) 63)) (isa.vu::vu-p-next u) (rnd-float)))))
  (dotimes (i 2048) (setf (aref *d0* i) (logior (rnd-float) (ash (rnd-float) 32))))
  (vu-rec-data-load *a* *d0*)
  nil)

(defun data-same-p ()
  "data memory now against *da*"
  (let ((same t))
    (dotimes (i 2048)
      (unless (= (aref *da* i) (mem-read 64 (+ +data+ (* 8 i)) :le))
        (when same
          (host-write-string " data at ") (host-write-hex (* 8 i) 4) (host-write-string " ")
          (host-write-hex (aref *da* i) 16) (host-write-string " / ") (host-write-hex (mem-read 64 (+ +data+ (* 8 i)) :le) 16))
        (setq same nil)))
    same))

(declaim (type u8 *lock*))
(defparameter *lock* 0 "1: the recompiled runs in lockstep")

(defun run-one (k)
  "program K from a random state: interpreted (*a*), then recompiled (*b*, from the same state and data)"
  (start-state)
  (vu-rec-mirror-copy *b* *a*)
  (vu-rec-options 0 0)
  (isa.vu:vu-run *a* 0)
  (vu-rec-data-save *a* *da*)
  (vu-rec-data-load *b* *d0*)
  (vu-rec-options 1 *lock*)
  (vu-rec-run *b* 0)
  (host-write-string "program ") (host-write-udec k)
  (host-write-string ": pairs ") (host-write-udec (isa.vu:vu-steps *a*))
  (host-write-string ", cycles ") (host-write-udec (isa.vu::vu-cycle *a*))
  (host-write-string ", stalls ") (host-write-udec (isa.vu::vu-stalls *a*))
  (vu-rec-status-ease *b* *a*)
  (if (and (vu-rec-mirror-same *a* *b*) (data-same-p))
      (host-write-string " same")
      (host-write-string " DIFFER"))
  (host-newline)
  ;; the counters start again for the next program
  (setf (isa.vu:vu-steps *a*) 0 (isa.vu::vu-cycle *a*) 0 (isa.vu::vu-stalls *a*) 0)
  (dotimes (i 128) (setf (aref (isa.vu::vu-vf-ready *a*) i) 0))
  (setf (isa.vu::vu-vf-ready-max *a*) 0 (isa.vu::vu-q-pending *a*) 0 (isa.vu::vu-p-pending *a*) 0)
  nil)

;; every upper's and lower's emitter within the registers its count says (needs.lisp)
(define-needs-check vu-upper-needs isa.vu::vu-upper vu-rec isa.vu::vu-decode-upper isa.vu::mul :most 4096)
(define-needs-check vu-lower-needs isa.vu::vu-lower vu-rec-lower isa.vu::vu-decode-lower isa.vu::div :most 1024)

(define-entry main "main" ()
  ;; each program, then each again in lockstep, then each again over the last (found or made by their words)
  (dotimes (k +nprogs+) (put-program k) (run-one k))
  (host-write-string "blocks ") (host-write-udec *lcode-blocks*)
  (host-write-string ", pairs ") (host-write-udec *vu-rec-pairs-made*)
  (host-write-string ", run ") (host-write-udec (lcode-entered)) (host-write-string ", the slow way ")
  (host-write-udec *vu-rec-slow*) (host-write-string ", stepped ")
  (host-write-udec *vu-rec-stepped*) (host-write-string "; ")
  (vu-rec-say-ways)
  ;; the blocks' registers held in host registers (vu.lisp), and the calls left with aliases around them
  (host-write-string "held: VI ") (host-write-udec *vu-rec-held-vi*)
  (host-write-string ", VF and ACC ") (host-write-udec *vu-rec-held-vec*)
  (host-write-string "; calls synced ") (host-write-udec *vu-rec-syncs*) (host-newline)
  (setq *lock* 1)
  (dotimes (k +nprogs+) (put-program k) (run-one k))
  (host-write-string "lockstep: blocks checked ") (host-write-udec *vu-rec-checked*)
  (host-write-string ", mismatches ") (host-write-udec *vu-rec-mismatches*) (host-newline)
  (setq *lock* 0)
  (dotimes (k +nprogs+) (put-program (- +nprogs+ 1 k)) (run-one (- +nprogs+ 1 k)))
  (host-write-string "blocks ") (host-write-udec *lcode-blocks*)
  (host-write-string ", found by content ") (host-write-udec (lcode-found))
  (host-write-string ", words changed ") (host-write-udec *vu-rec-changed*) (host-newline)
  (when (vu-rec-weakens-p)
    ;; a program whose second pair reads status, written untold over one that does not: the translator meets the reader,
    ;; and status is kept again; then a program told
    (setq *told* 0)
    (put-program 0)
    (mem-write 32 (+ +micro+ 8) (logior (ash #x16 25) (ash 2 16) #xFF) :le) ; fsand vi2, 0FFh
    (mem-write 32 (+ +micro+ 12) +unop+ :le)
    (run-one 0)
    (setq *told* 1)
    (put-program 1) (run-one 1)
    (host-write-string "without status: uppers ") (host-write-udec *vu-rec-flags-out*)
    (host-write-string ", programs ") (host-write-udec *vu-rec-programs*)
    (host-write-string ", with a reader ") (host-write-udec *vu-rec-programs-read*)
    (host-write-string ", readers untold ") (host-write-udec *vu-rec-untold-n*) (host-newline))
  (needs-say-taken-back)
  (vu-upper-needs)
  (vu-lower-needs)
  (when (vu-rec-weakens-p)
    ;; and the plans without MAC and status
    (setq *vu-rec-no-status* 1 *rec-track-off* (vu-off mac) *rec-track-mask* #xFFFFFFFF *rec-dead-fields* #xFFFFFFFF)
    (vu-upper-needs)
    (setq *rec-dead-fields* 0)
    (vu-lower-needs)
    (setq *vu-rec-no-status* 0 *rec-track-off* #xFFFFFFFF *rec-track-mask* 0)))

#-ctil (main)
