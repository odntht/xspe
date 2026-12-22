;;;; guest-mips.lisp - MIPS as an isel guest: what an instruction writes, for every pair onto any host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The guest side that every pair of src/isa/mips shares (mipsmips.lisp, the
;;;; recompiler's pairs; a model's other results are its auto pair's,
;;;; cmake/pairplans.cmake): an instruction's one result (a GPR, or a
;;;; store), its trap conditions, and a load's value in flight on the R3000A
;;;; (its load delay: mipsmips.lisp's header); the branches and loads a
;;;; block holds, and the RSP's loads and stores in its DMEM, a window of 4
;;;; KiB ("Windows" below); and their searches, proofs and listings, the
;;;; same for every host of the x86 family. A pair puts the result in its
;;;; host's terms (DEFINE-MIPS-REC-HOST, the end of this file); this file
;;;; names no host. files.cmake loads it before each pair of a MIPS guest
;;;; (guest-<isa>.lisp, an ISA's guest side).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(mips-writes mips-guest-raw mips-xlen vr4300-branch-info vr4300-load-info))

  (defun mips-model-key (isa) (intern (symbol-name isa) :keyword))

  (defun mips-xlen (isa) (isa.mips:mips-model-prop :xlen (mips-model-key isa)))

  (defun mips-writes (insn &optional (assume (guest-assumptions insn)))
    "what INSN writes when no trap condition holds, latest first, and its trap
     conditions: GUEST-WRITES with the traps apart"
    (guest-writes insn assume :traps t))

  (defun drop-place-reads (w)
    "the writes W without the accessor calls symexec records for the places
     of (setf (accessor cpu) ...) (an (:effect f) whose value is (f cpu)
     when (:place (f cpu)) is written)"
    (remove-if (lambda (x)
                 (and (consp (car x)) (eq (car (car x)) :effect) (consp (cdr x))
                      (assoc (list :place (cdr x)) w :test #'equal)))
               w))

  (defun mips-guest-raw (insn)
    "-> the register field INSN writes (nil for a store), its value, its
     trap conditions, all in the guest's terms; nil when it writes anything
     else, or reads a register other than a GPR. A load in flight (the
     R3000A's mips-ldr/mips-ldv) counts as writing its register."
    (multiple-value-bind (w traps) (mips-writes insn)
      (let* ((w (drop-place-reads w))
             (ldr (find '(:place (isa.mips:mips-ldr cpu)) w :key #'car :test #'equal))
             (ldv (find '(:place (isa.mips:mips-ldv cpu)) w :key #'car :test #'equal)))
        (unless (or (member :unknown traps) (some (lambda (p) (reads-other-state-p (cdr p))) w)
                    (some #'reads-other-state-p traps))
          (cond
            ((and ldr ldv (= (length w) 2) (symbolp (cdr ldr)) (not (eq (cdr ldv) :unknown)))
             (values (cdr ldr) (cdr ldv) traps t))
            ((and (= (length w) 1) (not (eq (cdr (first w)) :unknown)) (consp (car (first w))))
             (let ((key (car (first w))) (e (cdr (first w))))
               (cond ((and (eq (car key) :reg) (symbolp (second key))) (values (second key) e traps t))
                     ((and (eq (car key) :effect) (eq (second key) 'mem-write) (consp e))
                      (values nil e traps t)))))))))))

;; A MIPS model's branches and loads as a recompiled block holds them, whatever
;; the host: what each pair (mipsi386.lisp, mipsx86.lisp) covers in its own
;; terms. The VR4300's (an N64's) and the R3000A's (a PS1's) read the same
;; way; where their semantics differ, each form is named below.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-place-name (target)
    "the state accessor's name of a (:place (accessor cpu)) target, else nil"
    (and (consp target) (eq (car target) :place) (consp (second target)) (symbol-name (car (second target)))))

  (defun mips-inflight-p (insn)
    "does INSN leave a load in flight (the R3000A's load delay: it writes
     mips-ldr, not its register)?"
    (find '(:place (isa.mips:mips-ldr cpu)) (mips-writes insn) :key #'car :test #'equal))

  (defun mips-branch-info (insn)
    "for a branch or jump whose target is static in a block: (:cond C :target V :links ((field-or-number
     . value) ...) :likely L), C the condition (t: always), V the target address and the link values as
     expressions of the fields and of the pc the model's semantics read ((mips-npc cpu) on the VR4300,
     (mips-pc cpu) on the R3000A), L true for a likely branch (NULLIFY); nil for any other instruction. The
     target is the VR4300's 64-bit address (its VR4300-PC-TARGET's argument), or what the R3000A writes to
     nnpc, a 32-bit one"
    (multiple-value-bind (w traps) (mips-writes insn)
      (let ((jmp nil) (nnpc nil) (links nil) (likely nil) (ok (null traps)))
        (dolist (x w)
          (let ((k (car x)) (v (cdr x)))
            (cond ((equal (mips-place-name k) "MIPS-JMP") (setq jmp v))
                  ((equal (mips-place-name k) "MIPS-NNPC") (setq nnpc v))
                  ((and (consp k) (eq (car k) :reg)) (push (cons (second k) v) links))
                  ;; the reads of the pc the target and the link are made of
                  ((and (consp k) (eq (car k) :effect)
                        (member (symbol-name (second k)) '("MIPS-NPC" "MIPS-PC" "VR4300-PC-TARGET") :test #'string=)))
                  ((and (consp k) (eq (car k) :effect) (string= (symbol-name (second k)) "NULLIFY"))
                   (setq likely t))
                  (t (setq ok nil)))))
        (labels ((reads-reg-p (e) (cond ((atom e) nil) ((eq (car e) :reg) t) (t (some #'reads-reg-p e))))
                 (target-of (e)
                   ;; (wrap 32 (vr4300-pc-target cpu V)) -> V; else the 32-bit nnpc (wrap 32 V) itself
                   (and (consp e) (eq (car e) 'wrap) (eql (second e) 32) (consp (third e))
                        (if (string= (symbol-name (car (third e))) "VR4300-PC-TARGET")
                            (third (third e))
                            e))))
          (let* ((cnd (cond ((eql jmp 1) t)
                            ((and (consp jmp) (eq (car jmp) 'if) (eql (third jmp) 1)) (second jmp))))
                 (v (cond ((eq cnd t) (target-of nnpc))
                          ((and (consp nnpc) (eq (car nnpc) 'if) (equal (second nnpc) cnd)) (target-of (third nnpc))))))
            (when (and ok cnd v (not (reads-reg-p v)) (notany (lambda (l) (reads-reg-p (cdr l))) links))
              (list :cond cnd :target v :links links :likely likely)))))))

  (defun mips-jump-target (insn)
    "for a jump taken always (its description writes the jump and nnpc unconditionally), the target as an
     expression of the fields, the pc it reads and the GPRs it reads ((:reg R): a register jump's), whose
     value a fold that knows those GPRs has (src/rec/mips.lisp, REC-FOLD-JUMP); nil for any other instruction"
    (multiple-value-bind (w traps) (mips-writes insn)
      (let ((jmp nil) (nnpc nil))
        (dolist (x w)
          (let ((k (car x)) (v (cdr x)))
            (cond ((equal (mips-place-name k) "MIPS-JMP") (setq jmp v))
                  ((equal (mips-place-name k) "MIPS-NNPC") (setq nnpc v)))))
        (and (null traps) (eql jmp 1) (consp nnpc) (eq (car nnpc) 'wrap) (eql (second nnpc) 32)
             (if (and (consp (third nnpc)) (symbolp (car (third nnpc)))
                      (string= (symbol-name (car (third nnpc))) "VR4300-PC-TARGET"))
                 (third (third nnpc))
                 nnpc)))))

  ;; A load in a block (src/rec/mips.lisp, REC-EMIT-LOAD). Where the
  ;; machine's host map gives the bytes of the address directly (the N64's
  ;; KSEG0 and KSEG1 RDRAM, src/sys/n64/rdram.lisp; the PS1's RAM,
  ;; src/sys/ps1/bus.lisp), the read is a host load, and the rest is the
  ;; description's: a pair's plans give the address and the value V, the
  ;; read as the register (:reg +LOADED-REG+). What a load writes (symexec):
  ;;  - the VR4300: rt as (if (= exc 0) V rt), V a value of one (mem-read N
  ;;    (wrap 32 (vr4300-translate cpu VA 0 N VA))), its address error
  ;;    VR4300-TRANSLATE's;
  ;;  - the R3000A: V in flight (mips-ldv, and mips-ldr the field rt), V a
  ;;    value of one bus read (mips-bus-readN VA), its address error the
  ;;    trap condition that VA is not aligned (MIPS-LOAD-ALIGN-P);
  ;;  - the Allegrex: rt as V (or as the VR4300's form), V and its address
  ;;    error as the R3000A's.
  (defun mips-access-va (a access n)
    "the virtual address of an N-bit access (ACCESS 0 a load, 1 a store) whose bus address is A: of the VR4300's
     translated one, its fault address the same, else nil; A itself in a model that does not translate (the
     R3000A, the Allegrex)"
    (if (and (consp a) (eq (car a) 'wrap) (eql (second a) 32) (consp (third a))
             (string= (symbol-name (car (third a))) "VR4300-TRANSLATE"))
        (destructuring-bind (va acc size fault) (cddr (third a))
          (and (eql acc access) (eql (* 8 size) n) (equal va fault) va))
        a))

  (defun mips-load-info (insn)
    "for a load that writes one register (or puts it in flight) from one
     memory read at its address: (:dest field :n bits :va expression :value
     V with the read as (:reg +LOADED-REG+) :inflight T-or-nil :traps conditions
     :high H); nil for another instruction. A 128-bit read (the R5900's LQ)
     writes its low 64 bits to the register (V) and its high 64 to H, (:rf
     FILE field), which the block writes in the state"
    (multiple-value-bind (w traps) (mips-writes insn)
      (let* ((w (drop-place-reads w))
             (ldr (find '(:place (isa.mips:mips-ldr cpu)) w :key #'car :test #'equal))
             (ldv (find '(:place (isa.mips:mips-ldv cpu)) w :key #'car :test #'equal))
             (rt nil) (high nil) (ok t))
        (dolist (x w)
          (let ((k (car x)))
            (cond ((or (eq x ldr) (eq x ldv)))
                  ((and (consp k) (eq (car k) :reg) (null rt) (null ldr)) (setq rt x))
                  ;; a 128-bit read's high 64 bits to a register of a file (the R5900's LQ: gprhi), checked below
                  ((and (consp k) (eq (car k) :place) (consp (second k)) (eq (car (second k)) :rf)
                        (= (length (second k)) 3) (symbolp (third (second k))) (null high))
                   (setq high x))
                  ((and (consp k) (eq (car k) :effect)
                        (member (symbol-name (second k)) '("MIPS-EXC" "VR4300-TRANSLATE") :test #'string=)))
                  ;; the bus read's own effect: a device's, never the memory's the native way reads
                  ((and (consp k) (eq (car k) :effect) isa.mips::*mips-bus*
                        (eql 0 (search (format nil "~A-READ" (symbol-name isa.mips::*mips-bus*))
                                       (symbol-name (second k))))))
                  (t (setq ok nil)))))
        (when (and ok (or rt (and ldr ldv (symbolp (cdr ldr)))))
          (let ((reads nil)
                ;; the value read: the VR4300's (if (= exc 0) V rt), the R3000A's V in flight, the
                ;; Allegrex's V
                (v (if ldr
                       (cdr ldv)
                       (let ((e (cdr rt))) (if (and (consp e) (eq (car e) 'if) (equal (fourth e) (car rt))) (third e) e)))))
            (when v
              (labels ((bus-bits (e)
                         ;; a read of the machine's bus (src/isa/mips/state.lisp's
                         ;; *MIPS-BUS*): (PREFIX-READn a), n bits as the CPU sees them
                         (and (symbolp (car e)) isa.mips::*mips-bus* (= (length e) 2)
                              (loop for n in '(8 16 32 64 128)
                                    thereis (and (string= (symbol-name (car e))
                                                          (format nil "~A-READ~D" (symbol-name isa.mips::*mips-bus*) n))
                                                 n))))
                       (walk (e)
                         (cond ((atom e))
                               ((and (eq (car e) 'mem-read) (integerp (second e))) (push (list (second e) (third e) e) reads))
                               ((bus-bits e) (push (list (bus-bits e) (second e) e) reads))
                               (t (mapc #'walk e)))))
                (walk v))
              (when (= (length reads) 1)
                (destructuring-bind (n a form) (first reads)
                  (let ((va (mips-access-va a 0 n)))
                    ;; a 128-bit read: its low 64 bits the loaded bits, its high 64 the file's register
                    (when (and va (if high
                                      (and (= n 128) (equal (cdr high) `(wrap 64 (ash ,form -64))))
                                      (/= n 128)))
                      (list :dest (if ldr (cdr ldr) (second (car rt))) :n n :va va
                            :value (subst (if (>= n 64) `(:reg ,+loaded-reg+) `(wrap ,n (:reg ,+loaded-reg+)))
                                          form v :test #'equal)
                            :inflight (and ldr t) :traps traps
                            :high (and high (second (car high))))))))))))))

  (defun mips-base (va)
    "the base register field of address VA, (+ (:reg f) static) under wraps
     of 32 or 64 bits, else nil"
    (let ((x va))
      (loop while (and (consp x) (eq (car x) 'wrap) (member (second x) '(32 64))) do (setq x (third x)))
      (and (consp x) (eq (car x) '+) (= (length x) 3)
           (consp (second x)) (eq (car (second x)) :reg)
           (static-p (third x))
           (second (second x)))))

  ;; A store in a block (src/rec/mips.lisp, REC-EMIT-STORE). In a machine
  ;; with a bus (src/isa/mips/bus.lisp), a store is one write of it,
  ;; (PREFIX-WRITEn VA X), and nothing else but its address error, the trap
  ;; condition that VA is not aligned. Where the machine's map gives the
  ;; bytes of VA directly (its DEFINE-REC-RAM-WRITE), the write is a host
  ;; store of the low N bits of the value: a pair's plans give the address
  ;; into (:keep 0) and the value into (:keep 1). The value is X; for SB and
  ;; SH, X is the data lines, (wrap 32 (ash V S)) (state.lisp,
  ;; SET-MEM-LANES), and memory takes the access's lanes of them, which are
  ;; V's low N bits: the value is V. A write of 128 bits (the R5900's SQ)
  ;; is two halves: the low 64 bits the value, and the high 64 bits (:high)
  ;; a guest register a plan does not hold (the R5900's gprhi), which the
  ;; block reads from the state. The VR4300 writes where its translation
  ;; raised nothing, (if (= exc 0) (PREFIX-WRITEn PA X) :none): the native
  ;; way's addresses are translated without an exception, and a block runs
  ;; with none pending.
  (defun mips-store-info (insn)
    "for a store of one write of the machine's bus: (:n bits :va VA :value X
     :high H :traps conditions), X the value whose low bits (64 at most) it
     writes, H the high 64 bits of a 128-bit write (else nil); nil for
     another instruction"
    (when isa.mips::*mips-bus*
      (multiple-value-bind (w traps)
          (let ((*guarded-effects* (append (loop for n in '(8 16 32 64 128)
                                                 collect (format nil "~A-WRITE~D" (symbol-name isa.mips::*mips-bus*) n))
                                           *guarded-effects*)))
            (mips-writes insn))
        (let ((w (remove-if (lambda (x)
                              (and (consp (car x)) (eq (car (car x)) :effect) (consp (cdr x))
                                   (member (symbol-name (second (car x))) '("MIPS-EXC" "VR4300-TRANSLATE") :test #'string=)))
                            (drop-place-reads w))))
          (when (and (= (length w) 1) (consp (car (first w))) (eq (car (car (first w))) :effect)
                     (not (member :unknown traps)))
            (let* ((e (let ((e (cdr (first w))))
                        (if (and (consp e) (eq (car e) 'if) (eq (fourth e) :none)
                                 (equal (second e) '(= (isa.mips:mips-exc cpu) 0)))
                            (third e)
                            e)))
                   (p (format nil "~A-WRITE" (symbol-name isa.mips::*mips-bus*)))
                   (name (and (consp e) (symbolp (car e)) (= (length e) 3) (symbol-name (car e))))
                   (n (and name (> (length name) (length p)) (string= p (subseq name 0 (length p)))
                           (parse-integer name :start (length p) :junk-allowed t)))
                   (x (and (member n '(8 16 32 64 128)) (third e))))
              (when (and x (< n 32))
                ;; the data lines (wrap 32 (ash V S)): V
                (setq x (and (consp x) (eq (car x) 'wrap) (eql (second x) 32) (consp (third x))
                             (eq (car (third x)) 'ash) (= (length (third x)) 3)
                             (second (third x)))))
              (let ((high nil))
                (when (and x (= n 128))
                  ;; (wrap 128 (logior (ash H 64) L)): the value L, the high half H a register of a file
                  ;; ((:rf FILE field)) a block reads from the state
                  (let* ((y (and (consp x) (eq (car x) 'wrap) (eql (second x) 128) (third x)))
                         (terms (and (consp y) (eq (car y) 'logior) (= (length y) 3) (cdr y)))
                         (hi (find-if (lambda (u) (and (consp u) (eq (car u) 'ash) (eql (third u) 64))) terms))
                         (h (and hi (second hi))))
                    (setq high (and h (consp h) (eq (car h) :rf) (= (length h) 3) (symbolp (third h)) h)
                          x (and high (find-if-not (lambda (u) (eq u hi)) terms)))))
                (let ((va (and x (mips-access-va (second e) 1 n))))
                  (when va
                    (list :n n :va va :value x :high high :traps traps)))))))))))

;; Windows. The RSP's loads and stores reach its DMEM, 4 KiB of guest memory
;; at 0400_0000h, each byte's address cut to 12 bits (src/isa/mips/rsp.lisp,
;; RSP-DMEM-READ and -WRITE): symexec gives such an access as its B bytes,
;; (mem-read 8 (+ BASE (wrap W (+ A k)))) for k from 0 to B - 1, put
;; together big-endian ((logior (ash byte_k 8(B-1-k)) ...)), or each
;; written as (wrap 8 (ash X -8(B-1-k))). Where A + B is at most 2^W (no
;; byte wraps) they are the B bytes at BASE + A, one host access; a block
;; tests that, and leaves the access to the interpreter where it does not
;; hold (src/rec/mips.lisp). A pair's plans give A, (:keep 0), and a load's
;; value with those bytes as the loaded bits (:reg +LOADED-REG+), or the register X a
;; store takes its bytes from, (:keep 1).
(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(window-load-info window-store-info))

  (defun window-byte (addr)
    "(BASE W A k) of a byte's address (+ BASE (wrap W (+ A k))), BASE a
     number or a constant's name, else nil"
    (and (consp addr) (eq (car addr) '+) (= (length addr) 3)
         (let ((base (second addr)) (w (third addr)))
           (and (or (integerp base) (and (symbolp base) (boundp base) (integerp (symbol-value base))))
                (consp w) (eq (car w) 'wrap) (integerp (second w)) (consp (third w)) (eq (car (third w)) '+)
                (= (length (third w)) 3) (integerp (third (third w))) (>= (third (third w)) 0)
                (list base (second w) (second (third w)) (third (third w)))))))

  (defun window-read (e)
    "(:n bits :va A :base BASE :wrap W) when E is the value of the bytes at
     window offsets A, A + 1, ... put together big-endian (above), else nil"
    (when (and (consp e) (eq (car e) 'logior))
      (let* ((terms (cdr e)) (b (length terms)) (first nil) (shifts nil))
        (dolist (term terms (and first (= (length (remove-duplicates shifts)) b)
                                 (list :n (* 8 b) :va (third first) :base (first first) :wrap (second first))))
          (let ((x (and (consp term) (eq (car term) 'ash) (= (length term) 3) (integerp (third term))
                        (consp (second term)) (eq (car (second term)) 'mem-read) (eql (second (second term)) 8)
                        (window-byte (third (second term))))))
            ;; byte k (its address's) is the one shifted by 8(B-1-k): distinct shifts, distinct bytes
            (unless (and x (= (third term) (* 8 (- b 1 (fourth x))))
                         (or (null first) (equal (subseq x 0 3) (subseq first 0 3))))
              (return nil))
            (unless first (setq first x))
            (push (third term) shifts))))))

  (defun window-load-info (insn)
    "for a load that writes one register from a window (above): (:dest
     field :n bits :va A :base BASE :wrap W :value V), V with the bytes as
     the loaded bits (:reg +LOADED-REG+); nil for another instruction"
    (multiple-value-bind (w traps) (mips-writes insn)
      (let ((w (drop-place-reads w)))
        (when (and (null traps) (= (length w) 1) (consp (car (first w))) (eq (car (car (first w))) :reg)
                   (symbolp (second (car (first w)))) (not (eq (cdr (first w)) :unknown)))
          (let ((v (cdr (first w))) (found nil) (others 0))
            (labels ((walk (e)
                       (cond ((atom e))
                             ((window-read e) (push e found))
                             (t (when (eq (car e) 'mem-read) (incf others))
                                (mapc #'walk (cdr e))))))
              (walk v))
            (when (and (= (length found) 1) (= others 0))
              (let ((r (window-read (first found))))
                (list* :dest (second (car (first w)))
                       :value (subst (if (= (getf r :n) 64) `(:reg ,+loaded-reg+) `(wrap ,(getf r :n) (:reg ,+loaded-reg+)))
                                     (first found) v :test #'equal)
                       r))))))))

  (defun window-store-info (insn)
    "for a store of a register's bytes to a window (above): (:n bits :va A
     :base BASE :wrap W :value X), X the value whose low N bits it writes
     big-endian; nil for another instruction"
    (multiple-value-bind (w traps) (mips-writes insn)
      (let ((w (drop-place-reads w)) (first nil) (x nil) (ks nil))
        (when (and (null traps) w (every (lambda (p) (equal (car p) '(:effect mem-write))) w))
          (let ((b (length w)))
            (dolist (p w (and first (= (length (remove-duplicates ks)) b)
                              (list :n (* 8 b) :va (third first) :base (first first) :wrap (second first)
                                    :value x)))
              ;; (mem-write 8 ADDR (wrap 8 (ash X s)))
              (let* ((e (cdr p))
                     (a (and (consp e) (eq (car e) 'mem-write) (eql (second e) 8) (= (length e) 4)
                             (window-byte (third e))))
                     (val (and a (fourth e))))
                (unless (and a (< (fourth a) b) (consp val) (eq (car val) 'wrap) (eql (second val) 8)
                             (consp (third val)) (eq (car (third val)) 'ash) (= (length (third val)) 3)
                             (eql (third (third val)) (- (* 8 (- b 1 (fourth a)))))
                             (or (null first) (equal (subseq a 0 3) (subseq first 0 3)))
                             (or (null x) (equal x (second (third val)))))
                  (return nil))
                (unless first (setq first a))
                (setq x (second (third val)))
                (push (fourth a) ks)))))))))

;; ---- a MIPS model onto any CPU host ---------------------------------------------------------
;; A pair of a MIPS model with any CPU host differs only in the host's
;; register width (:gpr-width, default 64) vs the guest model's :xlen (32
;; or 64): whole 64-bit registers, 32-bit values in a 32-bit or 64-bit
;; host register, or 64-bit registers split into two 32-bit halves
;; (split.lisp). MIPS-REC-HOST-DERIVE computes the terms directly from
;; those declarations; the searches, the proofs and the listings below are
;; the same for every host and model, and the recompiler (src/rec/mips.lisp)
;; takes their plans by the host's key and the model.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(mips-rec-variants mips-rec-rows mips-rec-branch-variants mips-rec-load-variants
            mips-rec-store-variants mips-store-info print-mips-rec-stores
            mips-rec-window-variants mips-branch-info mips-jump-target mips-load-info mips-inflight-p
            print-mips-rec print-mips-rec-branches print-mips-rec-loads print-mips-rec-windows mips-uwidth mips-normal
            mips-field-widths mips-32-view))

  ;; In kernel mode (Status, its guard), KSEG0 and KSEG1 are unmapped, the low 512 MiB of physical
  ;; addresses [VR4300, 5.2.4]; and a jump's 64-bit target is its 32-bit pc slot where it is a sign-extended
  ;; 32-bit address (vrdefs.lisp, VR4300-PC-TARGET). Elsewhere each call is the interpreter's.
  (define-guest-address-map isa.mips::vr4300 isa.mips:vr4300-translate :address 1 :size 3
    :ranges ((#xFFFFFFFF80000000 #xFFFFFFFFBFFFFFFF (logand va #x1FFFFFFF)))
    :when (let ((status (aref (isa.mips::mips-cop0 cpu) 12)))
            (or (/= (logand status 6) 0) (= (logand status #x18) 0))))
  (define-guest-address-map isa.mips::vr4300 isa.mips::vr4300-pc-target :address 1
    :ranges ((0 #x7FFFFFFF (wrap 32 va)) (#xFFFFFFFF80000000 #xFFFFFFFFFFFFFFFF (wrap 32 va))))

  (defun mips-uwidth (insn bits)
    "the leaves' widths in a host's terms: a register BITS, a register of
     another file (:rf FILE f) or a slot (:slot FILE) its file's, a field its own"
    (lambda (x)
      (cond ((and (consp x) (eq (car x) :reg)) bits)
            ((and (consp x) (member (car x) '(:rf :slot)) (symbolp (second x)))
             (let ((f (core::regs-file (insn-isa insn) (second x) nil))) (and f (integerp (core::rf-width f)) (core::rf-width f))))
            ((symbolp x) (third (find x (insn-fields insn) :key #'first)))
            (t nil))))

  (defun mips-normal (x insn bits)
    "X with the wraps and sign extensions that cannot change it dropped
     (WIDTH-NORMAL's normal form), under a host's leaf widths: a register
     BITS"
    (let ((*uwidth-leaf* (mips-uwidth insn bits)))
      (let ((y (simp (width-tidy (simp x)))))
        (loop for z = (simp (width-tidy y)) until (equal z y) do (setq y z))
        y)))

  (defun mips-field-widths (insn)
    "((field . width) ...) of INSN"
    (mapcar (lambda (f) (cons (first f) (third f))) (insn-fields insn)))

  (defun mips-32-view (insn &optional loaded)
    "((guest (:reg f)) . (wrap 32 (:reg f))) for each register field of INSN:
     a 32-bit MIPS register held in a host register's low 32 bits"
    (declare (ignore loaded))
    (loop for f in (insn-fields insn)
          collect (cons (list :reg (first f)) `(wrap 32 (:reg ,(first f))))))

  (defun mips-32-value (insn e hbits)
    "E, a 32-bit MIPS value of INSN, in an HBITS-bit host register: its
     registers through MIPS-32-VIEW, the result zero-extended to HBITS"
    (let ((inner `(wrap 32 ,(sublis (mips-32-view insn) e :test #'equal))))
      (mips-normal (if (> hbits 32) `(wrap ,hbits ,inner) inner) insn hbits)))

  (defun vr4300-base-guard (f)
    "1 when register F (held as 32-bit halves) is a negative sign-extended
     32-bit value (its high half all ones, its low half's bit 31 set): then
     an address F + a 16-bit offset whose low half has bit 31 set (a KSEG0
     or KSEG1 one) has the high half all ones, a sign-extended 32-bit
     address; 0 sends the access the interpreter's way"
    `(b2i (= (wrap 32 (logand (:reg (+ 32 ,f)) (wrap 32 (ash (sext 32 (wrap 32 (:reg ,f))) -31)))) #xFFFFFFFF)))

  (defun mips-host-title-fn (key)
    (lambda ()
      (let ((t0 (host-entry (isel-host key) :title nil)))
        (cond ((functionp t0) (funcall t0))
              ((stringp t0) t0)
              (t (string-downcase (symbol-name key)))))))

  (defun mips-rec-host-derive (key guest)
    "derive the recompiler host terms for MIPS model GUEST onto isel host KEY
     purely from the host's :gpr-width and the guest model's :xlen"
    (let* ((host (isel-host key))
           (hbits (or (host-entry host :gpr-width nil) 64))
           (m (mips-model-key guest))
           (xlen (isa.mips:mips-model-prop :xlen m))
           (title (mips-host-title-fn key)))
      (cond
        ((and (eql xlen 64) (>= hbits 64))
         (list :title title
               :bits 64
               :value (lambda (insn dest e) (list (cons (list :gpr dest) (mips-normal `(wrap 64 ,e) insn 64))))
               :cond (lambda (insn c) (mips-normal `(b2i ,c) insn 64))
               :address (lambda (insn va base)
                          (declare (ignore base))
                          (list (cons '(:keep 0) (mips-normal `(wrap 64 ,va) insn 64))))
               :stored (lambda (insn x) (list (cons '(:keep 1) (mips-normal `(wrap 64 ,x) insn 64))))))
        ((and (eql xlen 32) (>= hbits 32))
         (list :title title
               :note (if (> hbits 32) "a register in a host register's low half" "a register in a host register")
               :bits hbits
               :value (lambda (insn dest e) (list (cons (list :gpr dest) (mips-32-value insn e hbits))))
               :inflight (lambda (insn e) (list (cons (list :slot 'ldv hbits) (mips-32-value insn e hbits))))
               :cond (lambda (insn c)
                       (mips-normal `(b2i ,(sublis (mips-32-view insn) c :test #'equal)) insn hbits))
               :address (lambda (insn va base)
                          (declare (ignore base))
                          (list (cons '(:keep 0) (mips-32-value insn va hbits))))
               :stored (when (>= hbits 64)
                         (lambda (insn x) (list (cons '(:keep 1) (mips-32-value insn x hbits)))))
               :view #'mips-32-view))
        ((and (eql xlen 64) (= hbits 32))
         (list :title title
               :note "registers as 32-bit halves"
               :bits 32
               :value (lambda (insn dest e)
                        (wide-gpr-writes insn dest e
                                         :fields (mips-field-widths insn) :isa (insn-isa insn)
                                         :normalizer (lambda (x) (mips-normal x insn 32))))
               :cond (lambda (insn c)
                       (let ((s (wide-split `(b2i ,c))))
                         (and s (mips-normal `(wrap 32 ,(first s)) insn 32))))
               :address (lambda (insn va base)
                          (let ((s (wide-split va)))
                            (when s
                              (list (cons '(:keep 0) (mips-normal `(wrap 32 ,(first s)) insn 32))
                                    (cons '(:keep 1) (mips-normal (vr4300-base-guard base) insn 32))))))
               :view (lambda (insn loaded)
                       (append (wide-reg-view insn)
                               (and loaded `(((:reg ,+loaded-reg+)
                                              . (logior (wrap 32 (:reg ,+loaded-reg+))
                                                        (ash (wrap 32 (:reg ,+loaded-high-reg+)) 32)))))))
               :want (lambda (target base view)
                       (if (equal target '(:keep 1))
                           (sublis view (vr4300-base-guard base) :test #'equal)
                           (error "the 64-on-32 MIPS loads write no address ~S" target)))
               :check (lambda (insn va base view)
                        (let ((r (prove-same `(logand ,(sublis view (vr4300-base-guard base) :test #'equal)
                                                      (b2i (>= (wrap 32 ,va) #x80000000))
                                                      (b2i (/= (wrap 32 (ash (wrap 64 ,va) -32)) #xFFFFFFFF)))
                                             0 :fields (mips-field-widths insn) :isa (insn-isa insn))))
                          (and (not (eq (car r) :proved)) r)))))
        (t
         (error "no derived MIPS host terms for model ~(~S~) (xlen ~S) onto host ~(~S~) (gpr-width ~S)"
                m xlen key hbits)))))

  (defun mips-rec-host (key guest prop)
    "PROP of the pair of the MIPS model GUEST (its ISA) onto host KEY (MIPS-REC-HOST-DERIVE)"
    (getf (mips-rec-host-derive key guest) prop))

  (defmacro with-mips-rec-leaves ((key insn) &body body)
    "BODY with INSN's leaf widths in host KEY's terms and its fields bound"
    (let ((i (gensym)))
      `(let* ((,i ,insn)
              (*uwidth-leaf* (mips-uwidth ,i (mips-rec-host ,key (insn-isa ,i) :bits)))
              (*field-widths* (mips-field-widths ,i)))
         ,@body)))

  (defun mips-rec-kept (what key guest search)
    "SEARCH's rows of WHAT for the MIPS model GUEST onto host KEY, through PAIR-SEARCH: a kit's lowering asks for
     them at every build (src/rec/mips.lisp), and the build's search cache keeps them"
    (pair-search (format nil "MIPS ~(~A~) -> ~(~A~) ~A" (mips-model-key guest) key what) search))

  (defun mips-rec-search (key insn writes &optional (tiles :safe))
    "the variants of host KEY's tiles that cover WRITES of INSN: :safe those
     that cannot trap, :all every one"
    (let* ((host (isel-host key))
           (all (funcall (host-entry host :tiles)))
           (these (if (eq tiles :all) all (remove-if (lambda (tl) (getf tl :traps)) all))))
      (with-isel-host (host)
        (let ((*tile-source* (lambda () these)))
          (search-variants insn
                           (lambda (i) (list (list (guest-assumptions i) writes (lambda () (insn-pair-guards i)))))
                           (normal-cover-strategy (mips-field-widths insn)))))))

  (defun mips-rec-writes (key insn)
    "-> the writes ((target . host expression) ...) of MIPS instruction
     INSN with one GPR result in host KEY's terms, its value in the guest's,
     and its trap conditions in the host's; nil for another instruction (a
     load in flight among them: a block holds it as a load), or one the
     host's terms do not hold"
    (multiple-value-bind (dest e traps ok) (mips-guest-raw insn)
      (when (and ok dest (not (mips-inflight-p insn)))
        (let* ((isa (insn-isa insn))
               (writes (funcall (mips-rec-host key isa :value) insn dest e))
               (ts (mapcar (lambda (tr) (funcall (mips-rec-host key isa :cond) insn tr)) traps)))
          (when (and writes (every #'identity ts))
            (values writes e ts))))))

  ;; An instruction whose one result goes to r0 (its field 0) and that
  ;; cannot trap writes nothing: the description's r0 keeps 0 (DEFREGS
  ;; :zero), so symexec under that field gives no write at all. Its code is
  ;; none, a variant of its own (no writes, the guard (= f 0)), after the
  ;; covers' (whose guard is (/= f 0)); an instruction the tiles do not
  ;; cover has it alone, so its form with r0 (SLL r0, r0, 0: NOP) is native.
  (defun mips-r0-noop (insn dest)
    "the variant with no writes of INSN, its one result to GPR field DEST,
     when DEST is 0: (cost guards writes assume), or nil when it writes
     something there or may trap (symexec under DEST = 0)"
    (let ((alt (cons (cons dest 0) (remove dest (guest-assumptions insn) :key #'car))))
      (multiple-value-bind (w traps) (mips-writes insn alt)
        (and (null traps) (null (drop-place-reads w))
             (list 0 (list `(= ,dest 0)) nil alt)))))

  (defun mips-noop-variant-p (v)
    "is variant V the r0 one (MIPS-R0-NOOP)? A cover always writes"
    (null (third v)))

  (defun mips-rec-variants (key guest)
    "for each instruction of the MIPS model GUEST with one GPR result:
     (name variants traps), VARIANTS ((cost guards writes assume) ...) of
     host KEY's tiles, then the r0 one where it writes nothing there (nil
     when there is none); the instructions searched in WORKER-COUNT workers at once (WORKER-MAP), kept
     (MIPS-REC-KEPT)"
    (mips-rec-kept
     "variants" key guest
     (lambda ()
       (let ((host (isel-host key)))
         (when (> (worker-count) 1)
           (with-isel-host (host) (funcall (host-entry host :tiles)))) ; the tiles made once before the workers start
         (remove nil
                 (worker-map (lambda (insn)
                               (with-mips-rec-leaves (key insn)
                                 (multiple-value-bind (writes v traps) (mips-rec-writes key insn)
                                   (declare (ignore v))
                                   (when writes
                                     (let ((noop (and (null traps) (mips-r0-noop insn (mips-guest-raw insn)))))
                                       (list (insn-name insn)
                                             (append (mips-rec-search key insn writes (if traps :all :safe))
                                                     (and noop (list noop)))
                                             traps))))))
                             (isa-insn-list guest)
                             :what (format nil "the MIPS ~(~A~) -> ~(~A~) search" (mips-model-key guest) key)
                             :name #'insn-name))))))

  (defun mips-rec-covered-p (row)
    "does ROW (MIPS-REC-VARIANTS) have a cover of the tiles, not the r0 variant alone?"
    (some (lambda (v) (not (mips-noop-variant-p v))) (second row)))

  (defun mips-one-result-variants (row)
    "the variants of ROW, an auto pair's (name variant ...), when each writes one GPR (or a register of a
     :join view whose low part is the GPR file: the R5900's gprq, GUEST-JOIN-WRITES) and its trap
     conditions, or nothing (the r0 one), and one does; else nil (a load: the block's glue)"
    (let ((guest *prove-isa*))
      (and (not (mips-load-info (find-insn guest (first row))))
           (some (lambda (v) (some (lambda (w) (member (caar w) '(:gpr :rf))) (third v))) (cdr row))
           (every (lambda (v)
                    (every (lambda (w)
                             (case (caar w)
                               ((:gpr :trap) t)
                               (:rf (find (second (car w)) (join-views guest) :key #'first :test #'core::same-name-p))))
                           (third v)))
                  (cdr row))
           (cdr row))))

  (defun mips-rec-rows (key guest &key (auto t) (take #'mips-one-result-variants) (fits (constantly t)))
    "the rows (name variants traps) a recompiler takes: MIPS-REC-VARIANTS's, and with AUTO the auto pair's
     (AUTO-PAIR-PLANS-FOR, (funcall TAKE row) its variants, nil for none) where it has no row or the auto
     pair's row covers every case (no refusal of it but a warning: a partial row never takes a whole one's
     place) and costs no more, by the dearest of the variants that write and FITS; in GUEST's order"
    (let* ((hand (mips-rec-variants key guest)) (taken nil) (*prove-isa* guest)
           (refused (remove-if (lambda (x) (eql 0 (search "warning: " (second x))))
                               (auto-pair-refusals guest key))))
      (flet ((price (vs) (let ((ps (loop for v in vs when (and (third v) (funcall fits v)) collect (first v))))
                           (and ps (reduce #'max ps)))))
        (dolist (r (and auto (auto-pair-plans-for guest key)))
          (let* ((h (assoc (first r) hand)) (vs (funcall take r)) (p (and vs (price vs))) (hp (and h (price (second h)))))
            (when (and p (or (null h) (and (not (assoc (first r) refused)) (or (null hp) (<= p hp)))))
              (push (list (first r) vs nil :auto) taken))))
        (sort (append (remove-if (lambda (x) (assoc (first x) taken)) hand) taken) #'<
              :key (lambda (x) (insn-index (find-insn guest (first x))))))))

  (defun mips-rec-branch-writes (key insn)
    "the write of a conditional branch's condition in host KEY's terms: ((:slot nnpc 32) . (b2i COND)), a
     register's field (COP1's C) its state slot's bits (GUEST-STATE-VIEW); nil for another instruction"
    (let ((info (mips-branch-info insn)))
      (when (and info (not (eq (getf info :cond) t)))
        (let ((c (funcall (mips-rec-host key (insn-isa insn) :cond) insn
                          (guest-state-view (insn-isa insn) (getf info :cond)))))
          (when c (list (cons (list :slot 'nnpc 32) c)))))))

  (defun mips-rec-branch-variants (key guest)
    "(name variants) of each conditional branch of GUEST whose condition
     (MIPS-REC-BRANCH-WRITES) host KEY's tiles cover; kept (MIPS-REC-KEPT)"
    (mips-rec-kept
     "branches" key guest
     (lambda ()
       (let ((out nil))
         (dolist (insn (isa-insn-list guest) (nreverse out))
           (with-mips-rec-leaves (key insn)
             (let ((writes (mips-rec-branch-writes key insn)))
               (when writes
                 (push (list (insn-name insn) (mips-rec-search key insn writes)) out)))))))))

  (defun mips-load-align-p (info)
    "are the trap conditions of load INFO (MIPS-LOAD-INFO) at most its
     address's alignment, which the block tests before the native way? (a
     byte's none; checked by MIPS-REC-LOAD-ALIGN-PROOF)"
    (let ((traps (getf info :traps)))
      (or (null traps) (and (null (cdr traps)) (> (getf info :n) 8)))))

  (defun mips-rec-load-writes (key insn)
    "-> the address writes and the value writes of load INSN in host KEY's
     terms, the loaded bits (:reg +LOADED-REG+); nil for another instruction, a load
     whose address is not a base register and an offset, or one with a trap
     condition other than its alignment"
    (let* ((info (mips-load-info insn))
           (base (and info (mips-load-align-p info) (mips-access-base (getf info :va)))))
      (when base
        (let* ((isa (insn-isa insn))
               (addr (funcall (mips-rec-host key isa :address) insn (getf info :va) base))
               (value (if (getf info :inflight)
                          (funcall (mips-rec-host key isa :inflight) insn (getf info :value))
                          (funcall (mips-rec-host key isa :value) insn (getf info :dest) (getf info :value)))))
          (when (and addr value)
            (values addr value))))))

  (defun mips-rec-load-variants (key guest)
    "(name bits address-variants value-variants) of each load of GUEST
     whose plans host KEY's tiles cover; kept (MIPS-REC-KEPT)"
    (mips-rec-kept
     "loads" key guest
     (lambda ()
       (let ((out nil))
         (dolist (insn (isa-insn-list guest) (nreverse out))
           ;; the fields' widths bound first: the base's offset is static (MIPS-BASE)
           (with-mips-rec-leaves (key insn)
             (multiple-value-bind (addr value) (mips-rec-load-writes key insn)
               (when addr
                 (push (list (insn-name insn) (getf (mips-load-info insn) :n)
                             (mips-rec-search key insn addr) (mips-rec-search key insn value))
                       out)))))))))

  (defun mips-access-base (va)
    "the base register field of a load's or store's address VA: MIPS-BASE's, or of (logand A M) under wraps of
     32 or 64 bits, M a number (LQ's and SQ's address, its low bits ignored): A's"
    (let ((x va))
      (loop while (and (consp x) (eq (car x) 'wrap) (member (second x) '(32 64))) do (setq x (third x)))
      (if (and (consp x) (eq (car x) 'logand) (= (length x) 3) (integerp (third x)))
          (mips-base (second x))
          (mips-base va))))

  (defun mips-rec-store-writes (key insn)
    "-> the address writes and the value writes of store INSN (MIPS-STORE-INFO) in host KEY's terms; nil for
     another instruction, a store whose address is not a base register and an offset, one with a trap condition
     other than its alignment, or a host with no store (:stored)"
    (let* ((info (mips-store-info insn))
           (base (and info (mips-load-align-p info) (mips-access-base (getf info :va))))
           (isa (insn-isa insn)))
      (when (and base (mips-rec-host key isa :stored))
        (let ((addr (funcall (mips-rec-host key isa :address) insn (getf info :va) base))
              (value (funcall (mips-rec-host key isa :stored) insn (getf info :value))))
          (when (and addr value)
            (values addr value))))))

  (defun mips-rec-store-variants (key guest)
    "(name bits address-variants value-variants) of each store of GUEST to the machine's memory
     (MIPS-STORE-INFO) whose plans host KEY's tiles cover; kept (MIPS-REC-KEPT)"
    (mips-rec-kept
     "stores" key guest
     (lambda ()
       (let ((out nil))
         (dolist (insn (isa-insn-list guest) (nreverse out))
           (with-mips-rec-leaves (key insn)
             (multiple-value-bind (addr value) (mips-rec-store-writes key insn)
               (when addr
                 (push (list (insn-name insn) (getf (mips-store-info insn) :n)
                             (mips-rec-search key insn addr) (mips-rec-search key insn value))
                       out)))))))))

  (defun mips-rec-window-variants (key guest)
    "(name kind bits address-variants value-variants) of each load (KIND
     :load) and store (:store) of GUEST to a window (the Windows above)
     whose plans host KEY's tiles cover: the window offset into (:keep 0),
     and the loaded value into the register (the loaded bits (:reg +LOADED-REG+)), or
     the stored register into (:keep 1); kept (MIPS-REC-KEPT)"
    (mips-rec-kept
     "windows" key guest
     (lambda ()
       (let ((out nil))
         (dolist (insn (isa-insn-list guest) (nreverse out))
           (with-mips-rec-leaves (key insn)
             (let* ((ld (window-load-info insn))
                    (st (and (null ld) (mips-rec-host key guest :stored) (window-store-info insn)))
                    (info (or ld st)))
               (when info
                 (let ((addr (funcall (mips-rec-host key guest :address) insn (getf info :va) nil))
                       (value (if ld
                                  (funcall (mips-rec-host key guest :value) insn (getf ld :dest) (getf ld :value))
                                  (funcall (mips-rec-host key guest :stored) insn (getf st :value)))))
                   (when (and addr value)
                     (push (list (insn-name insn) (if ld :load :store) (getf info :n)
                                 (mips-rec-search key insn addr) (mips-rec-search key insn value))
                           out)))))))))))

  ;; ---- proofs -------------------------------------------------------------------------

  (defun mips-rec-prove-writes (key guest insn writes want &optional dest v assume)
    "the status of WRITES ((target . plan) ...), a variant's of INSN on host
     KEY: each plan proved equal to (funcall WANT target) as the guest's
     semantics give it, at the target's width (a slot's own, else a host
     register's), under ASSUME (the variant's guards, or nil); a (:gpr-then ...)
     plan reads (:reg DEST) as the new value V. The first status that is not
     :proved, else (:proved)"
    (let ((host (isel-host key)) (bits (mips-rec-host key guest :bits)) (fields (mips-field-widths insn)))
      (or (loop for (target . plan) in writes
                for p = (catch 'unprovable (host-plan-expr plan host))
                for r = (if (and (consp p) (eq (car p) :unsupported))
                            p
                            (let ((x (funcall (host-entry host :operand) :i64 p)))
                              (when (eq (car target) :gpr-then)
                                (setq x (subst v (list :reg dest) x :test #'equal)))
                              (prove-same (funcall want target)
                                          `(wrap ,(if (eq (car target) :slot) (third target) bits) ,x)
                                          :fields fields :slots (guest-slots guest) :assume assume :isa guest)))
                unless (eq (car r) :proved) return r)
          (list :proved))))

  (defun mips-rec-value-want (key guest dest v)
    "what a write of the value V to GPR field DEST must equal on host KEY:
     (:gpr DEST) V's bits a host register holds; a slot (the load in
     flight, (:slot ldv 64)) V at its width; another target (the high half,
     (+ 32 DEST)) V's high 32 bits"
    (let ((bits (mips-rec-host key guest :bits)))
      (lambda (target)
        (cond ((equal target (list :gpr dest)) `(wrap ,bits ,v))
              ((eq (car target) :slot) `(wrap ,(third target) ,v))
              (t `(wrap 32 (ash (wrap 64 ,v) -32)))))))

  (defun mips-rec-view (key insn &optional loaded)
    (let ((f (mips-rec-host key (insn-isa insn) :view))) (and f (funcall f insn loaded))))

  (defun mips-noop-guard-assume (guards)
    "field-value alist ((field . value) ...) implied by equality guards (= FIELD INT) in GUARDS"
    (loop for g in guards
          when (and (consp g) (eq (car g) '=) (= (length g) 3) (symbolp (second g)) (integerp (third g)))
            collect (cons (second g) (third g))))

  (defun mips-rec-prove-noop (guest insn variant)
    "prove that r0 noop VARIANT ((cost guards writes assume), WRITES nil) of
     GUEST instruction INSN writes nothing and cannot trap under its GUARDS:
     symexec under the guards' field assumptions alone (leaving all other
     fields free) produces no writes or traps, or any residual write/trap
     proves equal to the unchanged place / 0 by SAT under GUARDS"
    (destructuring-bind (cost guards writes alt) variant
      (declare (ignore cost alt))
      (if writes
          (list :refuted "noop variant has writes")
          (let* ((fields (mips-field-widths insn))
                 (guard-assume (mips-noop-guard-assume guards))
                 (assume (when guards `(and ,@guards))))
            (multiple-value-bind (w traps) (mips-writes insn guard-assume)
              (let ((w (drop-place-reads w)))
                (cond
                  ((or (assoc :unsupported w) (member :unknown traps))
                   (list :unsupported "symexec gives unknown writes under noop guard"))
                  ((or w traps)
                   (or (loop for tr in traps
                             for r = (prove-same `(b2i ,tr) 0 :fields fields :assume assume :isa guest)
                             unless (eq (car r) :proved) return r)
                       (loop for (target . expr) in w
                             for old = (cond ((and (consp target) (eq (car target) :reg)) target)
                                             ((and (consp target) (eq (car target) :place)
                                                   (consp (second target))
                                                   (member (car (second target)) '(:rf :flag :slot)))
                                              (second target)))
                             for r = (if old
                                         (prove-same expr old :fields fields :assume assume :isa guest)
                                         (list :refuted "hidden non-register write under noop guard"))
                             unless (eq (car r) :proved) return r)
                       (list :proved)))
                  (t
                   (list :proved)))))))))

  (defun prove-mips-rec (key guest rows)
    "((name status microseconds) ...): the writes of every non-noop variant
     of each row of ROWS (MIPS-REC-VARIANTS) proved equal under its guards
     to what the guest instruction writes as symexec finds it, in host
     KEY's registers, the trap conditions apart; and every r0 noop variant
     verified to write nothing and raise no trap under its guard"
    (loop for (name variants nil auto) in rows
          for insn = (find-insn guest name)
          for (dest e) = (multiple-value-list (mips-guest-raw insn))
          for v = (sublis (mips-rec-view key insn) e :test #'equal)
          for want = (mips-rec-value-want key guest dest v)
          for covers = (remove-if #'mips-noop-variant-p variants)
          for noops = (remove-if-not #'mips-noop-variant-p variants)
          append (loop for cov in covers
                       for k from 1
                       for vname = (if (= k 1) name (format nil "~(~A~)/~D" name k))
                       for assume = (when (second cov) `(and ,@(second cov)))
                       collect (multiple-value-bind (r us)
                                   ;; an auto pair's plan (MIPS-REC-ROWS) as the generic front proves it
                                   (timed (if auto
                                              (let ((*trap-guests* (adjoin guest *trap-guests*))) (prove-guest-variant guest (isel-host key) name cov))
                                              (mips-rec-prove-writes key guest insn (third cov) want dest v assume)))
                                 (list vname r us)))
          append (loop for nv in noops
                       for k from 1
                       for vname = (if (= k 1)
                                       (format nil "~(~A~)/r0" name)
                                       (format nil "~(~A~)/r0/~D" name k))
                       collect (multiple-value-bind (r us)
                                   (timed (if auto
                                              (let ((*trap-guests* (adjoin guest *trap-guests*))) (prove-guest-variant guest (isel-host key) name nv))
                                              (with-mips-rec-leaves (key insn) (mips-rec-prove-noop guest insn nv))))
                                 (list vname r us)))))

  (defun prove-mips-rec-branches (key guest rows)
    "((name status microseconds) ...): the condition plan of each branch of
     ROWS proved equal to (b2i COND), in host KEY's registers"
    (loop for (name variants) in rows
          for insn = (find-insn guest name)
          for want = (let ((*field-widths* (mips-field-widths insn)))
                       (sublis (mips-rec-view key insn)
                               `(b2i ,(guest-state-view guest (getf (mips-branch-info insn) :cond))) :test #'equal))
          when variants
            collect (multiple-value-bind (r us)
                        (timed (mips-rec-prove-writes key guest insn (third (first variants))
                                                      (lambda (target)
                                                        (declare (ignore target))
                                                        want)))
                      (list name r us))))

  (defun mips-rec-load-align-proof (insn info va)
    "nil when the trap condition of load INFO (MIPS-LOAD-INFO) holds exactly
     where its address VA (in the host's view) is not aligned to its size,
     the test the block makes before the native way; else the status of the
     proof that failed"
    (let ((traps (getf info :traps)))
      (when traps
        (let ((r (prove-same `(b2i ,(first traps))
                             `(b2i (/= (wrap ,(1- (integer-length (floor (getf info :n) 8))) ,va) 0))
                             :fields (mips-field-widths insn) :isa (insn-isa insn))))
          (and (not (eq (car r) :proved)) r)))))

  (defun prove-mips-rec-loads (key guest rows)
    "((name status microseconds) ...): each load's plans proved, in host
     KEY's registers and the loaded bits (:reg +LOADED-REG+): its address against VA
     (and what the host's :check adds, and its trap condition against the
     block's alignment test), its value against V"
    (loop for (name nil avs vvs) in rows
          for insn = (find-insn guest name)
          for info = (mips-load-info insn)
          for dest = (getf info :dest)
          for view = (mips-rec-view key insn t)
          for base = (let ((*field-widths* (mips-field-widths insn))) (mips-access-base (getf info :va)))
          for va = (let ((*field-widths* (mips-field-widths insn))) (sublis view (getf info :va) :test #'equal))
          for v = (let ((*field-widths* (mips-field-widths insn))) (sublis view (getf info :value) :test #'equal))
          when (and avs vvs)
            append (list (multiple-value-bind (r us)
                             (timed
                               (let ((r (mips-rec-prove-writes
                                         key guest insn (third (first avs))
                                         (lambda (target)
                                           (if (equal target '(:keep 0))
                                               `(wrap ,(mips-rec-host key guest :bits) ,va)
                                               (funcall (mips-rec-host key guest :want) target base view))))))
                                 (if (eq (car r) :proved)
                                     (let ((check (mips-rec-host key guest :check)))
                                       (or (and check (funcall check insn va base view))
                                           (mips-rec-load-align-proof
                                            insn (list* :traps (mapcar (lambda (tr) (sublis view tr :test #'equal))
                                                                       (getf info :traps))
                                                        info)
                                            va)
                                           r))
                                     r)))
                           (list (format nil "~(~A~) address" name) r us))
                         (multiple-value-bind (r us)
                             (timed (mips-rec-prove-writes key guest insn (third (first vvs))
                                                           (mips-rec-value-want key guest dest v) dest v))
                           (list (format nil "~(~A~) value" name) r us)))))

  (defun prove-mips-rec-stores (key guest rows)
    "((name status microseconds) ...): each store's plans proved, in host KEY's registers: its address against
     VA (and what the host's :check adds, and its trap condition against the block's alignment test), its value
     against X (MIPS-STORE-INFO)"
    (loop for (name nil avs vvs) in rows
          for insn = (find-insn guest name)
          for info = (mips-store-info insn)
          for view = (mips-rec-view key insn nil)
          for bits = (mips-rec-host key guest :bits)
          for base = (let ((*field-widths* (mips-field-widths insn))) (mips-access-base (getf info :va)))
          for va = (let ((*field-widths* (mips-field-widths insn))) (sublis view (getf info :va) :test #'equal))
          for v = (let ((*field-widths* (mips-field-widths insn))) (sublis view (getf info :value) :test #'equal))
          when (and avs vvs)
            append (list (multiple-value-bind (r us)
                             (timed
                               (let ((r (mips-rec-prove-writes
                                         key guest insn (third (first avs))
                                         (lambda (target)
                                           (if (equal target '(:keep 0))
                                               `(wrap ,bits ,va)
                                               (funcall (mips-rec-host key guest :want) target base view))))))
                                 (if (eq (car r) :proved)
                                     (let ((check (mips-rec-host key guest :check)))
                                       (or (and check (funcall check insn va base view))
                                           (mips-rec-load-align-proof
                                            insn (list* :traps (mapcar (lambda (tr) (sublis view tr :test #'equal))
                                                                       (getf info :traps))
                                                        info)
                                            va)
                                           r))
                                     r)))
                           (list (format nil "~(~A~) address" name) r us))
                         (multiple-value-bind (r us)
                             (timed (mips-rec-prove-writes key guest insn (third (first vvs))
                                                           (lambda (target)
                                                             (declare (ignore target))
                                                             `(wrap ,bits ,v))))
                           (list (format nil "~(~A~) register" name) r us)))))

  (defun prove-mips-rec-windows (key guest rows)
    "((name status microseconds) ...): each window access's plans proved
     (the Windows above), in host KEY's registers (its view) and the loaded
     bits (:reg +LOADED-REG+): its window offset against A, a load's value against V,
     a store's register against X"
    (loop for (name kind nil avs vvs) in rows
          for insn = (find-insn guest name)
          for info = (if (eq kind :load) (window-load-info insn) (window-store-info insn))
          for view = (mips-rec-view key insn (eq kind :load))
          for bits = (mips-rec-host key guest :bits)
          for va = (let ((*field-widths* (mips-field-widths insn))) (sublis view (getf info :va) :test #'equal))
          for v = (let ((*field-widths* (mips-field-widths insn))) (sublis view (getf info :value) :test #'equal))
          when (and avs vvs)
            append (list (multiple-value-bind (r us)
                             (timed (mips-rec-prove-writes key guest insn (third (first avs))
                                                           (lambda (target)
                                                             (declare (ignore target))
                                                             `(wrap ,bits ,va))))
                           (list (format nil "~(~A~) address" name) r us))
                         (multiple-value-bind (r us)
                             (timed (if (eq kind :load)
                                        (mips-rec-prove-writes key guest insn (third (first vvs))
                                                               (mips-rec-value-want key guest (getf info :dest) v)
                                                               (getf info :dest) v)
                                        (mips-rec-prove-writes key guest insn (third (first vvs))
                                                               (lambda (target)
                                                                 (declare (ignore target))
                                                                 `(wrap ,bits ,v)))))
                           (list (format nil "~(~A~) ~:[register~;value~]" name (eq kind :load)) r us)))))

  ;; ---- listings -----------------------------------------------------------------------

  (defun mips-rec-title (key guest) (funcall (mips-rec-host key guest :title)))

  (defun print-mips-rec-writes (writes)
    (dolist (w writes)
      (format t "  ~(~A~):~{ ~(~A~)~}~%" (car w) (plan-ssa (cdr w)))))

  (defun mips-rec-window-loads (key guest rows)
    "the names of the rows of ROWS (MIPS-REC-VARIANTS) the tiles do not
     cover that are loads of a window whose offset and value plans host
     KEY's tiles cover (MIPS-REC-WINDOW-VARIANTS): a block runs those by
     their access, which it tests before the instruction's own plans
     (src/rec/mips.lisp's DEFINE-MIPS-BLOCK-GLUE), natively"
    (let ((loads (remove-if-not (lambda (x) (window-load-info (find-insn guest (first x))))
                                (remove-if #'mips-rec-covered-p rows))))
      (when loads
        (let ((windows (mips-rec-window-variants key guest)))
          (loop for x in loads
                for w = (find (first x) windows :key #'first)
                when (and w (eq (second w) :load) (fourth w) (fifth w))
                  collect (first x))))))

  (defun print-mips-rec (key guest &key auto)
    "every instruction of the MIPS model GUEST with one GPR result (MIPS-REC-ROWS: with AUTO the auto pair's too): its
     cheapest variant's plans on host KEY's build model, proved; those a
     block runs as window loads (MIPS-REC-WINDOW-LOADS, their plans in
     PRINT-MIPS-REC-WINDOWS); the instructions with none"
    (let* ((rows (mips-rec-rows key guest :auto auto)) (*print-pretty* nil)
           (windowed (mips-rec-window-loads key guest rows)))
      (format t "~(~A~) -> ~A, cost model ~(~A~)~@[, ~A~]~%" guest (mips-rec-title key guest) *cost-cpu*
              (mips-rec-host key guest :note))
      (dolist (x rows)
        (let ((v (find-if-not #'mips-noop-variant-p (second x))))
          (when v
            (format t "~(~A~) [~D]~@[ when~{ ~(~A~)~}~]~@[ unless~{ ~(~A~)~}~]~%" (first x) (first v) (second v)
                    (mapcar (lambda (tr) (if (and (consp tr) (eq (car tr) 'b2i)) (second tr) tr)) (third x)))
            (print-mips-rec-writes (third v)))))
      (format t "~(~A~): ~D instructions with one GPR result, ~D covered~%"
              guest (length rows) (+ (count-if #'mips-rec-covered-p rows) (length windowed)))
      (when windowed
        (format t "covered as window loads (their plans below):~{ ~(~A~)~}~%" windowed))
      (format t "not covered:~{ ~(~A~)~}~%"
              (mapcar #'first (remove-if (lambda (x) (or (mips-rec-covered-p x) (member (first x) windowed))) rows)))
      ;; symexec with the result's field 0 wrote nothing: those forms take no code
      (format t "to r0, nothing written (no code):~{ ~(~A~)~}~%"
              (mapcar #'first (remove-if-not (lambda (x) (some #'mips-noop-variant-p (second x))) rows)))
      (prove-report (format nil "~(~A~) -> ~A" guest (mips-rec-title key guest)) (prove-mips-rec key guest rows))))

  (defun print-mips-rec-branches (key guest)
    "the branches and jumps a block holds: their static targets and links,
     and each conditional one's condition plan on host KEY, proved"
    (let ((rows (mips-rec-branch-variants key guest)) (*print-pretty* nil))
      (dolist (i (isa-insn-list guest))
        (let ((info (mips-branch-info i)))
          (when info
            (format t "~(~A~): ~:[when ~(~S~)~;always~*~]~:[~;, likely~], target ~(~S~)~@[, links ~(~S~)~]~%"
                    (insn-name i) (eq (getf info :cond) t) (getf info :cond) (getf info :likely)
                    (getf info :target) (getf info :links)))))
      (dolist (x rows)
        (let ((v (first (second x))))
          (when v
            (format t "~(~A~) [~D]~%" (first x) (first v))
            (print-mips-rec-writes (third v)))))
      (format t "not covered:~{ ~(~A~)~}~%" (mapcar #'first (remove-if #'second rows)))
      (prove-report (format nil "~(~A~) -> ~A, branch conditions" guest (mips-rec-title key guest))
                    (prove-mips-rec-branches key guest rows))))

  (defun print-mips-rec-loads (key guest)
    "the loads a block runs natively from the machine's memory: their
     address and value plans on host KEY, proved"
    (let ((rows (mips-rec-load-variants key guest)) (*print-pretty* nil))
      (dolist (x rows)
        (destructuring-bind (name n avs vvs) x
          (format t "~(~A~) (~D bits~:[~;, the high 64 to the state~])~:[ not covered~;~]~%" name n
                  (getf (mips-load-info (find-insn guest name)) :high) (and avs vvs))
          (dolist (v (list (first avs) (first vvs)))
            (when v (print-mips-rec-writes (third v))))))
      (prove-report (format nil "~(~A~) -> ~A, loads" guest (mips-rec-title key guest))
                    (prove-mips-rec-loads key guest rows))))

  (defun print-mips-rec-stores (key guest)
    "the stores a block runs natively to the machine's memory: their address and value plans on host KEY,
     proved"
    (let ((rows (mips-rec-store-variants key guest)) (*print-pretty* nil))
      (dolist (x rows)
        (destructuring-bind (name n avs vvs) x
          (format t "~(~A~) (~D bits~:[~;, the high 64 from the state~])~:[ not covered~;~]~%" name n
                  (getf (mips-store-info (find-insn guest name)) :high) (and avs vvs))
          (dolist (v (list (first avs) (first vvs)))
            (when v (print-mips-rec-writes (third v))))))
      (prove-report (format nil "~(~A~) -> ~A, stores" guest (mips-rec-title key guest))
                    (prove-mips-rec-stores key guest rows))))

  (defun print-mips-rec-windows (key guest)
    "the loads and stores a block runs natively in a window (the Windows
     above): the window, and their offset and value plans on host KEY, proved"
    (let ((rows (mips-rec-window-variants key guest)) (*print-pretty* nil))
      (dolist (x rows)
        (destructuring-bind (name kind n avs vvs) x
          (let ((info (if (eq kind :load)
                          (window-load-info (find-insn guest name))
                          (window-store-info (find-insn guest name)))))
            (format t "~(~A~) (~(~A~), ~D bits, window ~X + ~D bits)~:[ not covered~;~]~%" name kind n
                    (let ((b (getf info :base))) (if (symbolp b) (symbol-value b) b)) (getf info :wrap)
                    (and avs vvs)))
          (dolist (v (list (first avs) (first vvs)))
            (when v (print-mips-rec-writes (third v))))))
      (prove-report (format nil "~(~A~) -> ~A, window loads and stores" guest (mips-rec-title key guest))
                    (prove-mips-rec-windows key guest rows)))))
