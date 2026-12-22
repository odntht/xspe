;;;; rastergrv.lisp - the RSX's vertex and fragment programs as grv graphs (rsxgrv.lisp), for the host's code: the CPU's lanes (src/present/swlanes.lisp), the AMD GPU's kernels (src/present/am3d.lisp) and the Adreno's ir3 (src/present/a8raster.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; raster.lisp runs each vertex on VP-RUN and each fragment on FP-RUN. Where the build has the CPU back end
;;;; (src/isel/files.cmake: XSPE_GRVX64), swlanes.lisp compiles a draw's programs and runs them on the
;;;; rasterizer's lanes; on an AMD GPU (XSPE_GPU=amdgpu), am3d.lisp compiles the fragment program into its
;;;; draw kernels; on an Adreno (XSPE_GPU=adreno), a8raster.lisp into ir3, WPOS.w from the clip w it gives
;;;; (*GRV-FP-POSITION-W*, rsxgrv.lisp's *RSXGRV-WPOS-W-INPUT*). These are their hooks (src/present/swshade.lisp's),
;;;; the RSX's programs:
;;;;   fragment   RSXGRV-FP-GRAPH, its identity RSXGRV-FP-HASH of its slots and SET_SHADER_CONTROL, its
;;;;              constants bank 1 (RSXGRV-FP-CONSTANTS); its inputs as FP-RUN's in raster.lisp: WPOS (0)
;;;;              the window position, attributes 1 to 13 by PS3SW-ATTR-VARYING (the back colours on a back
;;;;              face of a two-sided draw), the facing (14); depth written with SET_SHADER_CONTROL #x0E; a
;;;;              refusal said with the translator's reason (*RSXGRV-WHY*) and the shader control
;;;;   vertex     RSXGRV-VP-GRAPH, its identity RSXGRV-VP-HASH of its slots, start and VP-RUN's limit, its
;;;;              constants bank 0 (RSXGRV-VP-CONSTANTS), its inputs as VP-RUN's (PS3SW-VERTEX-INPUTS), the
;;;;              transform branch bits its parameter word 0
;;;; A program the translator or the back end refuses runs on the RSX's interpreter, as before: it stays the
;;;; reference (swlanes.lisp's *SWL-ON* 0: always).

(in-package :sys.ps3.present)

(defun present::present-grv-vp-hash ()
  (when (and (/= *ps3sw-prog-serial* 0)
             (= *ps3sw-prog-serial* *ps3sw-vp-hash-serial*)
             (= *ps3sw-vp-start* *ps3sw-vp-hash-start*))
    (return-from present::present-grv-vp-hash *ps3sw-vp-hash-val*))
  (let* ((h (isel::rsxgrv-vp-hash *ps3sw-program* *ps3sw-vp-start* +ps3sw-vp-limit+))
         (v (if (= h 0) 1 h)))
    (declare (type u64 h v))
    (setq *ps3sw-vp-hash-serial* *ps3sw-prog-serial*
          *ps3sw-vp-hash-start* *ps3sw-vp-start*
          *ps3sw-vp-hash-val* v)
    v))

(defun present::present-grv-vp-graph ()
  (isel::rsxgrv-vp-graph *ps3sw-program* *ps3sw-vp-start* +ps3sw-vp-limit+))

(defun present::present-grv-vp-constants (banks)
  (declare (type (simple-array u32 (4096)) banks))
  (isel::rsxgrv-vp-constants *ps3sw-constants* banks)
  nil)

(defun present::present-grv-vp-inputs (gfx sh v)
  (declare (type gfx gfx) (type shade sh) (type u32 v))
  (ps3sw-vertex-inputs gfx sh v))

(defun present::present-grv-vp-prepare-inputs (gfx mask)
  (declare (type gfx gfx) (type u32 mask))
  (ps3sw-prepare-vp-inputs gfx mask))

(defun present::present-grv-vp-inputs-fast (gfx sh v)
  (declare (type gfx gfx) (type shade sh) (type u32 v))
  (ps3sw-vertex-inputs-fast gfx sh v))

(defun present::present-grv-vp-param ()
  *ps3sw-branch-bits*)

(defun present::present-grv-fp-hash ()
  (if (= *ps3sw-fp* 0)
      0
      (let ((h (isel::rsxgrv-fp-hash *ps3sw-fp* (ps3sw-fp-control))))
        (declare (type u64 h))
        (if (= h 0) 1 h))))

(defun present::present-grv-fp-graph ()
  ;; WPOS.w from the host's input where it gives only that (the Adreno's clip w), else WPOS whole
  (setq isel::*rsxgrv-wpos-w-input* present::*grv-fp-position-w*)
  (let ((g (isel::rsxgrv-fp-graph *ps3sw-fp* (ps3sw-fp-control))))
    (declare (type u32 g))
    (setq isel::*rsxgrv-wpos-w-input* 0)
    g))

(defun present::present-grv-fp-constants (banks)
  (declare (type (simple-array u32 (4096)) banks))
  (isel::rsxgrv-fp-constants *ps3sw-fp* banks)
  nil)

(defun present::present-grv-fp-input (input back)
  (declare (type u32 input back))
  (case input
    (0 present::+grv-in-position+)
    (14 present::+grv-in-facing+)
    (otherwise (ps3sw-attr-varying input (if (and (= *ps3sw-two-side* 1) (= back 1)) 1 0)))))

(defun present::present-grv-fp-writes-depth ()
  (if (logtest *ps3sw-control* #x0E) 1 0))

(defun present::present-grv-fp-refusal ()
  (host-write-string "rsxgrv why ") (host-write-udec isel::*rsxgrv-why*)
  (host-write-string "; control ") (host-write-hex *ps3sw-control* 8)
  nil)
