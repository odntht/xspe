;;;; layout.lisp - host 64-bit C ABI sizes, alignments and member offsets of Direct3D 12 types.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Computes C struct and union layouts for every D3D12/DXGI type in
;;;; gen/structs.lisp under the 64-bit DirectX-Headers ABI (Windows x64 LLP64
;;;; and Linux/FreeBSD/macOS LP64 via wsl/winadapter.h, where
;;;; LONG/DWORD/BOOL/HRESULT and all enums are 32-bit, SIZE_T, pointers, and
;;;; COM interface handles are 64-bit, and WCHAR is wchar_t: 2 bytes on
;;;; Windows, 4 bytes under wsl/stubs/basetsd.h on LP64 POSIX hosts [DXHEADERS]).
;;;;
;;;; Anonymous nested unions and structs (emitted with member name "") have
;;;; their members hoisted into the enclosing struct's layout list at their
;;;; true offsets so (dx12-offsetof "D3D12_CLEAR_VALUE" "Color") and
;;;; (dx12-offsetof "D3D12_RESOURCE_BARRIER" "Transition") match offsetof().
;;;;
;;;; tests/isa/dx12/layout.lisp verifies every non-anonymous struct against cc
;;;; and the real directx/d3d12.h.

(in-package :isa.dx12)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defparameter *dx12-c-scalars*
    '(("char" 1) ("int8_t" 1) ("uint8_t" 1) ("int16_t" 2) ("uint16_t" 2)
      ("wchar_t" nil) ("int" 4) ("int32_t" 4) ("uint32_t" 4) ("float" 4)
      ("int64_t" 8) ("uint64_t" 8) ("double" 8) ("size_t" 8) ("void*" 8))
    "C scalar types and their size (= alignment) on 64-bit targets; nil uses host wchar_t width")

  (defun dx12-wchar-bytes ()
    "width in bytes (= alignment) of wchar_t/WCHAR on the host C ABI:
     2 on Windows (<windows.h>), 4 under wsl/winadapter.h on LP64 POSIX hosts"
    (if (eq (getf (core::find-model 'core::build nil) :os) :win32) 2 4))

  (defun dx12-dim (d)
    (if (integerp d) d (dx12-find-value d)))

  (defun dx12-round-up (x a) (* a (ceiling x a)))

  (defun dx12-type-layout (name)
    "-> size, alignment of the C type NAME (not a pointer)"
    (let ((c (assoc name *dx12-c-scalars* :test #'string=)))
      (if c
          (let ((sz (or (second c) (dx12-wchar-bytes))))
            (values sz sz))
          (let ((ty (dx12-find-type name)))
            (ecase (dx12t-kind ty)
              (:handle (values 8 8))
              ((:enum :bitmask) (let ((n (floor (dx12t-base ty) 8))) (values n n)))
              (:basetype (dx12-type-layout (dx12t-base ty)))
              ((:struct :union :desc) (let ((l (dx12-layout ty))) (values (first l) (second l)))))))))

  (defun dx12-member-layout (m)
    "-> size, alignment of member M (its array dimensions included)"
    (multiple-value-bind (size align)
        (if (> (dx12m-ptr m) 0) (values 8 8) (dx12-type-layout (dx12m-type m)))
      (dolist (d (dx12m-array m))
        (setq size (* size (dx12-dim d))))
      (values size align)))

  (defun dx12-hoist-anon (entries sub-ty base-off)
    "prepend hoisted members of anonymous nested struct/union SUB-TY at BASE-OFF onto ENTRIES"
    (let ((sub-layout (dx12-layout sub-ty)))
      (dolist (e (third sub-layout) entries)
        (let ((shifted (if (fourth e)
                           (list (first e) (+ base-off (second e)) (third e) (fourth e) (fifth e))
                           (list (first e) (+ base-off (second e)) (third e)))))
          (push shifted entries)))))

  (defun dx12-layout (ty)
    "(size align ((member-name offset size [bitpos bitwidth]) ...)) of a struct or union"
    (let ((ty (if (dx12-type-p ty) ty (dx12-find-type ty))))
      (or (dx12t-layout ty)
          (setf (dx12t-layout ty)
                (let ((off 0) (size 0) (align 1) (entries nil)
                      (bitpos nil) (bit-unit 0))
                  (dolist (m (dx12t-members ty))
                    (multiple-value-bind (msize malign) (dx12-member-layout m)
                      (setq align (max align malign))
                      (cond
                        ((eq (dx12t-kind ty) :union)
                         (if (string= (dx12m-name m) "")
                             (setq entries (dx12-hoist-anon entries (dx12-find-type (dx12m-type m)) 0))
                             (push (list (dx12m-name m) 0 msize) entries))
                         (setq size (max size msize)))
                        ((dx12m-bits m)
                         (when (or (null bitpos)
                                   (/= msize bit-unit)
                                   (> (+ bitpos (dx12m-bits m)) (* 8 msize)))
                           (when bitpos (setq off (+ off bit-unit)))
                           (setq off (dx12-round-up off malign)
                                 bitpos 0
                                 bit-unit msize))
                         (push (list (dx12m-name m) off msize bitpos (dx12m-bits m)) entries)
                         (setq bitpos (+ bitpos (dx12m-bits m))
                               size (+ off msize)))
                        (t
                         (when bitpos (setq off size bitpos nil bit-unit 0))
                         (setq off (dx12-round-up off malign))
                         (if (string= (dx12m-name m) "")
                             (setq entries (dx12-hoist-anon entries (dx12-find-type (dx12m-type m)) off))
                             (push (list (dx12m-name m) off msize) entries))
                         (setq off (+ off msize) size off)))))
                  (list (dx12-round-up size align) align (nreverse entries)))))))

  (defun dx12-member-offset (ty name)
    (let* ((ty (if (dx12-type-p ty) ty (dx12-find-type ty)))
           (key (dx12-key name))
           (nkey (dx12-key-norm name))
           (entries (third (dx12-layout ty)))
           (e (or (find key entries :key (lambda (x) (dx12-key (first x))) :test #'string=)
                  (find nkey entries :key (lambda (x) (dx12-key-norm (first x))) :test #'string=))))
      (unless e
        (error "~A has no member ~A (known: ~{~A~^, ~})"
               (dx12t-name ty) name (mapcar #'first entries)))
      (second e))))

(defmacro dx12-sizeof (type)
  "the host 64-bit size in bytes of the Direct3D 12 / DXGI type TYPE"
  (nth-value 0 (dx12-type-layout (dx12t-name (dx12-find-type type)))))

(defmacro dx12-offsetof (type member)
  "the offset in bytes of MEMBER (name or keyword, e.g. :min-depth) in TYPE"
  (dx12-member-offset type member))

;; ---- C99 bridge descriptor layouts (tools/ctil/resolute/dx12/dx12.h) ----

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defmacro dx12-desc-struct (name &rest members)
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (let ((ty (make-dx12-type :name ,name :kind :desc
                                 :header "resolute/dx12/dx12.h"
                                 :members (mapcar #'dx12-parse-member ',members))))
         ;; Registered in *dx12-types* for dx12-sizeof/dx12-offsetof/dx12-resolve,
         ;; intentionally excluded from *dx12-type-list* so the IDL golden registry stays exact.
         (setf (gethash (dx12-key ,name) *dx12-types*) ty))
       nil)))

(dx12-desc-struct "Dx12Viewport"
  ("top_left_x" "float")
  ("top_left_y" "float")
  ("width" "float")
  ("height" "float")
  ("min_depth" "float")
  ("max_depth" "float"))

(dx12-desc-struct "Dx12Rect"
  ("left" "int32_t")
  ("top" "int32_t")
  ("right" "int32_t")
  ("bottom" "int32_t"))

(dx12-desc-struct "Dx12Box"
  ("left" "uint32_t")
  ("top" "uint32_t")
  ("front" "uint32_t")
  ("right" "uint32_t")
  ("bottom" "uint32_t")
  ("back" "uint32_t"))

(dx12-desc-struct "Dx12VertexBufferView"
  ("buffer_location" "uint64_t")
  ("size_in_bytes" "uint32_t")
  ("stride_in_bytes" "uint32_t"))

(dx12-desc-struct "Dx12IndexBufferView"
  ("buffer_location" "uint64_t")
  ("size_in_bytes" "uint32_t")
  ("format" "uint32_t"))

(dx12-desc-struct "Dx12ClearValue"
  ("format" "uint32_t")
  ("color" "float" :array (4))
  ("depth" "float")
  ("stencil" "uint8_t")
  ("is_depth" "uint8_t"))

(dx12-desc-struct "Dx12InputElementDesc"
  ("semantic_name" "char" :ptr 1)
  ("semantic_index" "uint32_t")
  ("format" "uint32_t")
  ("input_slot" "uint32_t")
  ("aligned_byte_offset" "uint32_t")
  ("input_slot_class" "uint32_t")
  ("instance_data_step_rate" "uint32_t"))

(dx12-desc-struct "Dx12RtBlendDesc"
  ("blend_enable" "uint8_t")
  ("logic_op_enable" "uint8_t")
  ("src_blend" "uint32_t")
  ("dest_blend" "uint32_t")
  ("blend_op" "uint32_t")
  ("src_blend_alpha" "uint32_t")
  ("dest_blend_alpha" "uint32_t")
  ("blend_op_alpha" "uint32_t")
  ("logic_op" "uint32_t")
  ("write_mask" "uint8_t")
  ("write_mask_none" "uint8_t"))

(dx12-desc-struct "Dx12StencilOpDesc"
  ("stencil_fail_op" "uint32_t")
  ("stencil_depth_fail_op" "uint32_t")
  ("stencil_pass_op" "uint32_t")
  ("stencil_func" "uint32_t"))

(dx12-desc-struct "Dx12GraphicsPipelineDesc"
  ("root_signature" "uint64_t")
  ("vs_bytecode" "uint8_t" :ptr 1)
  ("vs_size" "uint64_t")
  ("ps_bytecode" "uint8_t" :ptr 1)
  ("ps_size" "uint64_t")
  ("input_elements" "Dx12InputElementDesc" :ptr 1)
  ("num_input_elements" "uint32_t")
  ("primitive_topology_type" "uint32_t")
  ("fill_mode" "uint32_t")
  ("cull_mode" "uint32_t")
  ("front_ccw" "uint8_t")
  ("depth_clip_disable" "uint8_t")
  ("depth_bias" "int32_t")
  ("depth_bias_clamp" "float")
  ("slope_scaled_depth_bias" "float")
  ("depth_enable" "uint8_t")
  ("depth_write" "uint8_t")
  ("depth_func" "uint32_t")
  ("stencil_enable" "uint8_t")
  ("stencil_read_mask" "uint8_t")
  ("stencil_read_mask_zero" "uint8_t")
  ("stencil_write_mask" "uint8_t")
  ("stencil_write_mask_zero" "uint8_t")
  ("front_face" "Dx12StencilOpDesc")
  ("back_face" "Dx12StencilOpDesc")
  ("alpha_to_coverage" "uint8_t")
  ("independent_blend" "uint8_t")
  ("rt_blend" "Dx12RtBlendDesc" :array (8))
  ("sample_mask" "uint32_t")
  ("num_render_targets" "uint32_t")
  ("rtv_formats" "uint32_t" :array (8))
  ("dsv_format" "uint32_t")
  ("sample_count" "uint32_t"))

(dx12-desc-struct "Dx12ComputePipelineDesc"
  ("root_signature" "uint64_t")
  ("cs_bytecode" "uint8_t" :ptr 1)
  ("cs_size" "uint64_t"))

(dx12-desc-struct "Dx12DescriptorRangeDesc"
  ("range_type" "uint32_t")
  ("num_descriptors" "uint32_t")
  ("base_shader_register" "uint32_t")
  ("register_space" "uint32_t")
  ("offset_from_table_start" "uint32_t"))

(dx12-desc-struct "Dx12RootParamDesc"
  ("parameter_type" "uint32_t")
  ("shader_visibility" "uint32_t")
  ("ranges" "Dx12DescriptorRangeDesc" :ptr 1)
  ("num_ranges" "uint32_t")
  ("shader_register" "uint32_t")
  ("register_space" "uint32_t")
  ("num_32bit_values" "uint32_t"))

(dx12-desc-struct "Dx12StaticSamplerDesc"
  ("filter" "uint32_t")
  ("address_u" "uint32_t")
  ("address_v" "uint32_t")
  ("address_w" "uint32_t")
  ("mip_lod_bias" "float")
  ("max_anisotropy" "uint32_t")
  ("comparison_func" "uint32_t")
  ("border_color" "uint32_t")
  ("min_lod" "float")
  ("max_lod" "float")
  ("shader_register" "uint32_t")
  ("register_space" "uint32_t")
  ("shader_visibility" "uint32_t"))

(dx12-desc-struct "Dx12RootSignatureDesc"
  ("parameters" "Dx12RootParamDesc" :ptr 1)
  ("num_parameters" "uint32_t")
  ("static_samplers" "Dx12StaticSamplerDesc" :ptr 1)
  ("num_static_samplers" "uint32_t")
  ("flags" "uint32_t"))

(dx12-desc-struct "Dx12SamplerDesc"
  ("filter" "uint32_t")
  ("address_u" "uint32_t")
  ("address_v" "uint32_t")
  ("address_w" "uint32_t")
  ("mip_lod_bias" "float")
  ("max_anisotropy" "uint32_t")
  ("comparison_func" "uint32_t")
  ("border_color" "float" :array (4))
  ("min_lod" "float")
  ("max_lod" "float"))

(dx12-desc-struct "Dx12TextureCopyLoc"
  ("resource" "uint64_t")
  ("is_footprint" "uint32_t")
  ("subresource_index" "uint32_t")
  ("offset" "uint64_t")
  ("format" "uint32_t")
  ("width" "uint32_t")
  ("height" "uint32_t")
  ("depth" "uint32_t")
  ("row_pitch" "uint32_t"))
