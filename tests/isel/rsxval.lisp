;;;; rsxval.lisp - every RSX shader operation, and GTA SA's programs, translated to SPIR-V modules (isel_rsxspv_val).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Writes one module per vector, scalar and fragment operation (with
;;;; typical operands: temporaries, inputs, constants, a swizzle, a
;;;; condition), modules for control flow, half registers, precisions,
;;;; textures of every kind, and GTA SA's programs, into *RSXVAL-DIR*;
;;;; rsxval.cmake runs spirv-val on each: the modules are printed, and the
;;;; script writes them there (fileout.lisp). Prints each module's size and the
;;;; instructions it could not translate.

(in-package :isel)

(defvar *rs* (make-rsx-shade))
(defvar *modules* 0)

(defun write-module (name &optional allow-refuse)
  (let ((n (rss-count *rs*)))
    (cond ((= n 0)
           (unless allow-refuse
             (error "~A: translation failed (why ~D ~D)" name *rsxgrv-why* *grvspv-why*))
           (format t "~A refused~%" name))
          (t
           (file-out-words (format nil "~A.spv" name) (loop for i below n collect (aref (rss-words *rs*) i)))
           (incf *modules*)
           (format t "~A ~D words~:[~; (~D not translated)~]~%" name n (> (rss-failures *rs*) 0) (rss-failures *rs*))))))

