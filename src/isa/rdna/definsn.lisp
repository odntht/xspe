;;;; definsn.lisp - declarative core:definsn registration for RDNA/GFX9-GFX12 derived strictly from DEFRDNASEM.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after rdnaexec.lisp so *RDNA-SEMS* and the executor's operand readers,
;;;; modifiers, EXEC/VCC/wave-size helpers, width predicates, and GFX11/GFX12
;;;; opcode renames are shared directly with zero duplication.
;;;; Leaves RDNA-DECODE (decode.lisp) untouched.
;;;;
;;;; Every instruction in (rdna-encodings) is registered via core:definsn on the
;;;; 96-bit normalized encoding word (low 32 bits + bits 63..32 trailing literal
;;;; `lit:32` for 32-bit formats; low 64 bits for 64-bit formats; full 96 bits
;;;; for RDNA 4 96-bit memory formats):
;;;;   - Instructions with an executable core DEFRDNASEM body (SALU, VALU VOP1/
;;;;     VOP2/VOPC/VOP3A/VOP3B including V_MADAK/V_FMAAK/V_MADMK/V_FMAMK whose
;;;;     literal K is bits 63..32 of the same 64-bit word, and pure SOPP branches)
;;;;     are lowered directly into core vocabulary over full-wave RDNA state
;;;;     (respecting EXEC, VCC, wave32/wave64, inline float constants, 32-bit
;;;;     literals, and VOP3 abs/neg/omod/clmp modifiers). Uncovered encodings
;;;;     (DPP/SDWA, VOP3 3rd-dword literals, OPSEL, non-float VOP3 modifiers) are
;;;;     refused by name via (no-core-body ...).
;;;;   - Described non-ALU / VOP3P / VOPD instructions use (no-core-body ...).
;;;;   - Only opcodes lacking any DEFRDNASEM description use (unsourced ...).

