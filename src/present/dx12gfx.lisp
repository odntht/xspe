;;;; dx12gfx.lisp - guest-agnostic core:gfx + core:grv Direct3D 12 draw and compute replay layer.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Shared Direct3D 12 execution engine over abstract core:gfx state, isa.dx12 costed
;;;; op planners (dx12-op-case), canonical core:texfmt bridges, and core:grv -> grvdxil
;;;; compute shaders. Parameterized by guest format bridges / op lambdas with zero guest
;;;; ISA tokens so any guest API or GPU replays draws and compute on DX12 with no
;;;; per-pair file in src/isel/.

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun present-dx12gfx-plan-fields (fields)
    "Intern generic (section field) pairs into :isa.dx12 for dx12-state-change-plan."
    (mapcar (lambda (gf)
              (list (intern (symbol-name (first gf)) :isa.dx12)
                    (intern (symbol-name (second gf)) :isa.dx12)))
            fields)))

(defstruct (dx12gfx (:conc-name dgx-))
  (gfx (make-gfx) :type gfx)
  (clear-serial 0 :type u32) (draw-serial 0 :type u32) (pso-dirty 1 :type u1)
  (color-img 0 :type u32) (depth-img 0 :type u32)
  (root-sig 0 :type u64) (saved-root-sig 0 :type u64) (sync-gen 1 :type u64) (last-image 0 :type u32)
  (made 0 :type u32) (failed 0 :type u32) (untranslated 0 :type u32)
  (no-format 0 :type u32) (tex-decoded 0 :type u32)
  (vp-up 0 :type u32) (vp-off 0 :type u32) (fp-up 0 :type u32) (fp-off 0 :type u32)
  (vb-count 0 :type u32))

(declaim (type dx12gfx *dx12gfx*))
(defvar *dx12gfx* (make-dx12gfx))

(defun present-dx12gfx-reset (&optional (s *dx12gfx*))
  (declare (type dx12gfx s))
  (progs-disk-reset)
  (progs-async-reset)
  (setf (dgx-clear-serial s) 0 (dgx-draw-serial s) 0 (dgx-pso-dirty s) 1
        (dgx-color-img s) 0 (dgx-depth-img s) 0 (dgx-sync-gen s) 1 (dgx-last-image s) 0
        (dgx-made s) 0 (dgx-failed s) 0 (dgx-untranslated s) 0
        (dgx-no-format s) 0 (dgx-tex-decoded s) 0
        (dgx-vp-up s) 0 (dgx-vp-off s) 0 (dgx-fp-up s) 0 (dgx-fp-off s) 0
        (dgx-vb-count s) 0) 0)

(defun present-dx12gfx-open-root-sig (p cb-banks tex-units &optional (s *dx12gfx*))
  "Reset texture cache and bind a dedicated VS/PS CBV+SRV+sampler root signature on P -> root-sig handle."
  (declare (type present p) (type u32 cb-banks tex-units) (type dx12gfx s))
  (texcache-reset)
  (setf (dgx-sync-gen s) 1 (dgx-last-image s) 0)
  (multiple-value-bind (rs saved) (present-dx12-build-gfx-root-sig p cb-banks tex-units)
    (declare (type u64 rs saved))
    (setf (dgx-root-sig s) rs (dgx-saved-root-sig s) saved) rs))

(defun present-dx12gfx-close-root-sig (p &optional (s *dx12gfx*))
  "Tear down the dedicated DX12 graphics root signature and reset cached state -> 0."
  (declare (type present p) (type dx12gfx s))
  (present-dx12-gpu-teardown p (dgx-root-sig s) (dgx-saved-root-sig s))
  (setf (dgx-sync-gen s) 1 (dgx-last-image s) 0 (dgx-root-sig s) 0 (dgx-saved-root-sig s) 0) 0)

(defun present-dx12gfx-bump-sync (&optional (s *dx12gfx*))
  (declare (type dx12gfx s))
  (setf (dgx-sync-gen s) (+ (dgx-sync-gen s) 1)))

(defun present-dx12gfx-make-shader (words len)
  (declare (type (simple-array (unsigned-byte 8) (262144)) words) (type u32 len))
  (let ((h (host-dx12p-shader-make words len)))
    (declare (type u64 h))
    (when (/= h 0) (present-register-shader h len nil)) h))

(defun present-dx12gfx-store-prog (b a stage key hash handle bank-mask extra)
  (declare (type u64 b a key hash handle extra) (type u8 stage) (type u32 bank-mask))
  (let ((idx (progs-store b a stage key hash 0 0 handle bank-mask extra)))
    (declare (type u32 idx))
    (when (and (/= *progs-evicted* 0) (/= *progs-evicted* handle))
      (present-retire-shader *present* *progs-evicted*))
    idx))

;;;; Persistent on-disk DXBC/DXIL shader cache (mirrors src/present/vkgfx.lisp)

