;;;; dxil_refusals.lisp - regression tests for DX12 shader refusal fixes (why=5, why=11, why=15).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(defun dxr-check (label cond)
  (unless cond (error "isel_dxil_refusals: FAILED ~A" label)))

(defun dxr-dxbc-p (buf len)
  (and (>= len 32) (= (aref buf 0) 68) (= (aref buf 1) 88) (= (aref buf 2) 66) (= (aref buf 3) 67)))

;; 1. core:grv grvxl-tex-invalid-p allows gradient sampling (what=4) for DXIL (full-p=0)
(dxr-check "txd-2d-dxil" (= (grvxl-tex-invalid-p 4 (gfx-code shade-dim dim-2d) 0 0 1 0 0) 0))
(dxr-check "txd-3d-dxil" (= (grvxl-tex-invalid-p 4 (gfx-code shade-dim dim-3d) 0 0 1 0 0) 0))
(dxr-check "txd-cube-dxil" (= (grvxl-tex-invalid-p 4 (gfx-code shade-dim dim-cube) 0 0 1 0 0) 0))
(dxr-check "txd-2d-array-dxil" (= (grvxl-tex-invalid-p 4 (gfx-code shade-dim dim-2d) 0 +shade-sample-array+ 1 0 0) 0))
(dxr-check "txd-shadow-refused" (= (grvxl-tex-invalid-p 4 (gfx-code shade-dim dim-2d) 0 +shade-sample-shadow+ 1 0 0) 1))
(dxr-check "txd-project-refused" (= (grvxl-tex-invalid-p 4 (gfx-code shade-dim dim-2d) 0 +shade-sample-project+ 1 0 0) 1))
(dxr-check "txd-3d-array-refused" (= (grvxl-tex-invalid-p 4 (gfx-code shade-dim dim-3d) 0 +shade-sample-array+ 1 0 0) 1))

;; 2. isa.dxil capacity: >48 resources and 32x32 viewIdState (514 words > 256)
(let ((m (isa.dxil:make-dxil-module)))
  (isa.dxil:dxil-init-stage m isa.dxil:+dxil-stage-ps+)
  (dotimes (i 18) (isa.dxil:dxil-add-res m isa.dxil:+dxil-res-cbv+ i i 0 65536))
  (dotimes (i 20) (isa.dxil:dxil-add-res m isa.dxil:+dxil-res-srv+ i i isa.dxil:+dxil-shape-tex2d+ 0))
  (dotimes (i 20) (isa.dxil:dxil-add-res m isa.dxil:+dxil-res-smp+ i i 0 0))
  (dotimes (i 2)  (isa.dxil:dxil-add-res m isa.dxil:+dxil-res-uav+ i i 12 0))
  (dxr-check "dxil-60-res-no-overflow" (and (= (isa.dxil:dxm-overflow m) 0) (= (isa.dxil::dxm-res-n m) 60)))
  (isa.dxil:dxil-set-viewid-arr m 128 128 512)
  (dxr-check "dxil-viewid-514" (= (isa.dxil::dxm-viewid-n m) 514)))

;; 3. grvdxil graphics lowering with >48 resources (16 cbanks + 18 textures/samplers = 52)
(progn
  (grv-reset)
  (let* ((s (grv "state0" :imm 0))
         (u (grv "input" :imm 4))
         (v (grv "input" :imm 5))
         (z (grv "const" :imm 0))
         (acc z))
    (dotimes (b 16)
      (setq acc (grv "fadd" acc (grv "cbank" z :imm b))))
    (dotimes (tunit 18)
      (grv-stage 0 u) (grv-stage 1 v) (grv-stage 2 z) (grv-stage 3 z)
      (let ((smp (grv-sample tunit 1 0 0 4)))
        (setq acc (grv "fadd" acc (grv-out smp 0 +grv-u32+)))))
    (setq s (grv "output" s acc :imm 0))
    (grv-root s)
    (let ((n (grvdxil-compile-ps)))
      (dxr-check "grvdxil-ps-52-res" (and (> n 0) (= *grvdxil-why* 0) (dxr-dxbc-p (isa.dxil:dxm-out *gd-m*) n))))))

