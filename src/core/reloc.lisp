;;;; reloc.lisp - ABI relocation facts and DEFINSN-derived instruction patching (#3674).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; Each host ABI declares its ELF64 relocation facts and its patchable
;;;; instruction relocations once via DEFABI-RELOCS. For each patchable
;;;; relocation, the opcode match mask/value, the field clear mask, the exact
;;;; bit-insertion positions, the endianness, and the signed reach limits are
;;;; derived directly from the host ISA's DEFINSN encodings rather than
;;;; hand-coded as magic constants in src/rec/emit*.lisp.
;;;;
;;;; Each entry also records :live-patch (:atomic-word when a single aligned
;;;; instruction word may be replaced while another thread executes it, nil
;;;; for multi-instruction sequences or non-branch forms).

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *abi-relocs* nil "((abi-name . plist) ...): DEFABI-RELOCS's")

  (defun reloc-same-name-p (a b)
    (and (symbolp a) (symbolp b) (string-equal (symbol-name a) (symbol-name b))))

  (defmacro defabi-relocs (abi &rest plist)
    "register relocation facts for ABI: :isa, :ref, :elf plist, and :entries list"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *abi-relocs*
             (acons ',abi ',plist
                    (remove ',abi *abi-relocs* :key #'car :test #'reloc-same-name-p)))
       ',abi))

  (defun abi-relocs-row (abi &optional (errorp t))
    (or (cdr (assoc abi *abi-relocs* :test #'reloc-same-name-p))
        (and errorp
             (error "no DEFABI-RELOCS for ABI ~S (~{~(~A~)~^ ~})" abi (mapcar #'car *abi-relocs*)))))

  (defun abi-relocs (abi)
    "all declared relocation entries of ABI"
    (getf (abi-relocs-row abi) :entries))

  (defun abi-reloc (abi name)
    "the declared relocation entry NAME of ABI, or nil"
    (find name (abi-relocs abi) :key (lambda (e) (getf e :name)) :test #'reloc-same-name-p))

  (defun abi-reloc-elf (abi key)
    "the ELF64 fact KEY of ABI (:machine :abs64 :call-reloc :call-addend :addr-reloc :addr-addend
     :addr-lo-reloc :addr-lo-pcrel :pad-byte)"
    (let ((elf (getf (abi-relocs-row abi) :elf)))
      (unless elf (error "ABI ~S has no :elf relocation facts" abi))
      (getf elf key)))

  (defun abi-live-patchable-p (abi name)
    "true when relocation NAME of ABI may be patched live while another thread executes it"
    (let ((e (abi-reloc abi name)))
      (and e (not (null (getf e :live-patch))))))

  (defun reloc-find-insn (isa-sym name)
    "look up DEFINSN NAME in ISA-SYM by symbol name (package-independent)"
    (or (find name (isa-insn-list isa-sym) :key #'insn-name :test #'reloc-same-name-p)
        (error "reloc: no DEFINSN ~A in ISA ~S" name isa-sym)))

  (defun reloc-common-mask-match (insns wbits)
    "compute the common fixed-bit (values mask match) agreed on by every insn in INSNS"
    (let ((mask 0) (match 0))
      (dotimes (b wbits (values mask match))
        (when (every (lambda (i) (logbitp b (insn-mask i))) insns)
          (let ((v (logbitp b (insn-match (first insns)))))
            (when (every (lambda (i) (eq (logbitp b (insn-match i)) v)) (rest insns))
              (setq mask (logior mask (ash 1 b)))
              (when v (setq match (logior match (ash 1 b))))))))))

  (defun reloc-find-field (insn fname)
    "find (name lsb width) for field FNAME on INSN"
    (or (find fname (insn-fields insn) :key #'first :test #'reloc-same-name-p)
        (error "reloc: DEFINSN ~S has no field ~A (fields: ~S)"
               (insn-name insn) fname (mapcar #'first (insn-fields insn)))))

  (defun reloc-resolve (entry isa-sym)
    "resolve relocation ENTRY against ISA-SYM's DEFINSN encodings -> resolved plist with
     :name :role :mask :match :clear-mask :fields :min :max :align :bias :pc-delta :live-patch :ref :width :endian"
    (let* ((info (find-isa isa-sym))
           (wbits (isa-word-bits info))
           (wmask (1- (ash 1 wbits)))
           (insns (mapcar (lambda (nm) (reloc-find-insn isa-sym nm)) (getf entry :insns)))
           (slices (getf entry :slices))
           (field-mask 0)
           (resolved-fields nil)
           (lo-bit nil)
           (hi-bit nil))
      (unless insns (error "reloc ~S has no :insns" (getf entry :name)))
      (multiple-value-bind (cmask cmatch) (reloc-common-mask-match insns wbits)
        (when (= cmask 0)
          (error "reloc ~S on ~S has empty common fixed-bit mask across ~S"
                 (getf entry :name) isa-sym (mapcar #'insn-name insns)))
        (dolist (fspec slices)
          (let* ((fname (first fspec))
                 (parts (rest fspec))
                 (f0 (reloc-find-field (first insns) fname))
                 (flsb (second f0))
                 (fwidth (third f0))
                 (sum 0))
            (dolist (other (rest insns))
              (let ((fo (reloc-find-field other fname)))
                (unless (and (= (second fo) flsb) (= (third fo) fwidth))
                  (error "reloc ~S: field ~A differs between ~S (~D:~D) and ~S (~D:~D)"
                         (getf entry :name) fname (insn-name (first insns)) flsb fwidth
                         (insn-name other) (second fo) (third fo)))))
            (dolist (p parts)
              (let ((dlsb (first p)) (sw (second p)))
                (incf sum sw)
                (setq lo-bit (if lo-bit (min lo-bit dlsb) dlsb))
                (setq hi-bit (if hi-bit (max hi-bit (+ dlsb sw -1)) (+ dlsb sw -1)))))
            (unless (= sum fwidth)
              (error "reloc ~S: slices for ~A sum to ~D bits, DEFINSN field width is ~D"
                     (getf entry :name) fname sum fwidth))
            (setq field-mask (logior field-mask (ash (1- (ash 1 fwidth)) flsb)))
            (push (list flsb fwidth parts) resolved-fields)))
        (let* ((explicit-reach (getf entry :reach))
               (align (if explicit-reach (or (getf entry :align) 1) (ash 1 lo-bit)))
               (min-bytes (if explicit-reach (first explicit-reach) (- (ash 1 hi-bit))))
               (max-bytes (if explicit-reach (second explicit-reach) (- (ash 1 hi-bit) align))))
          (list :name (getf entry :name)
                :role (getf entry :role)
                :mask cmask
                :match cmatch
                :clear-mask (logand wmask (lognot field-mask))
                :fields (nreverse resolved-fields)
                :min min-bytes
                :max max-bytes
                :align align
                :bias (or (getf entry :bias) 0)
                :pc-delta (or (getf entry :pc-delta) 0)
                :live-patch (getf entry :live-patch)
                :ref (getf entry :ref)
                :width wbits
                :endian (isa-endian info))))))

  (defun reloc-reach (abi name isa-sym)
    "-> (values min-bytes max-bytes align) derived from DEFINSN for relocation NAME of ABI"
    (let* ((e (or (abi-reloc abi name) (error "no reloc ~S on ABI ~S" name abi)))
           (r (reloc-resolve e isa-sym)))
      (values (getf r :min) (getf r :max) (getf r :align))))

  (defun reloc-pack-exprs (resolved src-expr)
    "list of bit-insertion forms packing SRC-EXPR into every field of RESOLVED"
    (let ((out nil))
      (dolist (f (getf resolved :fields) (nreverse out))
        (let ((cur (+ (first f) (second f))))
          (dolist (p (third f))
            (let ((dlsb (first p)) (sw (second p)))
              (decf cur sw)
              (let ((bits `(ldb (byte ,sw ,dlsb) ,src-expr)))
                (push (if (= cur 0) bits `(ash ,bits ,cur)) out))))))))

  (defun reloc-patch-word-form (resolved w-expr at-expr target-expr &key (check-range t))
    "generate static-subset Lisp code patching instruction word W-EXPR at AT-EXPR to TARGET-EXPR
     according to RESOLVED; when CHECK-RANGE is true, returns (ash 1 32) on range or alignment overflow"
    (let* ((d-var (gensym "D"))
           (pc-delta (getf resolved :pc-delta))
           (bias (getf resolved :bias))
           (base-expr (cond ((= pc-delta 0) at-expr)
                            ((< pc-delta 0) `(- ,at-expr ,(- pc-delta)))
                            (t `(+ ,at-expr ,pc-delta))))
           (src-expr (if (= bias 0) d-var `(wrap 64 (+ ,d-var ,bias))))
           (patched `(logior (logand ,w-expr ,(getf resolved :clear-mask))
                             ,@(reloc-pack-exprs resolved src-expr)))
           (min-b (getf resolved :min))
           (max-b (getf resolved :max))
           (align (getf resolved :align))
           (neg-min (- min-b))
           (span (+ (- max-b min-b) 1))
           (range-test `(< (wrap 64 (+ ,d-var ,neg-min)) ,span))
           (ok-test (if (> align 1)
                        `(and (= (logand ,d-var ,(1- align)) 0) ,range-test)
                        range-test)))
      `(let ((,d-var (wrap 64 (- ,target-expr ,base-expr))))
         (declare (type u64 ,d-var))
         ,(if check-range
              `(if ,ok-test ,patched (ash 1 32))
              patched))))

  (defun reloc-entries-disjoint-p (a b)
    (let ((both (logand (getf a :mask) (getf b :mask))))
      (/= (logand (getf a :match) both) (logand (getf b :match) both))))

  (defun reloc-dispatch-form (abi isa-sym w-var at-var target-var &key roles)
    "generate a COND dispatching W-VAR across all relocations of ABI matching ROLES (derived from DEFINSN),
     returning the patched u64 word or (ash 1 32) on mismatch/overflow"
    (let ((resolved (loop for e in (abi-relocs abi)
                          when (or (null roles) (member (getf e :role) roles))
                            collect (reloc-resolve e isa-sym))))
      (unless resolved
        (error "reloc-dispatch-form: no matching relocations for ABI ~S roles ~S" abi roles))
      (loop for tail on resolved
            for a = (first tail)
            do (dolist (b (rest tail))
                 (unless (reloc-entries-disjoint-p a b)
                   (error "reloc-dispatch-form: overlapping match masks on ABI ~S between ~S and ~S"
                          abi (getf a :name) (getf b :name)))))
      `(cond
         ,@(loop for r in resolved
                 collect `((= (logand ,w-var ,(getf r :mask)) ,(getf r :match))
                           ,(reloc-patch-word-form r w-var at-var target-var :check-range t)))
         (t (ash 1 32))))))