(defmacro present-dx12gfx-disk-backend () (progs-disk-backend-id #x4458313200000001))  ; DX12, format 1

(defun present-dx12gfx-disk-limits (path-tag relaxed cbank-range)
  "Deterministic 64-bit hash of DX12/grvdxil compile knobs affecting DXIL container output."
  (declare (type u32 path-tag relaxed cbank-range))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (setq h (progs-disk-mix64 h path-tag))
    (setq h (progs-disk-mix64 h relaxed))
    (progs-disk-mix64 h cbank-range)))

(defun present-dx12gfx-dxil-to-payload (bytes len)
  "Copy LEN DXBC/DXIL bytes from BYTES into *PROGS-DISK-PAYLOAD* -> byte length, or 0 if invalid/too large."
  (declare (type (simple-array (unsigned-byte 8) (262144)) bytes)
           (type u32 len))
  (when (or (< len 32) (> len (+progs-disk-payload-cap+)))
    (return-from present-dx12gfx-dxil-to-payload 0))
  (let ((magic (logior (aref bytes 0) (ash (aref bytes 1) 8)
                       (ash (aref bytes 2) 16) (ash (aref bytes 3) 24)))
        (dst *progs-disk-payload*))
    (declare (type u32 magic))
    (when (/= magic #x43425844)
      (return-from present-dx12gfx-dxil-to-payload 0))
    (dotimes (i len)
      (setf (aref dst i) (aref bytes i)))
    len))

(defun present-dx12gfx-payload-to-dxil (bytes nbytes)
  "Copy NBYTES of DXBC/DXIL from *PROGS-DISK-PAYLOAD* into BYTES -> byte length, or 0 if invalid."
  (declare (type (simple-array (unsigned-byte 8) (262144)) bytes)
           (type u32 nbytes))
  (when (or (< nbytes 32) (> nbytes (+progs-disk-payload-cap+)))
    (return-from present-dx12gfx-payload-to-dxil 0))
  (let* ((src *progs-disk-payload*)
         (magic (logior (aref src 0) (ash (aref src 1) 8)
                        (ash (aref src 2) 16) (ash (aref src 3) 24))))
    (declare (type u32 magic))
    (when (/= magic #x43425844)
      (return-from present-dx12gfx-payload-to-dxil 0))
    (dotimes (i nbytes)
      (setf (aref bytes i) (aref src i)))
    nbytes))

(defun present-dx12gfx-disk-load-dxil (key-lo key-hi)
  "Load a cached DXBC/DXIL container for (KEY-LO, KEY-HI) into *PROGS-DISK-PAYLOAD* -> byte length, or 0."
  (declare (type u64 key-lo key-hi))
  (let ((nbytes (progs-disk-load key-lo key-hi *progs-disk-payload* (+progs-disk-payload-cap+))))
    (declare (type u32 nbytes))
    (when (or (< nbytes 32) (> nbytes (+progs-disk-payload-cap+)))
      (return-from present-dx12gfx-disk-load-dxil 0))
    (let* ((src *progs-disk-payload*)
           (magic (logior (aref src 0) (ash (aref src 1) 8)
                          (ash (aref src 2) 16) (ash (aref src 3) 24))))
      (declare (type u32 magic))
      (if (= magic #x43425844) nbytes 0))))

(defun present-dx12gfx-disk-save-prog (key-lo key-hi slot nunits bytes len)
  "Persist *PROGS* slot SLOT metadata and DXBC/DXIL BYTES[0..LEN-1] under (KEY-LO, KEY-HI) -> 1 or 0."
  (declare (type u64 key-lo key-hi)
           (type u32 slot nunits len)
           (type (simple-array (unsigned-byte 8) (262144)) bytes))
  (let ((nb (present-dx12gfx-dxil-to-payload bytes len)))
    (declare (type u32 nb))
    (if (= nb 0)
        0
        (progs-disk-save-entry key-lo key-hi slot nunits *progs-disk-payload* nb))))

(defun present-dx12gfx-disk-load-prog (b a stage key hash key-lo key-hi)
  "Probe the persistent on-disk DXIL cache for (KEY-LO, KEY-HI); on hit, create the DX12 shader handle and store in *PROGS* -> slot+1, or 0."
  (declare (type u64 b a hash key-lo key-hi) (type u8 stage) (type u32 key))
  (let ((nbytes (present-dx12gfx-disk-load-dxil key-lo key-hi)))
    (declare (type u32 nbytes))
    (when (= nbytes 0)
      (return-from present-dx12gfx-disk-load-prog 0))
    (let ((h (present-dx12gfx-make-shader *progs-disk-payload* nbytes)))
      (declare (type u64 h))
      (when (= h 0)
        (return-from present-dx12gfx-disk-load-prog 0))
      (let* ((m *progs-disk-meta*)
             (slot (present-dx12gfx-store-prog b a stage key hash h
                                               (ldb (byte 32 0) (pdk-mask m))
                                               (pdk-extra m))))
        (declare (type u32 slot))
        (progs-disk-apply-meta slot)
        (+ slot 1)))))

(defmacro present-dx12gfx-progs-module
    ((b a stage key hash guest-bytes dxil-bytes-form translate-and-compile-form
      &key (path-tag 1) (relaxed 0) (cbank-range 0) (nunits 0) (bank-mask-form 0) (extra-form 0)))
  "Look up or compile a DXIL shader module in *PROGS* with persistent disk cache fallback -> slot+1, or 0."
  (let ((bv (gensym "B")) (av (gensym "A")) (stv (gensym "ST")) (kv (gensym "KEY"))
        (hv (gensym "HASH")) (gb (gensym "GB")) (found (gensym "FOUND"))
        (lim (gensym "LIM")) (klo (gensym "KLO")) (khi (gensym "KHI"))
        (dh (gensym "DH")) (len (gensym "LEN")) (h (gensym "H"))
        (slot (gensym "SLOT")) (db (gensym "DB")))
    `(block dx12gfx-pmod
       (let* ((,bv ,b) (,av ,a) (,stv ,stage) (,kv ,key) (,hv ,hash) (,gb ,guest-bytes)
              (,found (progs-find ,bv ,av ,stv ,kv)))
         (declare (type u64 ,bv ,av ,hv ,gb) (type u8 ,stv) (type u32 ,kv ,found))
         (when (and (< ,found (+progs-entries+)) (= (progs-check ,found ,hv ,gb) 1))
           (return-from dx12gfx-pmod (if (= (progs-handle ,found) 0) 0 (+ ,found 1))))
         (let* ((,lim (present-dx12gfx-disk-limits ,path-tag ,relaxed ,cbank-range))
                (,klo (progs-disk-key-lo (present-dx12gfx-disk-backend) ,lim ,stv ,kv ,hv ,gb))
                (,khi (progs-disk-key-hi (present-dx12gfx-disk-backend) ,lim ,stv ,kv ,hv ,gb))
                (,dh (present-dx12gfx-disk-load-prog ,bv ,av ,stv ,kv ,hv ,klo ,khi)))
           (declare (type u64 ,lim ,klo ,khi) (type u32 ,dh))
           (unless (= ,dh 0)
             (return-from dx12gfx-pmod ,dh))
           (let* ((,len ,translate-and-compile-form)
                  (,db ,dxil-bytes-form)
                  (,h (if (= ,len 0) 0 (present-dx12gfx-make-shader ,db ,len))))
             (declare (type u32 ,len) (type u64 ,h))
             (when (= ,h 0)
               (return-from dx12gfx-pmod 0))
             (let ((,slot (present-dx12gfx-store-prog ,bv ,av ,stv ,kv ,hv ,h ,bank-mask-form ,extra-form)))
               (declare (type u32 ,slot))
               (present-dx12gfx-disk-save-prog ,klo ,khi ,slot ,nunits ,db ,len)
               (+ ,slot 1))))))))

(defun present-dx12gfx-color-bytes (code) (declare (type u32 code)) (max 1 (dx12-format-host-bytes code :color)))
(defun present-dx12gfx-tex-bytes (code) (declare (type u32 code)) (dx12-format-host-bytes code :texture))
(defun present-dx12gfx-color-xfm (code) (declare (type u32 code)) (dx12-format-transform code :color))
(defun present-dx12gfx-tex-xfm (code) (declare (type u32 code)) (dx12-format-transform code :texture))
(defun present-dx12gfx-d24s8-p (dxf) (declare (type u32 dxf)) (= dxf (dx12-value "DXGI_FORMAT_D24_UNORM_S8_UINT")))
(defun present-dx12gfx-d32s8-p (dxf) (declare (type u32 dxf)) (= dxf (dx12-value "DXGI_FORMAT_D32_FLOAT_S8X24_UINT")))
(defun present-dx12gfx-swizzle-mapping (sr sg sb sa) (declare (type u8 sr sg sb sa)) (dx12-shader-component-mapping sr sg sb sa))
(defun present-dx12gfx-wb-get (off bytes) (declare (type u32 off bytes)) (host-dx12p-get off bytes))
(defun present-dx12gfx-wb-read (image x y width height offset texel-bytes plane)
  (declare (type u32 image x y width height offset texel-bytes plane))
  (host-dx12p-read-image-rect image x y width height offset texel-bytes plane))

(defun present-dx12gfx-tex-dxf (code depth-kind &optional (srgb 0))
  "Resolve host DXGI texture format for CODE with DEPTH-KIND (1=d24s8 2=d32f 3=d32s8 4=d16) and SRGB."
  (declare (type u32 code) (type u8 depth-kind srgb))
  (let* ((dxf0 (case depth-kind
                 (1 (dx12-value "DXGI_FORMAT_D24_UNORM_S8_UINT")) (2 (dx12-value "DXGI_FORMAT_D32_FLOAT"))
                 (3 (dx12-value "DXGI_FORMAT_D32_FLOAT_S8X24_UINT")) (4 (dx12-value "DXGI_FORMAT_D16_UNORM"))
                 (otherwise (let ((nat (dx12-format-of code :texture)))
                              (declare (type u32 nat))
                              (if (/= nat 0) nat (dx12-decode-format-of code :texture))))))
         (sdxf (if (/= srgb 0) (dx12-srgb-format dxf0) 0)))
    (declare (type u32 dxf0 sdxf))
    (if (/= sdxf 0) sdxf dxf0)))

(defmacro present-dx12gfx-tex-decode-kind (code)
  "the +TEXDEC-*+ decoder kind when guest texture format CODE uses decoded DX12 upload, else 0"
  `(case ,code
     ,@(loop for f in (dx12-guest-formats :texture)
             for p = (dx12-decode-plan f :texture)
             for k = (and p (tf-codec f) (texdec-kind-of-codec (tf-codec f)))
             when (and k (/= k 0)) collect `(,(tf-code f) ,k))
     (otherwise 0)))

(defmacro present-dx12gfx-tex-decode-bytes (code)
  "decoded texel byte size for guest texture format CODE lacking a native DXGI format, else 0"
  `(dx12-decode-host-bytes ,code :texture))

(defmacro present-dx12gfx-tex-block-w (code)
  "compressed block width in texels for decoded guest format CODE, else 1"
  `(case ,code
     ,@(loop for f in (dx12-guest-formats :texture)
             when (dx12-decode-plan f :texture) collect `(,(tf-code f) ,(first (tf-block f))))
     (otherwise 1)))

(defmacro present-dx12gfx-tex-block-h (code)
  "compressed block height in texels for decoded guest format CODE, else 1"
  `(case ,code
     ,@(loop for f in (dx12-guest-formats :texture)
             when (dx12-decode-plan f :texture) collect `(,(tf-code f) ,(second (tf-block f))))
     (otherwise 1)))

(defmacro present-dx12gfx-tex-block-bytes (code)
  "compressed block size in bytes for decoded guest format CODE, else 0"
  `(case ,code
     ,@(loop for f in (dx12-guest-formats :texture)
             when (dx12-decode-plan f :texture) collect `(,(tf-code f) ,(third (tf-block f))))
     (otherwise 0)))

(defun present-dx12gfx-decode-begin (kind bw bh srgb w0 w1 w2 w3)
  "Before the texels of block W0..W3 of KIND: what they share, for a codec whose row has a :split (texdeck.lisp)."
  (declare (type u32 kind bw bh w0 w1 w2 w3) (type u8 srgb))
  (texdec-split-case kind 0)
  nil)

(defun present-dx12gfx-decode-texel (kind bw bh srgb uoff w0 w1 w2 w3 lx ly)
  "Decode one texel (LX, LY) from compressed block W0..W3 of KIND (BW x BH, SRGB) into upload buffer at UOFF;
   PRESENT-DX12GFX-DECODE-BEGIN took the block before."
  (declare (type u32 kind bw bh uoff w0 w1 w2 w3 lx ly) (type u8 srgb))
  (when (texdec-split-kind-p kind)
    (let ((x lx) (y ly))
      (declare (type u32 x y))
      (present-put32 uoff (texdec-split-case kind 1)))
    (return-from present-dx12gfx-decode-texel nil))
  (case kind
    (#.+texdec-etc2-rgb+ (present-put32 uoff (etc2-rgb-texel w0 w1 lx ly)))
    (#.+texdec-etc2-rgb-a1+ (present-put32 uoff (etc2-rgb-a1-texel w0 w1 lx ly)))
    (#.+texdec-etc2-rgba+ (present-put32 uoff (etc2-rgba-texel w0 w1 w2 w3 lx ly)))
    (#.+texdec-eac-unorm+ (present-put16 uoff (eac-r11-unorm-texel w0 w1 lx ly)))
    (#.+texdec-eac-snorm+ (present-put16 uoff (eac-r11-snorm-texel w0 w1 lx ly)))
    (#.+texdec-eacx2-unorm+ (present-put32 uoff (eac-rg11-unorm-texel w0 w1 w2 w3 lx ly)))
    (#.+texdec-eacx2-snorm+ (present-put32 uoff (eac-rg11-snorm-texel w0 w1 w2 w3 lx ly)))
    (#.+texdec-e5b9g9r9+
     (let ((p64 (e5b9g9r9-texel w0)))
       (declare (type u64 p64))
       (present-put32 uoff (ldb (byte 32 0) p64))
       (present-put32 (wrap 32 (+ uoff 4)) (ldb (byte 32 32) p64))))
    (otherwise (present-put32 uoff 0)))
  nil)

(defun present-dx12gfx-tex-format-info (image host-dxf)
  (declare (type u32 image host-dxf))
  (let* ((tdxf (rtcache-host-fmt image))
         (base-dxf (if (/= tdxf 0) tdxf host-dxf)))
    (declare (type u32 tdxf base-dxf))
    (values base-dxf (dx12-depth-format-p base-dxf) (present-stencil-srv-format base-dxf))))

(defun present-dx12gfx-bind-sampled-unit (p gfx u image dxf view-type mapping levels fc int-p smp-key)
  (declare (type present p) (type gfx gfx) (type u32 u image dxf view-type mapping levels)
           (type u8 fc int-p) (type u64 smp-key))
  (let ((srv (present-srv image dxf view-type mapping levels))
        (smp (present-sampler p gfx u (if (/= int-p 0) 0 fc) smp-key)))
    (declare (type u32 srv smp))
    (if (or (= srv 0) (= smp 0)) 7 (progn (present-unit-bind u srv smp) 0))))

(defun present-dx12gfx-show (gva &optional (s *dx12gfx*))
  "Present the DX12 target at guest VA GVA (falling back to last rendered image; black when GVA = 0)."
  (declare (type u64 gva) (type dx12gfx s))
  (let ((p *present*))
    (when (or (null p) (= (pr-open p) 0)) (return-from present-dx12gfx-show 0))
    (let ((img (if (= gva 0) 0 (let ((i (rtcache-at gva))) (if (/= i 0) i (dgx-last-image s))))))
      (declare (type u32 img))
      (if (/= img 0) (progn (present-frame-end p img) 1) (progn (present-show-black) 0)))))

(defmacro present-dx12gfx-repack-texel (code role uoff copy-bpp src r8 r16 r32 r64)
  (let ((sv (gensym "SRC")) (uv (gensym "UOFF")) (cv (gensym "CBPP")))
    `(let ((,sv ,src) (,uv ,uoff) (,cv ,copy-bpp))
       (declare (type (unsigned-byte 64) ,sv) (type (unsigned-byte 32) ,uv ,cv))
       (macrolet ((rd (bytes off)
                    (list (ecase bytes (1 ',r8) (2 ',r16) (4 ',r32) (8 ',r64))
                          (list 'core:wrap 64 (list '+ ',sv off))))
                  (wr (bytes off val)
                    (if (= bytes 8)
                        `(let ((v64 ,val))
                           (when (<= (+ ,off 4) ,',cv) (present:present-put32 (core:wrap 32 (+ ,',uv ,off)) (ldb (byte 32 0) v64)))
                           (when (<= (+ ,off 8) ,',cv) (present:present-put32 (core:wrap 32 (+ ,',uv ,off 4)) (ldb (byte 32 32) v64))))
                        `(when (<= (+ ,off ,bytes) ,',cv)
                           (,(ecase bytes (1 'present:present-put8) (2 'present:present-put16) (4 'present:present-put32))
                            (core:wrap 32 (+ ,',uv ,off)) ,val)))))
         (isa.dx12:dx12-repack ,code ,role rd wr)))))

(defmacro present-dx12gfx-tex-cache-upload (p gva code w h d layers levels layout key pitch size
                                            upload-d host-dxf dim-kind has-st hash-form prep-form on-refuse
                                            &optional (s 'present:*dx12gfx*))
  "Look up/evict/recheck texcache entry, upload on miss via PREP-FORM + present-texture-upload -> (values img made)."
  (let ((iv (gensym "I")) (sg (gensym "SG")) (sz (gensym "SZ")))
    `(let* ((,sz ,size)
            (,iv (present:texcache-find ,gva ,code ,w ,h ,d ,levels ,layout ,key ,pitch ,sz))
            (,sg (present:texcache-sync-gen (present:pr-uploads ,p) (present:dgx-sync-gen ,s) 0)))
       (declare (type (unsigned-byte 32) ,iv) (type (unsigned-byte 64) ,sg ,sz))
       (unless (= present:*texcache-evicted* 0)
         (present:present-srvs-drop present:*texcache-evicted*)
         (present:host-dx12p-image-free present:*texcache-evicted*))
       (present:texcache-recheck-hash ,iv ,sz ,sg ,hash-form)
       (when (and (= present:*texcache-fresh* 1)
                  (/= (present:texcache-image ,iv) 0)
                  (>= (present:texcache-dirty-lo ,iv) (present:texcache-dirty-hi ,iv)))
         (if (<= ,sz (* 4 1024 1024))
             (if (= ,hash-form (present:texcache-hash ,iv))
                 (progn
                   (present:texcache-uploaded ,iv)
                   (present:texcache-set-check-serial ,iv ,sg)
                   (setq present:*texcache-fresh* 0))
                 (present:texcache-mark-dirty ,iv 0 #xFFFFFFFFFFFFFFFF))
             (progn
               (present:texcache-uploaded ,iv)
               (present:texcache-set-check-serial ,iv ,sg)
               (setq present:*texcache-fresh* 0))))
       (if (= present:*texcache-fresh* 1)
           (progn
             ,prep-form
             (multiple-value-bind (ok why)
                 (present:present-texture-upload ,p ,iv ,w ,h ,upload-d ,layers ,levels ,host-dxf ,dim-kind ,has-st)
               (declare (type (unsigned-byte 32) ok) (type (unsigned-byte 8) why))
               (if (= ok 0)
                   (values (,on-refuse why) 0)
                   (progn (present:texcache-clear-dirty ,iv)
                          (present:texcache-set-check-serial ,iv ,sg)
                          (present:texcache-set-hash ,iv (if (<= ,sz (* 4 1024 1024)) ,hash-form 0))
                          (values (present:texcache-image ,iv) 1)))))
           (values (present:texcache-image ,iv) 0)))))

(defmacro present-dx12gfx-bind-units (n e0 e1 resolve-call)
  "Resolve active texture units 0..N-1 across VS entry E0 and PS entry E1 -> 0 or refusal reason."
  (let ((blk (gensym "UNITS")) (v0 (gensym "E0")) (v1 (gensym "E1")))
    `(block ,blk
       (let ((,v0 ,e0) (,v1 ,e1))
         (declare (type (unsigned-byte 32) ,v0 ,v1))
         (present:present-units-unbind)
         (dotimes (u ,n 0)
           (let* ((w0 (present:progs-unit ,v0 u)) (vs-p (/= w0 #xFFFFFFFF))
                  (w (if vs-p w0 (present:progs-unit ,v1 u))))
             (declare (type (unsigned-byte 32) w0 w))
             (if (= w #xFFFFFFFF)
                 (present:present-unit-bind u 0 0)
                 (let ((why (,resolve-call (if vs-p (core:gfx-code shade-stage vertex) (core:gfx-code shade-stage fragment))
                                           (if vs-p ,v0 ,v1) u w)))
                   (declare (type (unsigned-byte 32) why))
                   (unless (= why 0) (return-from ,blk why))))))))))

(defmacro present-dx12gfx-sync-targets (p gva bytes wb-fn &optional keep-fn)
  (let ((pv (gensym "P")) (rc (gensym "RC")) (nv (gensym "N")))
    `(let ((,pv ,p) (,rc present:*rtcache*) (,nv 0))
       (declare (type (unsigned-byte 32) ,nv) (ignorable ,rc))
       (when (/= (present:pr-open ,pv) 0)
         (present:do-rtcache-overlapping (i ,gva ,bytes :dirty-only t)
           ,@(if keep-fn
                 `((when (,keep-fn (aref (present:rtc-address ,rc) i))
                     (,wb-fn ,pv i)
                     (setq ,nv (+ ,nv 1))))
                 `((,wb-fn ,pv i)
                   (setq ,nv (+ ,nv 1))))))
       ,nv)))

(defmacro present-dx12gfx-evict-target (p slot address wb-fn)
  (let ((pv (gensym "P")) (sv (gensym "SLOT")) (av (gensym "ADDR")) (rc (gensym "RC")))
    `(let ((,pv ,p) (,sv ,slot) (,av ,address) (,rc present:*rtcache*))
       (when (and (/= (aref (present:rtc-dirty ,rc) ,sv) 0) (/= (aref (present:rtc-address ,rc) ,sv) ,av))
         (,wb-fn ,pv ,sv))
       (present:present-srvs-drop (aref (present:rtc-image ,rc) ,sv)) nil)))

(defmacro present-dx12gfx-clear-gfx (p src-gfx valid-va-fn &optional (s 'present:*dx12gfx*))
  (let ((pv (gensym "P")) (pg (gensym "PG")) (im (gensym "IMG")) (st (gensym "S")))
    `(let* ((,pv ,p) (,st ,s) (,pg (present:dgx-gfx ,st)))
       (present:present-copy-gfx ,pg ,src-gfx)
       (dotimes (i 8) (unless (,valid-va-fn (core:gfx-ref ,pg attachment i address))
                        (setf (core:gfx-ref ,pg attachment i address) 0)))
       (unless (,valid-va-fn (core:gfx-ref ,pg depth-attachment address))
         (setf (core:gfx-ref ,pg depth-attachment address) 0))
       (let ((,im (present:present-clear ,pv ,pg)))
         (declare (type (unsigned-byte 32) ,im))
         (unless (= ,im 0) (setf (present:dgx-last-image ,st) ,im)) ,im))))

(defmacro present-dx12gfx-bind-constants (p g nslots cb-banks mask0 mask1 ps-base valid-va-fn clamp-fn)
  (let ((pv (gensym "P")) (gv (gensym "G")) (cb (gensym "CB")))
    `(let ((,pv ,p) (,gv ,g) (,cb ,cb-banks))
       (dotimes (e ,nslots)
         (let ((addr (core:gfx-ref ,gv constant-buffer e address)))
           (setf (core:gfx-ref ,gv constant-buffer e size)
                 (if (,valid-va-fn addr) (,clamp-fn addr (core:gfx-ref ,gv constant-buffer e size)) 0))))
       (if (and (= (present:present-bind-constants ,pv ,gv 0 ,cb ,mask0 0) 1)
                (= (present:present-bind-constants ,pv ,gv ,ps-base ,cb ,mask1 ,cb) 1)) 1 0))))

(defmacro present-dx12gfx-finish-draw (p pg vs ps on-refuse &optional (s 'present:*dx12gfx*))
  (let ((st (gensym "S")))
    `(let ((,st ,s))
       (multiple-value-bind (why img) (present:present-draw ,p ,pg ,vs ,ps)
         (declare (type (unsigned-byte 32) why img))
         (unless (= img 0) (setf (present:dgx-last-image ,st) img))
         (if (= why 1) 1 (progn (,on-refuse why) 0))))))

(defun present-dx12gfx-set-targets (color-img depth-img &optional (s *dx12gfx*))
  (declare (type u32 color-img depth-img) (type dx12gfx s))
  (setf (dgx-color-img s) color-img (dgx-depth-img s) depth-img)
  0)

(defun present-dx12gfx-dirty (&optional (s *dx12gfx*))
  (declare (type dx12gfx s))
  (setf (dgx-pso-dirty s) 1)
  0)

(defun present-dx12gfx-flush (src-gfx &optional (s *dx12gfx*))
  "Replay pending clear and draw serials from SRC-GFX using host DX12 state (dgx-gfx S) via dx12-op-case."
  (declare (type gfx src-gfx) (type dx12gfx s))
  (let ((dg (dgx-gfx s)) (cimg (dgx-color-img s)) (dimg (dgx-depth-img s)))
    (declare (type gfx dg) (type u32 cimg dimg))
    (when (/= cimg 0) (setf (gfx-ref dg attachment 0 view) (present-target-view cimg)))
    (when (/= dimg 0) (setf (gfx-depth-attachment-view dg) (present-target-view dimg)))
    (let ((cs (gfx-clear-serial src-gfx)))
      (declare (type u32 cs))
      (when (/= cs (dgx-clear-serial s))
        (setf (dgx-clear-serial s) cs)
        (let ((asp (gfx-clear-aspects src-gfx)))
          (declare (type u32 asp))
          (flet ((emit-clr (ci di r g b a ca)
                   (declare (type u32 ci di ca) (type single-float r g b a))
                   (present-clear-images ci di r g b a (gfx-clear-depth src-gfx) (gfx-clear-stencil src-gfx)
                                         (gfx-clear-x src-gfx) (gfx-clear-y src-gfx)
                                         (gfx-clear-width src-gfx) (gfx-clear-height src-gfx) ca)))
            (when (/= (logand asp 1) 0)
              (dx12-op-case clear (:aspects 1)
                (("ID3D12GraphicsCommandList" "ClearRenderTargetView")
                 (emit-clr cimg 0 (gfx-clear-r src-gfx) (gfx-clear-g src-gfx)
                           (gfx-clear-b src-gfx) (gfx-clear-a src-gfx) 1))))
            (when (/= (logand asp 6) 0)
              (dx12-op-case clear (:aspects 2)
                (("ID3D12GraphicsCommandList" "ClearDepthStencilView")
                 (emit-clr 0 dimg 0.0 0.0 0.0 1.0 (logand asp 6)))))))))
    (let ((ds (gfx-draw-serial src-gfx)))
      (declare (type u32 ds))
      (when (/= ds (dgx-draw-serial s))
        (setf (dgx-draw-serial s) ds)
        (when (= (dgx-pso-dirty s) 1)
          (present-pipeline dg)
          (setf (dgx-pso-dirty s) 0))
        (present-pass-views dg)
        (let ((direct (= (gfx-draw-kind src-gfx) (gfx-code draw-kind direct)))
              (cnt (gfx-draw-count src-gfx)) (fst (gfx-draw-first src-gfx)))
          (declare (type u32 cnt fst))
          (if (= (present-draw-call dg (if direct cnt 0) (gfx-draw-instances src-gfx)
                                    (if direct fst 0) (gfx-draw-first-instance src-gfx)
                                    (if direct 0 1) (if direct 0 cnt) (if direct 0 fst)
                                    (if direct 0 (gfx-draw-vertex-offset src-gfx)))
                 0)
              (maybe-prof-dispatch-skip 3)
              (maybe-prof-dispatch)))))
    0))

(defmacro present-dx12gfx-define-bridge (fmt-fn copy-fn step-fn guest-fmt-prefix)
  "Declare a guest-API -> DX12 core:texfmt bridge FMT-FN, core:gfx copier COPY-FN, and flush step STEP-FN."
  `(progn
     (core:define-texfmt-bridge ,fmt-fn ,guest-fmt-prefix "DXGI_FORMAT_")
     (core:define-gfx-copy-fn ,copy-fn :fmt-fn ,fmt-fn :src-first t)
     (defun ,step-fn (src-gfx dirty-p)
       (declare (type core:gfx src-gfx) (type u32 dirty-p))
       (when (/= dirty-p 0) (present-dx12gfx-dirty))
       (,copy-fn src-gfx (dgx-gfx *dx12gfx*))
       (present-dx12gfx-flush src-gfx))))

(defmacro present-dx12gfx-define-compute-shader (var-name len-name op-lambda ops)
  "Compile SSA OPS via grv-ops + OP-LAMBDA -> grvdxil-compile into static 65536-byte DXBC+DXIL array VAR-NAME."
  (let ((s-gl2 (intern "*GRV-GROUP-LOG2*" :isel)) (s-rst (intern "GRV-RESET" :isel))
        (s-ops (intern "GRV-OPS" :isel)) (s-cmp (intern "GRVDXIL-COMPILE" :isel))
        (s-why (intern "*GRVDXIL-WHY*" :isel)) (s-nb (intern "*GD-BYTES*" :isel))
        (s-gdm (intern "*GD-M*" :isel)))
    `(progn
       (declaim (type (simple-array u8 (65536)) ,var-name) (type u32 ,len-name))
       (defvar ,var-name
         (let ((a (make-array 65536 :element-type 'u8 :initial-element 0)) (,s-gl2 0))
           (,s-rst)
           (,s-ops ,ops ,op-lambda)
           (when (= (,s-cmp) 0) (error "dx12gfx: no DXIL container (~D)" ,s-why))
           (dotimes (i ,s-nb a) (setf (aref a i) (aref (isa.dxil:dxm-out ,s-gdm) i)))))
       (defconstant ,len-name ,s-nb))))

;;; ---- backend-neutral presenter replay facade (present-replay-*) ---------------------------------
;;; Parity with src/present/vkgfx.lisp so guest presenter bridges and backend-neutral callers
;;; compile and run identically against Direct3D 12 (*dx12gfx* / present-dx12gfx-*).

(defun present-replay-pc ()
  "active replay backend's pair-cache (NIL on DX12)"
  nil)

(defun present-replay-stage-cache (frag-p)
  "active replay backend's shader stage cache (0 = vertex, 1 = fragment; NIL on DX12)"
  (declare (type u1 frag-p) (ignore frag-p))
  nil)

(defun present-replay-stage-inputs (frag-p slot)
  "input attribute bitmask stored for stage FRAG-P at SLOT (0 on DX12)"
  (declare (type u1 frag-p) (type u32 slot) (ignore frag-p slot))
  0)

(defun present-replay-stage-samplers (frag-p slot)
  "sampler unit bitmask stored for stage FRAG-P at SLOT (0 on DX12)"
  (declare (type u1 frag-p) (type u32 slot) (ignore frag-p slot))
  0)

(defun present-replay-stage-aux (frag-p slot)
  "auxiliary metadata stored for stage FRAG-P at SLOT (0 on DX12)"
  (declare (type u1 frag-p) (type u32 slot) (ignore frag-p slot))
  0)

(defun present-replay-made () (dgx-made *dx12gfx*))
(defun present-replay-failed () (dgx-failed *dx12gfx*))
(defun present-replay-untranslated () (dgx-untranslated *dx12gfx*))
(defun present-replay-no-format () (dgx-no-format *dx12gfx*))
(defun present-replay-tex-decoded () (dgx-tex-decoded *dx12gfx*))

(defun present-replay-add-untranslated (n)
  (declare (type u32 n))
  (setf (dgx-untranslated *dx12gfx*) (+ (dgx-untranslated *dx12gfx*) n)))

(defun present-replay-inc-failed ()
  (setf (dgx-failed *dx12gfx*) (+ (dgx-failed *dx12gfx*) 1)))

(defun present-replay-vp-up () (dgx-vp-up *dx12gfx*))
(defun present-replay-vp-off () (dgx-vp-off *dx12gfx*))
(defun present-replay-fp-up () (dgx-fp-up *dx12gfx*))
(defun present-replay-fp-off () (dgx-fp-off *dx12gfx*))

(defun present-replay-set-vp-cache (up off)
  (declare (type u32 up off))
  (setf (dgx-vp-up *dx12gfx*) up (dgx-vp-off *dx12gfx*) off))

(defun present-replay-set-fp-cache (up off)
  (declare (type u32 up off))
  (setf (dgx-fp-up *dx12gfx*) up (dgx-fp-off *dx12gfx*) off))

(defun present-replay-set-vb-count (n)
  (declare (type u32 n))
  (setf (dgx-vb-count *dx12gfx*) n))

(defun present-replay-tex-image (slot)
  (declare (type u32 slot) (ignore slot))
  0)

(defun present-replay-srgb-by-view (code srgb)
  (declare (type u32 code) (type u4 srgb) (ignore code srgb))
  0)

(defun present-replay-depth-target-at-p (p address want-w want-h)
  (declare (type present p) (type u64 address) (type u32 want-w want-h)
           (ignore p address want-w want-h))
  nil)

(defun present-replay-shade-debug ()
  0)

(defun present-replay-stage-cache-load (p sc frag-p hash state-key guest-hash guest-bytes allow-fpow)
  (declare (type present p)
           (type u1 frag-p allow-fpow) (type u64 hash state-key guest-hash guest-bytes)
           (ignore p sc frag-p hash state-key guest-hash guest-bytes allow-fpow))
  0)

(defun present-replay-compile-stage-cache (p sc frag-p hash aux allow-fpow
                                           &optional (state-key 0) (guest-hash 0) (guest-bytes 0))
  (declare (type present p)
           (type u1 frag-p allow-fpow) (type u64 hash state-key guest-hash guest-bytes) (type u32 aux)
           (ignore p sc frag-p hash aux allow-fpow state-key guest-hash guest-bytes))
  0)

(defmacro present-replay-put-constants (vp arr bytes)
  (declare (ignore vp arr bytes))
  nil)

(defun present-replay-put32 (at val)
  (declare (type u32 at val))
  (present-put32 at val)
  nil)

(defun present-replay-viewport-params (g at)
  (declare (type gfx g) (type u32 at) (ignore g at))
  nil)

(defun present-replay-bind-programs (up vp fp)
  (declare (type u32 up vp fp) (ignore up vp fp))
  nil)

(defmacro present-replay-upload-gfx-texture
    ((p g u use image &key face-bytes-form level-blocks-fn level-extent-fn level-offset-fn texel-offset-fn format-bytes-fn))
  (declare (ignore p g u use image face-bytes-form level-blocks-fn level-extent-fn level-offset-fn texel-offset-fn format-bytes-fn))
  0)

(defmacro present-replay-ensure-gfx-texture ((p g u use bytes-form upload-fn &key picture-hash-form))
  (declare (ignore p g u use bytes-form upload-fn picture-hash-form))
  0)

(defmacro present-replay-prepare-gfx-unit
    ((p g u ch-var &key depth-fmt-form rtt-channel-form ensure-tex-form face-bytes-form level-offset-fn))
  (declare (ignore p g u ch-var depth-fmt-form rtt-channel-form ensure-tex-form face-bytes-form level-offset-fn))
  0)

(defun present-replay-texture-faces (g u)
  (declare (type gfx g) (type u8 u))
  (let ((k (gfx-ref g texture u kind))
        (layers (max 1 (gfx-ref g texture u layers))))
    (declare (type u8 k) (type u32 layers))
    (cond ((or (gfx-texture-cube-p k) (gfx-texture-cube-array-p k)) (max 6 layers))
          ((gfx-texture-d2-array-p k) layers)
          (t 1))))

(defun present-replay-texture-shadow-p (g u)
  (declare (type gfx g) (type u8 u))
  (let ((k (gfx-ref g texture u kind)))
    (or (= k (gfx-code texture-kind d2-shadow))
        (= k (gfx-code texture-kind cube-shadow))
        (= k (gfx-code texture-kind d2-array-shadow))
        (= k (gfx-code texture-kind cube-array-shadow)))))

(defun present-replay-host-block-bytes (code use)
  (declare (type u32 code) (type u8 use))
  (case use
    (0 (dx12-format-host-bytes code :texture))
    (1 (dx12-format-host-bytes code :shadow))
    (2 (dx12-format-host-bytes code :color))
    (otherwise (dx12-format-host-bytes code :vertex))))

(defun present-replay-convert-be (use code src dst n gbytes hbytes)
  (declare (type u8 use) (type u32 code src dst n gbytes hbytes)
           (ignore use code src dst n gbytes hbytes))
  nil)

(defun present-replay-upload-const4 (p w0 w1 w2 w3)
  (declare (type present p) (type u32 w0 w1 w2 w3) (ignore p w0 w1 w2 w3))
  #xFFFFFFFF)

(defun present-replay-vertex-format-ok-p (code)
  (declare (type u32 code))
  (/= (dx12-format-of code :vertex) 0))

(defmacro present-replay-upload-imm4 ((p arr count attr-idx))
  (declare (ignore p arr count attr-idx))
  #xFFFFFFFF)

(defun present-replay-bind-vertex-attr (pg loc nbind code on imm-p stride at)
  (declare (type gfx pg) (type u8 loc) (type u32 nbind code stride at)
           (ignore pg loc nbind code on imm-p stride at))
  nil)

(defun present-replay-topology (topology)
  "canonical topology for TOPOLOGY (or its DEFGFXREWRITE), #xFF when unsupported"
  (declare (type u8 topology))
  (let ((h (gfx-rewrite-topology topology)))
    (if (> h (gfx-code topology triangle-fan)) #xFF h)))

(defmacro present-replay-upload-indices ((p g topology indexed count first k-var) guest-index-form)
  (declare (ignore p g topology indexed count first k-var guest-index-form))
  #xFFFFFFFF)

(defun present-replay-commit-draw (p g pg topology indexed listed indices index-count count first-sub vertex-offset tex-mask)
  (declare (type present p) (type gfx g pg) (type u8 topology listed)
           (type u32 indices index-count count first-sub vertex-offset tex-mask)
           (ignore p g pg topology indexed listed indices index-count count first-sub vertex-offset tex-mask))
  0)

(defmacro present-replay-note-main-targets ((p g local-base code-var) format-bytes-form)
  (declare (ignore p g local-base code-var format-bytes-form))
  nil)

(defmacro present-replay-target-containing ((p address code-var) format-bytes-form)
  (declare (ignore p address code-var format-bytes-form))
  0)

(defun present-replay-target-at-for (p address want-depth &optional (want-w 0) (want-h 0))
  (declare (type present p) (type u64 address) (type u1 want-depth) (type u32 want-w want-h)
           (ignore p address want-depth want-w want-h))
  0)

(defun present-replay-mark-target (p address pitch row-bytes rows)
  (declare (type present p) (type u64 address) (type u32 pitch row-bytes rows)
           (ignore p address pitch row-bytes rows))
  nil)

(defun present-replay-target-current-p (address)
  (declare (type u64 address) (ignore address))
  1)

(defun present-replay-overwritten () 0)

(defun present-replay-record-readback (p slot bpp write-back)
  (declare (type present p) (type u32 slot bpp) (type u8 write-back)
           (ignore p slot bpp write-back))
  0)

(defun present-replay-async-enable (on)
  "Enable (non-zero) or disable (0, deterministic synchronous default) async shader/PSO enqueueing."
  (declare (type u32 on))
  (setf *progs-async-enabled* (if (/= on 0) 1 0))
  *progs-async-enabled*)

(defun present-replay-async-enqueue (key-lo key-hi stage)
  "Enqueue (KEY-LO, KEY-HI, STAGE) on the backend-neutral async compile queue -> slot or +PROGS-ASYNC-CAP+."
  (declare (type u64 key-lo key-hi) (type u8 stage))
  (progs-async-enqueue key-lo key-hi stage))

(defun present-replay-async-poll (key-lo key-hi stage)
  "Return the async compile state (+PROGS-ASYNC-STATE-*+) for (KEY-LO, KEY-HI, STAGE)."
  (declare (type u64 key-lo key-hi) (type u8 stage))
  (progs-async-poll key-lo key-hi stage))

(defun present-replay-async-pump (budget)
  "Claim up to BUDGET queued async compile jobs -> number of jobs claimed."
  (declare (type u32 budget))
  (let ((taken 0))
    (declare (type u32 taken))
    (dotimes (i budget taken)
      (declare (ignore i))
      (let ((slot (progs-async-take-next)))
        (declare (type u32 slot))
        (if (>= slot (+progs-async-cap+))
            (return taken)
            (setq taken (+ taken 1)))))))

(defun present-replay-async-pending ()
  "Total async shader/PSO jobs currently queued or compiling."
  (progs-async-pending-count))

(defun present-replay-async-stats ()
  "Log summary counters for the backend-neutral async shader/PSO compile queue."
  (progs-async-stats))

(defun present-replay-async-reset ()
  "Clear all queued/compiling/completed async shader/PSO compile entries and counters."
  (progs-async-reset))
