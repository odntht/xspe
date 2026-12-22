;;;; ppc.lisp - the PowerPC's blocks on every host of the x86 family: what the GameCube's loop needs of them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded before the host's glue (ppcx86.lisp, ppci386.lisp: files.cmake); in a build without the GameCube's
;;;; machine (src/sys/gc) every macro here expands to what the PS3's blocks had, so they keep it.
;;;;
;;;; The GameCube's Gekko (the ppc-bus switch: every access the machine's, behind the BATs) runs its blocks
;;;; through CPU-BLOCK (below): src/sys/gc's loop (loop.lisp, GC-STEPS) asks it to run the block at the pc,
;;;; where the machine says a block may hold the code (CODE-BLOCK-P, bus.lisp), the code read through its bus
;;;; (CODE-READ). It runs when no event comes due before its last instruction (CPU-BLOCK-FITS); the cycles of
;;;; its instructions are passed before each interpreted one (REC-GC-BEFORE) and after it; an interpreted load
;;;; lets the block go on only while the loop would not act (REC-GC-AFTER), and any other interpreted
;;;; instruction leaves it (GC-STEP-LEAVE-P). Its blocks do not link: the loop looks at its events and
;;;; interrupts between them. Before a block is looked up, the blocks that may hold a line of MEM1 a store
;;;; reached since are dropped, at both its effective addresses (REC-CODE-DROPS).

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (use-package :isa.ppc :rec))

