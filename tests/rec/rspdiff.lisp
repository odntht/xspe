;; The N64's RSP recompiled against its interpreter: random programs of
;; straight code in IMEM run by rsp-step and by the RSP's run of blocks
;; (src/rec/n64x86.lisp's RSP-REC-STEPS: blocks made from the plans of
;; the auto pair "rspx86", src/isel/mipsx86.lisp, a register the low word of its slot)
;; from the same state must end in the same state: the registers, pc, npc,
;; nnpc, the vector unit's registers and DMEM. Lowered to C
;; (tests/rec/tests.cmake) the blocks are real x86-64 code.
;;
;; The programs: the instructions with plans (RSP-REC-COVERED-NAMES), the
;; loads and stores of DMEM (r29 holds FF0h, so that a word or a halfword
;; at r29 + 0 .. 15 often wraps at DMEM's end: their plans take each byte
;; where it wraps to), forward branches and jumps of 1 to 4 words (never in a
;; delay slot), and instructions a block calls the interpreter for (SRAV,
;; COP0's MFC0 and MTC0 on the description's store, the vector unit's
;; VADD, VMUDH, MTC2, MFC2, LQV and SQV). The register fields are random (r0
;; among them, never r29), the registers random 32-bit values. Half the
;; programs start at IMEM offset F80h, so their blocks wrap at IMEM's end.
;; Each runs whole, then with budgets that end blocks early; then every
;; program runs again: its blocks are found by their words, each program
;; written over the last one (and told, as the machine tells every write
;; into IMEM: sys.n64's RSP-IMEM-WRITTEN).
(in-package :rec)

(defconstant +nrandom+ 32)
(defconstant +rlen+ 48)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *seed* 20261207)
  (defun lcg (n)
    "a deterministic pseudo-random integer below N (the same in every Lisp)"
    (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
    (mod (ash *seed* -24) n))

  (defparameter *window-names* '("LB" "LBU" "LH" "LHU" "LW" "LWU" "SB" "SH" "SW"))
  (defparameter *other-names* '("SRAV" "MFC0" "MTC0" "VADD" "VMUDH" "MTC2" "MFC2" "LQV" "SQV"))

  (defun rsp-names ()
    (append (mapcar #'symbol-name (rsp-rec-covered-names)) *window-names* *window-names* *other-names*))

  (defun origin (k) (if (oddp k) #xF80 0))

  (defun random-insn ()
    (let* ((names (rsp-names))
           (insn (find-insn 'isa.mips::rsp (intern (nth (lcg (length names)) names) :isa.mips)))
           (window (member (symbol-name (insn-name insn)) *window-names* :test #'string=))
           (at29 (and window (= (lcg 2) 0))))
      (apply #'isa-encode 'isa.mips::rsp (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((and at29 (string= n "RS")) 29)
                                      ((and at29 (string= n "IMM")) (lcg 16))
                                      ((member n '("RS" "RT" "RD") :test #'string=)
                                       (if (= (lcg 6) 0) 0 (1+ (lcg 28))))
                                      (t (lcg (ash 1 w)))))))))

  (defparameter *branch-names* '("BEQ" "BNE" "BLEZ" "BGTZ" "BLTZ" "BGEZ" "BLTZAL" "BGEZAL" "J" "JAL"))

  (defun random-branch (k i)
    "a forward branch or jump at program K's I-th word, 1 to 4 words past its slot"
    (let* ((insn (find-insn 'isa.mips::rsp (intern (nth (lcg (length *branch-names*)) *branch-names*) :isa.mips)))
           (off (1+ (lcg 4))))
      (apply #'isa-encode 'isa.mips::rsp (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((string= n "OFFSET") off)
                                      ((string= n "TARGET")
                                       (ash (logand (+ (origin k) (* 4 (+ i 1 off))) #xFFC) -2))
                                      ((member n '("RS" "RT") :test #'string=)
                                       (if (= (lcg 4) 0) 0 (1+ (lcg 28))))
                                      (t (lcg (ash 1 w)))))))))

  (defun all-programs ()
    "straight code with a branch at times (never in a delay slot)"
    (loop for k below +nrandom+
          collect (let ((prev nil))
                    (loop for i below +rlen+
                          collect (if (and (not prev) (< i (- +rlen+ 2)) (= (lcg 5) 0))
                                      (progn (setq prev t) (random-branch k i))
                                      (progn (setq prev nil) (random-insn))))))))

(defmacro define-programs ()
  (let* ((progs (all-programs)) (words (apply #'append progs)))
    `(progn
       (defconstant +nprogs+ ,(length progs))
       (declaim (type (simple-array u32 (,(length words))) *words*)
                (type (simple-array u32 (,(* 32 (length progs)))) *init*))
       (defparameter *words* (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                         :initial-contents ',words))
       (defparameter *init*
         (make-array ,(* 32 (length progs)) :element-type '(unsigned-byte 32)
                     :initial-contents ',(loop repeat (* 32 (length progs)) collect (lcg (ash 1 32))))))))

(define-programs)

;; one word of each DMEM access a block may run natively
(defmacro define-window-words ()
  (let ((names (mapcar #'string-downcase *window-names*)))
    `(progn
       (declaim (type (simple-array u32 (,(length names))) *window-words*))
       (defparameter *window-words*
         (make-array ,(length names) :element-type '(unsigned-byte 32)
                     :initial-contents ',(mapcar (lambda (n) (isa-encode 'isa.mips::rsp (intern (string-upcase n) :isa.mips)
                                                                         :rs 29 :rt 1))
                                                 names)))
       (defun window-name (k)
         (declare (type u32 k))
         (case k ,@(loop for n in names for k from 0 collect `(,k ,n)) (t "?")))
       (defun window-native-p (k)
         (declare (type u32 k))
         (case k (,(loop for n in names for k from 0
                         when (member n (rsp-rec-covered-names) :test #'string-equal) collect k)
                  t)
               (t nil))))))

(define-window-words)

(declaim (type isa.mips::mips *a* *b*) (type (simple-array u32 (1024)) *dmem-a*))
(defvar *a* (isa.mips::make-mips))
(defvar *b* (isa.mips::make-mips))
(defparameter *dmem-a* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
  "DMEM as the interpreter left it, for the recompiled run's to be compared with")

(defun load-program (k)
  "program K into IMEM at its origin, the write told"
  (declare (type u32 k))
  (let ((o (if (= (logand k 1) 1) #xF80 0)))
    (declare (type u32 o))
    (dotimes (i +rlen+)
      (isa.mips::mips-bus-write32 (+ isa.mips:+rsp-imem+ (logand (+ o (* 4 i)) #xFFC))
                                  (aref *words* (+ (* k +rlen+) i))))
    (sys.n64::rsp-imem-written o (* 4 +rlen+))
    o))

(defun init (cpu k o)
  "the state program K starts from at O, and DMEM"
  (declare (type isa.mips::mips cpu) (type u32 k o))
  (isa.mips::rsp-set-pc cpu o)
  (dotimes (i 32) (setf (aref (isa.mips::mips-gpr cpu) i) (aref *init* (+ (* 32 k) i))))
  (setf (aref (isa.mips::mips-gpr cpu) 0) 0
        (aref (isa.mips::mips-gpr cpu) 29) #xFF0)
  (dotimes (i 32) (setf (aref (isa.mips::mips-rspvr cpu) i) 0))
  (dotimes (i 8) (setf (aref (isa.mips::mips-rspacc cpu) i) 0))
  (setf (isa.mips::mips-rspvco cpu) 0 (isa.mips::mips-rspvcc cpu) 0 (isa.mips::mips-rspvce cpu) 0)
  (dotimes (i 16) (setf (aref isa.mips::*rsp-cop0* i) (wrap 32 (* (+ i 1) #x01000193))))
  (dotimes (i 1024)
    (isa.mips::mips-bus-write32 (+ isa.mips:+rsp-dmem+ (* 4 i)) (wrap 32 (* (+ i k 1) #x9E3779B9)))))

(defun mix (h x)
  (declare (type u64 h x))
  (wrap 64 (+ (* h 31) (logxor x (ash h -17)))))

(defun state-hash (cpu)
  (declare (type isa.mips::mips cpu))
  (let ((h 0))
    (declare (type u64 h))
    (dotimes (i 32) (setq h (mix h (aref (isa.mips::mips-gpr cpu) i))))
    (setq h (mix h (isa.mips::mips-pc cpu)))
    (setq h (mix h (isa.mips::mips-npc cpu)))
    (setq h (mix h (isa.mips::mips-nnpc cpu)))
    (setq h (mix h (isa.mips::mips-exc cpu)))
    (setq h (mix h (isa.mips::mips-bd cpu)))
    (dotimes (i 32)
      (let ((v (aref (isa.mips::mips-rspvr cpu) i)))
        (setq h (mix (mix h (wrap 64 v)) (wrap 64 (ash v -64))))))
    (dotimes (i 8) (setq h (mix h (aref (isa.mips::mips-rspacc cpu) i))))
    (setq h (mix h (isa.mips::mips-rspvco cpu)))
    (setq h (mix h (isa.mips::mips-rspvcc cpu)))
    (dotimes (i 16) (setq h (mix h (aref isa.mips::*rsp-cop0* i))))
    (dotimes (i 1024) (setq h (mix h (isa.mips::mips-bus-read32 (+ isa.mips:+rsp-dmem+ (* 4 i))))))
    h))

(defun say-differ (name x y)
  (declare (type u64 x y))
  (unless (= x y)
    (host-write-string " ") (host-write-string name) (host-write-string " ")
    (host-write-hex x 8) (host-write-string "/") (host-write-hex y 8))
  (= x y))

(defun same-p (a b)
  "the registers, the control state and DMEM of A (the interpreter's, its DMEM *dmem-a*) and B equal; what
   differs said, the interpreter's value first"
  (declare (type isa.mips::mips a b))
  (let ((ok t))
    (dotimes (i 32)
      (unless (= (aref (isa.mips::mips-gpr a) i) (aref (isa.mips::mips-gpr b) i))
        (setq ok nil)
        (host-write-string " r") (host-write-dec i) (host-write-string " ")
        (host-write-hex (aref (isa.mips::mips-gpr a) i) 8) (host-write-string "/")
        (host-write-hex (aref (isa.mips::mips-gpr b) i) 8)))
    (unless (and (say-differ "pc" (isa.mips::mips-pc a) (isa.mips::mips-pc b))
                 (say-differ "npc" (isa.mips::mips-npc a) (isa.mips::mips-npc b))
                 (say-differ "nnpc" (isa.mips::mips-nnpc a) (isa.mips::mips-nnpc b))
                 (say-differ "exc" (isa.mips::mips-exc a) (isa.mips::mips-exc b))
                 (say-differ "bd" (isa.mips::mips-bd a) (isa.mips::mips-bd b))
                 (say-differ "jmp" (isa.mips::mips-jmp a) (isa.mips::mips-jmp b)))
      (setq ok nil))
    (dotimes (i 1024)
      (let ((w (isa.mips::mips-bus-read32 (+ isa.mips:+rsp-dmem+ (* 4 i)))))
        (when (and ok (/= w (aref *dmem-a* i)))
          (setq ok nil)
          (host-write-string " DMEM ") (host-write-hex (* 4 i) 3) (host-write-string " ")
          (host-write-hex (aref *dmem-a* i) 8) (host-write-string "/") (host-write-hex w 8))))
    ok))

(defun run-one (k budget)
  "program K interpreted, then through blocks of at most BUDGET instructions"
  (declare (type u32 k budget))
  (let ((n 0) (o (load-program k)) (ha 0) (hb 0))
    (declare (type u32 n o) (type u64 ha hb))
    (init *a* k o)
    (dotimes (i +rlen+) (isa.mips::rsp-step *a*))
    (setq ha (state-hash *a*))
    (dotimes (i 1024) (setf (aref *dmem-a* i) (isa.mips::mips-bus-read32 (+ isa.mips:+rsp-dmem+ (* 4 i)))))
    (init *b* k o)
    (loop
      (when (>= n +rlen+) (return))
      (let ((m (rsp-rec-steps *b* (min budget (- +rlen+ n)))))
        (declare (type u32 m))
        (when (= m 0)
          (isa.mips::rsp-step *b*)
          (setq m 1))
        (setq n (+ n m))))
    (setq hb (state-hash *b*))
    (host-write-string "prog ") (host-write-dec k) (host-write-string " at ") (host-write-hex o 3)
    (host-write-string " budget ") (host-write-dec budget)
    (host-write-string ": state ") (host-write-hex ha 16)
    (if (and (= n +rlen+) (= ha hb))
        (host-write-string " same")
        (progn (host-write-string " DIFFER: rec ") (host-write-dec n) (host-write-string " steps, state ")
               (host-write-hex hb 16) (host-write-string ":")
               (same-p *a* *b*)))
    (host-newline)))

(define-entry main "main" ()
  (dotimes (r 2)
    (dotimes (k +nprogs+)
      (run-one k 1000)
      (run-one k (+ 3 (mod k 7)))))
  (host-write-string "blocks ") (host-write-udec *lcode-blocks*)
  (host-write-string " (found by content ") (host-write-udec (lcode-found))
  (host-write-string ", IMEM writes over code ") (host-write-udec (lcode-bumps))
  (host-write-string "), run ") (host-write-udec (lcode-entered))
  (host-write-string "; instructions native ") (host-write-udec *rsp-rec-native*)
  (host-write-string ", interpreted ") (host-write-udec *rsp-rec-fallback*)
  (host-write-string "; branches ") (host-write-udec *rsp-rec-branches*)
  (host-write-string " (native slots ") (host-write-udec *rsp-rec-slots-native*) (host-write-string ")")
  (host-newline)
  ;; the DMEM accesses a block runs natively (RSP-REC-COVERED-NAMES): one gone turns into the interpreter's
  (host-write-string "native DMEM accesses:")
  (dotimes (k (length *window-words*))
    (when (window-native-p k)
      (host-write-string " ") (host-write-string (window-name k))))
  (host-newline))

#-ctil (main)
