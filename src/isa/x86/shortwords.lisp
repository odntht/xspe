;;;; shortwords.lisp - an EVEX form's shorter word: the VEX form of the same instruction, from the description, proved.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; AVX-512 gives most of AVX's instructions a second encoding: 62h, three more prefix bytes, and what they can
;;;; say (registers 16 to 31, an opmask, a broadcast, a rounding). Where an instruction says none of it, VEX's
;;;; two or three bytes give the same instruction, one or two bytes shorter ([SDM] Vol. 2A, 2.3 and 2.7). A plan
;;;; names an EVEX form for what the host's registers may need; whoever writes the code knows the registers.
;;;;
;;;; (x86-short-words) -> the pairs ((EVEX form VEX form . operands) ...), and the EVEX forms with none
;;;; ((form . why) ...). OPERANDS is :all, or :registers where the VEX form takes no memory (a shift by an immediate).
;;;; A pair is two forms of the x86 description (src/isa/x86/gen), of which all of this holds:
;;;;   - one opcode: the map, the prefix (pp), the opcode byte, W (a VEX form that ignores it takes both), the
;;;;     ModRM digit and the immediate are the same, so the bytes after the opcode are too;
;;;;   - one length, 128 bits (or scalar) or 256, and no rounding of the EVEX form's own (EVEX.b). The description's
;;;;     EVEX forms have no opmask and no broadcast. Both forms clear a vector register above what they write
;;;;     (src/isa/x86/README.md: a VEX or EVEX write clears the upper bits);
;;;;   - the same operands: place, class, width, access and memory width, and the same rule for a memory
;;;;     operand's alignment (X86-UNALIGNED-MEMORY-P), so that the same accesses fault; or, for :registers, the
;;;;     same but for the memory the VEX form does not take;
;;;;   - the same semantics for every input: written alike, or proved (PROVE-SAME) from their tiles;
;;;;   - no CPU feature beyond the EVEX form's own and *X86-SHORT-WORD-FEATURES*: AVX-VNNI's VPDPBUSD is
;;;;     AVX512-VNNI's in VEX, and a CPU may have one and not the other.
;;;; Read by the recompiler's x86-64 layer (src/rec/emitx86.lisp, REC-SHORT-FORM). The proofs are isel's (its package,
;;;; its prover and its x86 tiles), so the file is listed after them, by who reads it (src/rec/files.cmake) and not with
;;;; the description (files.cmake): no plan search asks for a word's length, and a file they load names their cache.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(x86-short-words *x86-short-word-features*))

  (defparameter *x86-short-word-features* '(:avx :avx2 :fma :f16c)
    "the CPU features a pair's VEX form may ask beyond its EVEX form's, x86-64-v3's: who writes the short words asks
     for all of them at once, so one that a CPU with AVX-512 may lack (AES) would take every short word away there")

  (defun x86-word-field (name e)
    "the field NAME (*X86-ENC-FIELDS*) of the encoding word E"
    (destructuring-bind (width pos) (isa.x86::x86-enc-field name) (ldb (byte width pos) e)))

  (defun x86-word-opcode (e)
    "what the encoding word E says besides its prefix's own bits (VEX or EVEX, W)"
    (flet ((f (name) (x86-word-field name e)))
      (mapcar #'f '(isa.x86::vexl isa.x86::map isa.x86::pp isa.x86::opc isa.x86::modrm isa.x86::extra isa.x86::imm isa.x86::imm2
                    isa.x86::is4 isa.x86::regcls isa.x86::rmcls isa.x86::vvvvcls))))

  (defun x86-word-operands (a b)
    "what the forms A and B share of their operands, their names aside: :all, with the same faults on a memory
     one; :registers, where A's r/m may be memory and B's is a register alone; or nil"
    (flet ((ops (f) (mapcar #'cdr (isa.x86:x86f-operands f)))
           (bare (ops) (mapcar (lambda (o) (let ((k (position :mem o))) (if k (append (subseq o 0 k) (nthcdr (+ k 2) o)) o))) ops)))
      (let ((oa (ops a)) (ob (ops b)))
        (cond ((equal oa ob) (and (eq (and (x86-unaligned-memory-p a) t) (and (x86-unaligned-memory-p b) t)) :all))
              ((and (equal (bare oa) ob) (= 0 (x86-word-field 'isa.x86::rmmem (isa.x86:x86f-enc a)))) :registers)))))

  (defvar *x86-word-tiles* nil "form name -> its register tile, while X86-SHORT-WORDS-1 works")

  (defun x86-word-tile-table ()
    "form name -> its register tile (X86-TILES)"
    (let ((h (make-hash-table :test 'eq)))
      (dolist (tl (x86-tiles) h)
        (let ((op (getf tl :op)))
          (when (and (symbolp op) (null (getf tl :mem)) (null (gethash op h))) (setf (gethash op h) tl))))))

  (defun x86-word-same (a b)
    "are the forms A and B the same instruction? :same, :differs (refuted, or not proved), or :unread (a part of
     the semantics the description could not read, or no tile to compare)"
    (cond ((or (isa.x86:x86f-unread a) (isa.x86:x86f-unread b)) :unread)
          ((and (equal (isa.x86:x86f-body a) (isa.x86:x86f-body b))
                (equal (mapcar #'car (isa.x86:x86f-operands a)) (mapcar #'car (isa.x86:x86f-operands b))))
           :same)
          (t (let ((ta (gethash (isa.x86:x86f-name a) *x86-word-tiles*)) (tb (gethash (isa.x86:x86f-name b) *x86-word-tiles*)))
               (cond ((not (and ta tb)) :unread)
                     ((not (and (equal (getf ta :okinds) (getf tb :okinds)) (eq (getf ta :rkind) (getf tb :rkind)))) :differs)
                     (t (let* ((ps (getf ta :params))
                               (body (getf ta :body))
                               (other (sublis (mapcar #'cons (getf tb :params) ps) (getf tb :body)))
                               (vecs (loop for p in ps for k in (getf ta :okinds)
                                           for w = (case k (:v128 128) (:v256 256))
                                           when w collect (cons p w)))
                               (slots (loop for (p) in vecs collect (cons p (list :slot p))))
                               (imm (x86-word-field 'isa.x86::imm (isa.x86:x86f-enc a))))
                          (if (or (equal (simp body) (simp other))
                                  (eq :proved
                                      (car (prove-same (sublis slots body) (sublis slots other) :isa nil
                                                       :slots vecs
                                                       :fields (loop for p in ps for k in (getf ta :okinds)
                                                                     unless (assoc p vecs)
                                                                       collect (cons p (if (eq k :i64) 64 (* 8 imm))))))))
                              :same
                              :differs))))))))

  (defun x86-short-word (f twins)
    "(VEX form . :all or :registers), the form of TWINS (X86-WORD-OPCODE's) that is the EVEX form F with those
     operands; or nil and why there is none"
    (let ((e (isa.x86:x86f-enc f)) (why "no VEX form has its opcode"))
      (flet ((w (e) (x86-word-field 'isa.x86::vexw e)) (wig (e) (= 1 (x86-word-field 'isa.x86::wig e))))
        (cond ((/= 0 (x86-word-field 'isa.x86::evexb e)) (values nil "its rounding is in the word"))
              ((> (isa.x86:x86f-vlen f) 256) (values nil "it is longer than 256 bits"))
              (t (dolist (v twins (values nil why))
                   (let ((ve (isa.x86:x86f-enc v)) (operands (x86-word-operands f v)))
                     (cond ((not (or (wig ve) (wig e) (= (w e) (w ve)))) nil)
                           ((not operands) (setq why "the VEX form has other operands"))
                           ((set-difference (isa.x86:x86f-cpuid v)
                                            (append (isa.x86:x86f-cpuid f) *x86-short-word-features*))
                            (setq why "the VEX form asks for a CPU feature of its own"))
                           (t (let ((same (x86-word-same f v)))
                                (when (eq same :same) (return (values (cons (isa.x86:x86f-name v) operands) nil)))
                                (setq why (if (eq same :differs)
                                              "the VEX form is another instruction"
                                              "its semantics cannot be compared"))))))))))))

  (defun x86-short-words-1 (forms)
    "X86-SHORT-WORDS of FORMS, worked out"
    (let ((twins (make-hash-table :test 'equal)) (pairs nil) (left nil) (*x86-word-tiles* (x86-word-tile-table)))
      (dolist (f forms)
        (let ((e (isa.x86:x86f-enc f)))
          (when (= 1 (x86-word-field 'isa.x86::vex e))
            (push f (gethash (x86-word-opcode e) twins)))))
      (dolist (f forms (list (nreverse pairs) (nreverse left)))
        (let ((e (isa.x86:x86f-enc f)))
          (when (= 1 (x86-word-field 'isa.x86::evex e))
            (multiple-value-bind (v why) (x86-short-word f (gethash (x86-word-opcode e) twins))
              (if v (push (cons (isa.x86:x86f-name f) v) pairs) (push (cons (isa.x86:x86f-name f) why) left))))))))

  (defvar *x86-short-words* nil "(how many forms . X86-SHORT-WORDS-1's result), the last ones asked")

  (defun x86-short-words ()
    "the EVEX forms' VEX words: the pairs ((EVEX VEX . operands) ...), and the forms that have none ((EVEX . why) ...)"
    (let ((forms (isa.x86::x86-form-list)))
      (unless (eql (car *x86-short-words*) (length forms))
        (setq *x86-short-words*
              (cons (length forms)
                    (core:cached-search-eval
                     "x86-short-words"
                     (list :v3 *x86-short-word-features*
                           (loop for f in forms for e = (isa.x86:x86f-enc f)
                                 when (or (= 1 (x86-word-field 'isa.x86::evex e)) (= 1 (x86-word-field 'isa.x86::vex e)))
                                   collect (list (isa.x86:x86f-name f) e (isa.x86:x86f-operands f)
                                                 (isa.x86:x86f-cpuid f) (isa.x86:x86f-unread f)
                                                 (isa.x86:x86f-body f))))
                     (lambda () (x86-short-words-1 forms))))))
      (values (second *x86-short-words*) (third *x86-short-words*)))))