;; 4. grvdxil VS with 24 inputs x 18 outputs (96 * 3 = 288 viewIdState words > old 256 limit)
(progn
  (grv-reset)
  (let ((s (grv "state0" :imm 0))
        (acc (grv "const" :imm 0)))
    (dotimes (i 24)
      (setq acc (grv "fadd" acc (grv "input" :imm (ash i 2)))))
    (dotimes (o 18)
      (setq s (grv "output" s acc :imm (ash o 2))))
    (grv-root s)
    (let ((n (grvdxil-compile-vs)))
      (dxr-check "grvdxil-vs-288-viewid" (and (> n 0) (= *grvdxil-why* 0) (dxr-dxbc-p (isa.dxil:dxm-out *gd-m*) n))))))

;; 5. SM53 -> DXIL translator: LDG.E (why=5), STG.E (why=5), and TXD (why=11)
(define-handle-tracker sm53-dxr-htrack :isa isa.nvsass::sm53
  :decode isa.nvsass::sm53-decode :guard isa.nvsass::sm53-guard :skip isa.nvsass::sm53-sched-p
  :code-words 4096 :arrays ((isa.nvsass::*sm53-cb* 16384)))

(define-dxil-translator sm53dxr :isa isa.nvsass::sm53
  :hosts (:dxil-float-flush-any :dxil-float-any)
  :decode isa.nvsass::sm53-decode :guard isa.nvsass::sm53-guard :skip isa.nvsass::sm53-sched-p
  :combine isa.nvsass::*sm53-modifier-sets*
  :io (:in isa.nvsass::ain :out isa.nvsass::aout :handles isa.nvsass::th)
  :track-handle sm53-dxr-htrack
  :arrays ((isa.nvsass::*sm53-cb* :bank-words 16384 :banks 18))
  :names (isa.nvsass::exit isa.nvsass::mov32i isa.nvsass::fadd-r isa.nvsass::f2i-r
          isa.nvsass::ldg isa.nvsass::stg isa.nvsass::txd isa.nvsass::ast
          isa.nvsass::s2r isa.nvsass::shr-i isa.nvsass::vmnmx isa.nvsass::tld4
          isa.nvsass::shfl isa.nvsass::fswzadd))

