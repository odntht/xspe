;;;; gxp.lisp - a GXP program (SceGxmProgram) in guest memory: its header and its parameters.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A GXP is the container a shader compiler makes for one USSE program
;;;; (src/isa/usse: its code); a game keeps it in its memory and gives
;;;; sceGxm its address. The header's words, little-endian, and an offset
;;;; field counts from its own address [SCARLETNX src/vita/gpu/gxp.h, after
;;;; Vita3K's gxm/include/gxm/types.h]:
;;;;
;;;;    0 "GXP\0"   8 the size in bytes   20 flags (bit 0 a fragment program,
;;;;   3 it discards, 4 it writes its depth, 6 it reads the native colour, 7
;;;;   it reads its pixel's colour)   36 the parameter count   40 the
;;;;   parameters' offset   100 the default uniform buffer's 32-bit words
;;;;
;;;; A parameter is 16 bytes: its name's offset (signed, from the
;;;; parameter), its category (bits 0..3 of byte 4: attribute 0, uniform 1,
;;;; sampler 2, auxiliary surface 3, uniform buffer 4) and type (bits 4..7:
;;;; F32 F16 C10 U32 S32 U16 S16 U8 S8 aggregate), its component count (bits
;;;; 0..3 of byte 5) and container (bits 4..7: a uniform buffer 0..13, 14
;;;; the default one, 15 the textures), its semantic (byte 6) and semantic
;;;; index (byte 7), its array size (+8) and its resource index (+12: a
;;;; uniform's first 32-bit word in its buffer, an attribute's first
;;;; primary attribute register, a sampler's texture unit)
;;;; [VITAHEADERS psp2/gxm.h, SceGxmParameterCategory, SceGxmParameterType].
;;;;
;;;; Two things here are this machine's contract with the programs'
;;;; translation (src/isel/ussespv*.lisp) and its presenter (src/isel/gxmvk*.lisp):
;;;;
;;;;   attribute locations  the vertex input location of an attribute
;;;;                        parameter is its rank among the GXP's attribute
;;;;                        parameters (GXP-ATTRIBUTE-LOCATION), what a
;;;;                        vertex program's SceGxmVertexAttribute names by its
;;;;                        register (its resource index)
;;;;   container words      a uniform buffer's size is the end of the last
;;;;                        uniform in it (GXP-CONTAINER-WORDS), the words
;;;;                        sceGxmSetUniformDataF lays out (GXP-PARAM-WORDS)

(in-package :isa.gxm)

(defconstant +gxp-magic+ #x00505847)        ; "GXP\0"
(defconstant +gxp-flag-fragment+ 1)
(defconstant +gxp-flag-discard+ 8)
(defconstant +gxp-flag-depth+ 16)
(defconstant +gxp-flag-native-color+ 64)
(defconstant +gxp-flag-frag-color+ 128)
(defconstant +gxp-default-container+ 14)
(defconstant +gxp-texture-container+ 15)

(defmacro gxp-word (gxp offset) `(mem-read 32 (wrap 32 (+ ,gxp ,offset)) :le))

(defun gxp-p (gxp)
  "1 when a GXP is at GXP"
  (declare (type u32 gxp))
  (if (and (/= gxp 0) (= (gxp-word gxp 0) +gxp-magic+)) 1 0))

(defun gxp-flags (gxp) (declare (type u32 gxp)) (gxp-word gxp 20))
(defun gxp-size (gxp) (declare (type u32 gxp)) (gxp-word gxp 8))
(defun gxp-fragment-p (gxp) (declare (type u32 gxp)) (logand (gxp-flags gxp) 1))
(defun gxp-param-count (gxp) (declare (type u32 gxp)) (gxp-word gxp 36))
(defun gxp-default-uniform-words (gxp) (declare (type u32 gxp)) (gxp-word gxp 100))

(defun gxp-param (gxp i)
  "the address of parameter I"
  (declare (type u32 gxp i))
  (wrap 32 (+ gxp 40 (gxp-word gxp 40) (* 16 i))))

(defun gxp-param-name (q)
  "the address of parameter Q's name (a C string)"
  (declare (type u32 q))
  (wrap 32 (+ q (mem-read 32 q :le))))

(defun gxp-param-category (q) (declare (type u32 q)) (ldb (byte 4 0) (mem-read 8 (+ q 4))))
(defun gxp-param-type (q) (declare (type u32 q)) (ldb (byte 4 4) (mem-read 8 (+ q 4))))
(defun gxp-param-components (q) (declare (type u32 q)) (ldb (byte 4 0) (mem-read 8 (+ q 5))))
(defun gxp-param-container (q) (declare (type u32 q)) (ldb (byte 4 4) (mem-read 8 (+ q 5))))
(defun gxp-param-semantic (q) (declare (type u32 q)) (mem-read 8 (+ q 6)))
(defun gxp-param-semantic-index (q) (declare (type u32 q)) (mem-read 8 (+ q 7)))
(defun gxp-param-array-size (q) (declare (type u32 q)) (mem-read 32 (+ q 8) :le))
(defun gxp-param-resource (q) (declare (type u32 q)) (mem-read 32 (+ q 12) :le))

(defun gxp-type-bytes (type)
  "the bytes of one component of parameter TYPE"
  (declare (type u32 type))
  (case type ((1 2 5 6) 2) ((7 8) 1) (otherwise 4)))

(defun gxp-param-words (q)
  "the 32-bit words uniform parameter Q takes in its buffer: a scalar or a scalar array one word an
   element, one vector its components packed, an array of vectors each element aligned to 8 bytes
   (floats) or 4 (integers), as sceGxmSetUniformDataF writes them [SCARLETNX src/vita/hle/gxm.c]"
  (declare (type u32 q))
  (let* ((type (gxp-param-type q)) (size (gxp-type-bytes type)) (n (max 1 (gxp-param-components q)))
         (count (max 1 (gxp-param-array-size q))))
    (declare (type u32 type size n count))
    (cond ((= n 1) count)
          ((= count 1) (ceiling (* n size) 4))
          (t (let ((e (* n size)))
               (declare (type u32 e))
               (* count (floor (if (or (= type 0) (= type 1)) (logand (+ e 7) (lognot 7)) (logand (+ e 3) (lognot 3)))
                               4)))))))

(defun gxp-container-words (gxp c)
  "the 32-bit words of uniform buffer C (0..13, 14 the default) the program reads: the end of its
   last uniform"
  (declare (type u32 gxp c))
  (let ((end (if (= c +gxp-default-container+) (gxp-default-uniform-words gxp) 0)))
    (declare (type u32 end))
    (dotimes (i (min 1024 (gxp-param-count gxp)))
      (let ((q (gxp-param gxp i)))
        (when (and (= (gxp-param-category q) 1) (= (gxp-param-container q) c))
          (setq end (max end (+ (gxp-param-resource q) (gxp-param-words q)))))))
    end))

(defun gxm-gxp-container-words (gxp c)
  "the 32-bit words of uniform buffer C (0..14) the GXP needs: its container table's size (offsets
   144/148) or its uniforms' reach, whichever is more"
  (declare (type u32 gxp c))
  (let ((table (wrap 32 (+ gxp 148 (gxp-word gxp 148))))
        (size 0))
    (declare (type u32 table size))
    (dotimes (i (min (gxp-word gxp 144) 64))
      (let ((entry (wrap 32 (+ table (* 8 i)))))
        (declare (type u32 entry))
        (when (= (mem-read 16 entry :le) c)
          (setq size (mem-read 16 (wrap 32 (+ entry 6)) :le))
          (return))))
    (max (gxp-container-words gxp c) size)))

(defun gxp-attribute-location (gxp register)
  "the vertex input location of the attribute whose resource index is REGISTER: its rank among the
   program's attribute parameters, #xFFFFFFFF when it has none there"
  (declare (type u32 gxp register))
  (let ((rank 0) (found #xFFFFFFFF))
    (declare (type u32 rank found))
    (dotimes (i (min 1024 (gxp-param-count gxp)))
      (let ((q (gxp-param gxp i)))
        (when (= (gxp-param-category q) 0)
          (when (and (= found #xFFFFFFFF) (= (gxp-param-resource q) register)) (setq found rank))
          (setq rank (+ rank 1)))))
    found))