(in-package :isa.rdna)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rdna-def-body-has-head-p (body head-name)
    (labels ((walk (x)
               (cond ((atom x) nil)
                     ((and (symbolp (car x)) (string= (symbol-name (car x)) head-name)) t)
                     (t (or (walk (car x)) (walk (cdr x)))))))
      (walk body)))

  (defun rdna-def-body-writes-d-p (body)
    (labels ((walk (x)
               (cond ((atom x) nil)
                     ((and (symbolp (car x)) (string= (symbol-name (car x)) "RDNA-D") (= (length x) 2)) t)
                     (t (or (walk (car x)) (walk (cdr x)))))))
      (walk body)))

  (defun rdna-def-sopp-branch-p (body)
    "True when BODY is a pure SOPP branch over PC/SIMM16/SCC/VCC/EXEC (no hwreg/sys/wait)."
    (and (rdna-def-body-has-head-p body "RDNA-SET-PC")
         (not (rdna-def-body-has-head-p body "RDNA-HWREG-GET"))
         (not (rdna-def-body-has-head-p body "RDNA-SYS"))
         (not (rdna-def-body-has-head-p body "RDNA-WAIT"))
         (not (rdna-def-body-has-head-p body "RDNA-ENDPGM"))))

  (defun rdna-def-rewrite-sem (form ffmt)
    "Rewrite DEFRDNASEM lane forms in FORM into pure core vocabulary over local bindings."
    (cond
      ((atom form) form)
      ((eq (car form) 'quote) form)
      ((symbolp (car form))
       (let ((h (symbol-name (car form))))
         (cond
           ((string= h "RDNA-S")
            (nth (second form) '(s0 s1 s2)))
           ((string= h "RDNA-D")
            (if (cdr form)
                `(setq nd ,(rdna-def-rewrite-sem (second form) ffmt))
                'd-in))
           ((string= h "RDNA-SCC") 'scc-in)
           ((string= h "RDNA-VCC") 'vcc-in)
           ((string= h "RDNA-EXEC") 'exec-in)
           ((string= h "RDNA-SIMM16") 'simm16)
           ((string= h "RDNA-K") 'lit)
           ;; sem.lisp:1243: (rdna-pc) reads the next PC (current PC + 4 for 32-bit SOPP)
           ((string= h "RDNA-PC") '(wrap 64 (+ (rdna-pc cpu) 4)))
           ((string= h "RDNA-SET-PC")
            `(setf (rdna-npc cpu) ,(rdna-def-rewrite-sem (second form) ffmt)))
           ((string= h "RDNA-SET-SCC")
            `(setq nscc (wrap 1 ,(rdna-def-rewrite-sem (second form) ffmt))))
           ((string= h "RDNA-SET-VCC")
            `(setq nvcc (wrap 1 ,(rdna-def-rewrite-sem (second form) ffmt))))
           ((string= h "RDNA-SET-EXEC")
            `(setq nexec ,(rdna-def-rewrite-sem (second form) ffmt)))
           ((string= h "RDNA-EXP2")
            (let ((x (rdna-def-rewrite-sem (second form) ffmt)))
              (if (eq ffmt :f16)
                  `(fcvt :f16 :f32 :rne (fexp2 :f32 (fcvt :f32 :f16 :rne (wrap 16 ,x))))
                  `(fexp2 ,ffmt ,x))))
           ((string= h "RDNA-LOG2")
            (let ((x (rdna-def-rewrite-sem (second form) ffmt)))
              (if (eq ffmt :f16)
                  `(fcvt :f16 :f32 :rne (flog2 :f32 (fcvt :f32 :f16 :rne (wrap 16 ,x))))
                  `(flog2 ,ffmt ,x))))
           ((string= h "RDNA-LDEXP")
            (let ((x (rdna-def-rewrite-sem (second form) ffmt))
                  (e (rdna-def-rewrite-sem (third form) ffmt)))
              (if (eq ffmt :f16)
                  `(fcvt :f16 :f32 :rne
                         (ffma-scale :f32 :rne (fcvt :f32 :f16 :rne (wrap 16 ,x))
                                     (fconst :f32 1.0) (fneg :f32 (fconst :f32 0.0)) ,e))
                  `(ffma-scale ,ffmt :rne ,x (fconst ,ffmt 1.0) (fneg ,ffmt (fconst ,ffmt 0.0)) ,e))))
           (t (cons (car form) (mapcar (lambda (a) (rdna-def-rewrite-sem a ffmt)) (cdr form)))))))
      (t (mapcar (lambda (a) (rdna-def-rewrite-sem a ffmt)) form))))

  (defun rdna-def-encoding-96 (name fmt)
    "96-bit encoding string for RDNA instruction NAME in format FMT.
     32-bit formats bind bits 63..32 as `lit:32` for trailing 32-bit literals;
     32-bit and 64-bit formats leave bits 95..64 don't-care to fit the 96-bit ISA."
    (let* ((enc (rdna-encoding name))
           (w (second (rdna-format fmt))))
      (case w
        (32 (concatenate 'string "................................ lit:32 " enc))
        (64 (concatenate 'string "................................ " enc))
        (96 enc)
        (t (error "unsupported RDNA format width ~D for ~A (~A)" w name fmt)))))

  (defun rdna-def-src-guard (body c0 c1 c2 &optional uses-vcc)
    "refuses by name an operand of BODY's sources (codes C0 C1 C2, nil for none; S2 names the mask with USES-VCC) that
     the wave has no value for (src/lib/amdsrc.lisp)"
    (let* ((uses (logior (rdna-exec-src-uses body) (if uses-vcc 4 0)))
           (codes (loop for c in (list c0 c1 c2) for i from 0 when (and c (logbitp i uses)) collect c)))
      (when codes
        `((when (or ,@(mapcar (lambda (c) `(= (lib.amdsrc:amd-src-known-p ,c 0) 0)) codes))
            (no-core-body "[RDNA2ISA]: the wave has no value for a source operand (an aperture, LDS_DIRECT, reserved)"))))))

  (defun rdna-definsn-body (name fmt enc96)
    "Build core:definsn body for RDNA instruction NAME from DEFRDNASEM, or (no-core-body / unsourced ...)."
    (let* ((sem (rdna-exec-find-sem name))
           (fields (mapcar #'first (nth-value 2 (parse-encoding enc96 96)))))
      (flet ((hasf (s) (find s fields :test #'string=)))
        (cond
          ((null sem)
           `((unsourced "[RDNA-ISA]: no DEFRDNASEM description")))
          ;; Pure SOPP branches (s_branch, s_cbranch_scc0/1/vccz/vccnz/execz/execnz)
          ((and (string= fmt 'sopp) (rdna-def-sopp-branch-p (rdnas-body sem)) (hasf "SIMM16"))
           (let ((rewritten (mapcar (lambda (f) (rdna-def-rewrite-sem f :f32)) (rdnas-body sem))))
             `((let ((scc-in (rdna-scc cpu))
                     (vcc-in (rdna-vcc-mask cpu))
                     (exec-in (rdna-exec-mask cpu)))
                 (declare (type u8 scc-in) (type u64 vcc-in exec-in)
                          (ignorable scc-in vcc-in exec-in))
                 ,@rewritten))))
          ;; Non-ALU symbolic heads (memory/DS/MIMG/SMEM/system/wait/lane-transfer/etc.)
          ((not (rdna-alu-sem-p (rdnas-body sem)))
           `((no-core-body "[RDNA-ISA]: described in DEFRDNASEM, non-ALU core body not yet lowered")))
          ;; SALU: SOP1, SOP2, SOPC, SOPK
          ((member fmt '(sop1 sop2 sopc sopk) :test #'string=)
           (let* ((w (rdnas-width sem))
                  (body (rdnas-body sem))
                  (fw (rdna-exec-float-width name))
                  (ffmt (case fw (64 :f64) (16 :f16) (t :f32)))
                  (d64 (rdna-exec-salu-dst64-p name w))
                  (f-sdst (hasf "SDST"))
                  (f-ssrc0 (hasf "SSRC0"))
                  (f-ssrc1 (hasf "SSRC1"))
                  (f-lit (hasf "LIT"))
                  (lit-expr (or f-lit 0))
                  (writes-d (and f-sdst (rdna-def-body-writes-d-p body)))
                  (writes-scc (rdna-def-body-has-head-p body "RDNA-SET-SCC"))
                  (writes-exec (rdna-def-body-has-head-p body "RDNA-SET-EXEC"))
                  ;; SOPK: S0 is the register that SDST names
                  (s0-expr (if (or f-ssrc0 f-sdst) (rdna-exec-src-form name w 0 (or f-ssrc0 f-sdst) 0 'cpu lit-expr) 0))
                  (s1-expr (if f-ssrc1 (rdna-exec-src-form name w 1 f-ssrc1 0 'cpu lit-expr) 0))
                  (din-expr (if f-sdst
                                (if d64 `(rdna-sgpr-get64 cpu ,f-sdst) `(rdna-sgpr-get32 cpu ,f-sdst))
                                0))
                  (rewritten (mapcar (lambda (f) (rdna-def-rewrite-sem f ffmt)) body)))
             `(,@(rdna-def-src-guard body f-ssrc0 f-ssrc1 nil)
               (let* ((s0 ,s0-expr)
                      (s1 ,s1-expr)
                      (s2 0)
                      (d-in ,din-expr)
                      (scc-in (rdna-scc cpu))
                      (vcc-in 0)
                      (exec-in (rdna-exec-mask cpu))
                      (nd d-in)
                      (nscc scc-in)
                      (nvcc 0)
                      (nexec exec-in))
                 (declare (type u64 s0 s1 s2 d-in exec-in nd nexec)
                          (type u8 scc-in vcc-in nscc nvcc)
                          (ignorable s0 s1 s2 d-in scc-in vcc-in exec-in nd nscc nvcc nexec))
                 ,@rewritten
                 ,@(when writes-d
                     (list (if d64 `(rdna-sgpr-set64 cpu ,f-sdst nd)
                                   `(rdna-sgpr-set32 cpu ,f-sdst (wrap 32 nd)))))
                 ,@(when writes-scc
                     (list `(setf (rdna-scc cpu) (wrap 1 nscc))))
                 ,@(when writes-exec
                     (list `(rdna-set-exec-mask cpu nexec)))))))
          ;; VALU: VOP1, VOP2, VOPC, VOP3A, VOP3B (full wave32/wave64, EXEC-masked, modifiers)
          ((member fmt '(vop1 vop2 vopc vop3a vop3b) :test #'string=)
           (let* ((w (rdnas-width sem))
                  (body (rdnas-body sem))
                  (fw (rdna-exec-float-width name))
                  (dw (lib.amdsrc:amd-dst-fwidth name))
                  (ffmt (case fw (64 :f64) (16 :f16) (t :f32)))
                  (is-vop3 (and (member fmt '(vop3a vop3b) :test #'string=) t))
                  (d64 (rdna-exec-valu-dst64-p name w))
                  (f-vdst (hasf "VDST"))
                  (f-sdst (hasf "SDST"))
                  (f-src0 (hasf "SRC0"))
                  (f-src1 (hasf "SRC1"))
                  (f-vsrc1 (hasf "VSRC1"))
                  (f-src2 (hasf "SRC2"))
                  (f-abs (hasf "ABS"))
                  (f-neg (hasf "NEG"))
                  (f-omod (hasf "OMOD"))
                  (f-clmp (hasf "CLMP"))
                  (f-opsel (hasf "OPSEL"))
                  (f-lit (hasf "LIT"))
                  (lit-expr (if is-vop3 0 (or f-lit 0)))
                  (is-cmp (rdna-exec-cmp-p name))
                  (is-cmpx (rdna-exec-cmpx-p name))
                  (uses-vcc (rdna-exec-uses-vcc-p name))
                  (writes-vcc (rdna-exec-writes-vcc-p name))
                  (vsrc1 (and f-vsrc1 `(+ +src-vgpr0+ ,f-vsrc1)))
                  (raws (loop for f in (list f-src0 (or f-src1 vsrc1) f-src2) for i from 0
                              collect (if f (rdna-exec-src-form name w i f 'l 'cpu lit-expr) 0)))
                  ;; ABS and NEG of source I, where it is a float
                  (mods (lambda (i raw)
                          (let ((f (lib.amdsrc:amd-src-fwidth name i)))
                            (if (and is-vop3 (> f 0))
                                `(rdna-apply-src-mod ,raw ,f ,(if f-abs `(bit-at ,f-abs ,i) 0) ,(if f-neg `(bit-at ,f-neg ,i) 0))
                                raw))))
                  (omod-e (or f-omod 0))
                  (clmp-e (or f-clmp 0))
                  (vmask-expr (if (and is-vop3 uses-vcc f-src2)
                                  `(if (= (rdna-wave64 cpu) 1)
                                       (rdna-read-src64 cpu ,f-src2 0 0 0)
                                       (rdna-read-src32 cpu ,f-src2 0 0 0))
                                  `(rdna-vcc-mask cpu)))
                  (rewritten (mapcar (lambda (f) (rdna-def-rewrite-sem f ffmt)) body))
                  (guards
                    (append
                      ;; VOP1/VOP2/VOPC: refuse VOP3 (_e64) form (or any non-native encoding) by name
                      (when (not is-vop3)
                        `((when (/= (rdna-format-of (wrap 32 insn)) ,(rdna-format-index fmt))
                            (no-core-body "[RDNA-ISA]: VOP3 form of VOP1/VOP2/VOPC not yet lowered"))))
                      ;; VOP1/VOP2/VOPC: refuse DPP/SDWA modifier dwords by name
                      (when (and (not is-vop3) f-src0)
                        `((when (or (= ,f-src0 +src-dpp8+) (= ,f-src0 +src-dpp8fi+)
                                    (= ,f-src0 +src-sdwa+) (= ,f-src0 +src-dpp16+))
                            (no-core-body "[RDNA-ISA]: DPP/SDWA modifier dword not yet lowered"))))
                      ;; VOP3: trailing 32-bit literal is a 3rd dword outside the 64-bit word
                      (when is-vop3
                        (let ((lit-checks (loop for f in (list f-src0 f-src1 f-src2)
                                                when f collect `(= ,f +src-literal+))))
                          (when lit-checks
                            `((when (or ,@lit-checks)
                                (no-core-body "[RDNA-ISA]: VOP3 32-bit literal is a third dword outside 64-bit word"))))))
                      ;; VOP3A: refuse non-zero OPSEL by name until lowered
                      (when (and is-vop3 f-opsel)
                        `((when (/= ,f-opsel 0)
                            (no-core-body "[RDNA-ISA]: VOP3 OPSEL modifier not yet lowered"))))
                      ;; VOP3: refuse modifiers on non-float ops, and OMOD/CLMP on f16 ops
                      (when (and is-vop3 (= fw 0))
                        (let ((mod-checks (loop for f in (list f-abs f-neg f-omod f-clmp)
                                                when f collect `(/= ,f 0))))
                          (when mod-checks
                            `((when (or ,@mod-checks)
                                (no-core-body "[RDNA-ISA]: VOP3 modifier on non-float op not yet lowered"))))))
                      (when (and is-vop3 (or (= dw 16) (= dw 0)))
                        (let ((dst-checks (loop for f in (list f-omod f-clmp)
                                                when f collect `(/= ,f 0))))
                          (when dst-checks
                            `((when (or ,@dst-checks)
                                (no-core-body "[RDNA-ISA]: VOP3 OMOD/CLMP on a 16-bit float, integer or packed result not yet lowered"))))))
                      (rdna-def-src-guard body f-src0 f-src1 f-src2 uses-vcc))))
             `(,@guards
               (let ((lanes (if (= (rdna-wave64 cpu) 1) 64 32))
                     (emask (rdna-exec-mask cpu))
                     (vmask ,vmask-expr)
                     (out-mask 0)
                     (out-vcc 0)
                     (out-exec 0)
                     (scc-in (rdna-scc cpu)))
                 (declare (type u32 lanes)
                          (type u64 emask vmask out-mask out-vcc out-exec)
                          (type u8 scc-in)
                          (ignorable vmask out-mask out-vcc out-exec scc-in))
                 (dotimes (l lanes)
                   (when (/= (bit-at emask l) 0)
                     (let* ((raw0 ,(first raws))
                            (raw1 ,(second raws))
                            (raw2 ,(third raws))
                            (s0 ,(funcall mods 0 'raw0))
                            (s1 ,(funcall mods 1 'raw1))
                            (s2 ,(funcall mods 2 'raw2))
                            (d-in ,(if (or is-cmp (not f-vdst))
                                       0
                                       (if d64
                                           `(rdna-vgpr-get64 cpu ,f-vdst l)
                                           `(rdna-vgpr-get32 cpu ,f-vdst l))))
                            (vcc-in (bit-at vmask l))
                            (exec-in 1)
                            (nd d-in)
                            (nscc scc-in)
                            (nvcc vcc-in)
                            (nexec 1))
                       (declare (type u64 raw0 raw1 raw2 s0 s1 s2 d-in exec-in nd nexec)
                                (type u8 vcc-in nscc nvcc)
                                (ignorable raw0 raw1 raw2 s0 s1 s2 d-in vcc-in exec-in nd nscc nvcc nexec))
                       ,@rewritten
                       ,@(cond
                           (is-cmpx
                            `((when (/= nexec 0) (setq out-exec (logior out-exec (ash 1 l))))))
                           (is-cmp
                            `((when (/= nd 0) (setq out-mask (logior out-mask (ash 1 l))))))
                           (t
                            (let ((res (if (and is-vop3 (> dw 0))
                                           `(rdna-apply-dst-mod nd ,dw ,omod-e ,clmp-e)
                                           'nd)))
                              `((let ((r ,res))
                                  (setf (aref *rdna-tmp-lo* l) ,(rdna-exec-low-form name 'r 'd-in)
                                        (aref *rdna-tmp-hi* l) (bit-field r 32 32)))
                                ,@(when writes-vcc
                                    `((when (/= nvcc 0) (setq out-vcc (logior out-vcc (ash 1 l)))))))))))))
                 ,@(cond
                     (is-cmpx
                      `((rdna-set-exec-mask cpu out-exec)))
                     (is-cmp
                      (if (and is-vop3 f-vdst)
                          `((if (= (rdna-wave64 cpu) 1)
                                (rdna-sgpr-set64 cpu (logand ,f-vdst 127) out-mask)
                                (rdna-sgpr-set32 cpu (logand ,f-vdst 127) (wrap 32 out-mask))))
                          `((rdna-set-vcc-mask cpu out-mask))))
                     (t
                      `(,@(when f-vdst
                            `((dotimes (l lanes)
                                (when (/= (bit-at emask l) 0)
                                  ,(if d64
                                       `(rdna-vgpr-set64 cpu ,f-vdst l
                                                         (logior (aref *rdna-tmp-lo* l)
                                                                 (ash (aref *rdna-tmp-hi* l) 32)))
                                       `(rdna-vgpr-set32 cpu ,f-vdst l (aref *rdna-tmp-lo* l)))))))
                        ,@(when writes-vcc
                            (if (and is-vop3 f-sdst)
                                `((if (= (rdna-wave64 cpu) 1)
                                      (rdna-sgpr-set64 cpu ,f-sdst out-vcc)
                                      (rdna-sgpr-set32 cpu ,f-sdst (wrap 32 out-vcc))))
                                `((rdna-set-vcc-mask cpu out-vcc)))))))))))
          ;; VOP3P packed modifiers
          ((string= fmt 'vop3p)
           `((no-core-body "[RDNA-ISA]: described in DEFRDNASEM, VOP3P packed modifiers not yet lowered")))
          ;; Any other format (vopd, etc.)
          (t
           `((no-core-body "[RDNA-ISA]: described in DEFRDNASEM, format has no core body yet"))))))))

(defmacro define-rdna-definsns ()
  (let ((forms nil))
    (loop for e in (rdna-encodings)
          for name = (first e)
          for fmt = (second e)
          for op = (third e)
          for enc96 = (rdna-def-encoding-96 name fmt)
          do (push `(definsn rdna ,name ,enc96
                      (:asm ,(string-downcase (symbol-name name)))
                      (:doc ,(format nil "RDNA ~A opcode ~D (~A)" fmt op (string-downcase (symbol-name name))))
                      (:props :format ,fmt :opcode ,op)
                      ,@(rdna-definsn-body name fmt enc96))
                   forms))
    `(progn ,@(nreverse forms))))

(define-rdna-definsns)
