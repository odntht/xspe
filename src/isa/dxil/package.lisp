;;;; package.lisp - the ISA.DXIL package: DXIL shader ISA, semantics, cost, bitcode emitter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.dxil
  (:use :cl :core)
  (:export
    #:defdxil #:dxil-eval #:dxil-sem-lambda #:define-dxil-fn
    #:dxil-type #:dxil-type-bits #:dxil-comp #:dxil-llvm-type
    #:dxil-find-inst #:dxil-inst-list #:dxil-decode #:dxil-encode-key #:dxil-inst-key
    #:dxil-either #:dxil-ulp #:dxil-inexact
    #:*dxil-fenv* #:*dxil-default-fenv* #:*dxil-inst-list*
    #:dxil-op-class #:dxil-op-cost #:dxil-op-cost-units
    #:dxil-module #:make-dxil-module #:dxil-finish #:dxil-bytes
    #:dxm-out #:dxm-out-len #:dxm-stage #:dxm-overflow #:dxm-viewid-vals #:dxm-term-n
    #:+dxil-stage-cs+ #:+dxil-stage-vs+ #:+dxil-stage-ps+
    #:+dxil-sem-texcoord+ #:+dxil-sem-sv-position+ #:+dxil-sem-color+ #:+dxil-sem-sv-target+
    #:+dxil-sem-sv-depth+ #:+dxil-sem-sv-isfrontface+ #:+dxil-sem-sv-clipdistance+
    #:+dxil-sem-psize+ #:+dxil-sem-sv-vertexid+ #:+dxil-sem-sv-instanceid+
    #:+dxil-res-srv+ #:+dxil-res-uav+ #:+dxil-res-cbv+ #:+dxil-res-smp+
    #:+dxil-shape-tex1d+ #:+dxil-shape-tex2d+ #:+dxil-shape-tex3d+ #:+dxil-shape-texcube+
    #:+dxil-shape-tex2darray+
    #:+ty-i1+ #:+ty-i8+ #:+ty-i32+ #:+ty-i64+ #:+ty-f32+ #:+ty-f32-ptr+ #:+ty-i32-ptr+
    #:+dxil-cty-default+ #:+dxil-cty-f32+ #:+dxil-cty-u32+ #:+dxil-cty-i32+
    #:+dxil-elem-f32+ #:+dxil-elem-i32+ #:+dxil-elem-u32+
    #:dxil-init-stage #:dxil-add-sig-in #:dxil-add-sig-out #:dxil-set-uses-i64
    #:dxil-set-sig-in-cty #:dxil-set-sig-out-cty #:dxil-set-viewid #:dxil-set-viewid-arr
    #:dxil-add-res #:dxil-emit-create-handle #:dxil-emit-cbuf-load
    #:dxil-emit-sample #:dxil-emit-sample-bias #:dxil-emit-sample-level
    #:dxil-emit-sample-grad #:dxil-emit-sample-cmp #:dxil-emit-sample-cmplz
    #:dxil-emit-texture-load #:dxil-emit-texture-load-i32 #:dxil-emit-get-dimensions
    #:dxil-emit-texture-gather #:dxil-emit-texture-gather-i32 #:dxil-emit-texture-gather-cmp
    #:dxil-emit-discard #:dxil-emit-derivx #:dxil-emit-derivy
    #:dxil-emit-wave-get-lane-index #:dxil-emit-quad-read-lane-at #:dxil-emit-quad-op
    #:dxil-emit-load-input #:dxil-emit-load-input-i32
    #:dxil-emit-store-output #:dxil-emit-store-output-i32
    #:dxil-emit-alloca #:dxil-emit-alloca-local #:dxil-emit-gep-local #:dxil-emit-load #:dxil-emit-store
    #:dxil-emit-br #:dxil-emit-br-cond #:dxil-emit-ret-void #:dxil-begin-block
    #:dxil-patch-arg
    #:dxil-emit-extractval #:dxil-emit-dxop1
    #:dxil-const-i32 #:dxil-const-f32 #:dxil-const-i1 #:dxil-const-i8 #:dxil-const-i64 #:dxil-const-undef
    #:dxil-emit-uav-load #:dxil-emit-uav-load-vref #:dxil-emit-uav-load-handle
    #:dxil-emit-uav-store #:dxil-emit-uav-store-vref #:dxil-emit-uav-store-handle
    #:dxil-emit-barrier
    #:dxil-emit-atomic-binop #:dxil-emit-atomic-cas
    #:dxil-emit-thread-id #:dxil-emit-group-id #:dxil-emit-thread-id-in-group
    #:dxil-emit-inst
    #:dxil-emit-binop #:dxil-emit-cmp2 #:dxil-emit-select #:dxil-emit-cast
    #:dxil-space-read #:dxil-space-write #:dxil-barrier
    #:*dxil-quad-lane* #:*dxil-quad-vals* #:dxil-quad-deriv
    #:*dxil-inputs* #:*dxil-outputs* #:*dxil-discarded*
    #:*dxil-thread-id* #:*dxil-group-id* #:*dxil-group-thread-id* #:*dxil-flat-thread-id*
    #:*dxil-tex-dims* #:*dxil-texels*
    #:dxil-pack-v4 #:dxil-lane32 #:dxil-tex-set-dims #:dxil-tex-set-texel))