(let ((x (make-sm53dxr-xl)))
  (flet ((run-sm53 (label stage insns expect-win)
           (let* ((words (isa.nvsass::sm53-program
                          (mapcar (lambda (it)
                                    (if (symbolp it) it (cons (intern (symbol-name (car it)) :isa.nvsass) (cdr it))))
                                  insns)))
                  (n (length words)))
             (dotimes (i n) (setf (aref (sm53dxr-code x) i) (aref words i)))
             (setf (sm53dxr-stage x) stage
                   (sm53dxr-unit-base x) 0
                   (sm53dxr-unit-count x) 16)
             (let ((nb (sm53dxr-translate x n 0 0)))
               (dxr-check label
                          (and (> nb 0)
                               (= (sm53dxr-why x) 0)
                               (dxr-dxbc-p (sm53dxr-words x) nb)
                               (if expect-win (= (sm53dxr-win-used x) 1) t)))))))
    (run-sm53 "sm53-dxil-vs-ldg64" (gfx-code shade-stage vertex)
              '((ldg :rd 4 :ra 12 :offset 16 :size 4 :e 1) (exit)) t)
    (run-sm53 "sm53-dxil-ps-ldg64" (gfx-code shade-stage fragment)
              '((ldg :rd 4 :ra 12 :offset 16 :size 4 :e 1) (exit)) t)
    (run-sm53 "sm53-dxil-ps-stg64" (gfx-code shade-stage fragment)
              '((stg :rd 4 :ra 12 :offset 0 :size 4 :e 1) (exit)) t)
    (run-sm53 "sm53-dxil-ps-txd-2d" (gfx-code shade-stage fragment)
              '((txd :rd 4 :ra 0 :rb 2 :offset 1 :mask 15 :ttype 1 :array 0) (exit)) nil)
    (setf (aref (sm53dxr-code x) 0) #x5CB0038000071602
          (aref (sm53dxr-code x) 1) #xE30000000007000F
          (sm53dxr-stage x) (gfx-code shade-stage fragment)
          (sm53dxr-unit-base x) 0
          (sm53dxr-unit-count x) 16)
    (let ((nb (sm53dxr-translate x 2 0 0)))
      (dxr-check "sm53-dxil-ps-f2i-half-signed" (and (> nb 0) (= (sm53dxr-why x) 0) (dxr-dxbc-p (sm53dxr-words x) nb))))
    ;; Verify unwritten SV_Position.w defaults to 1.0f (#x3F800000) on both DXIL and SPIR-V
    (let* ((words (isa.nvsass::sm53-program
                   '((isa.nvsass::mov32i :rd 0 :imm32 #x3F000000)
                     (isa.nvsass::ast :rd 0 :ra 255 :rc 255 :offset #x70 :size 0)
                     (isa.nvsass::ast :rd 0 :ra 255 :rc 255 :offset #x74 :size 0)
                     (isa.nvsass::ast :rd 0 :ra 255 :rc 255 :offset #x78 :size 0)
                     (isa.nvsass::exit))))
           (n (length words))
           (pos-w-is-one-p (lambda ()
                             (let ((ok nil))
                               (dotimes (i core:*grv-n* ok)
                                 (when (and (= (aref core:*grv-kind* i) (core:grv-kind "output"))
                                            (= (core:grv-imm-of i) 3))
                                   (let ((v (core:grv-arg-of i 1)))
                                     (when (and (= (aref core:*grv-kind* v) (core:grv-kind "const"))
                                                (= (core:grv-imm-of v) #x3F800000))
                                       (setq ok t)))))))))
      (dotimes (i n) (setf (aref (sm53dxr-code x) i) (aref words i)))
      (setf (sm53dxr-stage x) (gfx-code shade-stage vertex)
            (aref (core:sif-out-kind (sm53dxr-iface x)) 0) (gfx-code shade-slot position))
      (dotimes (c 4) (setf (aref (sm53dxr-out-word x) c) (+ 1 (ash #x70 -2) c)))
      (let ((nb (sm53dxr-translate x n 0 0)))
        (dxr-check "sm53-dxil-vs-unwritten-pos-w-one"
                   (and (> nb 0) (= (sm53dxr-why x) 0) (dxr-dxbc-p (sm53dxr-words x) nb)
                        (funcall pos-w-is-one-p)))))
    ;; SHR-I with w=1, signed=1 (0x3829008000171313); code[0] is scheduler word
    (setf (aref (sm53dxr-code x) 0) 0
          (aref (sm53dxr-code x) 1) #x3829008000171313
          (aref (sm53dxr-code x) 2) #xE30000000007000F
          (sm53dxr-stage x) (gfx-code shade-stage fragment))
    (let ((nb (sm53dxr-translate x 3 0 0)))
      (dxr-check "sm53-dxil-ps-shr-i-w-signed" (and (> nb 0) (= (sm53dxr-why x) 0) (dxr-dxbc-p (sm53dxr-words x) nb))))
    ;; Verify VMNMX (imm-sign b50) and TLD4 (aoffi=2 PTP)
    (setf (sm53dxr-stage x) (gfx-code shade-stage fragment)
          (sm53dxr-unit-base x) 0
          (sm53dxr-unit-count x) 16)
    (dolist (spec '(("sm53-dxil-ps-vmnmx-imm-sign" #x3B34186061F71A26)
                    ("sm53-dxil-ps-tld4-aoffi2-ptp" #xC8B800E7A0470204)))
      (destructuring-bind (label word) spec
        (setf (aref (sm53dxr-code x) 0) 0
              (aref (sm53dxr-code x) 1) word
              (aref (sm53dxr-code x) 2) #xE30000000007000F)
        (let ((nb (sm53dxr-translate x 3 0 0)))
          (dxr-check label (and (> nb 0) (= (sm53dxr-why x) 0) (dxr-dxbc-p (sm53dxr-words x) nb))))))
    ;; S2R R2, SR_Y_DIRECTION (#x12) with origin-bottom 0 and 1; route R2 (1-based 3) to color output 0
    (shade-iface-reset (sm53dxr-iface x) (gfx-code shade-stage fragment))
    (shade-iface-input (sm53dxr-iface x) 0 (gfx-code shade-slot y-direction) 0 0)
    (shade-iface-output (sm53dxr-iface x) 0 (gfx-code shade-slot color) 0)
    (setf (aref (sm53dxr-in-map x) (ash #x3f8 -2)) 1
          (aref (sm53dxr-out-reg x) 0) 3
          (aref (sm53dxr-code x) 0) 0
          (aref (sm53dxr-code x) 1) #xF0C8000001270002
          (aref (sm53dxr-code x) 2) #xE30000000007000F
          (sm53dxr-stage x) (gfx-code shade-stage fragment)
          (sm53dxr-origin-bottom x) 0)
    (let* ((nb0 (sm53dxr-translate x 3 0 0))
           (b0 (subseq (sm53dxr-words x) 0 nb0)))
      (dxr-check "sm53-dxil-ps-s2r-ydir-top" (and (> nb0 0) (= (sm53dxr-why x) 0) (dxr-dxbc-p b0 nb0)))
      (setf (sm53dxr-origin-bottom x) 1)
      (let* ((nb1 (sm53dxr-translate x 3 0 0))
             (b1 (subseq (sm53dxr-words x) 0 nb1)))
        (dxr-check "sm53-dxil-ps-s2r-ydir-bottom" (and (> nb1 0) (= (sm53dxr-why x) 0) (dxr-dxbc-p b1 nb1)))
        (dxr-check "sm53-dxil-ps-s2r-ydir-differs" (not (equalp b0 b1)))))))

;; 6. grvdxil y-direction implicit fragment input (no ISG1 slot, origin-bottom=0 -> +1.0f, 1 -> -1.0f)
(let ((f (make-shade-iface))
      (outs nil))
  (shade-iface-reset f (gfx-code shade-stage fragment))
  (shade-iface-input f 0 (gfx-code shade-slot y-direction) 0 0)
  (shade-iface-output f 0 (gfx-code shade-slot color) 0)
  (dolist (ob '(0 1))
    (grv-reset)
    (let* ((s (grv "state0" :imm 0))
           (yd (grv "input" :imm 0)))
      (setq s (grv "output" s yd :imm 0))
      (grv-root s)
      (let ((n (grvdxil-compile-iface isa.dxil:+dxil-stage-ps+ f 0 0 0 0 65536 0 ob)))
        (dxr-check (if (= ob 0) "grvdxil-ydir-top" "grvdxil-ydir-bottom")
                   (and (> n 0) (= *grvdxil-why* 0) (dxr-dxbc-p (isa.dxil:dxm-out *gd-m*) n)))
        (push (subseq (isa.dxil:dxm-out *gd-m*) 0 n) outs))))
  (dxr-check "grvdxil-ydir-differs" (not (equalp (first outs) (second outs))))
  ;; the module is the one that the constant itself gives: +1.0 for the upper-left origin, -1.0 for the lower-left one
  (dolist (c (list (cons (second outs) #x3F800000) (cons (first outs) #xBF800000)))
    (grv-reset)
    (let ((s (grv "state0" :imm 0)))
      (setq s (grv "output" s (grv "const" :imm (cdr c)) :imm 0))
      (grv-root s)
      (let ((n (grvdxil-compile-iface isa.dxil:+dxil-stage-ps+ f 0 0 0 0 65536 0 0)))
        (dxr-check "grvdxil-ydir-value" (equalp (car c) (subseq (isa.dxil:dxm-out *gd-m*) 0 n)))))))

;; 7. isa.dxil instruction & byte-buffer caps (131072 insns, 1 MiB buf) + distinct overflow codes
(let ((m (isa.dxil:make-dxil-module)))
  (dxr-check "dxil-max-ins-131k" (>= isa.dxil::+dxil-max-ins+ 131072))
  (dxr-check "dxil-buf-cap-1m" (>= isa.dxil::+dxil-buf-cap+ 1048576))
  (isa.dxil:dxil-init-stage m isa.dxil:+dxil-stage-cs+)
  (let* ((c (isa.dxil:dxil-const-i32 m 1)) (acc c))
    (dotimes (i 66000)
      (setq acc (isa.dxil:dxil-emit-binop m 0 isa.dxil:+ty-i32+ acc c)))
    (isa.dxil:dxil-emit-ret-void m)
    (let ((nb (isa.dxil:dxil-finish m)))
      (dxr-check "dxil-66k-ins-finish-ok"
                 (and (> nb 262144) (= (isa.dxil:dxm-overflow m) 0)
                      (dxr-dxbc-p (isa.dxil:dxm-out m) nb)))))
  ;; Table overflow reports code 2 (distinct from byte-buffer overflow code 1)
  (isa.dxil:dxil-init-stage m isa.dxil:+dxil-stage-cs+)
  (dotimes (i (+ isa.dxil::+dxil-max-cst+ 2))
    (isa.dxil:dxil-const-i32 m i))
  (dxr-check "dxil-table-overflow-code-2" (= (isa.dxil:dxm-overflow m) 2)))

;; 8. grvdxil depth-negative-one VS SV_Position.z = 0.5 * (z + w) exact IR & constant guard
(let ((f (make-shade-iface)) (b-dneg0 nil) (b-dneg1 nil))
  (shade-iface-reset f (gfx-code shade-stage vertex))
  (shade-iface-input f 0 (gfx-code shade-slot varying) 0 0)
  (shade-iface-output f 0 (gfx-code shade-slot position) 0)
  (flet ((compile-vs (dneg1 emit-w)
           (grv-reset)
           (let* ((s (grv "state0" :imm 0))
                  (x (grv "input" :imm 0)) (y (grv "input" :imm 1))
                  (z (grv "input" :imm 2)) (w (grv "input" :imm 3)))
             (setq s (grv "output" s x :imm 0)
                   s (grv "output" s y :imm 1)
                   s (grv "output" s z :imm 2))
             (when emit-w (setq s (grv "output" s w :imm 3)))
             (grv-root s)
             (let ((n (grvdxil-compile-iface isa.dxil:+dxil-stage-vs+ f 0 0 0 0 65536 0 0 dneg1)))
               (dxr-check "grvdxil-dneg1-valid" (and (> n 0) (= *grvdxil-why* 0) (dxr-dxbc-p (isa.dxil:dxm-out *gd-m*) n)))
               (subseq (isa.dxil:dxm-out *gd-m*) 0 n))))
         (check-tail-half-z-plus-w (want-const-w)
           (let* ((m *gd-m*) (n (isa.dxil::dxm-ins-n m))
                  (i-store (if want-const-w (- n 3) (- n 2)))
                  (i-mul (- i-store 1)) (i-add (- i-store 2))
                  (op-fadd (gd-inst-code "fadd")) (op-fmul (gd-inst-code "fmul"))
                  (st-val (aref (isa.dxil::dxm-ins-args m) (+ (* i-store isa.dxil::+dxil-arg-stride+) 4)))
                  (mul-a  (aref (isa.dxil::dxm-ins-args m) (+ (* i-mul   isa.dxil::+dxil-arg-stride+) 0)))
                  (mul-b  (aref (isa.dxil::dxm-ins-args m) (+ (* i-mul   isa.dxil::+dxil-arg-stride+) 1)))
                  (add-b  (aref (isa.dxil::dxm-ins-args m) (+ (* i-add   isa.dxil::+dxil-arg-stride+) 1))))
             (dxr-check "grvdxil-dneg1-tail-fadd" (= (aref (isa.dxil::dxm-ins-op m) i-add) op-fadd))
             (dxr-check "grvdxil-dneg1-tail-fmul" (= (aref (isa.dxil::dxm-ins-op m) i-mul) op-fmul))
             (dxr-check "grvdxil-dneg1-chain"
                        (and (= mul-a (logior isa.dxil::+vref-ins-bit+ i-add))
                             (= st-val (logior isa.dxil::+vref-ins-bit+ i-mul))))
             (dxr-check "grvdxil-dneg1-half-const"
                        (and (= (logand mul-b isa.dxil::+vref-ins-bit+) 0)
                             (= (aref (isa.dxil::dxm-cst-val m) mul-b) #x3F000000)))
             (when want-const-w
               (dxr-check "grvdxil-dneg1-default-w-one"
                          (and (= (logand add-b isa.dxil::+vref-ins-bit+) 0)
                               (= (aref (isa.dxil::dxm-cst-val m) add-b) #x3F800000)))))))
    (setq b-dneg0 (compile-vs 0 t)
          b-dneg1 (compile-vs 1 t))
    (dxr-check "grvdxil-dneg1-differs-from-0" (not (equalp b-dneg1 b-dneg0)))
    (check-tail-half-z-plus-w nil)
    (compile-vs 1 nil)
    (check-tail-half-z-plus-w t)))

;; 9. SM 6.0 quad/wave ops: SHFL.BFLY 1/2 0x1C03 + FSWZADD + SFI0 WaveOps (#x4000)
(let ((x (make-sm53dxr-xl)))
  (labels ((sfi0-flags (buf n)
             (let ((chunks (logior (aref buf 28) (ash (aref buf 29) 8)
                                   (ash (aref buf 30) 16) (ash (aref buf 31) 24))))
               (dotimes (i chunks 0)
                 (let* ((p (+ 32 (* i 4)))
                        (off (logior (aref buf p) (ash (aref buf (+ p 1)) 8)
                                     (ash (aref buf (+ p 2)) 16) (ash (aref buf (+ p 3)) 24))))
                   (when (and (<= (+ off 16) n)
                              (= (aref buf off) 83) (= (aref buf (+ off 1)) 70)
                              (= (aref buf (+ off 2)) 73) (= (aref buf (+ off 3)) 48))
                     (return (logior (aref buf (+ off 8)) (ash (aref buf (+ off 9)) 8)
                                     (ash (aref buf (+ off 10)) 16) (ash (aref buf (+ off 11)) 24)))))))))
    (shade-iface-reset (sm53dxr-iface x) (gfx-code shade-stage fragment))
    (shade-iface-input (sm53dxr-iface x) 0 (gfx-code shade-slot varying) 0 0)
    (shade-iface-output (sm53dxr-iface x) 0 (gfx-code shade-slot color) 0)
    (setf (sm53dxr-stage x) (gfx-code shade-stage fragment)
          (aref (sm53dxr-in-map x) (ash #x80 -2)) 1
          (aref (sm53dxr-out-reg x) 0) 22)
    (dolist (spec '(("sm53-dxil-ps-shfl-bfly1" #xEF17700CF0170815)
                    ("sm53-dxil-ps-shfl-bfly2" #xEF17700CF0270815)
                    ("sm53-dxil-ps-fswzadd-99" #x50F8000990871515)))
      (destructuring-bind (label word) spec
        (setf (aref (sm53dxr-code x) 0) 0
              (aref (sm53dxr-code x) 1) word
              (aref (sm53dxr-code x) 2) #xE30000000007000F)
        (let* ((nb (sm53dxr-translate x 3 0 0))
               (buf (sm53dxr-words x)))
          (dxr-check label (and (> nb 0) (= (sm53dxr-why x) 0)
                                (dxr-dxbc-p buf nb)
                                (/= (logand (sfi0-flags buf nb) #x4000) 0))))))))

;; 10. grvdxil refuses quad-bcast and quad-swap outside pixel/compute stages (reason 2)
(let ((f (make-shade-iface)))
  (shade-iface-reset f (gfx-code shade-stage vertex))
  (shade-iface-input f 0 (gfx-code shade-slot varying) 0 0)
  (shade-iface-output f 0 (gfx-code shade-slot position) 0)
  (grv-reset)
  (let* ((s (grv "state0" :imm 0))
         (v (grv "input" :imm 0))
         (q (grv "quad-bcast" v :imm 0)))
    (setq s (grv "output" s q :imm 0))
    (grv-root s)
    (let ((n (grvdxil-compile-iface isa.dxil:+dxil-stage-vs+ f 0 0 0 0 65536 0 0)))
      (dxr-check "grvdxil-vs-quad-bcast-refused" (and (= n 0) (= *grvdxil-why* 2)))))
  (grv-reset)
  (let* ((s (grv "state0" :imm 0))
         (v (grv "input" :imm 0))
         (q (grv "quad-swap" v :imm 0)))
    (setq s (grv "output" s q :imm 0))
    (grv-root s)
    (let ((n (grvdxil-compile-iface isa.dxil:+dxil-stage-vs+ f 0 0 0 0 65536 0 0)))
      (dxr-check "grvdxil-vs-quad-swap-refused" (and (= n 0) (= *grvdxil-why* 2))))))

(format t "isel_dxil_refusals: ok~%")