;; (rec-gc name): the symbol NAME of the GameCube's machine (src/sys/gc) in a build of it, else nil;
;; (rec-hw name): the symbol NAME of the PS3 LLE hardware (src/sys/ps3/hw) in a build of it, else nil
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-gc (name) (and (find-package :sys.gc) (find-symbol name :sys.gc)))
  (defun rec-hw (name) (and (find-package :sys.ps3.hw) (find-symbol name :sys.ps3.hw)))

  (defun ppu-pure-load-p (insn)
    "does INSN only load: every call with an effect in its body a read of the bus (PPC-BUS-READn, one at least) or
     an exception's raise, every place it writes a register (a GPR, an FPR and its paired single)?"
    (let ((reads 0) (ok t) (isel::*pure-fns* (isel::ppu-readers)))
      (labels ((place-ok-p (p)
                 (and (consp p)
                      (or (eq (car p) :reg)
                          (and (eq (car p) :rf) (string= (symbol-name (second p)) "FPR"))
                          (and (eq (car p) 'aref) (consp (second p)) (symbolp (car (second p)))
                               (string= (symbol-name (car (second p))) "PPU-PS1")))))
               (walk (x)
                 (cond ((atom x))
                       ((eq (car x) 'quote))
                       ((member (car x) '(let let*))
                        (dolist (b (second x)) (when (consp b) (walk (second b))))
                        (mapc #'walk (cddr x)))
                       ((eq (car x) 'setf)
                        (loop for (p v) on (cdr x) by #'cddr
                              do (unless (place-ok-p p) (setq ok nil)) (walk v)))
                       ((eq (car x) 'setq) (loop for (nil v) on (cdr x) by #'cddr do (walk v)))
                       ((eq (car x) 'case) (walk (second x)) (dolist (c (cddr x)) (mapc #'walk (cdr c))))
                       ((eq (car x) 'cond) (dolist (c (cdr x)) (mapc #'walk c)))
                       ((symbolp (car x))
                        (let ((n (symbol-name (car x))))
                          (cond ((and (> (length n) 12) (string= (subseq n 0 12) "PPC-BUS-READ")) (incf reads))
                                ((string= n "RAISE"))
                                ((isel::effectful-p (car x)) (setq ok nil))))
                        (mapc #'walk (cdr x)))
                       (t (mapc #'walk x)))))
        (walk (isel::insn-canon insn))
        (and ok (> reads 0)))))

  (defun ppu-pure-mem-p (insn)
    "does INSN only load or store via PPC-BUS-READn/PPC-BUS-WRITEn (plus optional raise), writing only GPR/FPR/VR?"
    (let ((mem 0) (ok t) (isel::*pure-fns* (isel::ppu-readers)))
      (labels ((place-ok-p (p)
                 (and (consp p)
                      (or (eq (car p) :reg)
                          (and (eq (car p) :rf)
                               (member (symbol-name (second p)) '("FPR" "VR") :test #'string=)))))
               (walk (x)
                 (cond ((atom x))
                       ((eq (car x) 'quote))
                       ((member (car x) '(let let*))
                        (dolist (b (second x)) (when (consp b) (walk (second b))))
                        (mapc #'walk (cddr x)))
                       ((eq (car x) 'setf)
                        (loop for (p v) on (cdr x) by #'cddr
                              do (unless (place-ok-p p) (setq ok nil)) (walk v)))
                       ((eq (car x) 'setq) (loop for (nil v) on (cdr x) by #'cddr do (walk v)))
                       ((eq (car x) 'case) (walk (second x)) (dolist (c (cddr x)) (mapc #'walk (cdr c))))
                       ((eq (car x) 'cond) (dolist (c (cdr x)) (mapc #'walk c)))
                       ((symbolp (car x))
                        (let ((n (symbol-name (car x))))
                          (cond ((or (and (> (length n) 12) (string= (subseq n 0 12) "PPC-BUS-READ"))
                                     (and (> (length n) 13) (string= (subseq n 0 13) "PPC-BUS-WRITE")))
                                 (incf mem))
                                ((string= n "RAISE"))
                                ((isel::effectful-p (car x)) (setq ok nil))))
                        (mapc #'walk (cdr x)))
                       (t (mapc #'walk x)))))
        (walk (isel::insn-canon insn))
        (and ok (> mem 0))))))

;; the GameCube / PS3 LLE hooks in an interpreted instruction of a block: its block's instructions before it
;; passed, and after it whether the block must be left; elsewhere nothing
(defmacro gc-step-before (cpu)
  (cond ((rec-gc "CPU-BLOCK") `(rec-gc-before ,cpu pos))
        ((rec-hw "HW-CPU-BLOCK") `(rec-hw-before ,cpu pos))
        (t nil)))
(defmacro gc-step-leave-p (cpu fn)
  (cond ((rec-gc "CPU-BLOCK")
         (if (ppu-pure-load-p (find fn (isa-insn-list 'ppu) :key #'insn-fn))
             `(rec-gc-after ,cpu)
             t))
        ((rec-hw "HW-CPU-BLOCK")
         (if (let ((insn (find fn (isa-insn-list 'ppu) :key #'insn-fn)))
               ;; sync and icbi go on as a load does
               (or (ppu-pure-mem-p insn)
                   (member (symbol-name (insn-name insn)) '("SYNC" "ICBI") :test #'string=)))
             `(or (/= ,(rec-hw "*HW-MMIO-WRITTEN*") 0)
                  (/= ,(rec-hw "*HW-CODE-DIRTY*") 0))
             t))
        ;; the PS3's HLE and MLE: icbi on a line that blocks hold leaves its block, and they are dropped before
        ;; the next run
        ((eq fn (insn-fn (find-insn 'ppu 'isa.ppc::icbi))) '(/= (isa.ppc::ppu-code-gone cpu) 0))
        (t nil)))

(defmacro rec-code-read (addr)
  "the instruction word at guest address ADDR: guest memory's, or the bus-based machine's code reader"
  (cond ((rec-gc "CODE-READ") `(,(rec-gc "CODE-READ") (wrap 32 ,addr)))
        ((rec-hw "HW-CODE-READ") `(,(rec-hw "HW-CODE-READ") ,addr))
        (t `(mem-read 32 ,addr))))

;; on the GameCube a block ends at a 128 KiB boundary (a BAT's smallest block) or where CODE-BLOCK-P says
;; no block may hold the code; on PS3 LLE a block ends at a 4 KiB page boundary so every instruction in a
;; block shares one physical page
(defmacro rec-gc-stop-p (a)
  (cond ((rec-gc "CODE-BLOCK-P")
         `(let ((e (wrap 32 ,a))) (or (= (logand e #x1FFFF) 0) (not (,(rec-gc "CODE-BLOCK-P") e)))))
        ((rec-hw "HW-CPU-BLOCK")
         `(= (logand ,a #xFFF) 0))
        (t nil)))
(defun rec-stop-p (a) (declare (type u64 a) (ignorable a)) (rec-gc-stop-p a))

;;; ---- the PPU as a guest, on every host ------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ppu-hook-p (insn)
    "does INSN call the HLE's hooks (sc, an HLE thunk)? Those come only first
     in a block: a run loop that dispatches them itself (the loader's) then
     sees each one before it runs a block"
    (let ((hooks (list (find-symbol "LV2-SYSCALL" :isa.ppc) (find-symbol "HLE-TRAP" :isa.ppc))))
      (and (some (lambda (w)
                   (let ((k (car w)))
                     (and (consp k) (eq (car k) :effect) (member (second k) hooks))))
                 (ppu-writes insn))
           t)))

  (defun ppu-writes-msr-p (insn)
    "does INSN write the MSR (mtmsr, mtmsrd, the returns from an interrupt)?"
    (and (some (lambda (w)
                 (let ((k (car w)))
                   (and (consp k) (eq (car k) :place) (consp (second k)) (eq (car (second k)) 'ppu-msr))))
               (ppu-writes insn))
         t))

  (defun ppu-ends-block-p (insn)
    "does INSN (may) change the flow of control: write npc, or call the HLE?
     Ending blocks there only avoids translating dead code: any instruction
     that branches leaves the block at run time. On GameCube and PS3 LLE one
     that writes the MSR (mtmsr, mtmsrd) ends it for a reason of its own: the
     run loop has to see the interrupt it enabled and the fetch translation it
     turned on or off before the next instruction, and MSR is a declared
     register, so a plan may come to run it as native code, which leaves no
     block; its exit has no link either (REC-PPU-GUEST's :no-chain-p)"
    (and (or (ppu-hook-p insn)
             (and (or (rec-gc "CPU-BLOCK") (rec-hw "HW-CPU-BLOCK")) (ppu-writes-msr-p insn))
             (some (lambda (w)
                     (let ((k (car w)))
                       (and (consp k) (eq (car k) :place) (consp (second k)) (eq (car (second k)) 'ppu-npc))))
                   (ppu-writes insn)))
         t)))

(defmacro ppu-step-body (fn)
  "one PPU instruction (its function FN) as ppu-step runs it, the decoding done: true when the block must be left
   (guest.lisp, REC-STEP-BODY-OF; on the GameCube, the hooks above)"
  `(rec-step-body-of ppu ,fn :before (gc-step-before cpu) :leave (gc-step-leave-p cpu ,fn)))

(defun rec-fetch (addr)
  "the instruction word at ADDR: guest memory's, or on the GameCube its bus's (CODE-READ)"
  (declare (type u64 addr))
  (rec-code-read addr))

;; the interpreter for one instruction, called from recompiled code: one step at (ppu-pc cpu); true when the
;; block must be left (an exception, or the instruction went elsewhere than the next one). INSN is the word at
;; pc, decoded already.
(defmacro rec-ppu-step-entry ()
  `(define-rec-step-entry ppu ppu-step :step-pos ,(and (or (rec-gc "CPU-BLOCK") (rec-hw "HW-CPU-BLOCK")) t)))

(rec-ppu-step-entry)

(defmacro define-hw-mem-emitter ()
  "inline native TLB-checked XDR RAM load/store emitter for PS3 LLE (cellhv), following the
   define-rec-ram-read / define-rec-ram-write pattern in mips.lisp"
  (when (rec-hw "HW-CPU-BLOCK")
    (let* ((specs '((lbz    0  8 0 0 0 :d)  (lbzu   0  8 0 0 1 :d)  (lbzx   0  8 0 0 0 :x)  (lbzux  0  8 0 0 1 :x)
                    (lhz    0 16 0 1 0 :d)  (lhzu   0 16 0 1 1 :d)  (lhzx   0 16 0 1 0 :x)  (lhzux  0 16 0 1 1 :x)
                    (lha    0 16 1 1 0 :d)  (lhau   0 16 1 1 1 :d)  (lhax   0 16 1 1 0 :x)  (lhaux  0 16 1 1 1 :x)
                    (lwz    0 32 0 1 0 :d)  (lwzu   0 32 0 1 1 :d)  (lwzx   0 32 0 1 0 :x)  (lwzux  0 32 0 1 1 :x)
                    (lwa    0 32 1 1 0 :ds) (lwax   0 32 1 1 0 :x)  (lwaux  0 32 1 1 1 :x)
                    (ld     0 64 0 1 0 :ds) (ldu    0 64 0 1 1 :ds) (ldx    0 64 0 1 0 :x)  (ldux   0 64 0 1 1 :x)
                    (lhbrx  0 16 0 0 0 :x)  (lwbrx  0 32 0 0 0 :x)  (ldbrx  0 64 0 0 0 :x)
                    (stb    1  8 0 0 0 :d)  (stbu   1  8 0 0 1 :d)  (stbx   1  8 0 0 0 :x)  (stbux  1  8 0 0 1 :x)
                    (sth    1 16 0 1 0 :d)  (sthu   1 16 0 1 1 :d)  (sthx   1 16 0 1 0 :x)  (sthux  1 16 0 1 1 :x)
                    (stw    1 32 0 1 0 :d)  (stwu   1 32 0 1 1 :d)  (stwx   1 32 0 1 0 :x)  (stwux  1 32 0 1 1 :x)
                    (std    1 64 0 1 0 :ds) (stdu   1 64 0 1 1 :ds) (stdx   1 64 0 1 0 :x)  (stdux  1 64 0 1 1 :x)
                    (sthbrx 1 16 0 0 0 :x)  (stwbrx 1 32 0 0 0 :x)  (stdbrx 1 64 0 0 0 :x)))
           (lines (rec-hw "*HW-CODE-LINES*"))
           (cases
             (loop for (name st w sgn swp upd form) in specs
                   for insn = (find-insn 'ppu (find-symbol (symbol-name name) :isa.ppc))
                   when insn
                   collect `(,(insn-index insn)
                             (setq ok 1 is-store ,st width ,w sign ,sgn swap ,swp upd ,upd
                                   ra-zero ,(if (= upd 0) 1 0)
                                   has-rb ,(if (eq form :x) 1 0)
                                   disp ,(ecase form
                                           (:d  '(wrap 32 (sext 16 (ldb (byte 16 0) insn))))
                                           (:ds '(wrap 32 (sext 16 (logand insn #xFFFC))))
                                           (:x  0)))))))
      `(progn
         (defhost host-rec-lines-at ((lines (simple-array u8 (#x100000)))) u64
           (declare (ignore lines))
           0)
         (defun rec-hw-mem (at i insn step-addr emit)
           (declare (type u64 at step-addr) (type u32 i insn))
           (if (not (rec-emit-tlb-mem-p))
               nil
               (let ((ok 0) (is-store 0) (width 0) (sign 0) (swap 0) (upd 0) (ra-zero 0) (has-rb 0) (disp 0))
                 (declare (type u8 ok is-store sign swap upd ra-zero has-rb) (type u32 width disp))
                 (case (ppu-decode insn)
                   ,@cases
                   (t nil))
                 (if (= ok 0)
                     nil
                     (let ((rt (ldb (byte 5 21) insn))
                           (ra (ldb (byte 5 16) insn))
                           (rb (ldb (byte 5 11) insn)))
                       (declare (type u8 rt ra rb))
                       (if emit
                           (rec-emit-tlb-mem at i insn step-addr is-store width sign swap upd ra-zero ra rb
                                             has-rb disp rt
                                             (slot-offset isa.ppc::ppu isa.ppc::msr)
                                             (slot-offset isa.ppc::ppu isa.ppc::tlb-ea)
                                             (slot-offset isa.ppc::ppu isa.ppc::tlb-pa)
                                             #x10000000
                                             (host-rec-lines-at ,lines))
                           (progn
                             (unless (and (= ra-zero 1) (= ra 0)) (rec-count ra))
                             (when (= has-rb 1) (rec-count rb))
                             (rec-count rt)
                             (rec-need-temps 5)
                             t)))))))))))

(define-hw-mem-emitter)

(defmacro define-gc-mem-emitter ()
  "inline native MEM1 load/store emitter for GameCube/Wii (Gekko/Broadway), using the host-agnostic
   range-guard, code-line-check, and big-endian window-access primitives (x86-64 and A64); falls back
   to STEP-ADDR on addresses outside MEM1 (80/C0), page/line crossings, GX GPU-owned pages, or marked
   code-line stores"
  (when (and (rec-gc "CPU-BLOCK") (fboundp 'rec-emit-window-access) (not (rec-i386-p)))
    (let* ((specs '((lbz  0  8 0) (lbzu 0  8 1)
                    (lhz  0 16 0) (lhzu 0 16 1)
                    (lwz  0 32 0) (lwzu 0 32 1)
                    (stb  1  8 0) (stbu 1  8 1)
                    (sth  1 16 0) (sthu 1 16 1)
                    (stw  1 32 0) (stwu 1 32 1)))
           (lines (rec-gc "*CODE-LINES*"))
           (gx    (rec-gc "*GX*"))
           (mem1  (rec-gc "+MEM1-SIZE+"))
           (cases
             (loop for (name st w upd) in specs
                   for insn = (find-insn 'ppu (find-symbol (symbol-name name) :isa.ppc))
                   when insn
                   collect `(,(insn-index insn)
                             (setq ok 1 is-store ,st width ,w upd ,upd
                                   ra-zero ,(if (= upd 0) 1 0)
                                   disp (wrap 32 (sext 16 (ldb (byte 16 0) insn))))))))
      (let ((nlines (symbol-value (rec-gc "+CODE-LINES+")))
            (npages (symbol-value (find-symbol "+HOST-PAGES+" :isa.gx)))
            (gx-pages (find-symbol "FL-HOST-PAGES" :isa.gx)))
        `(progn
           (defhost host-rec-lines-at ((lines (simple-array u8 (,nlines)))) u64
             (declare (ignore lines))
             0)
           (defhost host-lcode-bytes-at ((b (simple-array u8 (,npages)))) u64
             (declare (ignore b))
             0)
           (defun rec-gc-mem (at i insn step-addr emit)
             (declare (type u64 at step-addr) (type u32 i insn))
             (let ((ok 0) (is-store 0) (width 0) (upd 0) (ra-zero 0) (disp 0))
               (declare (type u8 ok is-store upd ra-zero) (type u32 width disp))
               (case (ppu-decode insn)
                 ,@cases
                 (t nil))
               (if (= ok 0)
                   nil
                   (let ((rt (ldb (byte 5 21) insn))
                         (ra (ldb (byte 5 16) insn)))
                     (declare (type u8 rt ra))
                     (if emit
                         (let* ((dirty0 *rec-dirty*)
                                (ea (rec-temp)) (pa (rec-temp)) (t1 (rec-temp)) (t2 (rec-temp))
                                (bytes (ash width -3))
                                (o-range 0) (o-cross 0) (o-gx 0) (o-code 0))
                           (declare (type u64 dirty0) (type u8 ea pa t1 t2)
                                    (type u32 bytes o-range o-cross o-gx o-code))
                           ;; 1. Compute 32-bit EA in ea (zero-extended to 64 bits)
                           (if (and (= ra-zero 1) (= ra 0))
                               (rec-mov-imm ea disp)
                               (progn
                                 (let ((ara (aref *rec-alias* ra)))
                                   (declare (type u8 ara))
                                   (if (/= ara +no-reg+)
                                       (rec-mov-u32 ea ara)
                                       (progn (rec-load-gpr ea ra) (rec-mov-u32 ea ea))))
                                 (unless (= disp 0)
                                   (rec-emit-stack-add ea disp)
                                   (rec-mov-u32 ea ea))))
                           ;; 2. Guard EA in 80000000h/C0000000h MEM1 and translate PA = EA & 3FFFFFFFh
                           (setq o-range (rec-emit-range-guard pa ea #xBFFFFFFF #x80000000 (- ,mem1 bytes) 1))
                           ;; 3. Guard against 256-byte code-line crossing (stores) or 4 KiB page crossing (loads)
                           (when (> width 8)
                             (if (= is-store 1)
                                 (progn
                                   (rec-emit-mask-u32 t1 pa #xFF)
                                   (setq o-cross (rec-emit-cmp-u32-branch t1 (- #x100 bytes) 2)))
                                 (progn
                                   (rec-emit-mask-u32 t1 pa #xFFF)
                                   (setq o-cross (rec-emit-cmp-u32-branch t1 (- #x1000 bytes) 2)))))
                           ;; 4. Guard against GX GPU-owned 4 KiB pages (isa.gx:gx-touch)
                           (setq o-gx (rec-emit-code-line-check
                                        pa 0 12 (host-lcode-bytes-at (,gx-pages ,gx)) t1 t2))
                           ;; 5. Stores: guard against marked 256-byte code lines (*code-lines*)
                           (when (= is-store 1)
                             (setq o-code (rec-emit-code-line-check
                                            pa 0 8 (host-rec-lines-at ,lines) t1 t2)))
                           ;; 6. Big-endian direct MEM1 access via [membase + pa] and GPR writeback
                           (if (= is-store 0)
                               (progn
                                 (rec-emit-window-access 0 width t1 pa 0 1)
                                 (rec-gpr-out rt t1)
                                 (when (= upd 1) (rec-gpr-out ra ea)))
                               (progn
                                 (let ((ars (aref *rec-alias* rt)))
                                   (declare (type u8 ars))
                                   (if (/= ars +no-reg+)
                                       (rec-mov-u32 t1 ars)
                                       (rec-load-gpr t1 rt)))
                                 (rec-emit-window-access 1 width t1 pa 0 1)
                                 (when (= upd 1) (rec-gpr-out ra ea))))
                           ;; 7. Skip slow path, then emit interpreter fallback for any guard miss
                           (let ((dirty-fast *rec-dirty*)
                                 (done (rec-emit-skip)))
                             (declare (type u64 dirty-fast) (type u32 done))
                             (rec-patch-rel32 o-range)
                             (unless (= o-cross 0) (rec-patch-rel32 o-cross))
                             (rec-patch-rel32 o-gx)
                             (unless (= o-code 0) (rec-patch-rel32 o-code))
                             (rec-begin-insn)
                             (setq *rec-dirty* dirty0)
                             (rec-emit-fallback at i insn step-addr)
                             (setq *rec-dirty* dirty-fast)
                             (rec-patch-rel32 done))
                           t)
                         (progn
                           (unless (and (= ra-zero 1) (= ra 0)) (rec-count ra))
                           (rec-count rt)
                           (rec-need-temps 4)
                           t)))))))))))

(define-gc-mem-emitter)

(defmacro rec-ppu-guest (plans &key (chain t))
  "the PPU as a guest of the recompiler (guest.lisp), its plans PLANS: the PS3 HLE/MLE blocks linked (CHAIN nil:
   a host whose links are not written yet, A64's), the GameCube's linked within its event budget with inline MEM1
   accesses, and PS3 LLE keyed on (pc, pa) with a per-address-space context tag and exact step position (:step-pos t)"
  (let ((gc (rec-gc "CPU-BLOCK"))
        (hw (rec-hw "HW-CPU-BLOCK"))
        (gc-mem (and (rec-gc "CPU-BLOCK") (fboundp 'rec-emit-window-access) (not (rec-i386-p)))))
    `(progn
       ,@(when hw '((defun rec-link-pc-only-p () nil) (defun rec-link-ctx-p () t)))
       (define-rec-guest :ppu :isa ppu :prefix rec :decode ppu-decode :fetch rec-fetch
         :plans ,plans :ends-block-p ppu-ends-block-p :hook-p ppu-hook-p
         :step ppu-step-body :step-default rec-step
         :chain ,(cond (gc (and chain (not (rec-i386-p))))
                       (hw (and chain (not (rec-i386-p))))
                       (t chain))
         :no-chain-p ,(and (or gc hw) 'ppu-writes-msr-p)
         :probe ,(and chain (not hw) (not (rec-i386-p)))
         :stop-p ,(and (or gc hw) 'rec-stop-p)
         :keyed ,(and hw t)
         :step-pos ,(and (or gc hw) t)
         :link-ctx ,(and hw 'isa.ppc::link-ctx)
         :emit-mem ,(cond (hw 'rec-hw-mem) (gc-mem 'rec-gc-mem) (t nil))
         :prelink-attach ,(and gc t)
         ;; --explore's assembler (src/rec/explore.lisp): the PPU's own (src/isa/ppc/asm.lisp)
         :asm (isa.ppc::ppu-explore-asm-entries)))))

;; when the HLE is part of the build, its scheduler's step (sched-step, in
;; src/sys/ps3/lv2/sched.lisp: the ordinary instructions at pc) runs a block,
;; dropping stale blocks first when guest code went (os-code-gone: a PRX
;; unloaded or dynamic relocations patched live code)
(defmacro define-ppc-sched-step ()
  (let ((name (and (find-package :sys.ps3.lv2) (find-symbol "SCHED-STEP" :sys.ps3.lv2)))
        (insn (and (find-package :sys.ps3.lv2) (find-symbol "*SCHED-INSN*" :sys.ps3.lv2)))
        (hostp (and (find-package :sched) (find-symbol "SCHED-HOST-MODE-P" :sched)))
        (gone (and (find-package :sys.ps3.lv2) (find-symbol "OS-CODE-GONE" :sys.ps3.lv2))))
    (when name
      `(progn
         ;; a thread's slice first drops the blocks of code that went: it holds no machine
         ;; lock here, as a lookup that calls rec-room holds none
         (defun ,name (cpu max)
           (declare (type ppu cpu) (type u64 max))
           (when (/= *rec-stale* 0) (rec-drop-stale))
           (if (= *rec-enabled* 0)
               (progn (ppu-step cpu) 1)
               (let ((n (if ,(if hostp `(,hostp) nil)
                            (rec-run-until-hook cpu #xFFFFFFFFFFFFFFFF (min max #xFFFFFFFF))
                            (rec-run-one cpu #xFFFFFFFFFFFFFFFF (min max #xFFFFFFFF)))))
                 ;; a fault's report names the instruction that faulted (pc stays on it), not the
                 ;; first of the block or chain the slice took the word of
                 ,@(when insn `((unless (= (ppu-exc cpu) 0) (setq ,insn (rec-fetch (ppu-pc cpu))))))
                 n)))
         ;; LV2's OS-CODE-GONE (called from syscalls under the machine lock): the drop waits
         ;; for the next slice
         ,@(when gone
             `((defun ,gone (a size)
                 (declare (type (unsigned-byte 64) a size) (ignorable a size))
                 (rec-code-gone)
                 nil)))))))

;; the GameCube's runner (above), expanded at the end of the host's glue, where its blocks' table and run are
(defmacro define-gc-block ()
  (when (rec-gc "CPU-BLOCK")
    (flet ((g (n) (rec-gc n)))
      (let ((chain-ok (not (rec-i386-p)))
            (inline-mem (and (fboundp 'rec-emit-window-access) (not (rec-i386-p))))
            (high-bats (isa.ppc::ppu-model-has :high-bats)))
        `(progn
           (declaim (type u64 *rec-gc-last-now* *rec-lines-dropped* *rec-code-resets* *rec-gc-bat-skips*)
                    (type u32 *rec-gc-budget* *rec-gc-charged*)
                    (type u8 *rec-gc-bats-init* *rec-gc-fast-mem1*)
                    (type (simple-array u32 (18)) *rec-gc-ibat* *rec-gc-dbat*))
           (defparameter *rec-gc-budget* 0 "instruction budget of the current chained or single-block run")
           (defparameter *rec-gc-charged* 0 "how many of its first instructions have their cycles passed")
           (defparameter *rec-gc-last-now* #xFFFFFFFFFFFFFFFF "*NOW* at the end of the last cpu-block run")
           (defparameter *rec-gc-bats-init* 0 "1 once *rec-gc-ibat* and *rec-gc-dbat* hold a snapshot")
           (defparameter *rec-gc-fast-mem1* 0 "1 when DBATs + MSR[DR] map 80000000h/C0000000h MEM1 1:1 to 0")
           (defparameter *rec-gc-bat-skips* 0 "entries stepped because DBATs/MSR[DR] did not map MEM1 1:1")
           (defparameter *rec-gc-ibat* (make-array 18 :element-type 'u32 :initial-element 0))
           (defparameter *rec-gc-dbat* (make-array 18 :element-type 'u32 :initial-element 0))
           (defparameter *rec-lines-dropped* 0 "lines of code a store reached, their blocks dropped")
           (defparameter *rec-code-resets* 0 "times a store to code dropped every block")

           (defun rec-gc-sync-bats (cpu)
             "detect IBAT/DBAT/MSR translation changes: reset blocks and links on IBAT change; refresh
              *rec-gc-fast-mem1* on DBAT change"
             (declare (type ppu cpu))
             (let* ((msr (ppu-msr cpu))
                    (spr (ppu-spr cpu))
                    (im (logand msr #x4020))
                    (dm (logand msr #x4010))
                    (h4 ,(if high-bats '(logand (aref spr 1011) #x02000000) 0))
                    (ichg 0) (dchg 0))
               (declare (type u32 msr im dm h4) (type u8 ichg dchg))
               (when (or (= *rec-gc-bats-init* 0)
                         (/= (aref *rec-gc-ibat* 0) im)
                         (/= (aref *rec-gc-ibat* 1) h4))
                 (setq ichg 1))
               (when (or (= *rec-gc-bats-init* 0)
                         (/= (aref *rec-gc-dbat* 0) dm)
                         (/= (aref *rec-gc-dbat* 1) h4))
                 (setq dchg 1))
               (dotimes (i 8)
                 (when (/= (aref *rec-gc-ibat* (+ i 2)) (aref spr (+ 528 i))) (setq ichg 1))
                 (when (/= (aref *rec-gc-dbat* (+ i 2)) (aref spr (+ 536 i))) (setq dchg 1)))
               ,@(when high-bats
                   '((dotimes (i 8)
                       (when (/= (aref *rec-gc-ibat* (+ i 10)) (aref spr (+ 560 i))) (setq ichg 1))
                       (when (/= (aref *rec-gc-dbat* (+ i 10)) (aref spr (+ 568 i))) (setq dchg 1)))))
               (when (= ichg 1)
                 (when (= *rec-gc-bats-init* 1)
                   (rec-reset)
                   (rec-link-forget))
                 (setf (aref *rec-gc-ibat* 0) im (aref *rec-gc-ibat* 1) h4)
                 (dotimes (i 8) (setf (aref *rec-gc-ibat* (+ i 2)) (aref spr (+ 528 i))))
                 ,@(when high-bats
                     '((dotimes (i 8) (setf (aref *rec-gc-ibat* (+ i 10)) (aref spr (+ 560 i)))))))
               (when (= dchg 1)
                 (setf (aref *rec-gc-dbat* 0) dm (aref *rec-gc-dbat* 1) h4)
                 (dotimes (i 8) (setf (aref *rec-gc-dbat* (+ i 2)) (aref spr (+ 536 i))))
                 ,@(when high-bats
                     '((dotimes (i 8) (setf (aref *rec-gc-dbat* (+ i 10)) (aref spr (+ 568 i))))))
                 (let ((ok (if (= (ldb (byte 1 4) msr) 1) 1 0)))
                   (declare (type u8 ok))
                   (when (= ok 1)
                     (loop for off of-type u32 from 0 below ,(g "+MEM1-SIZE+") by #x20000
                           do (unless (and (= (ppc-translate cpu (logior #x80000000 off) 0) off)
                                           (= (ppc-translate cpu (logior #xC0000000 off) 0) off))
                                (setq ok 0)
                                (return))))
                   (setq *rec-gc-fast-mem1* ok)))
               (setq *rec-gc-bats-init* 1))
             nil)

           (defun rec-gc-before (cpu pos)
             "the block's interpreted instruction at chain position POS about to run: pass instructions before it"
             (declare (type ppu cpu) (type u32 pos) (ignore cpu))
             (,(g "CPU-BLOCK-CLOCK") (- pos *rec-gc-charged*))
             (setq *rec-gc-charged* pos)
             nil)

           (defun rec-gc-after (cpu)
             "after the block's interpreted load (REC-GC-BEFORE's), which went on to the next: true when the block
              or chain must be left there, the loop to act before one of the instructions after it (CPU-LOOP-ACTS-P),
              or a store the read made (a device's DMA) reached code a block holds, this one's maybe"
             (declare (type ppu cpu))
             (let ((left (if (>= (+ *rec-gc-charged* 1) *rec-gc-budget*)
                             0
                             (- *rec-gc-budget* *rec-gc-charged* 1))))
               (declare (type u32 left))
               (cond ((= left 0) nil)
                     ((/= ,(g "*CODE-STORED*") 0) t)
                     (t (,(g "CPU-LOOP-ACTS-P") cpu left)))))

           (defun rec-code-drops ()
             "the blocks that may hold a line of MEM1 a store reached since the last block: those that start up to
              a block's length before it, through its end, at 80000000h and C0000000h above it; every block when
              more lines were reached than the machine kept; unlink dropped blocks from link cells"
             (setq ,(g "*CODE-STORED*") 0)
             (loop
               (let ((pa (,(g "CODE-DIRTY-NEXT"))))
                 (declare (type u32 pa))
                 (cond ((= pa ,(g "+CODE-NONE+")) (return))
                       ((= pa ,(g "+CODE-ALL+"))
                        (rec-reset)
                        (setq *rec-code-resets* (+ *rec-code-resets* 1)))
                       (t
                        (setq *rec-lines-dropped* (+ *rec-lines-dropped* 1))
                        (loop for a of-type u32 from (if (< pa (* 4 +rec-max-insns+)) 0 (- pa (* 4 +rec-max-insns+)))
                                below (+ pa 256) by 4
                              do (rec-drop (logior a #x80000000))
                                 (rec-drop (logior a #xC0000000)))))))
             (rec-unlink-dropped)
             (rec-link-forget)
             nil)

           (defun ,(g "CPU-BLOCK") (cpu)
             (declare (type ppu cpu))
             (let ((pc (wrap 32 (ppu-pc cpu))))
               (declare (type u32 pc))
               (if (or (= *rec-enabled* 0) (/= (logand pc 3) 0) (not (,(g "CODE-BLOCK-P") pc)))
                   (progn (rec-link-forget) 0)
                   (progn
                     (rec-gc-sync-bats cpu)
                     (if ,(if inline-mem '(= *rec-gc-fast-mem1* 0) nil)
                         (progn (setq *rec-gc-bat-skips* (+ *rec-gc-bat-skips* 1)) (rec-link-forget) 0)
                         (progn
                           (unless (= ,(g "*CODE-STORED*") 0) (rec-code-drops))
                           (let* ((budget (,(g "CPU-BLOCK-BUDGET")))
                                  (slot (rec-lookup pc))
                                  (n (aref *rec-len* slot)))
                             (declare (type u32 budget slot n))
                             (if (and (> n 0) (<= n budget))
                                 ,(if chain-ok
                                      `(progn
                                         (if (= ,(g "*NOW*") *rec-gc-last-now*)
                                             (rec-link-after pc slot n)
                                             (rec-link-forget))
                                         (setq *rec-gc-budget* budget *rec-gc-charged* 0)
                                         (let ((ran (host-code-run-chain (aref *rec-entry* slot) cpu budget)))
                                           (declare (type u32 ran))
                                           (,(g "CPU-BLOCK-CLOCK") (- ran *rec-gc-charged*))
                                           (setq *rec-gc-last-now* ,(g "*NOW*"))
                                           (rec-count-chain n ran (wrap 32 (ppu-pc cpu)))
                                           (when (or (/= (ppu-exc cpu) 0)
                                                     (/= ,(g "*CODE-STORED*") 0)
                                                     (/= ,(g "*GC-STOP*") 0))
                                             (rec-link-forget))
                                           (,(g "CPU-EXCEPTION") cpu)
                                           ran))
                                      `(progn
                                         (setq *rec-gc-budget* n *rec-gc-charged* 0 *rec-entered* (+ *rec-entered* 1))
                                         (let ((ran (host-code-run (aref *rec-entry* slot) cpu)))
                                           (declare (type u32 ran))
                                           (,(g "CPU-BLOCK-CLOCK") (- ran *rec-gc-charged*))
                                           (rec-count-run slot ran)
                                           (,(g "CPU-EXCEPTION") cpu)
                                           ran)))
                                 (progn (rec-link-forget) 0)))))))))

           (defun ,(g "CPU-BLOCK-SAY") ()
             (when (>= ,(find-symbol "*FMT-VERBOSE*" :lib) 1)
               (host-write-string "run: code lines stored to with blocks ") (host-write-udec *rec-lines-dropped*)
               (host-write-string ", every block dropped for a store ") (host-write-udec *rec-code-resets*)
               (host-write-string " times")
               ,@(when chain-ok
                   '((host-write-string "; chained runs ") (host-write-udec (rec-linked))
                     (host-write-string ", table probes ") (host-write-udec (rec-probed))
                     (host-write-string ", cells unlinked ") (host-write-udec *rec-unlinked*)))
               (when (> *rec-gc-bat-skips* 0)
                 (host-write-string ", stepped for DBATs ") (host-write-udec *rec-gc-bat-skips*))
               (host-newline))
             nil))))))

;; PS3 PPU runtime devirtualisation (devirt.lisp, guest.lisp): declared when the PS3 loader's
;; RTTI reader (src/sys/ps3/loader/rtti.lisp) is in the build and the host emitter prices a
;; guarded exit below a plain indirect one (x86-64; not GameCube, not IA-32/A64, not standalone
;; PPU tests without the loader, and never overriding a test fold declared before ppc.lisp).
(defmacro define-ppc-devirt ()
  (let* ((pkg (find-package :sys.ps3.loader))
         (rtti (and pkg (find-symbol "PS3-RTTI" pkg)))
         (nvt (and pkg (find-symbol "PS3-RTTI-NVT" pkg)))
         (pc-bytes (getf (guest-context :ppu) :pc-bytes)))
    (when (and rtti nvt
               (not (rec-gc "CPU-BLOCK"))
               (not (assoc :ppu *rec-guest-devirt*))
               (macro-function 'define-rec-devirt)
               (rec-devirt-plan (list 'ps3-dv rtti pc-bytes) nil nil))
      `(progn
         (define-rec-devirt ps3-dv :isa isa.ppc::ppu :decode isa.ppc:ppu-decode :rtti ,rtti :abi ppc64-elf)
         (define-rec-guest-devirt :ppu ps3-dv ,rtti)))))

(define-ppc-devirt)

(rec-ppu-guest (rec-host-tilings 'isa.ppc::ppu))

(defhost host-code-run ((entry u32) (cpu ppu)) u32
  (rec-reference-run entry cpu))

(defhost host-code-run-chain ((entry u32) (cpu ppu) (left u32)) u32
  (rec-reference-chain entry cpu left))

(defmacro rec-ppu-run-loops ()
  `(define-rec-run-loops :ppu :step ppu-step :step-pos ,(and (or (rec-gc "CPU-BLOCK") (rec-hw "HW-CPU-BLOCK")) t)))

(rec-ppu-run-loops)

(define-ppc-sched-step)

;; PS3 LLE's block runner (sys.ps3.hw): blocks end at 4 KiB page boundaries and are keyed in block.lisp's
;; table on (pc, pa) so multiple user processes sharing virtual addresses stay cached simultaneously.
;; Any phys-write to a marked 256-byte XDR line bumps that page's generation, clears its line marks, and
;; queues the page for O(blocks-on-page) drop + O(in-degree) link unlinking via rec-unlink-dropped.
;; Chained exits compare (pc ^ cpu->link-ctx) against 2-way link cells within the exact DEC/HDEC budget,
;; while :step-pos passes chain->total + i to interpreted steps so mftb remains cycle-exact.
(defmacro define-hw-block ()
  (when (rec-hw "HW-CPU-BLOCK")
    (flet ((h (n) (rec-hw n)))
      (let ((n (ash 1 (rec-slot-bits)))
            (chain-ok (not (rec-i386-p))))
        `(progn
           (defhost host-code-run-wide ((entry u32) (cpu ppu)) u32
             (rec-reference-run entry cpu))
           (defhost host-code-run-chain-wide ((entry u32) (cpu ppu) (left u32)) u32
             (rec-reference-chain entry cpu left))

           (declaim (type (simple-array u64 (,n)) *rec-hw-pc* *rec-hw-pa* *rec-hw-key*)
                    (type (simple-array u32 (,n)) *rec-hw-pg-next*)
                    (type (simple-array u32 (65536)) *rec-hw-pg-head*)
                    (type (simple-array u32 (512)) *rec-hw-stale-cells*)
                    (type (simple-array u32 (2)) *rec-hw-pend-cell* *rec-hw-pend-gen*)
                    (type (simple-array u64 (4)) *rec-hw-u-gen* *rec-hw-u-ctx*)
                    (type (simple-array u64 (2)) *rec-hw-pend-key* *rec-hw-k-gen* *rec-hw-k-ctx* *rec-hw-r-gen* *rec-hw-r-ctx*)
                    (type u32 *rec-hw-ctx-next* *rec-hw-stale-n*)
                    (type u64 *rec-hw-kern-gen* *rec-hw-kern-e* *rec-hw-kern-v* *rec-hw-kern-ctx* *rec-hw-base-i*
                          *rec-hw-pa-miss*))
           (define-tls *rec-hw-base-i*)
           (defparameter *rec-hw-pc* (make-array ,n :element-type 'u64 :initial-element 0))
           (defparameter *rec-hw-pa* (make-array ,n :element-type 'u64 :initial-element #xFFFFFFFFFFFFFFFF))
           (defparameter *rec-hw-key* (make-array ,n :element-type 'u64 :initial-element 0))
           (defparameter *rec-hw-pg-next* (make-array ,n :element-type 'u32 :initial-element 0))
           (defparameter *rec-hw-pg-head* (make-array 65536 :element-type 'u32 :initial-element 0))
           (defparameter *rec-hw-stale-cells* (make-array 512 :element-type 'u32 :initial-element 0))
           (defparameter *rec-hw-stale-n* 0)
           (defparameter *rec-hw-pend-cell* (make-array 2 :element-type 'u32 :initial-element +code-full+))
           (defparameter *rec-hw-pend-gen* (make-array 2 :element-type 'u32 :initial-element 0))
           (defparameter *rec-hw-pend-key* (make-array 2 :element-type 'u64 :initial-element 0))
           ;; by thread, and 2 on for supervisor state
           (defparameter *rec-hw-u-gen* (make-array 4 :element-type 'u64 :initial-element #xFFFFFFFFFFFFFFFF))
           (defparameter *rec-hw-u-ctx* (make-array 4 :element-type 'u64 :initial-element 0))
           (defparameter *rec-hw-k-gen* (make-array 2 :element-type 'u64 :initial-element #xFFFFFFFFFFFFFFFF))
           (defparameter *rec-hw-k-ctx* (make-array 2 :element-type 'u64 :initial-element 0))
           (defparameter *rec-hw-r-gen* (make-array 2 :element-type 'u64 :initial-element #xFFFFFFFFFFFFFFFF))
           (defparameter *rec-hw-r-ctx* (make-array 2 :element-type 'u64 :initial-element 0))
           (defparameter *rec-hw-ctx-next* 2)
           (defparameter *rec-hw-kern-gen* #xFFFFFFFFFFFFFFFF)
           (defparameter *rec-hw-kern-e* 0)
           (defparameter *rec-hw-kern-v* 0)
           (defparameter *rec-hw-kern-ctx* (ash 1 40))
           (defparameter *rec-hw-base-i* 0)
           (defparameter *rec-hw-pa-miss* 0)

           (defun rec-stop-world () (,(h "HW-SMP-STOP-WORLD")) nil)
           (defun rec-resume-world () (,(h "HW-SMP-RESUME-WORLD")) nil)

           (defun rec-reset-others ()
             "clear per-page block lists and pending link cells whenever rec-reset runs (under stop-world + rec-lock)"
             (dotimes (i 65536) (setf (aref *rec-hw-pg-head* i) 0))
             (setf (aref *rec-hw-pend-cell* 0) +code-full+
                   (aref *rec-hw-pend-cell* 1) +code-full+)
             (setq *rec-hw-stale-n* 0)
             nil)

           (defun rec-hw-key (pc pa)
             "combined 64-bit block table key from virtual PC and 4 KiB physical page of PA"
             (declare (type u64 pc pa))
             (let ((h (logxor pc (wrap 64 (ash (* (ash pa -12) #xBF58476D1CE4E5B9) 2)))))
               (declare (type u64 h))
               (if (or (= h 0) (= h #xFFFFFFFFFFFFFFFF)) 4 h)))

           (defun rec-hw-alloc-ctx ()
             "allocate a fresh 20-bit link-context epoch in bits 59..40; resets code cache on wrap"
             (loop
               (rec-lock)
               (if (>= *rec-hw-ctx-next* #xFFFFE)
                   (let ((gen *rec-gen*))
                     (declare (type u32 gen))
                     (host-rec-unlock)
                     (rec-stop-world)
                     (rec-lock)
                     (when (= *rec-gen* gen)
                       (rec-reset)
                       (setq *rec-hw-ctx-next* 1
                             *rec-hw-kern-gen* #xFFFFFFFFFFFFFFFF)
                       (dotimes (j 4) (setf (aref *rec-hw-u-gen* j) #xFFFFFFFFFFFFFFFF))
                       (setf (aref *rec-hw-k-gen* 0) #xFFFFFFFFFFFFFFFF
                             (aref *rec-hw-k-gen* 1) #xFFFFFFFFFFFFFFFF
                             (aref *rec-hw-r-gen* 0) #xFFFFFFFFFFFFFFFF
                             (aref *rec-hw-r-gen* 1) #xFFFFFFFFFFFFFFFF))
                     (host-rec-unlock)
                     (rec-resume-world))
                   (let ((e *rec-hw-ctx-next*))
                     (declare (type u32 e))
                     (setq *rec-hw-ctx-next* (+ e 1))
                     (host-rec-unlock)
                     (return (ash (wrap 64 e) 40))))))

           (defun rec-hw-link-ctx (k cpu pc)
             "link-context tag (bits 59..40) for thread K's current address space and mode at PC. What a link takes for
              granted is where the address it goes on at is translated to, so a tag must die with any change of that"
             (declare (type u32 k) (type ppu cpu) (type u64 pc))
             (let* ((msr (ppu-msr cpu))
                    (ir (ldb (byte 1 5) msr))
                    (pr (ldb (byte 1 14) msr))
                    (hv (ldb (byte 1 60) msr))
                    (sf (ldb (byte 1 63) msr))
                    (e0 (aref (ppu-slb-e cpu) 0)))
               (declare (type u64 msr e0) (type u32 ir pr hv sf))
               (cond
                 ((and (= ir 1) (= pr 0) (= sf 1) (logbitp 27 e0) (= (logand (logxor pc e0) #xFFFFFFFFF0000000) 0))
                  ;; Kernel virtual mode in SLB entry 0's segment, the one slbia keeps: shared by both threads while
                  ;; they have the same entry and nothing the segment's pages hang on changed for either (kern-gen, of
                  ;; which each event moves its own thread's count, so the sum never comes back)
                  (let ((kg (ppu-kern-gen cpu)) (v0 (aref (ppu-slb-v cpu) 0)))
                    (declare (type u64 kg v0))
                    (unless (= (aref *rec-hw-k-gen* k) kg)
                      (let ((sum (wrap 64 (+ (ppu-kern-gen (aref ,(h "*THREADS*") 0))
                                             (ppu-kern-gen (aref ,(h "*THREADS*") 1)))))
                            (ctx 0))
                        (declare (type u64 sum ctx))
                        (rec-lock)
                        (when (and (= sum *rec-hw-kern-gen*) (= e0 *rec-hw-kern-e*) (= v0 *rec-hw-kern-v*))
                          (setq ctx *rec-hw-kern-ctx*))
                        (host-rec-unlock)
                        (when (= ctx 0)
                          (setq ctx (rec-hw-alloc-ctx))
                          (rec-lock)
                          (setq *rec-hw-kern-gen* sum *rec-hw-kern-e* e0 *rec-hw-kern-v* v0 *rec-hw-kern-ctx* ctx)
                          (host-rec-unlock))
                        (setf (aref *rec-hw-k-gen* k) kg
                              (aref *rec-hw-k-ctx* k) ctx)))
                    (aref *rec-hw-k-ctx* k)))
                 ((= ir 1)
                  ;; User virtual mode, 32-bit supervisor state and the kernel's other segments: unique per thread &
                  ;; SLB/HTAB generation
                  (let ((ug (logior (logand (ppu-mmu-gen cpu) #x3FFFFFFFFFFFFFFF) (ash sf 63) (ash pr 62)))
                        (j (if (= pr 1) k (+ k 2))))
                    (declare (type u64 ug) (type u32 j))
                    (unless (= (aref *rec-hw-u-gen* j) ug)
                      (setf (aref *rec-hw-u-gen* j) ug
                            (aref *rec-hw-u-ctx* j) (rec-hw-alloc-ctx)))
                    (aref *rec-hw-u-ctx* j)))
                 (t
                  ;; Real addressing mode
                  (let ((rg (logior (logand (ppu-kern-gen cpu) #x0FFFFFFFFFFFFFFF)
                                    (ash hv 60) (ash sf 61) (ash pr 62))))
                    (declare (type u64 rg))
                    (unless (= (aref *rec-hw-r-gen* k) rg)
                      (setf (aref *rec-hw-r-gen* k) rg
                            (aref *rec-hw-r-ctx* k) (rec-hw-alloc-ctx)))
                    (aref *rec-hw-r-ctx* k))))))

           (defun rec-hw-page-forget (s)
             "take slot S out of the list of its block's page, before that block is dropped alone: another page's block
              may take the slot (rec-slot), and one word chains it"
             (declare (type u32 s))
             (let* ((pg (wrap 32 (ash (logand (aref *rec-hw-pa* s) #xFFFFFFFF) -12)))
                    (at (aref *rec-hw-pg-head* pg)) (next (aref *rec-hw-pg-next* s)))
               (declare (type u32 pg at next))
               (if (= at (+ s 1))
                   (setf (aref *rec-hw-pg-head* pg) next)
                   (loop
                     (when (= at 0) (return))
                     (let ((after (aref *rec-hw-pg-next* (- at 1))))
                       (declare (type u32 after))
                       (when (= after (+ s 1))
                         (setf (aref *rec-hw-pg-next* (- at 1)) next)
                         (return))
                       (setq at after)))))
             (setf (aref *rec-hw-pg-next* s) 0)
             nil)

           (defun rec-hw-drain-dirty ()
             "drop and unlink all queued dirty 4 KiB code pages (caller holds world stopped + rec-lock)"
             (unless (= ,(h "*HW-CODE-DIRTY*") 0)
               (if (/= ,(h "*HW-DIRTY-PG-OVF*") 0)
                   (rec-reset)
                   (progn
                     (dotimes (i ,(h "*HW-DIRTY-PGN*"))
                       (let* ((pg (aref ,(h "*HW-DIRTY-PGS*") i))
                              (head (aref *rec-hw-pg-head* pg)))
                         (declare (type u32 pg head))
                         (setf (aref *rec-hw-pg-head* pg) 0)
                         (loop
                           (when (= head 0) (return))
                           (let* ((s (- head 1))
                                  (next (aref *rec-hw-pg-next* s)))
                             (declare (type u32 s next))
                             (setf (aref *rec-hw-pg-next* s) 0)
                             (rec-drop (aref *rec-hw-key* s))
                             (setq head next)))))
                     (rec-unlink-dropped)))
               (setq ,(h "*HW-CODE-DIRTY*") 0
                     ,(h "*HW-DIRTY-PGN*") 0
                     ,(h "*HW-DIRTY-PG-OVF*") 0))
             nil)

           (defun ,(h "HW-REC-SYNC-DIRTY") ()
             "called at SMP slice barrier when worker 1 is already parked: drop/unlink dirty code pages
              and recycle any SMP link cells that missed with a stale context/target"
             (when (or (/= ,(h "*HW-CODE-DIRTY*") 0) (> *rec-hw-stale-n* 0))
               (rec-lock)
               (rec-hw-drain-dirty)
               (dotimes (i *rec-hw-stale-n*)
                 (let ((c (aref *rec-hw-stale-cells* i)))
                   (declare (type u32 c))
                   (host-code-link c +code-full+ 0 0)
                   (rec-cell-detach c)))
               (setq *rec-hw-stale-n* 0)
               (host-rec-unlock))
             nil)

           (defun rec-hw-check-dirty ()
             "drop and unlink any 4 KiB pages written as code (stop-world when SMP is active)"
             (unless (= ,(h "*HW-CODE-DIRTY*") 0)
               (rec-stop-world)
               (rec-lock)
               (rec-hw-drain-dirty)
               (host-rec-unlock)
               (rec-resume-world))
             nil)

           (defun rec-hw-lookup (pc key pg tag-pa)
             "lock-free lookup of (PC, PA) block under KEY; compiles lock-free outside rec-lock and publishes
              metadata before host-rec-tag-set release under rec-lock so concurrent SMP readers never see stale data"
             (declare (type u64 pc key tag-pa) (type u32 pg))
             (let ((slot (rec-slot key)) (tag (wrap 64 (+ key 1))))
               (declare (type u32 slot) (type u64 tag))
               (when (and (= (host-rec-tag *rec-tag* slot) tag)
                          (= (aref *rec-hw-pc* slot) pc)
                          (= (aref *rec-hw-pa* slot) tag-pa))
                 (return-from rec-hw-lookup slot)))
             (loop
               (let ((gen0 (host-code-resets)) (tag (wrap 64 (+ key 1))))
                 (declare (type u32 gen0) (type u64 tag))
                 (rec-translate-compile pc)
                 (rec-lock)
                 (let* ((stale (/= (host-code-resets) gen0))
                        (s (if stale 0 (rec-slot key)))
                        (hit (and (not stale) (= (host-rec-tag *rec-tag* s) tag))))
                   (declare (type u32 s))
                   (cond
                     (stale
                      (host-rec-unlock))
                     ((and hit (= (aref *rec-hw-pc* s) pc) (= (aref *rec-hw-pa* s) tag-pa))
                      (host-rec-unlock)
                      (return s))
                     (hit
                      ;; hash collision or page-gen mismatch: drop + unlink under stop-world
                      (setq *rec-hw-pa-miss* (+ *rec-hw-pa-miss* 1))
                      (host-rec-unlock)
                      (rec-stop-world)
                      (rec-lock)
                      ;; the lock was let go: the slot is asked again
                      (let ((old (rec-slot key)))
                        (declare (type u32 old))
                        (when (= (host-rec-tag *rec-tag* old) tag) (rec-hw-page-forget old)))
                      (rec-drop key)
                      (rec-unlink-dropped)
                      (host-rec-unlock)
                      (rec-resume-world))
                     (t
                      ;; pre-write metadata into slot S before rec-commit publishes *rec-tag*[S] with release
                      (unless (rec-no-room-p *rec-pos* 0)
                        (setf (aref *rec-hw-pc* s) pc
                              (aref *rec-hw-pa* s) tag-pa
                              (aref *rec-hw-key* s) key
                              (aref *rec-hw-pg-next* s) (aref *rec-hw-pg-head* pg)
                              (aref *rec-hw-pg-head* pg) (+ s 1)))
                      (let ((r (rec-translate-commit key))
                            (gen *rec-gen*) (cause *rec-room-cause*))
                        (declare (type u32 r gen) (type u8 cause))
                        (host-rec-unlock)
                        (if (= r +rec-no-room+)
                            (rec-room gen cause)
                            (return r)))))))))

           (defun rec-hw-before (cpu pos)
             "update sys.ps3.hw:*slice-i* before an interpreted instruction inside a chained run so mftb is exact, and
              *pc-now*, the pc a device's messages name"
             (declare (type ppu cpu) (type u32 pos))
             (setq ,(h "*SLICE-I*") (+ *rec-hw-base-i* pos) ,(h "*PC-NOW*") (ppu-pc cpu))
             nil)

           (defun ,(h "HW-CPU-BLOCK") (k cpu left)
             (declare (type u32 k) (type ppu cpu) (type u64 left))
             (,(h "HW-SMP-CHECK-STOP") k)
             (rec-hw-check-dirty)
             (let* ((sf (ldb (byte 1 63) (ppu-msr cpu)))
                    (mg (ppu-mmu-gen cpu))
                    (pc (if (= sf 0) (wrap 32 (ppu-pc cpu)) (ppu-pc cpu))))
               (declare (type u32 sf) (type u64 mg pc) (ignorable mg))
               (if (or (= *rec-enabled* 0) (= pc 0) (/= (logand pc 3) 0)
                       (and (= sf 0) (>= pc #xFFFFF000)))
                   (progn (setf (aref *rec-hw-pend-cell* k) +code-full+) 0)
                   (let ((pa (,(h "HW-CODE-BLOCK-P") cpu pc)))
                     (declare (type u64 pa))
                     (if (= pa isa.ppc::+ppc64-fault+)
                         (progn (setf (aref *rec-hw-pend-cell* k) +code-full+) 0)
                         (let* ((pg (wrap 32 (ash pa -12)))
                                (gen (aref ,(h "*HW-PAGE-GEN*") pg))
                                (tag-pa (logior pa (ash (wrap 64 gen) 32)))
                                (key (rec-hw-key pc pa))
                                (hi20 (ldb (byte 20 40) pc))
                                ;; compute link-ctx BEFORE rec-hw-lookup so any ctx-wrap rec-reset happens first
                                (ctx ,(if chain-ok '(if (= hi20 0) (rec-hw-link-ctx k cpu pc) 0) 0)))
                           (declare (type u32 pg gen hi20) (type u64 tag-pa key ctx) (ignorable hi20 ctx))
                           (setq ,(h "*HW-REC-PAGE-PA*") (logand pa #xFFFFFFFFFFFFF000))
                           (let* ((slot (rec-hw-lookup pc key pg tag-pa))
                                  (n (aref *rec-len* slot)))
                             (declare (type u32 slot n))
                             (if (and (> n 0) (<= n left))
                                 ,(if chain-ok
                                      `(let* ((lkey (logxor pc ctx))
                                              (budget (if (= hi20 0) (if (> left #xFFFFFFFF) #xFFFFFFFF (wrap 32 left)) n)))
                                         (declare (type u32 budget) (type u64 lkey))
                                         (when (= hi20 0)
                                           (let ((pcell (aref *rec-hw-pend-cell* k)))
                                             (declare (type u32 pcell))
                                             (when (and (/= pcell +code-full+)
                                                        (= lkey (aref *rec-hw-pend-key* k))
                                                        (= (aref *rec-hw-pend-gen* k) *rec-gen*))
                                               (if (= ,(h "*SMP-ON*") 0)
                                                   (rec-link-fill pcell slot lkey n)
                                                   (progn
                                                     (rec-lock)
                                                     (when (= (aref *rec-hw-pend-gen* k) *rec-gen*)
                                                       (if (= (aref *rec-cell-to* pcell) 0)
                                                           (rec-link-fill pcell slot lkey n)
                                                           (when (< *rec-hw-stale-n* 512)
                                                             (setf (aref *rec-hw-stale-cells* *rec-hw-stale-n*) pcell)
                                                             (setq *rec-hw-stale-n* (+ *rec-hw-stale-n* 1)))))
                                                     (host-rec-unlock))))))
                                         (setf (aref *rec-hw-pend-cell* k) +code-full+
                                               (ppu-link-ctx cpu) ctx)
                                         (setq ,(h "*HW-MMIO-WRITTEN*") 0
                                               *rec-hw-base-i* ,(h "*SLICE-I*"))
                                         (,(h "HW-RUN-MOVE") k)
                                         (if (and (/= ,(h "*SMP-ON*") 0)
                                                  (or (/= (ppu-mmu-gen cpu) mg) (/= ,(h "*SMP-STOP-REQ*") 0)))
                                             ;; the other thread flushed this one's translations since the block was
                                             ;; looked up, or wants it to stop: what was found is not entered
                                             (progn (,(h "HW-RUN-MOVE") k) 0)
                                             (let* ((msr0 (ppu-msr cpu))
                                                    (ran (host-code-run-chain-wide (aref *rec-entry* slot) cpu budget)))
                                               (declare (type u64 msr0) (type u32 ran))
                                               (,(h "HW-RUN-MOVE") k)
                                               (when (= (ldb (byte 1 63) (ppu-msr cpu)) 0)
                                                 (setf (ppu-pc cpu) (wrap 32 (ppu-pc cpu))))
                                               (host-rec-count-add +rec-count-entered+ 1)
                                               (when (> ran n) (host-rec-count-add +rec-count-linked+ 1))
                                               (host-rec-count-add +rec-count-ran+ ran)
                                               (host-rec-count-add +rec-count-ran-native+ (host-code-chain-native))
                                               (let ((lcell (host-code-last-cell))
                                                     (npc (ppu-pc cpu)))
                                                 (declare (type u32 lcell) (type u64 npc))
                                                 (when (and (/= lcell +code-full+)
                                                            (= hi20 0)
                                                            (= (ldb (byte 20 40) npc) 0)
                                                            (= (ppu-exc cpu) 0)
                                                            ;; else HW-KICK ended the run: its last cell is right
                                                            (= (ppu-link-ctx cpu) ctx)
                                                            (= ,(h "*HW-MMIO-WRITTEN*") 0)
                                                            (= ,(h "*HW-CODE-DIRTY*") 0)
                                                            (= (logand (logxor msr0 (ppu-msr cpu)) #x9000000000004020)
                                                               0))
                                                   (setf (aref *rec-hw-pend-cell* k) lcell
                                                         (aref *rec-hw-pend-key* k) (logxor npc ctx)
                                                         (aref *rec-hw-pend-gen* k) *rec-gen*)))
                                               ran)))
                                      `(progn
                                         (setq ,(h "*HW-MMIO-WRITTEN*") 0
                                               *rec-hw-base-i* ,(h "*SLICE-I*")
                                               *rec-entered* (+ *rec-entered* 1))
                                         (,(h "HW-RUN-MOVE") k)
                                         (if (and (/= ,(h "*SMP-ON*") 0) (/= (ppu-mmu-gen cpu) mg))
                                             (progn (,(h "HW-RUN-MOVE") k) 0)
                                             (let ((ran (host-code-run-wide (aref *rec-entry* slot) cpu)))
                                               (declare (type u32 ran))
                                               (,(h "HW-RUN-MOVE") k)
                                               (when (= (ldb (byte 1 63) (ppu-msr cpu)) 0)
                                                 (setf (ppu-pc cpu) (wrap 32 (ppu-pc cpu))))
                                               (rec-count-run slot ran)
                                               ran))))
                                 (progn (setf (aref *rec-hw-pend-cell* k) +code-full+) 0)))))))))

           (defun ,(h "HW-CPU-BLOCK-SAY") ()
             (when (>= ,(find-symbol "*FMT-VERBOSE*" :lib) 1)
               (host-write-string "run: code lines written ") (host-write-udec ,(h "*HW-CODE-WRITES*"))
               (host-write-string ", page/gen remaps ") (host-write-udec *rec-hw-pa-miss*)
               (host-write-string ", chained runs ") (host-write-udec (rec-linked))
               (host-write-string ", cells unlinked ") (host-write-udec *rec-unlinked*)
               (host-newline)
               (host-write-string "run: flushes of both threads' TLBs ")
               (host-write-udec (+ (aref ,(h "*HW-FLUSHES*") 0) (aref ,(h "*HW-FLUSHES*") 1)))
               (host-write-string ", those that waited for the other thread's run ")
               (host-write-udec (+ (aref ,(h "*HW-FLUSH-WAITS*") 0) (aref ,(h "*HW-FLUSH-WAITS*") 1)))
               (host-newline))
             nil))))))

;; a program that writes its own code says so by icbi, a line at a time (branch.lisp, CODE-LINE-GONE)
(defmacro define-ppc-icache ()
  ;; a machine with its bus under the fetches watches the stores to its code itself: its icbi calls nothing
  (unless (or (rec-gc "CPU-BLOCK") (rec-hw "HW-CPU-BLOCK"))
    `(progn
       (define-rec-lines-gone ,(model-prop (isa-model 'ppu) :cache-line) 4)
       (defun isa.ppc::code-line-gone (ea)
         (declare (type (unsigned-byte 64) ea))
         (unless (= *rec-enabled* 0) (rec-code-line-gone ea))
         (if (= *rec-stale* 0) 0 1)))))
(define-ppc-icache)

(define-gc-block)

(define-hw-block)