(defun vp-program (insns &optional (start 0))
  (let ((prog (make-array 2176 :element-type '(unsigned-byte 32) :initial-element 0)))
    (loop for i in insns for s from start
          do (dotimes (k 4) (setf (aref prog (+ (* 4 s) k)) (ldb (byte 32 (* 32 (- 3 k))) i))))
    prog))

(defun vp-module (name insns &optional (start 0) allow-refuse)
  (rsx-vp-translate *rs* (vp-program insns start) start)
  (write-module name allow-refuse))

(defun fp-module (name slots &optional (address #x20000) allow-refuse)
  (loop for w in (isa.rsx::fp-memory-words slots) for a from address by 4 do (mem-write 32 a w))
  (rsx-fp-translate *rs* address)
  (write-module name allow-refuse))

;;; vertex programs: each vector operation, each scalar operation (writing o[0], end)
(let ((s0 (isa.rsx::vp-src-bits :input 0)) (s1 (isa.rsx::vp-src-bits :const 0 :swz "yzwx"))
      (s2 (isa.rsx::vp-src-bits :temp 1 :neg t)))
  (dolist (i (isa-insn-list 'isa.rsx::rsx-vpv))
    (vp-module (format nil "vp-~(~A~)" (insn-name i))
               (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :dtmp 1 :src0 s0 :isrc 2)
                     (isa.rsx::vp-assemble :vec (insn-name i) :vres t :dst 0 :src0 s0 :isrc 3 :src1 s1 :csrc 7
                                           :src2 s2 :end t))))
  (dolist (i (isa-insn-list 'isa.rsx::rsx-vps))
    (unless (member (insn-name i) '(isa.rsx::sbra isa.rsx::sbri isa.rsx::scal isa.rsx::scli isa.rsx::sret
                                    isa.rsx::sbrb isa.rsx::sclb))
      (vp-module (format nil "vp-~(~A~)" (insn-name i))
                 (list (isa.rsx::vp-assemble :sca (insn-name i) :vres nil :dst 0 :smask "xyzw" :src2 s0 :isrc 1
                                             :end t))
                 0 (member (insn-name i) '(isa.rsx::spsh isa.rsx::spop))))))

;;; vertex: relative constants, saturation, conditional writes, clip planes and the output mask
(setf (rsk-clip-control (rss-key *rs*)) #x210021 (rsk-output-mask (rss-key *rs*)) #x3FFFFF)
(vp-module "vp-modifiers"
           (list (isa.rsx::vp-assemble :vec 'isa.rsx::varl :dtmp 1 :src0 (isa.rsx::vp-src-bits :input 0) :vmask "x")
                 (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :dtmp 63 :src0 (isa.rsx::vp-src-bits :input 0 :swz "w"))
                 (isa.rsx::vp-assemble :vec 'isa.rsx::vmul :vres t :dst 5 :dtmp 2 :sat t :src0 (isa.rsx::vp-src-bits :const 0)
                                       :csrc 4 :icst t :ars 1 :src1 (isa.rsx::vp-src-bits :input 0) :abs1 t)
                 (isa.rsx::vp-assemble :vec 'isa.rsx::vadd :vres t :dst 0 :cct t :cond 4 :csw "xxyy"
                                       :src0 (isa.rsx::vp-src-bits :temp 2) :src2 (isa.rsx::vp-src-bits :const 0) :csrc 500
                                       :end t)))
(setf (rsk-clip-control (rss-key *rs*)) 0 (rsk-output-mask (rss-key *rs*)) #xFFFFFFFF)

;;; vertex: branches, calls, static branches (the dispatcher)
(vp-module "vp-flow"
           (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :dtmp 0 :src0 (isa.rsx::vp-src-bits :const 0) :sca 'isa.rsx::scal
                                       :target 6)
                 (isa.rsx::vp-assemble :vec 'isa.rsx::vadd :dtmp 0 :src0 (isa.rsx::vp-src-bits :temp 0)
                                       :src2 (isa.rsx::vp-src-bits :const 0 :neg t) :csrc 1)
                 (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :src0 (isa.rsx::vp-src-bits :temp 0) :sca 'isa.rsx::sbri
                                       :target 1 :cond 4 :csw "x")
                 (isa.rsx::vp-assemble :sca 'isa.rsx::sbrb :target 5 :src2 (logior (ash 3 2) (ash 1 7)))
                 (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :src0 (isa.rsx::vp-src-bits :temp 1))
                 (isa.rsx::vp-assemble :vec 'isa.rsx::vadd :vres t :dst 0 :src0 (isa.rsx::vp-src-bits :temp 0)
                                       :src2 (isa.rsx::vp-src-bits :temp 1) :end t)
                 (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :dtmp 1 :src0 (isa.rsx::vp-src-bits :const 0) :csrc 2
                                       :sca 'isa.rsx::sret)))

;;; fragment programs: each operation (sources: an input, a constant, a half register)
(dolist (i (isa-insn-list 'isa.rsx::rsx-fp))
  (unless (member (insn-name i) '(isa.rsx::ife isa.rsx::loop isa.rsx::rep isa.rsx::brk isa.rsx::ret))
    (fp-module (format nil "fp-~(~A~)" (insn-name i))
               (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 3 :half t :src0 (isa.rsx::fp-src-bits :input 0) :attr 2)
                     (isa.rsx::fp-assemble (insn-name i) :dst 0 :src0 (isa.rsx::fp-src-bits :input 0 :swz "yxwz") :attr 4
                                           :src1 (isa.rsx::fp-src-bits :const 0) :src2 (isa.rsx::fp-src-bits :temp 3 :half t)
                                           :tex 2 :end t)
                     (isa.rsx::fp-constant 0.5 2.0 -1.0 4.0))
               #x20000 (member (insn-name i) '(isa.rsx::cal isa.rsx::texbem isa.rsx::txpbem
                                               isa.rsx::bemlum isa.rsx::timeswtex)))))

;;; fragment: precisions, scale, conditions, half outputs, R/H aliasing, depth export
(setf (rsk-shader-control (rss-key *rs*)) #x0E)
(fp-module "fp-precision"
           (list (isa.rsx::fp-assemble 'isa.rsx::mad :dst 1 :prec 2 :scale 6 :setcc t :src0 (isa.rsx::fp-src-bits :input 0)
                                       :attr 1 :src1 (isa.rsx::fp-src-bits :input 0 :neg t) :p1 3 :abs1 t
                                       :src2 (isa.rsx::fp-src-bits :temp 1) :p2 4)
                 (isa.rsx::fp-assemble 'isa.rsx::add :dst 0 :half t :mask "xw" :cond "lt eq" :csw "wzyx"
                                       :src0 (isa.rsx::fp-src-bits :temp 1) :src1 (isa.rsx::fp-src-bits :temp 0 :half t))
                 (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :src0 (isa.rsx::fp-src-bits :temp 0 :neg t) :p0 1 :abs0 t
                                       :mask "y" :prec 1)
                 (isa.rsx::fp-assemble 'isa.rsx::mov :dst 1 :half t :sat t :src0 (isa.rsx::fp-src-bits :input 0) :persp t
                                       :attr 6 :end t)))
(setf (rsk-shader-control (rss-key *rs*)) #x40)

;;; fragment: structured control flow, kills, an indexed input
(fp-module "fp-flow"
           (list (isa.rsx::fp-assemble 'isa.rsx::loop :count 3 :start 0 :step 1 :endo 6)
                 (isa.rsx::fp-assemble 'isa.rsx::add :dst 0 :src0 (isa.rsx::fp-src-bits :temp 0)
                                       :src1 (isa.rsx::fp-src-bits :input 0) :idx t :areg 1)
                 (isa.rsx::fp-assemble 'isa.rsx::mov :nodst t :setcc t :src0 (isa.rsx::fp-src-bits :temp 0 :neg t))
                 (isa.rsx::fp-assemble 'isa.rsx::brk :cond "lt" :csw "x")
                 (isa.rsx::fp-assemble 'isa.rsx::ife :cond "gt" :else 5 :endo 6)
                 (isa.rsx::fp-assemble 'isa.rsx::kil :cond "eq")
                 (isa.rsx::fp-assemble 'isa.rsx::ife :cond "lt" :else 8 :endo 10)
                 (isa.rsx::fp-assemble 'isa.rsx::ret :cond "gt")
                 (isa.rsx::fp-assemble 'isa.rsx::mov :dst 1 :src0 (isa.rsx::fp-src-bits :const 0))
                 (isa.rsx::fp-constant 1.0 1.0 1.0 1.0)
                 (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :src0 (isa.rsx::fp-src-bits :temp 1) :end t)))

;;; fragment: two-sided colours, flat shading, four targets, alpha test, window origin, 16-bit exports
(let ((k (rss-key *rs*)))
  (setf (rsk-two-side k) 1 (rsk-flat k) 1 (rsk-targets k) 4 (rsk-alpha-test k) 1 (rsk-alpha-func k) 4
        (rsk-window-origin k) 1 (rsk-shader-control k) 0)
  (fp-module "fp-state"
             (list (isa.rsx::fp-assemble 'isa.rsx::mul :dst 0 :half t :src0 (isa.rsx::fp-src-bits :input 0) :attr 1
                                         :src1 (isa.rsx::fp-src-bits :input 0) :attr 1)
                   (isa.rsx::fp-assemble 'isa.rsx::add :dst 4 :half t :src0 (isa.rsx::fp-src-bits :input 0) :attr 0
                                         :src1 (isa.rsx::fp-src-bits :input 0) :end t)))
  (setf (rsk-two-side k) 0 (rsk-flat k) 0 (rsk-targets k) 1 (rsk-alpha-test k) 0 (rsk-alpha-func k) 7
        (rsk-window-origin k) 0 (rsk-shader-control k) #x40))

;;; fragment: textures of every kind, the texture layer's format work, each sampling form
(let ((k (rss-key *rs*)))
  (dotimes (u 6) (setf (aref (rsk-tex-kind k) u) u))
  (setf (aref (rsk-tex-control k) 1) #x3FFF)
  (fp-module "fp-textures"
             (append (loop for u below 6
                           append (list (isa.rsx::fp-assemble 'isa.rsx::tex :dst u :tex u :attr 4
                                                              :src0 (isa.rsx::fp-src-bits :input 0))
                                        (isa.rsx::fp-assemble 'isa.rsx::txp :dst u :tex u :attr 5 :bx2 t
                                                              :src0 (isa.rsx::fp-src-bits :input 0))
                                        (isa.rsx::fp-assemble 'isa.rsx::txb :dst u :tex u :attr 5
                                                              :src0 (isa.rsx::fp-src-bits :input 0)
                                                              :src1 (isa.rsx::fp-src-bits :temp 0 :swz "w"))
                                        (isa.rsx::fp-assemble 'isa.rsx::txl :dst u :tex u :attr 5
                                                              :src0 (isa.rsx::fp-src-bits :input 0)
                                                              :src1 (isa.rsx::fp-src-bits :temp 0 :swz "w"))))
                     (list (isa.rsx::fp-assemble 'isa.rsx::txd :dst 7 :tex 2 :attr 6 :src0 (isa.rsx::fp-src-bits :input 0)
                                                 :src1 (isa.rsx::fp-src-bits :temp 1) :src2 (isa.rsx::fp-src-bits :temp 2)
                                                 :end t))))
  (dotimes (u 16) (setf (aref (rsk-tex-kind k) u) 1 (aref (rsk-tex-control k) u) 0)))

;;; GTA SA's programs
(dolist (p isa.rsx::*gta-vps*)
  (destructuring-bind (name start &rest words) p
    (let ((prog (make-array 2176 :element-type '(unsigned-byte 32) :initial-element 0)))
      (loop for w in words for i from (* 4 start) do (setf (aref prog i) w))
      (rsx-vp-translate *rs* prog start)
      (write-module (subseq name 0 7)))))
(dolist (p isa.rsx::*gta-fps*)
  (destructuring-bind (name address &rest words) p
    (loop for w in words for a from address by 4 do (mem-write 32 a w))
    (rsx-fp-translate *rs* address)
    (format t "  constants at slots~{ ~D~}~%" (loop for i below (rss-const-count *rs*) collect (aref (rss-const-slot *rs*) i)))
    (write-module (subseq name 0 7))))
(format t "~D modules~%" *modules*)
