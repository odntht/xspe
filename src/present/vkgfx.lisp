;;;; vkgfx.lisp - guest-agnostic core:gfx + core:grv Vulkan draw and compute replay layer.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Shared Vulkan presenter execution engine over abstract core:gfx state, core:grv -> grvspv
;;;; shaders, and paircache/texup/frame subsystems. Parameterized by guest callbacks so any
;;;; machine whose command processor derives core:gfx state and lifts shaders to core:grv
;;;; executes draws and compute dispatches on Vulkan with zero per-pair Vulkan glue.

(in-package :present)

(defstruct (vkgfx (:conc-name vgx-))
  (pc (make-pair-cache) :type pair-cache)
  (draws 0 :type u32)
  (skips 0 :type u32)
  (why 0 :type u32)
  (why-count (make-array 9 :element-type 'u32 :initial-element 0) :type (simple-array u32 (9)))
  (made 0 :type u32)
  (failed 0 :type u32)
  (failed-op 0 :type u32)
  (dispatches 0 :type u32)
  (dispatch-skips 0 :type u32)
  (dispatch-why 0 :type u32)
  (dispatch-aux 0 :type u32)
  (loads 0 :type u32)
  (writebacks 0 :type u32)
  (depth-loads 0 :type u32)
  (depth-writebacks 0 :type u32)
  (tex-decoded 0 :type u32)
  (aux1 0 :type u32)
  (aux2 0 :type u32)
  (pending 0 :type u32)
  (vs-slot 0 :type u32)
  (detile-pipe 0 :type u64)
  (wb-refused 0 :type u32)
  (wb-said 0 :type u32)
  (depth-form 0 :type u32)
  (depth-said 0 :type u32)
  (tex-dispatches 0 :type u32)
  (tex-yuv 0 :type u32)
  (dirty (make-array 2048 :element-type 'u8 :initial-element 0) :type (simple-array u8 (2048)))
  (stale (make-array 2048 :element-type 'u8 :initial-element 0) :type (simple-array u8 (2048)))
  (known (make-array 2048 :element-type 'u8 :initial-element 0) :type (simple-array u8 (2048)))
  (fmt (make-array 2048 :element-type 'u32 :initial-element 0) :type (simple-array u32 (2048)))
  (cs-img (make-array 192 :element-type 'u32 :initial-element 0) :type (simple-array u32 (192)))
  (vs-cache (make-stage-cache) :type stage-cache)
  (fs-cache (make-stage-cache) :type stage-cache)
  (dummy (make-array 10 :element-type 'u32 :initial-element 0) :type (simple-array u32 (10)))
  (no-format 0 :type u32)
  (no-format-codes (make-array 8 :element-type 'u32 :initial-element 0) :type (simple-array u32 (8)))
  (no-format-said 0 :type u8)
  (untranslated 0 :type u32)
  (vp-up 0 :type u32) (vp-off 0 :type u32)
  (fp-up 0 :type u32) (fp-off 0 :type u32)
  (bound-up 0 :type u32) (bound-vp 0 :type u32) (bound-fp 0 :type u32)
  (direct-vg (make-gfx) :type gfx) (direct-pso 0 :type u64) (direct-vs 0 :type u64)
  (direct-pass-open 0 :type u1) (direct-img 0 :type u32) (direct-w 0 :type u32) (direct-h 0 :type u32)
  (efb-dirty 0 :type u32) (efb-cpu-newer 1 :type u32) (efb-zdirty 0 :type u32) (efb-zcpu-newer 1 :type u32)
  (batch-count 0 :type u32)
  (kept-used (make-array 32 :element-type 'u8 :initial-element 0) :type (simple-array u8 (32)))
  ;; the guest memory under each target when the GPU last wrote the target (PRESENT-VKGFX-MARK-TARGET)
  (mark-address (make-array 128 :element-type 'u64 :initial-element 0) :type (simple-array u64 (128)))
  (mark-hash (make-array 128 :element-type 'u64 :initial-element 0) :type (simple-array u64 (128)))
  (mark-pitch (make-array 128 :element-type 'u32 :initial-element 0) :type (simple-array u32 (128)))
  (mark-row (make-array 128 :element-type 'u32 :initial-element 0) :type (simple-array u32 (128)))
  (mark-rows (make-array 128 :element-type 'u32 :initial-element 0) :type (simple-array u32 (128)))
  (marks 0 :type u1)                    ; the machine notes its targets
  ;; slot + 1 of the target that is face F, level L of the cube a unit reads (PRESENT-VKGFX-CUBE-LEVELS), at 6 L + F
  (cube-slot (make-array 84 :element-type 'u32 :initial-element 0) :type (simple-array u32 (84)))
  (cube-copies 0 :type u32)             ; the times one was filled from its targets
  (overwritten 0 :type u32))

(declaim (type vkgfx *vkgfx*))
(defparameter *vkgfx* (make-vkgfx))

(defun present-vkgfx-reset (c device)
  "reset stage caches, dummy images, and format-diagnostic counters in C (destroying modules when DEVICE /= 0)"
  (declare (type vkgfx c) (type u64 device))
  (stage-cache-reset (vgx-vs-cache c) device)
  (stage-cache-reset (vgx-fs-cache c) device)
  (progs-async-reset)
  (setf (vgx-vs-slot c) 0 (vgx-pending c) 0 (vgx-wb-said c) 0 (vgx-tex-dispatches c) 0 (vgx-tex-yuv c) 0
        (vgx-no-format c) 0 (vgx-no-format-said c) 0 (vgx-tex-decoded c) 0
        (vgx-made c) 0 (vgx-failed c) 0 (vgx-untranslated c) 0
        (vgx-vp-up c) 0 (vgx-fp-up c) 0 (vgx-bound-up c) 0
        (vgx-efb-dirty c) 0 (vgx-efb-cpu-newer c) 1 (vgx-efb-zdirty c) 0 (vgx-efb-zcpu-newer c) 1 (vgx-batch-count c) 0)
  (dotimes (i 10) (setf (aref (vgx-dummy c) i) 0))
  (dotimes (i 8) (setf (aref (vgx-no-format-codes c) i) 0))
  (dotimes (i 32) (setf (aref (vgx-kept-used c) i) 0))
  (dotimes (i 128) (setf (aref (vgx-mark-address c) i) 0))
  (setf (vgx-marks c) 0 (vgx-overwritten c) 0 (vgx-cube-copies c) 0)
  nil)

(defun present-gpu-open (p)
  "reset the shared guest-agnostic Vulkan graphics/compute cache on presenter open"
  (declare (type present p) (ignorable p))
  (let ((c *vkgfx*))
    (pair-cache-open (vgx-pc c))
    (progs-reset)
    (progs-disk-reset)
    (rtcache-reset)
    (setf (vgx-detile-pipe c) 0)
    (present-vkgfx-reset c 0)
    (dotimes (i 2048) (setf (aref (vgx-dirty c) i) 0 (aref (vgx-stale c) i) 0 (aref (vgx-known c) i) 0)))
  nil)

(defun present-gpu-close (p)
  "destroy cached Vulkan resources in the shared guest-agnostic cache on presenter close"
  (declare (type present p))
  (let ((c *vkgfx*))
    (pair-cache-close (vgx-pc c) p)
    (present-close-progs p)
    (texdec-close p)
    (rtcache-reset)
    (unless (= (vgx-detile-pipe c) 0)
      (host-vk-destroy-pipeline (pr-device p) (vgx-detile-pipe c) 0)
      (setf (vgx-detile-pipe c) 0))
    (present-vkgfx-reset c (pr-device p)))
  nil)

(defun present-vkgfx-skip (ctx p why)
  "record a skipped draw in CTX and inform the presenter P -> nil"
  (declare (type vkgfx ctx) (type present p) (type u32 why))
  (setf (vgx-skips ctx) (+ (vgx-skips ctx) 1) (vgx-why ctx) why)
  (when (< why 9) (setf (aref (vgx-why-count ctx) why) (+ (aref (vgx-why-count ctx) why) 1)))
  (maybe-prof-dispatch-skip why)
  (present-skip p 0)
  nil)

(defun present-vkgfx-cs-skip (ctx why)
  "record a skipped compute dispatch in CTX -> nil"
  (declare (type vkgfx ctx) (type u32 why))
  (setf (vgx-dispatch-skips ctx) (+ (vgx-dispatch-skips ctx) 1) (vgx-dispatch-why ctx) why)
  (maybe-prof-dispatch-skip why)
  nil)

(defmacro present-vkgfx-disk-backend () (progs-disk-backend-id #x564B475800000002))  ; VKGX, format 2

(defun present-vkgfx-disk-limits (path-tag sb-set sb-base sb-readonly img-set img-base
                                  lds-dwords local-x local-y local-z allow-fpow)
  "Deterministic 64-bit hash of Vulkan/grvspv compile knobs affecting SPIR-V output."
  (declare (type u32 path-tag sb-set sb-base sb-readonly img-set img-base
                 lds-dwords local-x local-y local-z allow-fpow))
  (let ((h #xCBF29CE484222325)
        (lr (if (= (vk-on "VK_KHR_dynamic_rendering_local_read") 1) 1 0)))
    (declare (type u64 h) (type u32 lr))
    (setq h (progs-disk-mix64 h path-tag))
    (setq h (progs-disk-mix64 h (present-nan-preserve)))
    (setq h (progs-disk-mix64 h lr))
    (setq h (progs-disk-mix64 h allow-fpow))
    (setq h (progs-disk-mix64 h (host-vkp-shader-int64)))
    (setq h (progs-disk-mix64 h (logior (the u64 sb-set) (ash (the u64 sb-base) 8)
                                        (ash (the u64 sb-readonly) 16)
                                        (ash (the u64 img-set) 24) (ash (the u64 img-base) 32))))
    (setq h (progs-disk-mix64 h lds-dwords))
    (progs-disk-mix64 h (logior (the u64 local-x) (ash (the u64 local-y) 16) (ash (the u64 local-z) 32)))))

(defun present-vkgfx-spv-to-payload (words nw)
  "Pack NW SPIR-V u32 words from WORDS into *PROGS-DISK-PAYLOAD* (little-endian) -> byte length, or 0 if too large."
  (declare (type (simple-array (unsigned-byte 32) (#.(isa.spirv::spv-total-words))) words)
           (type u32 nw))
  (when (or (= nw 0) (> nw 65536))
    (return-from present-vkgfx-spv-to-payload 0))
  (let ((nbytes (* 4 nw)) (dst *progs-disk-payload*))
    (declare (type u32 nbytes))
    (when (> nbytes (+progs-disk-payload-cap+))
      (return-from present-vkgfx-spv-to-payload 0))
    (dotimes (i nw)
      (let ((w (aref words i)) (off (* 4 i)))
        (declare (type u32 w off))
        (setf (aref dst off) (logand w #xFF)
              (aref dst (+ off 1)) (logand (ash w -8) #xFF)
              (aref dst (+ off 2)) (logand (ash w -16) #xFF)
              (aref dst (+ off 3)) (logand (ash w -24) #xFF))))
    nbytes))

(defun present-vkgfx-payload-to-spv (words nbytes)
  "Unpack NBYTES of little-endian SPIR-V from *PROGS-DISK-PAYLOAD* into WORDS -> word count, or 0 if invalid."
  (declare (type (simple-array (unsigned-byte 32) (#.(isa.spirv::spv-total-words))) words)
           (type u32 nbytes))
  (when (or (< nbytes 20) (/= (logand nbytes 3) 0) (> nbytes (+progs-disk-payload-cap+)))
    (return-from present-vkgfx-payload-to-spv 0))
  (let ((nw (ash nbytes -2)) (src *progs-disk-payload*))
    (declare (type u32 nw))
    (when (> nw #.(isa.spirv::spv-total-words))
      (return-from present-vkgfx-payload-to-spv 0))
    (dotimes (i nw)
      (let ((off (* 4 i)))
        (declare (type u32 off))
        (setf (aref words i)
              (logior (aref src off)
                      (ash (aref src (+ off 1)) 8)
                      (ash (aref src (+ off 2)) 16)
                      (ash (aref src (+ off 3)) 24)))))
    (if (= (aref words 0) #x07230203) nw 0)))

(defun present-vkgfx-disk-load-spv (key-lo key-hi)
  "Load a cached SPIR-V module for (KEY-LO, KEY-HI) into isel:*gs-words* and *PROGS-DISK-META* -> word count, or 0."
  (declare (type u64 key-lo key-hi))
  (let ((nbytes (progs-disk-load key-lo key-hi *progs-disk-payload* (+progs-disk-payload-cap+))))
    (declare (type u32 nbytes))
    (if (= nbytes 0)
        0
        (let ((nw (present-vkgfx-payload-to-spv isel:*gs-words* nbytes)))
          (declare (type u32 nw))
          (when (> nw 0) (setq isel:*gs-words-n* nw))
          nw))))

(declaim (type u32 *vkgfx-int64-refused*))
(defparameter *vkgfx-int64-refused* 0 "the modules this device could not take, for their 64-bit integers")

(defun present-vkgfx-takes (n)
  "N, the words of the SPIR-V module just compiled, or 0, which is a refusal, where it has 64-bit integers and the
   device has no shaderInt64: counted, and said the first time. What would draw with it is skipped"
  (declare (type u32 n))
  (when (or (= n 0) (= isel:*gs-int64* 0) (= (host-vkp-shader-int64) 1))
    (return-from present-vkgfx-takes n))
  (when (= *vkgfx-int64-refused* 0)
    (host-write-string "present: a shader with 64-bit integers is refused, for the device has no shaderInt64; what it")
    (host-write-string " would draw is skipped, and counted in the status line") (host-newline))
  (setq *vkgfx-int64-refused* (+ *vkgfx-int64-refused* 1))
  0)

(defmacro present-vkgfx-module
    ((ctx p key stage &key (sb-set 1) (sb-base 2) (sb-readonly 1) (img-set 0) (img-base 20)
                           (lds-dwords 0) (local-x 0) (local-y 0) (local-z 0)
                           translate copy-iface failed-code on-fail spv-key-var spv-n-var on-spv))
  "Look up or compile a core:grv -> grvspv shader module into CTX's pair-cache -> VkShaderModule handle or 0."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (kv (or spv-key-var (gensym "KEY"))) (stv (gensym "ST"))
        (pc (gensym "PC")) (found (gensym "FOUND")) (ok (gensym "OK")) (n (or spv-n-var (gensym "N")))
        (fc (gensym "FC")) (h (gensym "H"))
        (sbs (gensym "SBS")) (sbb (gensym "SBB")) (sbr (gensym "SBR"))
        (ims (gensym "IMS")) (imb (gensym "IMB")) (lds (gensym "LDS"))
        (lx (gensym "LX")) (ly (gensym "LY")) (lz (gensym "LZ"))
        (lim (gensym "LIM")) (klo (gensym "KLO")) (khi (gensym "KHI")) (nb (gensym "NB")))
    `(block vkgfx-mod
       (let* ((,cv ,ctx) (,pv ,p) (,kv ,key) (,stv ,stage) (,pc (vgx-pc ,cv))
              (,found (pair-module-find ,pc ,kv)))
         (declare (type vkgfx ,cv) (type present ,pv) (type u64 ,kv) (type u32 ,stv ,found) (type pair-cache ,pc))
         (unless (= ,found 0) (return-from vkgfx-mod (pair-module-at ,pc (- ,found 1))))
         (let* ((,sbs ,sb-set) (,sbb ,sb-base) (,sbr ,sb-readonly)
                (,ims ,img-set) (,imb ,img-base) (,lds ,lds-dwords)
                (,lx ,local-x) (,ly ,local-y) (,lz ,local-z)
                (,lim (present-vkgfx-disk-limits 2 ,sbs ,sbb ,sbr ,ims ,imb ,lds ,lx ,ly ,lz 0))
                (,klo (progs-disk-key-lo (present-vkgfx-disk-backend) ,lim (ldb (byte 8 0) ,stv) 0 ,kv 1))
                (,khi (progs-disk-key-hi (present-vkgfx-disk-backend) ,lim (ldb (byte 8 0) ,stv) 0 ,kv 1))
                (,n (present-vkgfx-disk-load-spv ,klo ,khi)))
           (declare (type u32 ,sbs ,sbb ,sbr ,ims ,imb ,lds ,lx ,ly ,lz ,n)
                    (type u64 ,lim ,klo ,khi))
           (when (= ,n 0)
             (let ((,ok ,translate))
               (declare (type u32 ,ok))
               (when (= ,ok 1)
                 ,copy-iface
                 (setq ,n (present-vkgfx-takes
                           (isel:grvspv-compile-iface ,stv :sb-set ,sbs :sb-base ,sbb :sb-readonly ,sbr
                                                      :img-set ,ims :img-base ,imb :lds-dwords ,lds
                                                      :local-x ,lx :local-y ,ly :local-z ,lz)))))
             (when (= ,n 0)
               (let ((,fc ,failed-code))
                 (declare (type u32 ,fc))
                 (setf (vgx-failed-op ,cv) (if (= ,fc 0) #x20000 ,fc)))
               ,@(when on-fail `(,on-fail))
               (return-from vkgfx-mod 0))
             (let ((,nb (present-vkgfx-spv-to-payload isel:*gs-words* ,n)))
               (declare (type u32 ,nb))
               (when (> ,nb 0)
                 (progs-disk-save ,klo ,khi 0 0 0 0
                                  (pdk-units *progs-disk-meta*) (pdk-unit-bindless *progs-disk-meta*)
                                  *progs-disk-payload* ,nb))))
           ,@(when on-spv `(,on-spv))
           (let ((,h (present-vk-module (pr-device ,pv) isel:*gs-words* ,n)))
             (declare (type u64 ,h))
             (if (= ,h 0)
                 (setf (vgx-failed-op ,cv) #x20002)
                 (progn
                   (pair-module-store ,pc ,pv ,kv ,h 0)
                   (setf (vgx-made ,cv) (+ (vgx-made ,cv) 1))))
             ,h))))))

(defmacro present-vkgfx-texture-image
    ((ctx p g u w h d wb hb gbytes tiled-p shape-key hash-bytes x-var y-var z-var
      &key (allow-3d nil) (check-once t) (max-texels nil) (track-stats nil))
     lin-addr-form tile-addr-form)
  "Ensure unit U's cached Vulkan image in CTX's pair-cache, detiling and uploading via PAIR-UPLOAD-BLOCKS-LE -> slot+1 or 0."
  (let* ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (uv (gensym "U")) (pc (gensym "PC"))
         (code (gensym "CODE")) (vk (gensym "VK")) (hbytes (gensym "HB")) (wv (gensym "W")) (hv (gensym "H"))
         (dv (gensym "D")) (wbv (gensym "WB")) (hbv (gensym "HBL")) (gbv (gensym "GB")) (srgb (gensym "SRGB"))
         (flags (gensym "FL")) (addr (gensym "ADDR")) (img (gensym "IMG")) (slot (gensym "SLOT"))
         (up `(when (= (pair-upload-blocks-le (,pv ,img ,code ,wv ,hv ,dv ,wbv ,hbv ,gbv ,hbytes ,tiled-p
                                               ,x-var ,y-var ,z-var ,@(when track-stats `(,pc)))
                         ,lin-addr-form ,tile-addr-form)
                       0)
                (setf (aref (pc-tex-hash ,pc) ,slot) 0)
                ,@(if track-stats
                      `((setf (pc-tex-full ,pc) (+ (pc-tex-full ,pc) 1)))
                      `((return-from vkgfx-tex 0))))))
    `(block vkgfx-tex
       (let* ((,cv ,ctx) (,pv ,p) (,gv ,g) (,uv ,u) (,pc (vgx-pc ,cv))
              (,code (gfx-ref ,gv texture ,uv format)) (,vk (vk-format-of ,code :texture))
              (,hbytes (vk-format-host-bytes ,code :texture))
              (,wv ,w) (,hv ,h) (,dv ,d) (,wbv ,wb) (,hbv ,hb) (,gbv ,gbytes)
              (,addr (gfx-ref ,gv texture ,uv address))
              (,srgb (if (and (= (gfx-ref ,gv texture ,uv srgb) 7) (/= (vk-srgb-format ,vk) 0)) 1 0))
              (,flags (logior ,@(when allow-3d `((if (= (gfx-ref ,gv texture ,uv kind) (gfx-code texture-kind d3)) 2 0)))
                              (if ,(if allow-3d `(/= (vk-srgb-format ,vk) 0) `(= ,srgb 1)) 4 0))))
         (declare (type vkgfx ,cv) (type present ,pv) (type gfx ,gv) (type u8 ,uv) (type pair-cache ,pc)
                  (type u32 ,code ,vk ,hbytes ,wv ,hv ,dv ,wbv ,hbv ,gbv ,srgb ,flags) (type u64 ,addr))
         (when (or (= ,vk 0) ,@(when max-texels `((> (* ,wv ,hv) ,max-texels))))
           (return-from vkgfx-tex 0))
         (pair-texture-ensure
           (,pc ,pv ,addr ,shape-key (+ (pr-frames ,pv) 1) ,img ,slot
            :check-once ,check-once :return-slot t :vkfmt ,vk :w ,wv :h ,hv :d ,dv :flags ,flags
            :hash-form (present-texture-hash (wrap 32 ,addr) ,hash-bytes)
            ,@(when track-stats `(:on-hit (setf (pc-tex-hits ,pc) (+ (pc-tex-hits ,pc) 1))))
            :on-upload-hit ,up :on-upload-new ,up))))))

(defmacro present-vkgfx-prepare-textures
    ((ctx p g first count k-var u-var key-var &key (depth-rtt nil) (allow-3d nil))
     derive-enabled-form sampler-key-form tex-image-form)
  "Prepare COUNT sampled texture units starting at FIRST into CTX's pair-cache -> unit bitmask."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (fv (gensym "FIRST"))
        (mask (gensym "MASK")) (en (gensym "EN")))
    `(let ((,cv ,ctx) (,pv ,p) (,gv ,g) (,fv ,first) (,mask 0))
       (declare (type vkgfx ,cv) (type present ,pv) (type gfx ,gv) (type u8 ,fv) (type u32 ,mask))
       (dotimes (,k-var ,count ,mask)
         (let ((,u-var (+ ,fv ,k-var)) (,key-var #xCBF29CE484222325))
           (declare (type u8 ,u-var) (type u64 ,key-var))
           (let ((,en ,derive-enabled-form))
             (declare (type u32 ,en))
             ,sampler-key-form
             (pair-prepare-sampled-unit ((vgx-pc ,cv) ,pv ,gv ,u-var ,key-var (/= ,en 0)
                                         :depth-rtt ,depth-rtt :allow-3d ,allow-3d)
               ,tex-image-form))
           (setq ,mask (logior ,mask (ash 1 ,u-var))))))))

(defmacro present-vkgfx-stage-draw-data
    ((p base-words table-dwords w0 w1 nbuf-fn addr-fn bytes-fn slot-fn table-fn tn-fn
      &key rect-p indexed-p count rect-slot index-var index-form))
  "Stage two draw stages' tables and buffers into P's upload buffer (with optional rect-list u32 index staging) -> 1 or 0."
  (let ((at (gensym "AT")) (next (gensym "NEXT")) (cnt (gensym "CNT")))
    (if rect-slot
        `(pair-stage-draw-data
           (,p ,base-words ,table-dwords ,w0 ,w1 ,nbuf-fn ,addr-fn ,bytes-fn ,slot-fn ,table-fn ,tn-fn ,at ,next)
           (setf (aref (,table-fn ,w0) ,rect-slot) 0)
           (when (and ,rect-p ,indexed-p)
             (let ((,cnt ,count))
               (declare (type u32 ,cnt))
               (when (or (> (+ ,next (* 4 ,cnt)) (* 16 1024 1024)) (> (+ ,at ,next (* 4 ,cnt)) (pr-upload-size ,p)))
                 (return-from pair-stage-draw 0))
               (dotimes (,index-var ,cnt) (host-vkp-put32 (+ ,at ,next (* 4 ,index-var)) ,index-form))
               (setf (aref (,table-fn ,w0) ,rect-slot) (floor ,next 4))
               (setq ,next (logand (+ ,next (* 4 ,cnt) 15) (lognot 15)))))
           (when (> (+ ,at ,next) (pr-upload-size ,p)) (return-from pair-stage-draw 0))
           (host-vkp-put32 (+ ,at (* 4 ,rect-slot)) (aref (,table-fn ,w0) ,rect-slot)))
        `(pair-stage-draw-data
           (,p ,base-words ,table-dwords ,w0 ,w1 ,nbuf-fn ,addr-fn ,bytes-fn ,slot-fn ,table-fn ,tn-fn ,at ,next)))))

(defmacro present-vkgfx-draw
    ((ctx g count indexed-p p-var pg-var
      &key (rect-p nil) (depth-mask nil) pre-derive walk-form compile-vs compile-fs stage-data
           prepare-textures clear-form patch-pipeline tex-mask
           blend-r blend-g blend-b blend-a index-var index-form on-skip on-drawn))
  "Execute one guest-agnostic core:gfx draw on Vulkan through CTX -> nil."
  (let* ((cv (gensym "CTX")) (gv (gensym "G")) (cnt (gensym "CNT")) (a (gensym "A")) (cb (gensym "CB"))
        (vs (gensym "VS")) (fs (gensym "FS")) (tex (gensym "TEX")) (sx (gensym "SX")) (sy (gensym "SY"))
        (rec (gensym "RECT"))
        (skip (lambda (code)
                (if on-skip
                    `(progn (present-vkgfx-skip ,cv ,p-var ,code) (,on-skip ,code) (return-from vkgfx-draw nil))
                    `(return-from vkgfx-draw (present-vkgfx-skip ,cv ,p-var ,code))))))
    `(block vkgfx-draw
       (let ((,cv ,ctx) (,p-var *present*))
         (declare (type vkgfx ,cv) (type present ,p-var))
         (when (= (pr-open ,p-var) 0) (return-from vkgfx-draw nil))
         (present-frame ,p-var)
         (let* ((,gv ,g) (,pg-var *present-gfx*) (,a *present-arena*) (,cb (pr-cb ,p-var)) (,cnt ,count)
                (,rec ,(if rect-p `(if ,rect-p 1 0) 0)))
           (declare (type gfx ,gv ,pg-var) (type u32 ,cnt ,rec))
           (when (= ,cnt 0) (return-from vkgfx-draw nil))
           ,@(when pre-derive `(,pre-derive))
           (unless (present-valid-viewport-p ,gv 32768.0) ,(funcall skip 6))
           (when (= ,walk-form 0) ,(funcall skip 1))
           (let ((,vs ,compile-vs) (,fs ,compile-fs))
             (declare (type u64 ,vs ,fs))
             (when (or (= ,vs 0) (= ,fs 0)) ,(funcall skip 2))
             (when (= ,stage-data 0) ,(funcall skip 3))
             (let ((,tex ,prepare-textures))
               (declare (type u32 ,tex))
               (when (= (present-pass ,p-var ,gv) 0) ,(funcall skip 4))
               ,@(when clear-form `(,clear-form))
               (present-prepare-pipeline-gfx ,p-var ,pg-var ,gv ,vs ,fs)
               (setf (gfx-ref ,pg-var primitive topology) (gfx-rewrite-topology (gfx-ref ,gv primitive topology)))
               ,@(when patch-pipeline `(,patch-pipeline))
               (when (= (present-use-pipeline ,p-var ,a ,cb ,pg-var) 0) ,(funcall skip 5))
               (pair-bind-textures (vgx-pc ,cv) ,p-var ,(if tex-mask `(logand ,tex ,tex-mask) tex))
               (let* ((,sx (min (gfx-ref ,gv scissor 0 x) (pr-pass-width ,p-var)))
                      (,sy (min (gfx-ref ,gv scissor 0 y) (pr-pass-height ,p-var))))
                 (declare (type u32 ,sx ,sy))
                 (present-emit-dynamic-state
                  ,p-var ,a ,cb (gfx-ref ,gv viewport 0 x) (gfx-ref ,gv viewport 0 y)
                  (gfx-ref ,gv viewport 0 width) (gfx-ref ,gv viewport 0 height)
                  (min 1.0 (max 0.0 (gfx-ref ,gv viewport 0 min-depth)))
                  (min 1.0 (max 0.0 (gfx-ref ,gv viewport 0 max-depth)))
                  ,sx ,sy (min (gfx-ref ,gv scissor 0 width) (- (pr-pass-width ,p-var) ,sx))
                  (min (gfx-ref ,gv scissor 0 height) (- (pr-pass-height ,p-var) ,sy))
                  ,(if depth-mask 0 `(gfx-ref ,pg-var depth test))
                  ,(if depth-mask 0 `(gfx-ref ,pg-var depth write))
                  (gfx-ref ,gv depth compare)
                  (if (= ,rec 1) 0 (gfx-ref ,gv raster cull-mode))
                  (gfx-ref ,gv raster front-face)
                  ,(if depth-mask 0 `(gfx-ref ,gv stencil-face 0 reference))
                  ,(if depth-mask 0 `(gfx-ref ,gv stencil-face 1 reference))
                  0 ,blend-r ,blend-g ,blend-b ,blend-a))
               (if (= ,rec 1)
                   (vk-emit-draw ,a ,cb (* 6 (floor ,cnt 3)) 1 0 0)
                   (present-emit-rewritten-draw
                    (,p-var ,a ,cb (gfx-ref ,gv primitive topology) ,cnt ,indexed-p ,index-var
                     ,(funcall skip 6) ,(funcall skip 3))
                    ,index-form))
               (vka-reset ,a)
               (setf (vgx-draws ,cv) (+ (vgx-draws ,cv) 1) (pr-draws ,p-var) (+ (pr-draws ,p-var) 1))
               ,@(when on-drawn `(,on-drawn))))))
       nil)))

(defmacro present-vkgfx-dispatch
    ((ctx p-var nunits nsto sto-fmt base-hash rsrc2 tx ty tz lds gx gy gz extra-var
      &key walk-form prepare-storage prepare-textures compile-module stage-data
           nbuf buf-wr buf-addr buf-bytes addr-var on-writeback (aux-inc 0) on-skip on-dispatched))
  "Execute one guest-agnostic core:grv compute dispatch on Vulkan through CTX -> nil."
  (let ((cv (gensym "CTX")) (pc (gensym "PC")) (data (gensym "DATA")) (why (gensym "WHY"))
        (gxv (gensym "GX")) (gyv (gensym "GY")) (gzv (gensym "GZ")))
    `(block vkgfx-cs
       (let ((,cv ,ctx) (,p-var *present*))
         (declare (type vkgfx ,cv) (type present ,p-var))
         (when (= (pr-open ,p-var) 0) (return-from vkgfx-cs nil))
         (present-frame ,p-var)
         (let ((,gxv ,gx) (,gyv ,gy) (,gzv ,gz) (,pc (vgx-pc ,cv)))
           (declare (type u32 ,gxv ,gyv ,gzv) (type pair-cache ,pc))
           (when (or (= ,gxv 0) (= ,gyv 0) (= ,gzv 0)) (return-from vkgfx-cs nil))
           (macrolet ((cs-skip (,why)
                        (list 'progn (list 'present-vkgfx-cs-skip ',cv ,why)
                              ,@(when on-skip `((list ',on-skip ,why)))
                              nil)))
             (when (= ,walk-form 0) (return-from vkgfx-cs (cs-skip 1)))
             (let ((,data (pair-run-compute-dispatch
                            (,pc ,p-var ,nunits ,nsto ,sto-fmt ,base-hash ,rsrc2 ,tx ,ty ,tz ,lds ,gxv ,gyv ,gzv ,extra-var)
                            :prepare-storage ,prepare-storage
                            :prepare-textures ,prepare-textures
                            :compile-module ,compile-module
                            :stage-data ,stage-data
                            :on-skip cs-skip)))
               (declare (type u32 ,data))
               (unless (= ,data 0)
                 (setf (vgx-dispatches ,cv) (+ (vgx-dispatches ,cv) 1)
                       (vgx-dispatch-aux ,cv) (+ (vgx-dispatch-aux ,cv) ,aux-inc))
                 (maybe-prof-dispatch)
                 (present-readback-compute-buffers
                  (,p-var ,nbuf ,buf-wr ,buf-addr ,buf-bytes (pc-cs-buf-off ,pc) (- ,data 1) ,addr-var)
                  ,on-writeback)
                 ,@(when on-dispatched `(,on-dispatched)))))))
       nil)))

;;; ---- guest-agnostic envshade, progs-cache, vertex-buffer, surface-coherence & detile helpers -------

(defun present-env-vertex-input (pg stride-words)
  "configure the 7-attribute envshade vertex input layout (STRIDE-WORDS u32s per vertex) into PG"
  (declare (type gfx pg) (type u32 stride-words))
  (present-reset-vertex-input pg)
  (dotimes (loc 7)
    (pair-vertex-binding-set pg loc 0
                             (case loc (3 (vk-value VK_FORMAT_R32G32_SFLOAT)) (5 (vk-value VK_FORMAT_R32G32B32_SFLOAT))
                                   (6 (vk-value VK_FORMAT_R32_SFLOAT)) (otherwise (vk-value VK_FORMAT_R32G32B32A32_SFLOAT)))
                             (* 4 stride-words)
                             (case loc (0 0) (1 32) (2 48) (3 88) (4 16) (5 72) (otherwise 64))))
  (setf (gfx-ref pg vertex-binding count) 1)
  nil)

(defun present-vkgfx-env-module (ctx p g kind)
  "cached envshade vertex (KIND 0) or fragment (KIND 1) module in CTX's pair-cache -> slot+1 or 0"
  (declare (type vkgfx ctx) (type present p) (type gfx g) (type u8 kind))
  (let* ((c (vgx-pc ctx)) (key (if (= kind 0) 1 (logior (present-env-key g) 2)))
         (found (pair-module-find c key)))
    (declare (type pair-cache c) (type u64 key) (type u32 found))
    (unless (= found 0) (return-from present-vkgfx-env-module found))
    (let ((a *present-arena*))
      (vka-reset a)
      (let ((h (present-env-module a (pr-device p) g kind)))
        (declare (type u64 h))
        (vka-reset a)
        (if (= h 0) 0 (pair-module-store c p key h))))))

(defmacro present-vkgfx-progs-module
    ((ctx p addr size stage key &key (sb-set 1) (sb-base 0) (sb-readonly 1) (nunits 0)
                                     translate on-fail unit-var unit-words-form))
  "Look up or compile a core:grv -> grvspv shader module in the progs cache -> slot+1 or 0."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (av (gensym "ADDR")) (sv (gensym "SZ")) (stv (gensym "ST"))
        (kv (gensym "KEY")) (bytes (gensym "BYTES")) (hash (gensym "HASH")) (found (gensym "FOUND"))
        (sc (gensym "SC")) (ok (gensym "OK")) (n (gensym "N")) (h (gensym "H")) (f (gensym "F")) (slot (gensym "SLOT"))
        (sbs (gensym "SBS")) (sbb (gensym "SBB")) (sbr (gensym "SBR"))
        (lim (gensym "LIM")) (klo (gensym "KLO")) (khi (gensym "KHI")) (disk-hit (gensym "DH"))
        (mask (gensym "MASK")) (extra (gensym "EXTRA")) (nb (gensym "NB")))
    `(block vkgfx-pmod
       (let* ((,cv ,ctx) (,pv ,p) (,av ,addr) (,sv ,size) (,stv ,stage) (,kv ,key)
              (,bytes (min 65536 (max 16 ,sv))) (,hash (present-mix (host-mem-hash ,av ,bytes) ,sv))
              (,found (progs-find ,av 0 ,stv ,kv)))
         (declare (type vkgfx ,cv) (type present ,pv) (type u32 ,av ,sv ,bytes ,found) (type u8 ,stv) (type u64 ,kv ,hash))
         (when (and (< ,found (+progs-entries+)) (= (progs-check ,found ,hash ,bytes) 1))
           (return-from vkgfx-pmod (if (= (progs-handle ,found) 0) 0 (+ ,found 1))))
         (let* ((,sc (if (= ,stv 0) (gfx-code shade-stage vertex) (gfx-code shade-stage fragment)))
                (,sbs ,sb-set) (,sbb ,sb-base) (,sbr ,sb-readonly)
                (,lim (present-vkgfx-disk-limits 3 ,sbs ,sbb ,sbr 0 20 0 0 0 0 0))
                (,klo (progs-disk-key-lo (present-vkgfx-disk-backend) ,lim (ldb (byte 8 0) ,sc) ,kv ,hash ,sv))
                (,khi (progs-disk-key-hi (present-vkgfx-disk-backend) ,lim (ldb (byte 8 0) ,sc) ,kv ,hash ,sv))
                (,n (present-vkgfx-disk-load-spv ,klo ,khi))
                (,disk-hit (if (> ,n 0) 1 0)))
           (declare (type u32 ,sc ,sbs ,sbb ,sbr ,n) (type u64 ,lim ,klo ,khi) (type u1 ,disk-hit))
           (when (= ,disk-hit 0)
             (let ((,ok ,translate))
               (declare (type u32 ,ok))
               (when (= ,ok 1)
                 (setq ,n (present-vkgfx-takes
                           (isel:grvspv-compile-iface ,sc :sb-set ,sbs :sb-base ,sbb :sb-readonly ,sbr
                                                      :nan-preserve (present-nan-preserve)))))))
           (let ((,h (if (= ,n 0) 0 (present-vk-module (pr-device ,pv) isel:*gs-words* ,n))))
             (declare (type u64 ,h))
             (if (= ,h 0)
                 (progn (setf (vgx-failed ,cv) (+ (vgx-failed ,cv) 1)) ,@(when on-fail `(,on-fail)))
                 (setf (vgx-made ,cv) (+ (vgx-made ,cv) 1)))
             (let* ((,f isel:*gs-iface*)
                    (,mask (if (= ,disk-hit 1) (pdk-mask *progs-disk-meta*) (sif-in-used ,f)))
                    (,extra (if (= ,disk-hit 1) (pdk-extra *progs-disk-meta*)
                                (logior (sif-sampler-used ,f) (ash (sif-reads-color ,f) 32))))
                    (,slot (progs-store ,av 0 ,stv ,kv ,hash ,av (max 16 ,sv) ,h ,mask ,extra)))
               (declare (type u64 ,mask ,extra) (type u32 ,slot))
               (unless (= *progs-evicted* 0) (present-retire-shader ,pv *progs-evicted*))
               (if (= ,disk-hit 1)
                   (progs-disk-apply-meta ,slot)
                   (progn
                     ,@(when (> nunits 0)
                         `((dotimes (,unit-var ,nunits) (progs-set-unit ,slot ,unit-var ,unit-words-form))))
                     (when (and (/= ,h 0) (> ,n 0))
                       (let ((,nb (present-vkgfx-spv-to-payload isel:*gs-words* ,n)))
                         (declare (type u32 ,nb))
                         (when (> ,nb 0)
                           (progs-disk-save-entry ,klo ,khi ,slot ,nunits *progs-disk-payload* ,nb))))))
               (if (= ,h 0) 0 (+ ,slot 1)))))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vkgfx-depth-form-costs ()
    "-> (form-0 form-1): SPIR-V cost units of shader depth transform vs viewport depth range"
    (flet ((u (op type) (or (isa.spirv::spv-op-cost-units op type) 0)))
      (list (+ (* 2 (u "OpAccessChain" 'isa.spirv::u32)) (* 2 (u "OpLoad" 'isa.spirv::u32))
               (* 2 (u "OpBitcast" 'isa.spirv::f32)) (* 2 (u "OpFMul" 'isa.spirv::f32)) (u "OpFAdd" 'isa.spirv::f32))
            0))))

(defmacro vkgfx-depth-form-pick ()
  (let* ((costs (vkgfx-depth-form-costs))
         (forms (stable-sort (list '(0) '(1 "VK_EXT_depth_clip_control" "VK_EXT_depth_range_unrestricted"))
                             #'< :key (lambda (f) (nth (car f) costs)))))
    `(cond ,@(mapcar (lambda (f) `((and ,@(mapcar (lambda (e) `(= (vk-on ,e) 1)) (cdr f))) ,(car f))) forms)
           (t 0))))

(defun present-vkgfx-depth-form (ctx prefix verbose)
  "pick cheapest Vulkan depth transform (0 shader, 1 viewport) supported by the device, logging once"
  (declare (type vkgfx ctx) (type u32 verbose))
  (let* ((want #.(destructuring-bind (c0 c1) (vkgfx-depth-form-costs) (if (< c1 c0) 1 0)))
         (form (vkgfx-depth-form-pick)))
    (declare (type u32 want form))
    (setf (vgx-depth-form ctx) form)
    (when (= (vgx-depth-said ctx) 0)
      (setf (vgx-depth-said ctx) 1)
      (when (>= verbose 1)
        (host-write-string prefix)
        (host-write-string (if (= form 1) ": the depth transform in the viewport (form 1"
                               ": the depth transform in the vertex program (form 0"))
        (host-write-string (if (= want 1) "; the build's 1: costs " "; the build's 0: costs "))
        (host-write-udec #.(first (vkgfx-depth-form-costs)))
        (host-write-string " and ")
        (host-write-udec #.(second (vkgfx-depth-form-costs)))
        (host-write-string ")") (host-newline)))
    form))

(defun present-vkgfx-local-read-p ()
  "1 when VK_KHR_dynamic_rendering_local_read is enabled on this device"
  (if (= (vk-on "VK_KHR_dynamic_rendering_local_read") 1) 1 0))

(defmacro present-vkgfx-uniform-data
    ((p vs fs s-var c-var w0 w1 w2 w3 w4) addr-form)
  "Stage 2 stages x 16 uniform buffers from PROGS-UNIT plus 5 trailer u32 words into P's GCN data block -> 1 or 0."
  (let ((pv (gensym "P")) (vsv (gensym "VS")) (fsv (gensym "FS")) (at (gensym "AT")) (next (gensym "NEXT"))
        (slot (gensym "SLOT")) (words (gensym "WORDS")) (addr (gensym "ADDR")))
    `(block vkgfx-udata
       (let* ((,pv ,p) (,vsv ,vs) (,fsv ,fs) (,at (present-reserve-gcn-data ,pv)) (,next 64))
         (declare (type present ,pv) (type u32 ,vsv ,fsv ,at ,next))
         (when (= ,at #xFFFFFFFF) (return-from vkgfx-udata 0))
         (dotimes (,s-var 2)
           (let ((,slot (- (if (= ,s-var 0) ,vsv ,fsv) 1)))
             (declare (type u32 ,slot))
             (dotimes (,c-var 16)
               (let ((,words (if (< ,c-var 15) (progs-unit ,slot ,c-var) 0)) (,addr ,addr-form))
                 (declare (type u32 ,words ,addr))
                 (if (or (= ,words 0) (= ,addr 0))
                     (host-vkp-put32 (+ ,at (* 4 (+ ,c-var (* 16 ,s-var)))) 0)
                     (progn
                       (when (> (+ ,at (* 4 (+ ,next ,words))) (pr-upload-size ,pv)) (return-from vkgfx-udata 0))
                       (host-vkp-put-guest (+ ,at (* 4 ,next)) ,addr (* 4 ,words) 0)
                       (host-vkp-put32 (+ ,at (* 4 (+ ,c-var (* 16 ,s-var)))) ,next)
                       (setq ,next (+ ,next ,words))))))))
         (host-vkp-put32 (+ ,at 128) ,w0) (host-vkp-put32 (+ ,at 132) ,w1) (host-vkp-put32 (+ ,at 136) ,w2)
         (host-vkp-put32 (+ ,at 140) ,w3) (host-vkp-put32 (+ ,at 144) ,w4)
         (setf (pr-upload ,pv) (+ ,at (* 4 ,next)))
         (host-vkp-bind-gcn ,at)
         1))))

(defmacro present-vkgfx-upload-vertices
    ((ctx p pg nattr used k-var loc-form code-form count-form stride-form gbytes-form base-form instanced-form))
  "Upload NATTR vertex attributes into CTX's pair-cache and configure PG's vertex bindings -> 0 ok, 1 fail."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (pgv (gensym "PG")) (pc (gensym "PC")) (fed (gensym "FED"))
        (i (gensym "I")) (loc (gensym "LOC")) (code (gensym "CODE")) (vk (gensym "VK")) (cnt (gensym "CNT"))
        (st (gensym "ST")) (hb (gensym "HB")) (gb (gensym "GB")) (base (gensym "BASE")) (inst (gensym "INST"))
        (at (gensym "AT")) (v (gensym "V")) (dst (gensym "DST")))
    `(block vkgfx-vtx
       (let* ((,cv ,ctx) (,pv ,p) (,pgv ,pg) (,pc (vgx-pc ,cv)) (,fed 0))
         (declare (type vkgfx ,cv) (type present ,pv) (type gfx ,pgv) (type pair-cache ,pc) (type u32 ,fed))
         (present-reset-vertex-input ,pgv)
         (dotimes (,i 16) (setf (aref (pc-vb-offsets ,pc) ,i) 0))
         (dotimes (,k-var ,nattr)
           (let* ((,loc ,loc-form) (,code ,code-form) (,vk (vk-format-of ,code :vertex)) (,inst ,instanced-form)
                  (,cnt ,count-form) (,st ,stride-form) (,hb (vk-format-host-bytes ,code :vertex))
                  (,gb ,gbytes-form) (,base ,base-form))
             (declare (type u32 ,loc ,code ,vk ,cnt ,st ,hb ,gb ,base))
             (when (< ,loc 16)
               (when (= ,vk 0) (return-from vkgfx-vtx 1))
               (let ((,at (pair-upload-vertex-stream (,pc ,pv ,code ,base ,cnt ,st ,gb ,hb :v-var ,v :at-var ,dst)
                            :packed-form (host-vkp-put-guest ,dst ,base (* ,cnt ,gb) (vk-format-transform ,code :vertex))
                            :element-form (present-vk-convert-le :vertex ,code (wrap 32 (+ ,base (* ,v ,st)))
                                                                 (+ ,dst (* ,v ,hb)) 1 ,gb ,hb))))
                 (declare (type u32 ,at))
                 (when (= ,at #xFFFFFFFF) (return-from vkgfx-vtx 1))
                 (setf (aref (pc-vb-offsets ,pc) ,loc) ,at ,fed (logior ,fed (ash 1 ,loc)))
                 (pair-vertex-binding-set ,pgv ,loc ,loc ,vk (if (= ,st 0) 0 ,hb) 0
                                          (if ,inst (gfx-code input-rate instance) (gfx-code input-rate vertex)))))))
         (setf (gfx-ref ,pgv vertex-binding count) 16 (pc-vb-count ,pc) 16)
         (if (= (logand ,used (lognot ,fed)) 0) 0 1)))))

(defun present-vkgfx-note-target (ctx image format)
  "record IMAGE as known with FORMAT in CTX; a first-seen image starts stale"
  (declare (type vkgfx ctx) (type u32 image format))
  (when (and (/= image 0) (< image 2048))
    (when (= (aref (vgx-known ctx) image) 0)
      (setf (aref (vgx-known ctx) image) 1 (aref (vgx-stale ctx) image) 1))
    (setf (aref (vgx-fmt ctx) image) format))
  nil)

(defmacro present-vkgfx-load-color-pixels ((ctx p image w h x-var y-var) pixel-rgba-form)
  "Upload W x H RGBA8 pixels from PIXEL-RGBA-FORM into IMAGE -> 1 or 0."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (im (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H")) (at (gensym "AT")))
    `(let ((,cv ,ctx) (,pv ,p) (,im ,image) (,wv ,w) (,hv ,h))
       (declare (type vkgfx ,cv) (type present ,pv) (type u32 ,im ,wv ,hv))
       (if (present-with-image-upload (,pv ,at ,im 0 0 ,wv ,hv (* 4 ,wv ,hv))
             (dotimes (,y-var ,hv)
               (dotimes (,x-var ,wv)
                 (host-vkp-put32 (+ ,at (* 4 (+ ,x-var (* ,y-var ,wv)))) ,pixel-rgba-form))))
           (progn (setf (vgx-loads ,cv) (wrap 32 (+ (vgx-loads ,cv) 1))) 1)
           0))))

(defmacro present-vkgfx-load-depth-pixels ((ctx p image fmt-code w h bits x-var y-var) depth-val-form)
  "Upload W x H depth values (BITS bits) from DEPTH-VAL-FORM into IMAGE -> 1 or 0."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (im (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H"))
        (bv (gensym "BITS")) (vkf (gensym "VKF")) (tb (gensym "TB")) (at (gensym "AT")))
    `(let* ((,cv ,ctx) (,pv ,p) (,im ,image) (,wv ,w) (,hv ,h) (,bv ,bits)
            (,vkf (present-surface-vk-format ,fmt-code)) (,tb (pair-depth-texel ,vkf)))
       (declare (type vkgfx ,cv) (type present ,pv) (type u32 ,im ,wv ,hv ,bv ,vkf ,tb))
       (if (present-with-image-upload (,pv ,at ,im 0 0 ,wv ,hv (* ,tb ,wv ,hv))
             (dotimes (,y-var ,hv)
               (dotimes (,x-var ,wv)
                 (pair-put-depth-texel ,at (+ ,x-var (* ,y-var ,wv)) ,tb ,vkf ,depth-val-form ,bv))))
           (progn (setf (vgx-depth-loads ,cv) (wrap 32 (+ (vgx-depth-loads ,cv) 1))) 1)
           0))))

(defmacro present-vkgfx-writeback-color-pixels ((ctx p i x-var y-var rgba-var) write-pixel-form)
  "Read back RGBA8 colour target slot I and run WRITE-PIXEL-FORM for each (X, Y, RGBA) -> nil."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (iv (gensym "I")) (im (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H")))
    `(block vkgfx-wbc
       (let* ((,cv ,ctx) (,pv ,p) (,iv ,i) (,im (aref (pr-target-image ,pv) ,iv))
              (,wv (aref (pr-target-width ,pv) ,iv)) (,hv (aref (pr-target-height ,pv) ,iv)))
         (declare (type vkgfx ,cv) (type present ,pv) (type u32 ,iv ,im ,wv ,hv))
         (when (> (* 4 ,wv ,hv) (* 16 1024 1024)) (return-from vkgfx-wbc nil))
         (unless (= (present-read-image-wait ,pv ,im ,wv ,hv 4) 0) (return-from vkgfx-wbc nil))
         (setf (vgx-pending ,cv) 0 (vgx-writebacks ,cv) (wrap 32 (+ (vgx-writebacks ,cv) 1)))
         (dotimes (,y-var ,hv)
           (dotimes (,x-var ,wv)
             (let ((,rgba-var (host-vkp-get (* 4 (+ ,x-var (* ,y-var ,wv))) 4)))
               (declare (type u32 ,rgba-var))
               ,write-pixel-form))))
       nil)))

(defmacro present-vkgfx-writeback-depth-pixels ((ctx p i fmt-code bits x-var y-var val-var) write-depth-form)
  "Read back depth target slot I and run WRITE-DEPTH-FORM for each (X, Y, VAL) -> nil."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (iv (gensym "I")) (im (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H"))
        (vkf (gensym "VKF")) (tb (gensym "TB")) (bv (gensym "BITS")))
    `(block vkgfx-wbd
       (let* ((,cv ,ctx) (,pv ,p) (,iv ,i) (,im (aref (pr-target-image ,pv) ,iv))
              (,wv (aref (pr-target-width ,pv) ,iv)) (,hv (aref (pr-target-height ,pv) ,iv))
              (,vkf (present-surface-vk-format ,fmt-code)) (,tb (pair-depth-texel ,vkf)) (,bv ,bits))
         (declare (type vkgfx ,cv) (type present ,pv) (type u32 ,iv ,im ,wv ,hv ,vkf ,tb ,bv))
         (when (> (* ,tb ,wv ,hv) (* 16 1024 1024)) (return-from vkgfx-wbd nil))
         (unless (= (present-read-image-wait ,pv ,im ,wv ,hv ,tb) 0) (return-from vkgfx-wbd nil))
         (setf (vgx-pending ,cv) 0 (vgx-depth-writebacks ,cv) (wrap 32 (+ (vgx-depth-writebacks ,cv) 1)))
         (dotimes (,y-var ,hv)
           (dotimes (,x-var ,wv)
             (let ((,val-var (pair-get-depth-texel (+ ,x-var (* ,y-var ,wv)) ,tb ,vkf ,bv)))
               (declare (type u32 ,val-var))
               ,write-depth-form))))
       nil)))

(defmacro present-vkgfx-sync-targets ((ctx pa bytes p-var i-var image-var target-bytes-form) writeback-form)
  "Write back dirty targets overlapping [PA, PA+BYTES) (or all when BYTES=0), mark stale, and flush pending draws."
  (let ((cv (gensym "CTX")) (pav (gensym "PA")) (bv (gensym "BYTES")) (st (gensym "ST")) (en (gensym "END")))
    `(block vkgfx-sync
       (let ((,cv ,ctx) (,pav ,pa) (,bv ,bytes) (,p-var *present*))
         (declare (type vkgfx ,cv) (type u32 ,pav ,bv) (type present ,p-var))
         (when (= (pr-open ,p-var) 0) (return-from vkgfx-sync nil))
         (dotimes (,i-var (pr-target-count ,p-var))
           (let* ((,image-var (aref (pr-target-image ,p-var) ,i-var))
                  (,st (wrap 32 (aref (pr-target-address ,p-var) ,i-var)))
                  (,en (+ ,st ,target-bytes-form)))
             (declare (type u32 ,image-var ,st) (type u64 ,en))
             (when (and (< ,image-var 2048) (/= ,image-var 0)
                        (or (= ,bv 0) (and (< ,pav ,en) (< ,st (+ ,pav ,bv)))))
               (when (= (aref (vgx-dirty ,cv) ,image-var) 1)
                 ,writeback-form
                 (setf (aref (vgx-dirty ,cv) ,image-var) 0))
               (unless (= ,bv 0) (setf (aref (vgx-stale ,cv) ,image-var) 1)))))
         (when (= (vgx-pending ,cv) 1)
           (present-flush ,p-var)
           (setf (vgx-pending ,cv) 0)))
       nil)))

(defmacro present-vkgfx-transfer-surface ((address code w h bytes stride layout at load-p x-var y-var) pixel-addr-form)
  "Copy a linear or tiled colour surface between guest memory and upload offset AT."
  (let ((av (gensym "ADDR")) (cv (gensym "CODE")) (wv (gensym "W")) (hv (gensym "H")) (bv (gensym "BYTES"))
        (sv (gensym "STRIDE")) (lv (gensym "LAY")) (atv (gensym "AT")) (sw (gensym "SWAP")) (ga (gensym "GA"))
        (ua (gensym "UA")) (n (gensym "N")))
    `(let* ((,av ,address) (,cv ,code) (,wv ,w) (,hv ,h) (,bv ,bytes) (,sv ,stride) (,lv ,layout) (,atv ,at)
            (,sw (vk-format-transform ,cv :color)))
       (declare (type u32 ,av ,cv ,wv ,hv ,bv ,sv ,lv ,atv ,sw))
       (dotimes (,y-var ,hv)
         (if (= ,lv 0)
             (let ((,ga (wrap 32 (+ ,av (* ,y-var ,sv)))) (,ua (+ ,atv (* ,y-var ,wv ,bv))) (,n (* ,wv ,bv)))
               (declare (type u32 ,ga ,ua ,n))
               ,(if load-p `(host-vkp-put-guest ,ua ,ga ,n ,sw) `(host-vkp-get-guest ,ga ,ua ,n ,sw)))
             (dotimes (,x-var ,wv)
               (let ((,ga ,pixel-addr-form) (,ua (+ ,atv (* 4 (+ ,x-var (* ,y-var ,wv))))))
                 (declare (type u32 ,ga ,ua))
                 ,(if load-p `(host-vkp-put-guest ,ua ,ga 4 ,sw) `(host-vkp-get-guest ,ga ,ua 4 ,sw)))))))))

(defun present-vkgfx-color-format-ok-p (code)
  "true when colour format CODE has a direct Vulkan host format matching guest byte size"
  (declare (type u32 code))
  (and (/= (vk-format-of code :color) 0) (/= (vk-format-transform code :color) 1)))

(defmacro present-vkgfx-decode-tex-levels
    ((ctx p image w h levels layers f-var k-var x-var y-var lw-var lh-var) texel-form)
  "Decode LEVELS x LAYERS RGBA8 texels into IMAGE (flipping rows when LAYERS=6) and transition to sampled -> 1 or 0."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (im (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H"))
        (lv (gensym "LEVS")) (ly (gensym "LAYS")) (ok (gensym "OK")) (at (gensym "AT")) (flip (gensym "FLIP")))
    `(let ((,cv ,ctx) (,pv ,p) (,im ,image) (,wv ,w) (,hv ,h) (,lv ,levels) (,ly ,layers) (,ok 1))
       (declare (type vkgfx ,cv) (type present ,pv) (type u32 ,im ,wv ,hv ,lv ,ly ,ok))
       (let ((,flip (if (= ,ly 6) 1 0)))
         (declare (type u32 ,flip))
         (dotimes (,f-var ,ly)
           (dotimes (,k-var ,lv)
             (let ((,lw-var (ash ,wv (- ,k-var))) (,lh-var (ash ,hv (- ,k-var))))
               (declare (type u32 ,lw-var ,lh-var))
               (if (present-with-image-upload (,pv ,at ,im ,k-var ,f-var ,lw-var ,lh-var (* 4 ,lw-var ,lh-var))
                     (dotimes (,y-var ,lh-var)
                       (dotimes (,x-var ,lw-var)
                         (host-vkp-put32 (+ ,at (* 4 (+ ,x-var (* (if (= ,flip 1) (- ,lh-var 1 ,y-var) ,y-var) ,lw-var))))
                                         ,texel-form))))
                   (setf (vgx-tex-decoded ,cv) (wrap 32 (+ (vgx-tex-decoded ,cv) 1)))
                   (setq ,ok 0))))))
       (host-vkp-image-use ,im 1)
       ,ok)))

(defmacro present-vkgfx-prepare-env-textures ((ctx p g nunits u-var) levels-form tex-image-form)
  "Prepare NUNITS sampled texture units (RTT or decoded 2D/cube RGBA8) into CTX's pair-cache -> ready mask."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (pc (gensym "PC")) (tgt (gensym "TGT")) (im (gensym "IMG")))
    `(let* ((,cv ,ctx) (,pv ,p) (,gv ,g) (,pc (vgx-pc ,cv)))
       (declare (type vkgfx ,cv) (type present ,pv) (type gfx ,gv) (type pair-cache ,pc))
       (dotimes (,u-var ,nunits)
         (setf (aref (pc-layouts ,pc) ,u-var) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
         (if (= (gfx-ref ,gv texture ,u-var enable) 0)
             (setf (aref (pc-views ,pc) ,u-var) (pair-dummy ,pc ,pv 0))
             (let ((,tgt (present-color-target-image ,pv (gfx-ref ,gv texture ,u-var address))))
               (declare (type u32 ,tgt))
               (if (/= ,tgt 0)
                   (progn (present-sample-image ,pv ,tgt)
                          (setf (aref (pc-views ,pc) ,u-var) (pair-view ,pc ,pv ,tgt 1 0)))
                   (let ((,im ,tex-image-form))
                     (declare (type u32 ,im))
                     (setf (aref (pc-views ,pc) ,u-var)
                           (if (= ,im 0) (pair-dummy ,pc ,pv 0)
                               (pair-view ,pc ,pv ,im ,levels-form
                                          (if (and (= ,u-var 0) (= (gfx-ref ,gv texture ,u-var kind) (gfx-code texture-kind cube))) 1 0))))))))
         (setf (aref (pc-samplers ,pc) ,u-var) (pair-sampler ,pc ,pv ,gv ,u-var)))
       (pair-ready-mask ,pc ,nunits))))

(defmacro present-vkgfx-draw-vb
    ((ctx g p-var pg-var
      &key (vp-limit 32768.0) (vp-flip nil)
           pre-pass-form vs-handle fs-handle (mod-skip 1) (vp-skip 6)
           prepare-textures stage-data (data-skip 2)
           vertex-offset-form (vertex-skip 3)
           index-bytes-form index-addr-form index-u32-p (index-skip 7) (pass-skip 4) (pipe-skip 5) (desc-skip 8)
           (want-read-form 0) clear-form
           vertex-input-form patch-pipeline
           (color-view-form 0) (read-barrier-p nil)
           vp-x vp-y vp-w vp-h vp-min-d vp-max-d sc-x sc-y sc-w sc-h
           (blend-r 0.0) (blend-g 0.0) (blend-b 0.0) (blend-a 0.0)
           (use-pair-vbs nil) count-form (instances-form 1) on-drawn))
  "Execute one guest-agnostic vertex-buffer/indexed core:gfx draw on Vulkan through CTX -> nil."
  (let* ((cv (gensym "CTX")) (gv (gensym "G")) (a (gensym "A")) (cb (gensym "CB")) (pc (gensym "PC"))
         (vs (gensym "VS")) (fs (gensym "FS")) (tex (gensym "TEX")) (voff (gensym "VOFF"))
         (ibytes (gensym "IB")) (iat (gensym "IAT")) (open (gensym "OPEN")) (rd (gensym "RD"))
         (skip (lambda (code) `(return-from vkgfx-dvb (present-vkgfx-skip ,cv ,p-var ,code)))))
    `(block vkgfx-dvb
       (let ((,cv ,ctx) (,p-var *present*))
         (declare (type vkgfx ,cv) (type present ,p-var))
         (when (= (pr-open ,p-var) 0) (return-from vkgfx-dvb nil))
         (present-frame ,p-var)
         (let* ((,gv ,g) (,pg-var *present-gfx*) (,a *present-arena*) (,cb (pr-cb ,p-var)) (,pc (vgx-pc ,cv)))
           (declare (type gfx ,gv ,pg-var) (type pair-cache ,pc))
           ,@(when pre-pass-form `(,pre-pass-form))
           (unless (present-valid-viewport-p ,gv ,vp-limit ,(if vp-flip 1 0)) ,(funcall skip vp-skip))
           (let ((,vs ,vs-handle) (,fs ,fs-handle))
             (declare (type u64 ,vs ,fs))
             (when (or (= ,vs 0) (= ,fs 0)) ,(funcall skip mod-skip))
             (let ((,tex ,(or prepare-textures 0)) (,voff 0)
                   ,@(when index-bytes-form `((,ibytes 0) (,iat 0))))
               (declare (type u32 ,tex ,voff ,@(when index-bytes-form `(,ibytes ,iat))))
               ,@(when stage-data `((when (= ,stage-data 0) ,(funcall skip data-skip))))
               ,@(when vertex-offset-form
                   `((setq ,voff ,vertex-offset-form)
                     (when (= ,voff #xFFFFFFFF) ,(funcall skip vertex-skip))))
               ,@(when index-bytes-form
                   `((setq ,ibytes ,index-bytes-form ,iat (present-upload-block ,p-var ,ibytes))
                     (when (= ,iat #xFFFFFFFF) ,(funcall skip index-skip))
                     (host-vkp-put-guest ,iat ,index-addr-form ,ibytes 0)))
               (let ((,rd ,want-read-form))
                 (declare (type u32 ,rd))
                 (setf (pr-want-read ,p-var) ,rd)
                 (let ((,open (present-pass ,p-var ,gv)))
                   (declare (type u32 ,open))
                   (setf (pr-want-read ,p-var) 0)
                   (when (= ,open 0) ,(funcall skip pass-skip)))
                 ,@(when clear-form `(,clear-form))
                 (present-prepare-pipeline-gfx ,p-var ,pg-var ,gv ,vs ,fs)
                 ,@(when vertex-input-form `((when (= ,vertex-input-form 1) ,(funcall skip vertex-skip))))
                 ,@(when patch-pipeline `(,patch-pipeline))
                 (when (= (present-use-pipeline ,p-var ,a ,cb ,pg-var) 0) ,(funcall skip pipe-skip))
                 (when (= (pair-bind-textures ,pc ,p-var ,tex ,color-view-form) 0) ,(funcall skip desc-skip))
                 ,@(when read-barrier-p `((when (= ,rd 1) (host-vkp-read-barrier ,cb))))
                 (present-emit-dynamic-state
                  ,p-var ,a ,cb ,vp-x ,vp-y ,vp-w ,vp-h ,vp-min-d ,vp-max-d ,sc-x ,sc-y ,sc-w ,sc-h
                  (gfx-ref ,pg-var depth test) (gfx-ref ,pg-var depth write) (gfx-ref ,gv depth compare)
                  (gfx-ref ,gv raster cull-mode) (gfx-ref ,gv raster front-face)
                  (gfx-ref ,gv stencil-face 0 reference) (gfx-ref ,gv stencil-face 1 reference) 0
                  ,blend-r ,blend-g ,blend-b ,blend-a)
                 ,@(if use-pair-vbs
                       `((pair-bind-upload-vbs ,pc ,p-var))
                       `((present-emit-upload-vb ,p-var 0 ,voff)))
                 ,@(if index-bytes-form
                       `((vk-emit-index-buffer ,a ,cb (present-upload-buffer-of ,p-var ,iat) (present-upload-local ,p-var ,iat)
                                               (if ,index-u32-p (gfx-code index-type uint32) (gfx-code index-type uint16)))
                         (vk-emit-draw-indexed ,a ,cb ,count-form ,instances-form 0 0 0))
                       `((vk-emit-draw ,a ,cb ,count-form ,instances-form 0 0)))
                 (vka-reset ,a)
                 (setf (vgx-draws ,cv) (+ (vgx-draws ,cv) 1) (pr-draws ,p-var) (+ (pr-draws ,p-var) 1))
                 ,@(when on-drawn `(,on-drawn)))))))
       nil)))

(defun present-vkgfx-upload-tex-linear (p code base pitch cols rows gbytes image level layer w h)
  "upload a linear texture level (CODE, COLS x ROWS blocks, PITCH bytes/row) into IMAGE -> 0 ok, 1 full"
  (declare (type present p) (type u32 code base pitch cols rows gbytes image level layer w h))
  (let* ((hbytes (vk-format-host-bytes code :texture))
         (at (logand (+ (pr-upload p) 255) (lognot 255)))
         (out-bytes (* cols rows hbytes)))
    (declare (type u32 hbytes at out-bytes))
    (when (> (+ at out-bytes) (pr-upload-size p)) (return-from present-vkgfx-upload-tex-linear 1))
    (host-vkp-tex-cpu-begin at out-bytes)
    (if (and (= pitch (* cols gbytes)) (= (vk-format-transform code :texture) 0))
        (host-vkp-put-guest at base (* pitch rows) 0)
        (dotimes (y rows)
          (present-vk-convert-le :texture code (wrap 32 (+ base (* y pitch))) (+ at (* y cols hbytes)) cols gbytes hbytes)))
    (setf (pr-upload p) (+ at out-bytes))
    (host-vkp-texture-copy image level layer w h 1 at)
    (host-vkp-tex-cpu-end)
    0))

(defun present-vkgfx-upload-tex-paletted (p ctx pipe base pal-addr entries pcols prows mode pitch w h image level layer min-log2)
  "upload and detile a 4/8-bit paletted texture level via PIPE into IMAGE -> 0 ok, 1 full, 2 fail"
  (declare (type present p) (type vkgfx ctx) (type u64 pipe)
           (type u32 base pal-addr entries pcols prows mode pitch w h image level layer min-log2))
  (let* ((at (logand (+ (pr-upload p) 255) (lognot 255)))
         (p4 (= entries 16))
         (src-bytes (if (= mode 2) (* pitch h) (if p4 (floor (+ (* pcols prows) 1) 2) (* pcols prows))))
         (src 16) (pal (+ src (* 4 (floor (+ src-bytes 15) 16)))) (dst (+ pal entries)) (end (+ dst (* w h))))
    (declare (type u32 at src-bytes src pal dst end))
    (unless (detile-block-room-p p at (* 4 end)) (return-from present-vkgfx-upload-tex-paletted 1))
    (host-vkp-put-guest (+ at (* 4 src)) base src-bytes 0)
    (host-vkp-put-guest (+ at (* 4 pal)) pal-addr (* 4 entries) 0)
    (let ((r (detile-dispatch-to-image p pipe at (* w h) src dst w h mode 0 pal (if p4 2 1)
                                       (if (= mode 2) (if p4 (* 2 pitch) pitch) w) min-log2 (floor (+ w 31) 32)
                                       end image level layer w h)))
      (when (= r 0) (setf (vgx-tex-dispatches ctx) (+ (vgx-tex-dispatches ctx) 1)))
      r)))

(defun present-vkgfx-upload-tex-detile (p ctx pipe code base gbytes pcols prows cols rows mode w h image level layer min-log2)
  "convert and detile a tiled/swizzled texture level via PIPE into IMAGE -> 0 ok, 1 full, 2 fail"
  (declare (type present p) (type vkgfx ctx) (type u64 pipe)
           (type u32 code base gbytes pcols prows cols rows mode w h image level layer min-log2))
  (let* ((hbytes (vk-format-host-bytes code :texture)) (eshift 0)
         (at (logand (+ (pr-upload p) 255) (lognot 255)))
         (out-bytes (* cols rows hbytes)))
    (declare (type u32 hbytes eshift at out-bytes))
    (loop while (> (ash 1 eshift) 0) do (when (= (ash 1 eshift) hbytes) (return)) (setq eshift (+ eshift 1)) (when (>= eshift 8) (return-from present-vkgfx-upload-tex-detile 2)))
    (let* ((src 16) (src-words (floor (+ (* pcols prows hbytes) 15) 16)) (dst (+ src (* 4 src-words)))
           (out-words (floor (+ out-bytes 3) 4)) (end (+ dst (* 4 (floor (+ out-words 3) 4)))))
      (declare (type u32 src src-words dst out-words end))
      (unless (detile-block-room-p p at (* 4 end)) (return-from present-vkgfx-upload-tex-detile 1))
      (present-vk-convert-le :texture code base (+ at (* 4 src)) (* pcols prows) gbytes hbytes)
      (let ((r (detile-dispatch-to-image p pipe at out-words src dst cols rows mode eshift 0 0 cols min-log2
                                         (floor (+ cols 31) 32) end image level layer w h)))
        (when (= r 0) (setf (vgx-tex-dispatches ctx) (+ (vgx-tex-dispatches ctx) 1)))
        r))))

(defun present-vkgfx-pass-color-view (p)
  "Vulkan VkImageView of P's current render pass colour target 0"
  (declare (type present p))
  (host-vkp-image-view (aref (pr-pass-color p) 0)))

(defun present-vkgfx-tex-finish-upload (ctx image)
  "transition IMAGE to sampled layout and increment CTX's pair-cache upload counter"
  (declare (type vkgfx ctx) (type u32 image))
  (host-vkp-image-use image 1)
  (let ((c (vgx-pc ctx))) (setf (pc-tex-uploads c) (+ (pc-tex-uploads c) 1)))
  nil)

(defmacro present-vkgfx-ensure-cube-tex
    ((ctx p g u addr key hash-bytes image-var &key (clut-addr 0) (clut-bytes 0)) upload-form)
  "Ensure 2D or cube texture unit U in CTX's pair-cache using UPLOAD-FORM (returns 0 ok, 1 full, 2 unsupported) -> slot+1 or 0."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (uv (gensym "U")) (pc (gensym "PC"))
        (av (gensym "ADDR")) (kv (gensym "KEY")) (hb (gensym "HB")) (ca (gensym "CA"))
        (vk (gensym "VK")) (cube (gensym "CUBE")) (fl (gensym "FL")) (sl (gensym "SLOT"))
        (h (gensym "H")) (r (gensym "R")))
    `(block vkgfx-ctex
       (let* ((,cv ,ctx) (,pv ,p) (,gv ,g) (,uv ,u) (,pc (vgx-pc ,cv)) (,av ,addr) (,kv ,key)
              (,hb ,hash-bytes) (,ca ,clut-addr) (,vk 0) (,cube nil) (,fl 0))
         (declare (type vkgfx ,cv) (type present ,pv) (type gfx ,gv) (type u8 ,uv) (type pair-cache ,pc)
                  (type u32 ,av ,hb ,ca ,vk ,fl) (type u64 ,kv))
         (pair-texture-ensure
           (,pc ,pv ,av ,kv (+ (pr-frames ,pv) 1) ,image-var ,sl
            :return-slot t :vkfmt ,vk :w (gfx-ref ,gv texture ,uv width) :h (gfx-ref ,gv texture ,uv height)
            :layers (if ,cube 6 1) :levels (gfx-ref ,gv texture ,uv levels) :flags ,fl
            :hash-form (let ((,h (present-texture-hash ,av ,hb)))
                         (declare (type u64 ,h))
                         (if (= ,ca 0) ,h (present-mix ,h (host-mem-hash ,ca ,clut-bytes))))
            :on-hit (setf (pc-tex-hits ,pc) (+ (pc-tex-hits ,pc) 1))
            :on-upload-hit (progn (present-end-pass ,pv)
                                  (unless (= ,upload-form 0)
                                    (setf (aref (pc-tex-hash ,pc) ,sl) 0 (pc-tex-full ,pc) (+ (pc-tex-full ,pc) 1))))
            :on-upload-new (progn (present-end-pass ,pv)
                                  (let ((,r ,upload-form))
                                    (declare (type u32 ,r))
                                    (cond ((= ,r 1) (setf (aref (pc-tex-hash ,pc) ,sl) 0 (pc-tex-full ,pc) (+ (pc-tex-full ,pc) 1)))
                                          ((= ,r 2) (setf (aref (pc-tex-address ,pc) ,sl) 0 (aref (pc-tex-key ,pc) ,sl) 0)
                                           (return-from vkgfx-ctex 0))))))
           (setq ,vk (vk-format-of (gfx-ref ,gv texture ,uv format) :texture)
                 ,cube (= (gfx-ref ,gv texture ,uv kind) (gfx-code texture-kind cube))
                 ,fl (logior (if ,cube 1 0) (if (= (vk-srgb-format ,vk) 0) 0 4)))
           (when (= ,vk 0) (return-from vkgfx-ctex 0)))))))

(defmacro present-vkgfx-prepare-masked-textures ((ctx p g mask nunits u-var &key (color-only-rtt nil) (allow-cube nil))
                                                 derive-form tex-image-form)
  "Prepare every unit U in MASK (< NUNITS) into CTX's pair-cache -> MASK."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (mv (gensym "MASK")))
    `(let ((,cv ,ctx) (,pv ,p) (,gv ,g) (,mv ,mask))
       (declare (type vkgfx ,cv) (type present ,pv) (type gfx ,gv) (type u32 ,mv))
       (dotimes (,u-var ,nunits ,mv)
         (when (logbitp ,u-var ,mv)
           ,derive-form
           (pair-prepare-sampled-unit ((vgx-pc ,cv) ,pv ,gv ,u-var nil (= (gfx-ref ,gv texture ,u-var enable) 1)
                                       :color-only-rtt ,color-only-rtt :allow-cube ,allow-cube)
             ,tex-image-form))))))

;;; ---- rewritten-topology indexed draw, stage-cache UBOs, and generic core:gfx textures -----------

(defun present-vkgfx-topology (topology)
  "canonical Vulkan topology for TOPOLOGY (or its DEFGFXREWRITE), #xFF when unsupported"
  (declare (type u8 topology))
  (let ((h (gfx-rewrite-topology topology)))
    (if (> h (gfx-code topology triangle-fan)) #xFF h)))

(defmacro present-vkgfx-upload-indices ((p g topology indexed count first k-var) guest-index-form)
  "Upload u32 indices for TOPOLOGY/INDEXED/COUNT/FIRST into P's upload buffer -> largest index or #xFFFFFFFF."
  (let ((pv (gensym "P")) (gv (gensym "G")) (tv (gensym "TOPO")) (iv (gensym "IDX")) (cv (gensym "CNT"))
        (fv (gensym "FIRST")) (n (gensym "N")) (at (gensym "AT")) (largest (gensym "MAX"))
        (wide (gensym "WIDE")) (ea (gensym "EA")) (q (gensym "Q")) (h (gensym "H")) (ii (gensym "I")))
    `(block vkgfx-idx
       (let* ((,pv ,p) (,gv ,g) (,tv ,topology) (,iv ,indexed) (,cv ,count) (,fv ,first)
              (,n (gfx-rewrite-count ,tv ,cv)) (,at (present-align ,pv)) (,largest 0))
         (declare (type present ,pv) (type gfx ,gv) (type u8 ,tv) (type u1 ,iv)
                  (type u32 ,cv ,fv ,n ,at ,largest))
         (when (> (+ ,at (* 4 ,n)) (pr-upload-size ,pv)) (return-from vkgfx-idx #xFFFFFFFF))
         (let* ((,wide (if (= (gfx-ref ,gv index type) (gfx-code index-type uint32)) 1 0))
                (,ea (wrap 32 (+ (gfx-ref ,gv index address) (* (if (= ,wide 1) 4 2) ,fv)))))
           (when (and (= ,iv 1) (= (gfx-rewrite-indexed ,tv) 0)
                      (<= (the (unsigned-byte 64) (+ ,ea (* (if (= ,wide 1) 4 2) ,n))) #x100000000))
             (setq ,largest (host-vkp-put-indices ,at ,ea ,n ,wide (gfx-ref ,gv primitive restart)
                                                  (logand (gfx-ref ,gv primitive restart-index)
                                                          (if (= ,wide 1) #xFFFFFFFF #xFFFF))))
             (unless (= ,largest #xFFFFFFFF) (setf (pr-upload ,pv) (+ ,at (* 4 ,n))))
             (return-from vkgfx-idx ,largest)))
         (when (and (= ,iv 0) (= ,tv (gfx-code topology quad-list)))
           (let ((,q (floor ,cv 4)))
             (declare (type u32 ,q))
             (when (= (host-vkp-put-quad-indices ,at ,q ,fv) 0)
               (setf (pr-upload ,pv) (+ ,at (* 4 ,n)))
               (return-from vkgfx-idx (if (= ,q 0) 0 (+ ,fv (* 4 ,q) -1))))
             (return-from vkgfx-idx #xFFFFFFFF)))
         (dotimes (,h ,n)
           (let* ((,k-var (+ ,fv (gfx-rewrite-source ,tv ,h ,cv)))
                  (,ii (if (= ,iv 1) ,guest-index-form ,k-var)))
             (unless (= ,ii #xFFFFFFFF) (setq ,largest (max ,largest ,ii)))
             (host-vkp-put32 (+ ,at (* 4 ,h)) ,ii)))
         (setf (pr-upload ,pv) (+ ,at (* 4 ,n)))
         ,largest))))

(defun present-vkgfx-stage-cache-load (ctx p sc frag-p hash state-key guest-hash guest-bytes allow-fpow)
  "Try to satisfy a stage-cache miss from the persistent on-disk SPIR-V cache -> slot + 1, or 0 on miss."
  (declare (type vkgfx ctx) (type present p) (type stage-cache sc)
           (type u1 frag-p allow-fpow) (type u64 hash state-key guest-hash guest-bytes))
  (let* ((st (if (= frag-p 1) (gfx-code shade-stage fragment) (gfx-code shade-stage vertex)))
         (lim (present-vkgfx-disk-limits 1 0 0 1 0 20 0 0 0 0 allow-fpow))
         (klo (progs-disk-key-lo (present-vkgfx-disk-backend) lim (ldb (byte 8 0) st) state-key guest-hash guest-bytes))
         (khi (progs-disk-key-hi (present-vkgfx-disk-backend) lim (ldb (byte 8 0) st) state-key guest-hash guest-bytes))
         (nw (present-vkgfx-disk-load-spv klo khi)))
    (declare (type u32 st nw) (type u64 lim klo khi))
    (when (= nw 0) (return-from present-vkgfx-stage-cache-load 0))
    (let ((handle (present-vk-module (pr-device p) isel:*gs-words* nw)))
      (declare (type u64 handle))
      (when (= handle 0) (return-from present-vkgfx-stage-cache-load 0))
      (let* ((m *progs-disk-meta*)
             (inputs (if (= frag-p 1) 0 (ldb (byte 32 0) (pdk-mask m))))
             (samplers (ldb (byte 32 0) (pdk-extra m)))
             (aux (ldb (byte 16 0) (pdk-corner m)))
             (slot (stage-cache-store sc p hash handle inputs samplers aux)))
        (declare (type u32 inputs samplers slot) (type u16 aux))
        (setf (vgx-made ctx) (+ (vgx-made ctx) 1))
        (+ slot 1)))))

(defun present-vkgfx-compile-stage-cache (ctx p sc frag-p hash aux allow-fpow
                                          &optional (state-key 0) (guest-hash 0) (guest-bytes 0))
  "compile isel:*gs-iface* to SPIR-V, persist to the disk cache, and store in SC -> slot + 1, or 0 on failure"
  (declare (type vkgfx ctx) (type present p) (type stage-cache sc)
           (type u1 frag-p allow-fpow) (type u64 hash state-key guest-hash guest-bytes) (type u32 aux))
  (let* ((st (if (= frag-p 1) (gfx-code shade-stage fragment) (gfx-code shade-stage vertex)))
         (nw (present-vkgfx-takes
               (isel:grvspv-compile-iface st :nan-preserve (present-nan-preserve) :allow-fpow allow-fpow)))
         (handle (present-vk-module (pr-device p) isel:*gs-words* nw)))
    (declare (type u32 st nw) (type u64 handle))
    (when (= handle 0)
      (setf (vgx-failed ctx) (+ (vgx-failed ctx) 1))
      (return-from present-vkgfx-compile-stage-cache 0))
    (let* ((inputs (if (= frag-p 1) 0 (sif-in-used isel:*gs-iface*)))
           (samplers (sif-sampler-used isel:*gs-iface*))
           (slot (stage-cache-store sc p hash handle inputs samplers aux))
           (gh (if (and (= guest-hash 0) (= guest-bytes 0)) hash guest-hash))
           (gb (if (= guest-bytes 0) 1 guest-bytes))
           (nbytes (present-vkgfx-spv-to-payload isel:*gs-words* nw)))
      (declare (type u32 inputs samplers slot nbytes) (type u64 gh gb))
      (when (> nbytes 0)
        (let* ((lim (present-vkgfx-disk-limits 1 0 0 1 0 20 0 0 0 0 allow-fpow))
               (klo (progs-disk-key-lo (present-vkgfx-disk-backend) lim (ldb (byte 8 0) st) state-key gh gb))
               (khi (progs-disk-key-hi (present-vkgfx-disk-backend) lim (ldb (byte 8 0) st) state-key gh gb)))
          (declare (type u64 lim klo khi))
          (progs-disk-save klo khi inputs samplers aux 0
                           (pdk-units *progs-disk-meta*) (pdk-unit-bindless *progs-disk-meta*)
                           *progs-disk-payload* nbytes)))
      (setf (vgx-made ctx) (+ (vgx-made ctx) 1))
      (+ slot 1))))

(defun present-vkgfx-viewport-params (g at)
  "write pass-normalised viewport scale and offset (8 f32 words) into the upload buffer at AT"
  (declare (type gfx g) (type u32 at))
  (let ((pw (float (max 1 (gfx-ref g pass width)) 1.0)) (ph (float (max 1 (gfx-ref g pass height)) 1.0))
        (x (gfx-ref g viewport 0 x)) (w (gfx-ref g viewport 0 width))
        (y (gfx-ref g viewport 0 y)) (h (gfx-ref g viewport 0 height)))
    (host-vkp-put32 at (f32-bits (/ w pw))) (host-vkp-put32 (+ at 4) (f32-bits (/ h ph)))
    (host-vkp-put32 (+ at 8) (f32-bits 1.0)) (host-vkp-put32 (+ at 12) (f32-bits 1.0))
    (host-vkp-put32 (+ at 16) (f32-bits (/ (- (+ (* 2.0 x) w) pw) pw)))
    (host-vkp-put32 (+ at 20) (f32-bits (/ (- (+ (* 2.0 y) h) ph) ph)))
    (host-vkp-put32 (+ at 24) 0) (host-vkp-put32 (+ at 28) 0))
  nil)

(defmacro present-vkgfx-put-constants (vp arr bytes)
  `(host-vkp-put-constants ,vp ,arr ,bytes))

(defun present-vkgfx-bind-programs (ctx up vp fp)
  "deduplicated binding of vertex/fragment UBO offsets VP and FP for upload generation UP"
  (declare (type vkgfx ctx) (type u32 up vp fp))
  (unless (and (/= up 0) (= (vgx-bound-up ctx) up) (= (vgx-bound-vp ctx) vp) (= (vgx-bound-fp ctx) fp))
    (host-vkp-bind-programs vp fp)
    (setf (vgx-bound-up ctx) up (vgx-bound-vp ctx) vp (vgx-bound-fp ctx) fp))
  nil)

(defun present-vkgfx-put32 (at val)
  (declare (type u32 at val))
  (host-vkp-put32 at val)
  nil)

(defun present-vkgfx-shade-debug ()
  (ldb (byte 8 0) (host-vkp-shade-debug)))

(defun present-vkgfx-convert-be (use code src dst n gbytes hbytes)
  "convert N big-endian elements/blocks of CODE for USE (0 texture, 1 shadow, 2 color, 3 vertex)"
  (declare (type u8 use) (type u32 code src dst n gbytes hbytes))
  (case use
    (0 (present-vk-convert-be :texture code src dst n gbytes hbytes))
    (1 (present-vk-convert-be :shadow code src dst n gbytes hbytes))
    (2 (present-vk-convert-be :color code src dst n gbytes hbytes))
    (otherwise (present-vk-convert-be :vertex code src dst n gbytes hbytes)))
  nil)

(defun present-vkgfx-host-block-bytes (code use)
  (declare (type u32 code) (type u8 use))
  (case use
    (0 (vk-format-host-bytes code :texture))
    (1 (vk-format-host-bytes code :shadow))
    (2 (vk-format-host-bytes code :color))
    (otherwise (vk-format-host-bytes code :vertex))))

(defun present-vkgfx-vertex-format-ok-p (code)
  (declare (type u32 code))
  (/= (vk-format-of code :vertex) 0))

(defun present-vkgfx-upload-const4 (p w0 w1 w2 w3)
  "upload a 4-word constant vertex attribute -> upload offset, or #xFFFFFFFF when full"
  (declare (type present p) (type u32 w0 w1 w2 w3))
  (let ((at (present-align p)))
    (when (> (+ at 16) (pr-upload-size p)) (return-from present-vkgfx-upload-const4 #xFFFFFFFF))
    (host-vkp-put32 at w0) (host-vkp-put32 (+ at 4) w1)
    (host-vkp-put32 (+ at 8) w2) (host-vkp-put32 (+ at 12) w3)
    (setf (pr-upload p) (+ at 16))
    at))

(defmacro present-vkgfx-upload-imm4 ((p arr count attr-idx))
  "Upload COUNT 4-word immediate vertex attributes for ATTR-IDX (64 words/vertex) -> offset or #xFFFFFFFF."
  (let ((pv (gensym "P")) (av (gensym "ARR")) (cv (gensym "CNT")) (iv (gensym "I"))
        (at (gensym "AT")) (v (gensym "V")) (k (gensym "K")))
    `(block vkgfx-imm
       (let* ((,pv ,p) (,av ,arr) (,cv ,count) (,iv ,attr-idx) (,at (present-align ,pv)))
         (declare (type present ,pv) (type u32 ,cv ,at) (type u8 ,iv))
         (when (> (+ ,at (* ,cv 16)) (pr-upload-size ,pv)) (return-from vkgfx-imm #xFFFFFFFF))
         (dotimes (,v ,cv)
           (dotimes (,k 4) (host-vkp-put32 (+ ,at (* 16 ,v) (* 4 ,k)) (aref ,av (+ (* 64 ,v) (* 4 ,iv) ,k)))))
         (setf (pr-upload ,pv) (+ ,at (* ,cv 16)))
         ,at))))

(defun present-vkgfx-bind-vertex-attr (ctx pg loc nbind code on imm-p stride at)
  "record vertex buffer offset AT and descriptor in PG for attribute LOC at binding NBIND"
  (declare (type vkgfx ctx) (type gfx pg) (type u8 loc) (type u32 nbind code stride at))
  (let ((vk (if on (vk-format-of code :vertex) (vk-value VK_FORMAT_R32G32B32A32_SFLOAT))))
    (setf (aref (pc-vb-offsets (vgx-pc ctx)) nbind) at)
    (pair-vertex-binding-set pg loc nbind vk
                             (cond (imm-p 16)
                                   ((and on (/= stride 0)) (vk-format-host-bytes code :vertex))
                                   (t 0))))
  nil)

(defun present-vkgfx-commit-draw (ctx p g pg topology indexed listed indices index-count count first-sub vertex-offset tex-mask)
  "bind pipeline, pass-sized dynamic state, VBs, textures, and emit draw/draw-indexed -> 1 ok, 0 skipped"
  (declare (type vkgfx ctx) (type present p) (type gfx g pg) (type u8 topology) (type u1 listed)
           (type u32 indices index-count count first-sub vertex-offset tex-mask))
  (let ((a *present-arena*) (cb (pr-cb p)))
    (setf (gfx-ref pg primitive topology) topology)
    (when (and (/= topology (gfx-code topology triangle-list))
               (/= topology (gfx-code topology line-list))
               (/= topology (gfx-code topology point-list)))
      (setf (gfx-ref pg primitive restart) (gfx-ref g primitive restart)))
    (when (= (present-use-pipeline p a cb pg) 0)
      (return-from present-vkgfx-commit-draw 0))
    (let* ((x (min (max (gfx-ref g scissor 0 x) 0) (pr-pass-width p)))
           (y (min (max (gfx-ref g scissor 0 y) 0) (pr-pass-height p)))
           (sw (min (gfx-ref g scissor 0 width) (- (pr-pass-width p) x)))
           (sh (min (gfx-ref g scissor 0 height) (- (pr-pass-height p) y))))
      (present-emit-dynamic-state
       p a cb 0.0 0.0 (float (pr-pass-width p) 1.0) (float (pr-pass-height p) 1.0)
       (gfx-ref g viewport 0 min-depth) (gfx-ref g viewport 0 max-depth) x y sw sh
       (gfx-ref pg depth test) (gfx-ref pg depth write) (gfx-ref g depth compare)
       (gfx-ref g raster cull-mode) (gfx-ref g raster front-face)
       (gfx-ref g stencil-face 0 reference) (gfx-ref g stencil-face 0 reference) 1
       (gfx-ref g blend-constant r) (gfx-ref g blend-constant g)
       (gfx-ref g blend-constant b) (gfx-ref g blend-constant a)))
    (pair-bind-upload-vbs (vgx-pc ctx) p)
    (pair-bind-textures (vgx-pc ctx) p (logand tex-mask #xFFFFF))
    (if (or indexed (= listed 1))
        (progn
          (vk-emit-index-buffer a cb (present-upload-buffer-of p indices) (present-upload-local p indices)
                                (gfx-code index-type uint32))
          (vk-emit-draw-indexed a cb index-count 1 0 (if indexed vertex-offset 0) 0))
        (vk-emit-draw a cb count 1 first-sub 0))
    (vka-reset a)
    (setf (pr-draws p) (+ (pr-draws p) 1))
    1))

;;; ---- a target and the guest memory under it ----
;;; A console's targets are its memory: what wrote an address last is what a texture there reads. Here a
;;; target is an image of its own, so the presenter must know which is newer. The GPU's writes are seen
;;; (a machine calls PRESENT-VKGFX-MARK-TARGET after a clear or a draw); the CPU's are not, so a few lines
;;; of the memory under the target are hashed when the GPU writes the target and again when something
;;; would read it: a difference says that something else wrote the memory since. The memory is then what
;;; is read, until the GPU writes the target again.

(defun present-vkgfx-memory-mark (address pitch row-bytes rows)
  "a hash of at most 33 lines of 64 bytes among ROWS rows of ROW-BYTES bytes, PITCH apart (0: packed), from
   guest ADDRESS: the first, then two in each halving of the size, so that a small texture in a large
   target's place is seen too"
  (declare (type u32 address pitch row-bytes rows))
  (let ((h (host-mem-hash address (min 64 row-bytes))) (stride (if (= pitch 0) row-bytes pitch))
        (half (ash (* (wrap 64 row-bytes) rows) -1)) (at #x9E3779B9))
    (declare (type u64 h half) (type u32 stride at))
    (dotimes (k 32 h)
      (when (< half 64) (return h))
      (let* ((q (+ half (ash (* half (ash at -8)) -24)))
             (row (wrap 32 (floor q row-bytes))) (x (logand (wrap 32 (mod q row-bytes)) #xFFFFFFC0)))
        (declare (type u64 q) (type u32 row x))
        (setq h (present-mix h (host-mem-hash (wrap 32 (+ address (* row stride) x)) (min 64 (- row-bytes x))))
              at (wrap 32 (+ at #x9E3779B9)))
        (when (= (logand k 1) 1) (setq half (ash half -1)))))))

(defun present-vkgfx-mark-of (ctx address)
  "the entry that holds the mark of the target at ADDRESS, 128 for none"
  (declare (type vkgfx ctx) (type u64 address))
  (dotimes (i 128 128)
    (when (= (aref (vgx-mark-address ctx) i) address) (return i))))

(defun present-vkgfx-mark-new (ctx p)
  "an entry for a new mark: a free one, else one whose target is gone (at most 128 targets live)"
  (declare (type vkgfx ctx) (type present p))
  (let ((free (present-vkgfx-mark-of ctx 0)))
    (declare (type u32 free))
    (when (< free 128) (return-from present-vkgfx-mark-new free))
    (dotimes (i 128 0)
      (when (= (present-target-at p (aref (vgx-mark-address ctx) i)) 0) (return i)))))

(defun present-vkgfx-mark-target (ctx p address pitch row-bytes rows)
  "the GPU wrote the target at ADDRESS (ROWS rows of ROW-BYTES bytes, PITCH apart, 0: packed), or, with
   ROWS 0, the target noted there went to memory: the target is what the memory should hold from now on"
  (declare (type vkgfx ctx) (type present p) (type u64 address) (type u32 pitch row-bytes rows))
  (let ((i (present-vkgfx-mark-of ctx address)))
    (declare (type u32 i))
    (when (or (= address 0) (and (= rows 0) (= i 128)) (and (/= rows 0) (= row-bytes 0)))
      (return-from present-vkgfx-mark-target nil))
    (when (= i 128)
      (setq i (present-vkgfx-mark-new ctx p))
      (setf (aref (vgx-mark-address ctx) i) address))
    (unless (= rows 0)
      (setf (aref (vgx-mark-pitch ctx) i) pitch (aref (vgx-mark-row ctx) i) row-bytes
            (aref (vgx-mark-rows ctx) i) rows))
    (setf (vgx-marks ctx) 1
          (aref (vgx-mark-hash ctx) i)
          (present-vkgfx-memory-mark (wrap 32 address) (aref (vgx-mark-pitch ctx) i) (aref (vgx-mark-row ctx) i)
                                     (aref (vgx-mark-rows ctx) i))))
  nil)

(defun present-vkgfx-target-current-p (ctx address)
  "1 while the target at ADDRESS is newer than the memory under it; 0 when something wrote the memory since the
   GPU wrote the target, or the GPU never did. Always 1 for a machine that notes no target"
  (declare (type vkgfx ctx) (type u64 address))
  (when (= (vgx-marks ctx) 0) (return-from present-vkgfx-target-current-p 1))
  (let ((i (if (= address 0) 128 (present-vkgfx-mark-of ctx address))))
    (declare (type u32 i))
    (cond ((= i 128) 0)
          ((= (aref (vgx-mark-hash ctx) i)
              (present-vkgfx-memory-mark (wrap 32 address) (aref (vgx-mark-pitch ctx) i)
                                         (aref (vgx-mark-row ctx) i) (aref (vgx-mark-rows ctx) i)))
           1)
          (t (setf (aref (vgx-mark-address ctx) i) 0 (vgx-overwritten ctx) (+ (vgx-overwritten ctx) 1))
             0))))

(defmacro define-present-vkgfx-texel-bytes ()
  (let ((fs (remove-if-not (lambda (f) (and (not (tf-host f)) (not (tf-codec f))
                                            (intersection '(:texture :color :depth) (tf-usage f))))
                           *texfmts*)))
    `(defun present-vkgfx-texel-bytes (code)
       "the guest bytes of a texel of format CODE, 0 for a block format or none"
       (declare (type u32 code) (ignorable code))
       (case code ,@(mapcar (lambda (f) `(,(tf-code f) ,(texfmt-block-bytes f))) fs) (otherwise 0)))))
(define-present-vkgfx-texel-bytes)

(defun present-vkgfx-target-at-for (p address want-depth &optional (want-w 0) (want-h 0) (want-bytes 0))
  "render target slot + 1 at ADDRESS preferring matching WANT-W x WANT-H and WANT-DEPTH, breaking ties by recency;
   with WANT-BYTES, only a target whose texels have that many bytes"
  (declare (type present p) (type u64 address) (type u1 want-depth) (type u32 want-w want-h want-bytes))
  (let ((best 0) (best-score 0) (best-use 0))
    (declare (type u32 best best-score best-use))
    (dotimes (i (pr-target-count p) best)
      (when (and (= (aref (pr-target-address p) i) address)
                 (or (= want-bytes 0) (= (present-vkgfx-texel-bytes (aref (pr-target-format p) i)) want-bytes)))
        (let* ((is-d (if (vk-depth-format-p (present-surface-vk-format (aref (pr-target-format p) i))) 1 0))
               (size-ok (and (> want-w 0) (= (aref (pr-target-width p) i) want-w) (= (aref (pr-target-height p) i) want-h)))
               (score (+ 1 (if (= is-d want-depth) 2 0) (if size-ok 4 0)))
               (use (aref (pr-target-use p) i)))
          (when (or (> score best-score) (and (= score best-score) (>= use best-use)))
            (setq best (+ i 1) best-score score best-use use)))))))

(defun present-vkgfx-texture-target (ctx p g u want-depth)
  "slot + 1 of the target that texture unit U reads, 0 when it reads memory: the target at its address, while
   nothing wrote the memory since, if its texels are the texture's size (a block format's never are)"
  (declare (type vkgfx ctx) (type present p) (type gfx g) (type u8 u) (type u1 want-depth))
  (let* ((address (gfx-ref g texture u address)) (bytes (present-vkgfx-texel-bytes (gfx-ref g texture u format)))
         (slot (if (or (= (gfx-ref g texture u enable) 0) (= bytes 0))
                   0
                   (present-vkgfx-target-at-for p address want-depth (gfx-ref g texture u width)
                                                (gfx-ref g texture u height) bytes))))
    (declare (type u64 address) (type u32 bytes slot))
    (if (or (= slot 0) (= (present-vkgfx-target-current-p ctx address) 0)) 0 slot)))

(defun present-vkgfx-depth-target-at-p (p address want-w want-h)
  "T when ADDRESS matches a depth render target in P that is newer than the memory under it"
  (declare (type present p) (type u64 address) (type u32 want-w want-h))
  (let ((slot (present-vkgfx-target-at-for p address 0 want-w want-h)))
    (declare (type u32 slot))
    (and (/= slot 0) (vk-depth-format-p (present-surface-vk-format (aref (pr-target-format p) (- slot 1))))
         (= (present-vkgfx-target-current-p *vkgfx* address) 1))))

(defun present-vkgfx-record-readback (p slot bpp write-back)
  "record an eager readback of colour target SLOT when synchronous write-back is forced -> SLOT or 0"
  (declare (type present p) (type u32 slot bpp) (type u8 write-back))
  (when (or (= slot 0) (= write-back 0) (= (present-writeback-sync-p write-back) 0))
    (return-from present-vkgfx-record-readback 0))
  (let* ((i (- slot 1)) (code (aref (pr-target-format p) i)))
    (when (= (vk-format-transform code :color) 1) (return-from present-vkgfx-record-readback 0))
    (if (= (host-vkp-read-image (aref (pr-target-image p) i) (aref (pr-target-width p) i)
                                (aref (pr-target-height p) i) 0 bpp) 0)
        slot 0)))

(defmacro present-vkgfx-note-main-targets ((ctx p g local-base code-var) format-bytes-form)
  "Record small main-memory (< LOCAL-BASE) colour attachments drawn in this pass for flip write-back."
  (let ((pc (gensym "PC")) (pv (gensym "P")) (gv (gensym "G")) (lb (gensym "LB"))
        (n (gensym "N")) (w (gensym "W")) (h (gensym "H")) (i (gensym "I")) (addr (gensym "ADDR"))
        (sz (gensym "SZ")) (found (gensym "F")) (k (gensym "K")))
    `(let* ((,pc (vgx-pc ,ctx)) (,pv ,p) (,gv ,g) (,lb ,local-base)
            (,n (min 4 (gfx-ref ,gv color-target count)))
            (,w (gfx-ref ,gv pass width)) (,h (gfx-ref ,gv pass height)))
       (declare (type pair-cache ,pc) (type present ,pv) (type gfx ,gv) (type u32 ,lb ,n ,w ,h))
       (dotimes (,i ,n)
         (unless (= (aref (pr-pass-color ,pv) ,i) 0)
           (let ((,addr (gfx-ref ,gv attachment ,i address)))
             (when (and (/= ,addr 0) (< ,addr ,lb))
               (let* ((,code-var (gfx-ref ,gv color-target ,i format)) (,sz (* ,w ,h ,format-bytes-form)))
                 (when (and (> ,sz 0) (<= ,sz 65536) (/= (vk-format-transform ,code-var :color) 1))
                   (let ((,found 0))
                     (declare (type u1 ,found))
                     (dotimes (,k (pc-main-count ,pc))
                       (when (= (aref (pc-main-addrs ,pc) ,k) ,addr) (setq ,found 1)))
                     (when (and (= ,found 0) (< (pc-main-count ,pc) 8))
                       (let ((,k (pc-main-count ,pc)))
                         (setf (aref (pc-main-addrs ,pc) ,k) ,addr
                               (pc-main-count ,pc) (+ ,k 1))))))))))))))

(defmacro present-vkgfx-target-containing ((p address code-var) format-bytes-form)
  "slot + 1 of the colour target that a write-back would store over ADDRESS, or 0: one the GPU wrote since its last
   write-back, its rows as far apart as in guest memory. What lies between its rows is not its own: another target
   may stand there"
  (let ((pv (gensym "P")) (av (gensym "ADDR")) (i (gensym "I")) (base (gensym "BASE")) (row (gensym "ROW"))
        (stride (gensym "STRIDE")))
    `(let ((,pv ,p) (,av ,address))
       (declare (type present ,pv) (type u64 ,av))
       (dotimes (,i (pr-target-count ,pv) 0)
         (let* ((,base (aref (pr-target-address ,pv) ,i)) (,code-var (aref (pr-target-format ,pv) ,i))
                (,row (* (aref (pr-target-width ,pv) ,i) ,format-bytes-form))
                (,stride (max (aref (pr-target-pitch ,pv) ,i) ,row)))
           (declare (type u64 ,base) (type u32 ,code-var ,row ,stride))
           (when (and (= (aref (pr-target-new ,pv) ,i) 1) (/= ,row 0) (>= ,av ,base)
                      (< ,av (+ ,base (* (aref (pr-target-height ,pv) ,i) ,stride)))
                      (< (mod (- ,av ,base) ,stride) ,row)
                      (not (vk-depth-format-p (present-surface-vk-format ,code-var))))
             (return (+ ,i 1))))))))

(defmacro present-vkgfx-bc-codec (code)
  `(if (= (vk-format-of ,code :texture) 0) (texdec-format-kind ,code) 0))

(defun present-vkgfx-srgb-by-view (code srgb)
  "gamma mask (R G B) a VkImageView of CODE can decode itself (7 or 0)"
  (declare (type u32 code) (type u4 srgb))
  (let* ((vk0 (vk-format-of code :texture))
         (vk (if (/= vk0 0) vk0 (vk-decode-format-of code))))
    (declare (type u32 vk0 vk))
    (if (and (= (logand srgb 7) 7) (/= (vk-srgb-format vk) 0)
             (<= (gfx-code component-swizzle r) (vk-texture-channel code 0) (gfx-code component-swizzle b))
             (<= (gfx-code component-swizzle r) (vk-texture-channel code 1) (gfx-code component-swizzle b))
             (<= (gfx-code component-swizzle r) (vk-texture-channel code 2) (gfx-code component-swizzle b)))
        7 0)))

(defun present-vkgfx-texture-key (g u)
  "hash of unit U's texture shape (everything except the address)"
  (declare (type gfx g) (type u8 u))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (setq h (present-mix h (gfx-ref g texture u format)))
    (setq h (present-mix h (logior (gfx-ref g texture u width) (ash (gfx-ref g texture u height) 16)
                                   (ash (gfx-ref g texture u depth) 32) (ash (gfx-ref g texture u levels) 48))))
    (setq h (present-mix h (logior (gfx-ref g texture u kind) (ash (gfx-ref g texture u layout) 8)
                                   (ash (gfx-ref g texture u border) 16) (ash (gfx-ref g texture u pitch) 24))))
    (present-mix h (max 1 (gfx-ref g texture u layers)))))

(defun present-vkgfx-texture-faces (g u)
  (declare (type gfx g) (type u8 u))
  (let ((k (gfx-ref g texture u kind))
        (layers (max 1 (gfx-ref g texture u layers))))
    (declare (type u8 k) (type u32 layers))
    (cond ((or (gfx-texture-cube-p k) (gfx-texture-cube-array-p k)) (max 6 layers))
          ((gfx-texture-d2-array-p k) layers)
          (t 1))))

(defun present-vkgfx-texture-shadow-p (g u)
  (declare (type gfx g) (type u8 u))
  (let ((k (gfx-ref g texture u kind)))
    (or (= k (gfx-code texture-kind d2-shadow))
        (= k (gfx-code texture-kind cube-shadow))
        (= k (gfx-code texture-kind d2-array-shadow))
        (= k (gfx-code texture-kind cube-array-shadow)))))

(defmacro define-present-vkgfx-texture-names ()
  (let ((fs (remove-if-not (lambda (f) (and (not (tf-host f)) (member :texture (tf-usage f)))) *texfmts*)))
    `(defun present-vkgfx-texture-name (code)
       (declare (type u32 code))
       (case code ,@(mapcar (lambda (f) `(,(tf-code f) ,(string-downcase (symbol-name (tf-name f))))) fs)
         (otherwise "?")))))
(define-present-vkgfx-texture-names)

(defmacro present-vkgfx-format-limits ()
  (cond ((eq isa.vk::*vk-limits-source* :spec)
         " has no Vulkan format on this device (XSPE_VK_LIMITS=spec: the device lacks it, or the driver table turns it off)")
        ((eq isa.vk::*vk-limits-source* :dynamic)
         " has no Vulkan format on this device (XSPE_VK_LIMITS=dynamic: the device lacks it, or the driver table turns it off)")
        ((getf isa.vk::*vk-limits-info* :profile)
         " has no Vulkan format on this device (XSPE_VK_LIMITS=profile: the device lacks it, or the driver table turns it off)")
        (t " has no Vulkan format under this build's limits (XSPE_VK_LIMITS=device: this GPU's formats)")))

(defun present-vkgfx-texture-say-once (ctx code use tail)
  (declare (type vkgfx ctx) (type u32 code) (type u8 use))
  (dotimes (i (vgx-no-format-said ctx))
    (when (= (aref (vgx-no-format-codes ctx) i) code) (return-from present-vkgfx-texture-say-once nil)))
  (when (< (vgx-no-format-said ctx) 8)
    (setf (aref (vgx-no-format-codes ctx) (vgx-no-format-said ctx)) code
          (vgx-no-format-said ctx) (+ (vgx-no-format-said ctx) 1))
    (host-write-string "present: texture format ") (host-write-string (present-vkgfx-texture-name code))
    (host-write-string " (#x") (host-write-hex code 5)
    (host-write-string (case use (0 ") sampled") (1 ") sampled with a depth compare") (otherwise ") as a colour target")))
    (host-write-string (present-vkgfx-format-limits)) (host-write-string tail) (host-newline))
  nil)

(defun present-vkgfx-texture-no-format (ctx code use)
  (declare (type vkgfx ctx) (type u32 code) (type u8 use))
  (setf (vgx-no-format ctx) (+ (vgx-no-format ctx) 1))
  (present-vkgfx-texture-say-once ctx code use "; drawn without it, and counted in the status line"))

(defun present-vkgfx-texture-decoded (ctx code)
  (declare (type vkgfx ctx) (type u32 code))
  (setf (vgx-tex-decoded ctx) (+ (vgx-tex-decoded ctx) 1))
  (present-vkgfx-texture-say-once ctx code 0 "; its blocks are decoded on the GPU"))

(defun present-vkgfx-sampler-normalized (ctx p g u)
  "cached VkSampler for unit U forcing normalised coordinates while preserving G's unnormalized flag"
  (declare (type vkgfx ctx) (type present p) (type gfx g) (type u8 u))
  (let ((unnorm (gfx-ref g texture u unnormalized)))
    (declare (type u8 unnorm))
    (setf (gfx-ref g texture u unnormalized) 0)
    (prog1 (pair-sampler-key (vgx-pc ctx) p g u (present-sampler-key g u))
      (setf (gfx-ref g texture u unnormalized) unnorm))))

(defun present-vkgfx-dummy (ctx p kind)
  "1x1 zero/depth dummy texture view for KIND in CTX's cache"
  (declare (type vkgfx ctx) (type present p) (type u8 kind))
  (let* ((k (if (or (= kind (gfx-code texture-kind none)) (>= kind 10))
                (gfx-code texture-kind d2) kind))
         (depth (or (= k (gfx-code texture-kind d2-shadow))
                    (= k (gfx-code texture-kind cube-shadow))
                    (= k (gfx-code texture-kind d2-array-shadow))
                    (= k (gfx-code texture-kind cube-array-shadow))))
         (cube (or (gfx-texture-cube-p k) (gfx-texture-cube-array-p k)))
         (format (if depth (vk-value VK_FORMAT_D16_UNORM) (vk-value VK_FORMAT_R8G8B8A8_UNORM)))
         (layers (if cube 6 1)))
    (when (= (aref (vgx-dummy ctx) k) 0)
      (let ((image (host-vkp-texture 1 1 1 layers 1 format
                                     (logior (if cube 1 0) (if (= k (gfx-code texture-kind d3)) 2 0))))
            (at (present-align p)))
        (when (= image 0) (return-from present-vkgfx-dummy 0))
        (host-vkp-put32 at 0) (setf (pr-upload p) (+ at 4))
        (present-end-pass p)
        (dotimes (f layers) (host-vkp-texture-copy image 0 f 1 1 1 at))
        (host-vkp-image-use image 1)
        (setf (aref (vgx-dummy ctx) k) image)))
    (pair-view-of (vgx-pc ctx) p (aref (vgx-dummy ctx) k) format (present-tex-view-type k)
                  #x06050403 (present-tex-aspect (if depth 1 0) 0) 1 layers)))

(defun present-vkgfx-rtt-view-format (surf-vk tex-code)
  "compatible 32-bit bitcast VkFormat view when sampling colour render target SURF-VK as TEX-CODE"
  (declare (type u32 surf-vk tex-code))
  (if (or (= surf-vk (vk-value VK_FORMAT_B8G8R8A8_UNORM)) (= surf-vk (vk-value VK_FORMAT_R32_SFLOAT)))
      (let ((tvk (vk-format-of tex-code :texture)))
        (declare (type u32 tvk))
        (cond ((or (= tvk (vk-value VK_FORMAT_R16G16_SFLOAT)) (= tvk (vk-value VK_FORMAT_R16G16_UNORM))
                   (= tvk (vk-value VK_FORMAT_R32_SFLOAT)) (= tvk (vk-value VK_FORMAT_B8G8R8A8_UNORM)))
               tvk)
              ((= tvk (vk-value VK_FORMAT_R8G8B8A8_UNORM)) (vk-value VK_FORMAT_B8G8R8A8_UNORM))
              (t surf-vk)))
      surf-vk))

(defmacro present-vkgfx-swizzle-word ((code g u rtt ch-var) rtt-channel-form)
  "4-byte packed component mapping for unit U (through RTT-CHANNEL-FORM when RTT=1, else vk-texture-channel)."
  (let ((cv (gensym "CODE")) (gv (gensym "G")) (uv (gensym "U")) (rv (gensym "RTT"))
        (w (gensym "W")) (o (gensym "O")) (s (gensym "S")) (v (gensym "V")))
    `(let ((,cv ,code) (,gv ,g) (,uv ,u) (,rv ,rtt) (,w 0))
       (declare (type u32 ,cv ,w) (type gfx ,gv) (type u8 ,uv) (type u1 ,rv))
       (dotimes (,o 4 ,w)
         (let* ((,s (case ,o (0 (gfx-ref ,gv texture ,uv swizzle-r)) (1 (gfx-ref ,gv texture ,uv swizzle-g))
                      (2 (gfx-ref ,gv texture ,uv swizzle-b)) (otherwise (gfx-ref ,gv texture ,uv swizzle-a))))
                (,v (if (< ,s (gfx-code component-swizzle r))
                        ,s
                        (let ((,ch-var (- ,s (gfx-code component-swizzle r))))
                          (if (= ,rv 1) ,rtt-channel-form (vk-texture-channel ,cv ,ch-var))))))
           (setq ,w (logior ,w (ash ,v (* 8 ,o)))))))))

(defmacro present-vkgfx-upload-gfx-level
    ((p g u use kind image face level base
      &key level-blocks-fn level-extent-fn level-offset-fn texel-offset-fn format-bytes-fn))
  "Upload one face/level of unit U into IMAGE (with optional GPU TEXDEC when KIND /= 0) -> 0 ok, 1 full."
  (let ((pv (gensym "P")) (gv (gensym "G")) (uv (gensym "U")) (usv (gensym "USE")) (kv (gensym "KIND"))
        (imv (gensym "IMG")) (fv (gensym "FACE")) (lv (gensym "LVL")) (bv (gensym "BASE"))
        (code (gensym "CODE")) (layout (gensym "LAY")) (w (gensym "W")) (h (gensym "H")) (d (gensym "D"))
        (pitch (gensym "PITCH")) (border (gensym "BDR")) (wb (gensym "WB")) (hb (gensym "HB"))
        (ew (gensym "EW")) (eh (gensym "EH")) (dl (gensym "DL")) (gb (gensym "GB")) (hb2 (gensym "HBY"))
        (obpp (gensym "OBPP")) (hdr (gensym "HDR")) (start (gensym "ST")) (at (gensym "AT"))
        (z (gensym "Z")) (y (gensym "Y")) (x (gensym "X")) (row (gensym "ROW")) (src (gensym "SRC")) (dst (gensym "DST")))
    `(block vkgfx-ulvl
       (let* ((,pv ,p) (,gv ,g) (,uv ,u) (,usv ,use) (,kv ,kind) (,imv ,image) (,fv ,face) (,lv ,level) (,bv ,base)
              (,code (gfx-ref ,gv texture ,uv format)) (,layout (gfx-ref ,gv texture ,uv layout))
              (,w (gfx-ref ,gv texture ,uv width)) (,h (gfx-ref ,gv texture ,uv height)) (,d (gfx-ref ,gv texture ,uv depth))
              (,pitch (gfx-ref ,gv texture ,uv pitch)) (,border (gfx-ref ,gv texture ,uv border))
              (,wb (,level-blocks-fn ,code ,w ,lv)) (,hb (,level-blocks-fn ,code ,h ,lv))
              (,ew (,level-extent-fn ,w ,lv)) (,eh (,level-extent-fn ,h ,lv)) (,dl (,level-extent-fn ,d ,lv))
              (,gb (,format-bytes-fn ,code))
              (,hb2 (if (/= ,kv 0) ,gb (present-vkgfx-host-block-bytes ,code ,usv)))
              (,obpp (if (/= ,kv 0) (vk-decode-bytes-of ,code) 0))
              (,hdr (if (/= ,kv 0) (if (> ,dl 1) (* 256 ,dl) 64) 0))
              (,start (wrap 32 (+ ,bv (,level-offset-fn ,code ,layout ,w ,h ,d ,pitch ,border ,lv))))
              (,at (if (/= ,kv 0)
                       (detile-reserve ,pv (+ (* ,wb ,hb ,dl ,gb) (- ,hdr 64)) (* ,ew ,eh ,dl ,obpp))
                       (present-upload-block ,pv (* ,wb ,hb ,dl ,hb2)))))
         (declare (type u32 ,gb ,hb2 ,obpp ,hdr ,start ,at))
         (when (or (= ,at #xFFFFFFFF) (and (/= ,kv 0) (> ,dl 1) (/= (logand (* ,ew ,eh ,obpp) 3) 0)))
           (return-from vkgfx-ulvl 1))
         (dotimes (,z ,dl)
           (dotimes (,y ,hb)
             (let ((,row (+ ,at ,hdr (* ,hb2 ,wb (+ ,y (* ,hb ,z))))))
               (declare (type u32 ,row))
               (if (= ,layout (gfx-code texture-layout linear))
                   (let ((,src (wrap 32 (+ ,start (,texel-offset-fn ,code ,layout ,w ,h ,d ,pitch ,border ,lv 0 ,y ,z)))))
                     (if (/= ,kv 0) (host-vkp-put-guest ,row ,src (* ,wb ,gb) 0)
                         (present-vkgfx-convert-be ,usv ,code ,src ,row ,wb ,gb ,hb2)))
                   (dotimes (,x ,wb)
                     (let ((,src (wrap 32 (+ ,start (,texel-offset-fn ,code ,layout ,w ,h ,d ,pitch ,border ,lv ,x ,y ,z))))
                           (,dst (+ ,row (* ,x ,hb2))))
                       (if (/= ,kv 0) (host-vkp-put-guest ,dst ,src ,gb 0)
                           (present-vkgfx-convert-be ,usv ,code ,src ,dst 1 ,gb ,hb2))))))))
         (let ((,dst (if (/= ,kv 0)
                         (present-vk-tex-decode-slices
                          ,pv ,kv ,code (if (and (= ,kv +texdec-astc+) (/= (logand (gfx-ref ,gv texture ,uv srgb) 7) 0)) 1 0)
                          ,at 0 ,ew ,eh ,dl (* ,wb ,gb) ,hb ,obpp (floor ,hdr 4) *detile-dst*)
                         ,at)))
           (declare (type u32 ,dst))
           (host-vkp-texture-copy ,imv ,lv ,fv ,ew ,eh ,dl ,dst))
         0))))

(defmacro present-vkgfx-upload-gfx-texture
    ((ctx p g u use image &key face-bytes-form level-blocks-fn level-extent-fn level-offset-fn texel-offset-fn format-bytes-fn))
  "Upload every face and mip level of unit U into IMAGE and transition to sampled -> 0 ok, 1 full."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (uv (gensym "U")) (usv (gensym "USE"))
        (imv (gensym "IMG")) (code (gensym "CODE")) (kind (gensym "KIND")) (fb (gensym "FB"))
        (base (gensym "BASE")) (f (gensym "F")) (l (gensym "L")))
    `(block vkgfx-utex
       (let* ((,cv ,ctx) (,pv ,p) (,gv ,g) (,uv ,u) (,usv ,use) (,imv ,image)
              (,code (gfx-ref ,gv texture ,uv format))
              (,kind (if (= ,usv 0) (present-vkgfx-bc-codec ,code) 0))
              (,fb ,face-bytes-form)
              (,base (wrap 32 (gfx-ref ,gv texture ,uv address))))
         (declare (type vkgfx ,cv) (type present ,pv) (type gfx ,gv) (type u8 ,uv ,usv) (type u32 ,imv ,code ,kind ,fb ,base))
         (dotimes (,f (present-vkgfx-texture-faces ,gv ,uv))
           (dotimes (,l (gfx-ref ,gv texture ,uv levels))
             (unless (= (present-vkgfx-upload-gfx-level
                          (,pv ,gv ,uv ,usv ,kind ,imv ,f ,l (wrap 32 (+ ,base (* ,f ,fb)))
                           :level-blocks-fn ,level-blocks-fn :level-extent-fn ,level-extent-fn
                           :level-offset-fn ,level-offset-fn :texel-offset-fn ,texel-offset-fn
                           :format-bytes-fn ,format-bytes-fn))
                        0)
               (host-vkp-image-use ,imv 1)
               (return-from vkgfx-utex 1))))
         (present-vkgfx-tex-finish-upload ,cv ,imv)
         0))))

(defmacro present-vkgfx-ensure-gfx-texture
    ((ctx p g u use bytes-form upload-fn &key picture-hash-form))
  "Ensure core:gfx texture unit U in CTX's pair-cache (supporting BC/ASTC GPU decode fallback) -> slot+1 or 0.
   PICTURE-HASH-FORM: the hash of a display buffer (USE 2), which its flip has made already."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (uv (gensym "U")) (usv (gensym "USE"))
        (pc (gensym "PC")) (addr (gensym "ADDR")) (bytes (gensym "BYTES")) (code (gensym "CODE"))
        (vk (gensym "VK")) (faces (gensym "FACES")) (flags (gensym "FLAGS"))
        (vk0 (gensym "VK0")) (dec (gensym "DEC")) (img (gensym "IMG")) (sl (gensym "SL")))
    `(block vkgfx-gtex
       (let* ((,cv ,ctx) (,pv ,p) (,gv ,g) (,uv ,u) (,usv ,use) (,pc (vgx-pc ,cv))
              (,addr (gfx-ref ,gv texture ,uv address)) (,bytes ,bytes-form)
              (,code (gfx-ref ,gv texture ,uv format)) (,vk 0) (,faces 1) (,flags 0))
         (declare (type vkgfx ,cv) (type present ,pv) (type gfx ,gv) (type u8 ,uv ,usv) (type pair-cache ,pc)
                  (type u32 ,bytes ,code ,vk ,faces ,flags))
         (pair-texture-ensure
           (,pc ,pv ,addr (present-vkgfx-texture-key ,gv ,uv) (+ (pr-frames ,pv) 1) ,img ,sl
            :return-slot t :vkfmt ,vk :w (gfx-ref ,gv texture ,uv width) :h (gfx-ref ,gv texture ,uv height)
            :d (gfx-ref ,gv texture ,uv depth) :layers ,faces :levels (gfx-ref ,gv texture ,uv levels) :flags ,flags
            :hash-form ,(let ((content `(present-texture-hash (wrap 32 ,addr) ,bytes)))
                          (if picture-hash-form `(if (= ,usv 2) ,picture-hash-form ,content) content))
            :on-hit (setf (pc-tex-hits ,pc) (+ (pc-tex-hits ,pc) 1))
            :on-upload-hit (progn (present-end-pass ,pv)
                                  (unless (= (,upload-fn ,pv ,gv ,uv ,usv (aref (pc-tex-image ,pc) ,sl)) 0)
                                    (setf (aref (pc-tex-hash ,pc) ,sl) 0 (pc-tex-full ,pc) (+ (pc-tex-full ,pc) 1))))
            :on-upload-new (progn (present-end-pass ,pv)
                                  (unless (= (,upload-fn ,pv ,gv ,uv ,usv (aref (pc-tex-image ,pc) ,sl)) 0)
                                    (setf (aref (pc-tex-hash ,pc) ,sl) 0 (pc-tex-full ,pc) (+ (pc-tex-full ,pc) 1)))))
           (let* ((,vk0 (case ,usv (0 (vk-format-of ,code :texture)) (1 (vk-format-of ,code :shadow))
                          (otherwise (vk-format-of ,code :color))))
                  (,dec (and (= ,usv 0) (= ,vk0 0) (/= (texdec-format-kind ,code) 0))))
             (setq ,vk (if ,dec (vk-decode-format-of ,code) ,vk0)
                   ,faces (present-vkgfx-texture-faces ,gv ,uv)
                   ,flags (logior (if (and (or (gfx-texture-cube-p (gfx-ref ,gv texture ,uv kind))
                                               (gfx-texture-cube-array-p (gfx-ref ,gv texture ,uv kind)))
                                           (>= ,faces 6)
                                           (= (mod ,faces 6) 0)
                                           (= (gfx-ref ,gv texture ,uv width) (gfx-ref ,gv texture ,uv height)))
                                      1 0)
                                  (if (= (gfx-ref ,gv texture ,uv kind) (gfx-code texture-kind d3)) 2 0)
                                  (if (= (vk-srgb-format ,vk) 0) 0 4)))
             (when (and ,dec (/= ,vk 0)) (present-vkgfx-texture-decoded ,cv ,code))
             (when (= ,vk 0)
               (present-vkgfx-texture-no-format ,cv ,code ,usv)
               (return-from vkgfx-gtex 0))))))))

;;; ---- a cube whose faces were drawn ----
;;; Each face of a console's cube, and each of its levels, is a target of its own: a 2D image. The view a cube's
;;; shader reads must be a cube's (VUID-vkCmdDraw-viewType-07752: with a 2D view it reads past the image's end), so
;;; the faces are copied into one image with six layers, on the GPU, again when one of them was drawn since.

(defun present-vkgfx-cube-target (ctx p address width height bytes format)
  "slot + 1 of the colour target at ADDRESS that is WIDTH x HEIGHT, has texels of BYTES bytes and is newer than the
   memory there, 0 for none; with a FORMAT, only a target of that format"
  (declare (type vkgfx ctx) (type present p) (type u64 address) (type u32 width height bytes format))
  (let* ((slot (present-vkgfx-target-at-for p address 0 width height bytes)) (i (- (max slot 1) 1))
         (code (aref (pr-target-format p) i)))
    (declare (type u32 slot i code))
    (if (or (= slot 0) (/= (aref (pr-target-width p) i) width) (/= (aref (pr-target-height p) i) height)
            (and (/= format 0) (/= code format)) (vk-depth-format-p (present-surface-vk-format code))
            (= (present-vkgfx-target-current-p ctx address) 0))
        0
        slot)))

(defmacro present-vkgfx-cube-levels ((ctx p g u) face-bytes-form level-offset-fn)
  "how many levels of unit U's cube, from level 0 on, have a target of one format for each of the six faces; CTX's
   CUBE-SLOT gets them. FACE-BYTES-FORM: the guest bytes from one face to the next"
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (uv (gensym "U")) (fb (gensym "FB")) (code (gensym "CODE"))
        (w (gensym "W")) (h (gensym "H")) (bytes (gensym "BYTES")) (fmt (gensym "FMT")) (n (gensym "N")) (l (gensym "L"))
        (f (gensym "F")) (slot (gensym "SLOT")) (at (gensym "AT")))
    `(let* ((,cv ,ctx) (,pv ,p) (,gv ,g) (,uv ,u) (,fb ,face-bytes-form) (,code (gfx-ref ,gv texture ,uv format))
            (,w (gfx-ref ,gv texture ,uv width)) (,h (gfx-ref ,gv texture ,uv height))
            (,bytes (present-vkgfx-texel-bytes ,code)) (,fmt 0) (,n 0))
       (declare (type u32 ,fb ,code ,w ,h ,bytes ,fmt ,n))
       (block vkgfx-cube-levels
         (when (= ,bytes 0) (return-from vkgfx-cube-levels 0))
         (dotimes (,l (min 14 (gfx-ref ,gv texture ,uv levels)))
           (let ((,at (+ (gfx-ref ,gv texture ,uv address)
                         (,level-offset-fn ,code (gfx-ref ,gv texture ,uv layout) ,w ,h (gfx-ref ,gv texture ,uv depth)
                                           (gfx-ref ,gv texture ,uv pitch) (gfx-ref ,gv texture ,uv border) ,l))))
             (declare (type u64 ,at))
             (dotimes (,f 6)
               (let ((,slot (present-vkgfx-cube-target ,cv ,pv (+ ,at (* ,f ,fb)) (max 1 (ash ,w (- ,l)))
                                                       (max 1 (ash ,h (- ,l))) ,bytes ,fmt)))
                 (declare (type u32 ,slot))
                 (when (= ,slot 0) (return-from vkgfx-cube-levels ,n))
                 (setq ,fmt (aref (pr-target-format ,pv) (- ,slot 1)))
                 (setf (aref (vgx-cube-slot ,cv) (+ (* 6 ,l) ,f)) ,slot))))
           (setq ,n (+ ,l 1)))
         ,n))))

(defun present-vkgfx-cube-stamp (ctx p n)
  "changes when one of the first N targets of CTX's CUBE-SLOT was drawn since: a pass gives its targets a new use,
   and a copy (PRESENT-VKGFX-CUBE-FILL) ends the open pass, so what is drawn after it is in another pass"
  (declare (type vkgfx ctx) (type present p) (type u32 n))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (dotimes (k n h)
      (let* ((i (- (aref (vgx-cube-slot ctx) k) 1)) (image (aref (pr-target-image p) i)))
        (declare (type u32 i image))
        (setq h (present-mix (present-mix h (logior (aref (pr-target-use p) i) (ash image 32))) (host-vkp-image-gen image)))))))

(defun present-vkgfx-cube-fill (ctx p image levels width height)
  "the targets in CTX's CUBE-SLOT copied into IMAGE's faces and LEVELS -> 1, 0 when one could not be. Each target is
   left as a texture's image is: another unit of this draw may read it as the 2D texture it is too"
  (declare (type vkgfx ctx) (type present p) (type u32 image levels width height))
  (let ((ok 1))
    (declare (type u1 ok))
    (setf (vgx-cube-copies ctx) (wrap 32 (+ (vgx-cube-copies ctx) 1)))
    (present-end-pass p)
    (dotimes (l levels)
      (dotimes (f 6)
        (let ((src (aref (pr-target-image p) (- (aref (vgx-cube-slot ctx) (+ (* 6 l) f)) 1))))
          (declare (type u32 src))
          (when (= (host-vkp-image-blit src image l f (max 1 (ash width (- l))) (max 1 (ash height (- l)))) 0) (setq ok 0))
          (host-vkp-image-use src 1)
          (setf (aref (pr-sampled p) src) 1))))
    (host-vkp-image-use image 1)
    ok))

(defun present-vkgfx-cube-image (ctx p g u levels)
  "slot + 1 in the pair cache of the cube of unit U whose LEVELS are the targets in CTX's CUBE-SLOT, 0 when it cannot
   be made"
  (declare (type vkgfx ctx) (type present p) (type gfx g) (type u8 u) (type u32 levels))
  (let* ((pc (vgx-pc ctx)) (w (gfx-ref g texture u width)) (h (gfx-ref g texture u height))
         (vk (present-surface-vk-format (aref (pr-target-format p) (- (aref (vgx-cube-slot ctx) 0) 1)))))
    (declare (type u32 w h vk))
    (macrolet ((fill ()
                 '(when (= (present-vkgfx-cube-fill ctx p image levels w h) 0)
                   (setf (aref (pc-tex-hash pc) slot) 0 (pc-tex-full pc) (+ (pc-tex-full pc) 1)))))
      (pair-texture-ensure
          (pc p (gfx-ref g texture u address) (present-mix (present-vkgfx-texture-key g u) (logior (ash vk 32) (ash levels 8) 6))
           (+ (pr-frames p) 1) image slot
           :check-once nil :return-slot t :vkfmt vk :w w :h h :layers 6 :levels levels
           :flags 5 :hash-form (present-vkgfx-cube-stamp ctx p (* 6 levels))    ; a cube, with views of other formats
           :on-upload-hit (fill) :on-upload-new (fill))))))

(defmacro present-vkgfx-prepare-gfx-unit
    ((ctx p g u ch-var &key depth-fmt-form rtt-channel-form ensure-tex-form face-bytes-form level-offset-fn))
  "Prepare unit U's view, sampler (normalised), and layout into CTX's pair-cache (dummy, RTT with self-read, or cached texture)."
  (let ((cv (gensym "CTX")) (pv (gensym "P")) (gv (gensym "G")) (uv (gensym "U")) (pc (gensym "PC"))
        (kind (gensym "KIND")) (shadow (gensym "SHD")) (tcode (gensym "TC")) (wd (gensym "WD")) (tgt (gensym "TGT"))
        (img (gensym "IMG")) (vk (gensym "VK")) (depth (gensym "DEP")) (byv (gensym "BYV"))
        (vv0 (gensym "VV0")) (vv (gensym "VV")) (self (gensym "SELF")) (entry (gensym "ENT")) (cube (gensym "CUBE"))
        (flat (gensym "FLAT")) (cent (gensym "CENT")))
    `(let* ((,cv ,ctx) (,pv ,p) (,gv ,g) (,uv ,u) (,pc (vgx-pc ,cv))
            (,kind (gfx-ref ,gv texture ,uv kind)) (,shadow (present-vkgfx-texture-shadow-p ,gv ,uv))
            (,tcode (gfx-ref ,gv texture ,uv format))
            (,wd (if (or ,shadow ,depth-fmt-form) 1 0))
            ;; a target is one 2D image: what a cube's or a volume's shader reads is never it
            (,flat (= (present-tex-view-type ,kind) (vk-value VK_IMAGE_VIEW_TYPE_2D)))
            (,tgt (if ,flat (present-vkgfx-texture-target ,cv ,pv ,gv ,uv ,wd) 0))
            (,cube (if (and (= (gfx-ref ,gv texture ,uv enable) 1) (= ,wd 0) (gfx-texture-cube-p ,kind))
                       (present-vkgfx-cube-levels (,cv ,pv ,gv ,uv) ,face-bytes-form ,level-offset-fn)
                       0))
            (,cent (if (= ,cube 0) 0 (present-vkgfx-cube-image ,cv ,pv ,gv ,uv ,cube))))
       (cond ((or (= (gfx-ref ,gv texture ,uv enable) 0) (= ,kind (gfx-code texture-kind none)))
              (setf (aref (pc-views ,pc) ,uv) (present-vkgfx-dummy ,cv ,pv ,kind)
                    (aref (pc-layouts ,pc) ,uv) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)))
             ((/= ,tgt 0)
              (let* ((,img (aref (pr-target-image ,pv) (- ,tgt 1)))
                     (,vk (present-surface-vk-format (aref (pr-target-format ,pv) (- ,tgt 1))))
                     (,depth (vk-depth-format-p ,vk))
                     (,byv (if (or ,depth ,shadow) 0 (present-vkgfx-srgb-by-view ,tcode (gfx-ref ,gv texture ,uv srgb))))
                     (,vv0 (if ,depth ,vk (present-vkgfx-rtt-view-format ,vk ,tcode)))
                     (,vv (if (and (/= ,byv 0) (/= (vk-srgb-format ,vv0) 0)) (vk-srgb-format ,vv0) ,vv0))
                     (,self (and (not ,depth) (= (gfx-ref ,gv texture ,uv address) (gfx-ref ,gv attachment 0 address)))))
                (if ,self (setf (pr-want-read ,pv) 1) (present-sample-image ,pv ,img))
                (setf (pc-tex-rtt ,pc) (+ (pc-tex-rtt ,pc) 1)
                      (aref (pc-views ,pc) ,uv)
                      (pair-view-of ,pc ,pv ,img ,vv (vk-value VK_IMAGE_VIEW_TYPE_2D)
                                    (if ,depth #x03030303 (present-vkgfx-swizzle-word (,tcode ,gv ,uv 1 ,ch-var) ,rtt-channel-form))
                                    (present-tex-aspect (if ,depth 1 0) 0) 1 1)
                      (aref (pc-layouts ,pc) ,uv) (cond (,self (vk-value VK_IMAGE_LAYOUT_GENERAL))
                                                        (,depth (vk-value VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL))
                                                        (t (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))))))
             ((/= ,cent 0)
              (let* ((,vk (aref (pc-tex-vkformat ,pc) (- ,cent 1)))
                     (,byv (present-vkgfx-srgb-by-view ,tcode (gfx-ref ,gv texture ,uv srgb)))
                     (,vv0 (present-vkgfx-rtt-view-format ,vk ,tcode))
                     (,vv (if (and (/= ,byv 0) (/= (vk-srgb-format ,vv0) 0)) (vk-srgb-format ,vv0) ,vv0)))
                (setf (pc-tex-rtt ,pc) (+ (pc-tex-rtt ,pc) 1)
                      (aref (pc-views ,pc) ,uv)
                      (pair-view-of ,pc ,pv (aref (pc-tex-image ,pc) (- ,cent 1)) ,vv (vk-value VK_IMAGE_VIEW_TYPE_CUBE)
                                    (present-vkgfx-swizzle-word (,tcode ,gv ,uv 1 ,ch-var) ,rtt-channel-form)
                                    (present-tex-aspect 0 0) ,cube 6)
                      (aref (pc-layouts ,pc) ,uv) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))))
             (t
              (let ((,entry ,ensure-tex-form))
                (if (= ,entry 0)
                    (setf (aref (pc-views ,pc) ,uv) (present-vkgfx-dummy ,cv ,pv ,kind)
                          (aref (pc-layouts ,pc) ,uv) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
                    (let* ((,vk (aref (pc-tex-vkformat ,pc) (- ,entry 1)))
                           (,byv (if ,shadow 0 (present-vkgfx-srgb-by-view ,tcode (gfx-ref ,gv texture ,uv srgb)))))
                      (setf (aref (pc-views ,pc) ,uv)
                            (pair-view-of ,pc ,pv (aref (pc-tex-image ,pc) (- ,entry 1))
                                          (if (= ,byv 0) ,vk (vk-srgb-format ,vk)) (present-tex-view-type ,kind)
                                          (if ,shadow #x03030303 (present-vkgfx-swizzle-word (,tcode ,gv ,uv 0 ,ch-var) ,rtt-channel-form))
                                          (present-tex-aspect (if (vk-depth-format-p ,vk) 1 0) 0)
                                          (gfx-ref ,gv texture ,uv levels) (present-vkgfx-texture-faces ,gv ,uv))
                            (aref (pc-layouts ,pc) ,uv) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)))))))
       (setf (aref (pc-samplers ,pc) ,uv) (present-vkgfx-sampler-normalized ,cv ,pv ,gv ,uv))
       nil)))

;;; ---- direct core:gfx Vulkan replay, state-change planning & compiled SPIR-V compute dispatch ----

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun present-vkgfx-vk-fields (fields)
    (mapcar (lambda (gf) (list (intern (symbol-name (first gf)) :isa.vk) (intern (symbol-name (second gf)) :isa.vk)))
            fields))

  (defun present-vkgfx-emit-step-form (cmd a cb g pso-dirty-sym)
    (cond
      ((string= cmd "vkCmdSetViewport")
       `(vk-emit-viewport ,a ,cb 0 (gfx-ref ,g viewport 0 x) (gfx-ref ,g viewport 0 y)
                          (gfx-ref ,g viewport 0 width) (gfx-ref ,g viewport 0 height)
                          (gfx-ref ,g viewport 0 min-depth) (gfx-ref ,g viewport 0 max-depth)))
      ((string= cmd "vkCmdSetScissor")
       `(vk-emit-scissor ,a ,cb 0 (gfx-ref ,g scissor 0 x) (gfx-ref ,g scissor 0 y)
                         (gfx-ref ,g scissor 0 width) (gfx-ref ,g scissor 0 height)))
      ((string= cmd "vkCmdSetDepthTestEnable")
       `(vk-emit-depth ,a ,cb (gfx-depth-test ,g) (gfx-depth-write ,g) (gfx-depth-compare ,g)))
      ((string= cmd "vkCmdSetCullMode")
       `(vk-emit-raster ,a ,cb (gfx-raster-cull-mode ,g) (gfx-raster-front-face ,g)))
      ((string= cmd "vkCmdSetStencilReference")
       `(vk-emit-stencil-reference ,a ,cb 1 (gfx-ref ,g stencil-face 0 reference)))
      ((string= cmd "vkCmdSetBlendConstants")
       `(vk-emit-blend-constants ,a ,cb (gfx-blend-constant-r ,g) (gfx-blend-constant-g ,g)
                                 (gfx-blend-constant-b ,g) (gfx-blend-constant-a ,g)))
      ((string= cmd "vkCmdBindIndexBuffer")
       `(when (/= (gfx-index-address ,g) 0)
          (vk-emit-index-buffer ,a ,cb (gfx-index-buffer ,g) (gfx-index-offset ,g) (gfx-index-type ,g))))
      ((string= cmd "vkCmdBeginRendering") `(vk-emit-begin-rendering ,a ,cb ,g 0))
      ((string= cmd "vkCmdBindPipeline") `(setf ,pso-dirty-sym 1))
      (t nil))))

(defmacro present-vkgfx-lower-writes (writes-expr arena cb dst-gfx pso-dirty-place)
  "Plan Vulkan emissions at compile time for a guest command's core:gfx WRITES-EXPR via vk-state-change-plan."
  (let* ((writes (present-vkgfx-vk-fields (eval writes-expr)))
         (plan (vk-state-change-plan writes :dynamic *present-dynamic-states*))
         (forms (remove nil (mapcar (lambda (c) (present-vkgfx-emit-step-form c arena cb dst-gfx pso-dirty-place))
                                    (getf plan :commands)))))
    `(progn
       ,@(when (eq (getf plan :pass) :restart) `((vk-emit-begin-rendering ,arena ,cb ,dst-gfx 0)))
       ,@(when (member (getf plan :pipeline) '(:switch :create)) `((setf ,pso-dirty-place 1)))
       ,@forms 0)))

(defun present-vkgfx-direct-open (ctx width height mode)
  "open presenter and create default passthrough vertex module for direct core:gfx replay -> 0 or <0"
  (declare (type vkgfx ctx) (type u32 width height mode))
  (setf (vgx-direct-pass-open ctx) 0 (vgx-direct-img ctx) 0 (vgx-direct-w ctx) 0 (vgx-direct-h ctx) 0)
  (let ((rc (present-open width height mode)))
    (declare (type s32 rc))
    (when (< rc 0) (return-from present-vkgfx-direct-open rc))
    (setf (vgx-direct-vs ctx) (present-shader-module *present-arena* (pr-device *present*) 0 0 0 1))
    (vka-reset *present-arena*)
    0))

(defun present-vkgfx-direct-close (ctx)
  "wait, destroy direct PSO and vertex shader module, and close presenter -> 0"
  (declare (type vkgfx ctx))
  (let ((p *present*))
    (when (/= (pr-open p) 0)
      (host-vkp-wait)
      (when (/= (vgx-direct-pso ctx) 0)
        (host-vk-destroy-pipeline (pr-device p) (vgx-direct-pso ctx) 0)
        (setf (vgx-direct-pso ctx) 0))
      (when (/= (vgx-direct-vs ctx) 0)
        (host-vk-destroy-shader-module (pr-device p) (vgx-direct-vs ctx) 0)
        (setf (vgx-direct-vs ctx) 0))
      (present-close)))
  0)

(defun present-vkgfx-direct-set-target (ctx dg vk-img width height)
  (declare (type vkgfx ctx) (type gfx dg) (type u32 vk-img width height))
  (setf (vgx-direct-img ctx) vk-img (vgx-direct-w ctx) width (vgx-direct-h ctx) height
        (gfx-pass-width dg) width (gfx-pass-height dg) height (gfx-pass-layers dg) 1)
  0)

(defmacro present-vkgfx-direct-flush ((ctx dg vb-bufs vb-offs clear-serial-place draw-serial-place pso-dirty-place copy-gfx-fn))
  "Sync guest core:gfx DG to host Vulkan via COPY-GFX-FN and dispatch clears/draws via vk-op-case."
  (let ((cv (gensym "CTX")) (p (gensym "P")) (a (gensym "A")) (dgv (gensym "DG")) (vg (gensym "VG"))
        (cimg (gensym "IMG")) (cb (gensym "CB")) (cs (gensym "CS")) (asp (gensym "ASP"))
        (ds (gensym "DS")) (old (gensym "OLD")) (np (gensym "NP")) (b (gensym "B")))
    `(let* ((,cv ,ctx) (,p *present*) (,a *present-arena*) (,dgv ,dg) (,vg (vgx-direct-vg ,cv)) (,cimg (vgx-direct-img ,cv)))
       (declare (type vkgfx ,cv) (type present ,p) (type gfx ,dgv ,vg) (type u32 ,cimg))
       (,copy-gfx-fn ,dgv ,vg)
       (setf (gfx-pass-width ,vg) (max 1 (vgx-direct-w ,cv)) (gfx-pass-height ,vg) (max 1 (vgx-direct-h ,cv))
             (gfx-pass-layers ,vg) 1 (gfx-multisample-samples ,vg) (max 1 (gfx-multisample-samples ,vg))
             (gfx-multisample-sample-mask ,vg) 1 (gfx-raster-line-width ,vg) 1.0
             (gfx-blend-count ,vg) (max 1 (gfx-color-target-count ,vg))
             (gfx-viewport-count ,vg) (max 1 (gfx-viewport-count ,vg))
             (gfx-scissor-count ,vg) (max 1 (gfx-scissor-count ,vg))
             (gfx-ref ,vg program (gfx-code shade-stage vertex) identity) (vgx-direct-vs ,cv)
             (gfx-ref ,vg program (gfx-code shade-stage fragment) identity) (pr-fs ,p))
       (when (/= ,cimg 0) (setf (gfx-ref ,vg attachment 0 view) (host-vkp-image-view ,cimg)))
       (present-frame ,p)
       (let ((,cb (pr-cb ,p)))
         (declare (type u64 ,cb))
         (when (and (= (vgx-direct-pass-open ,cv) 0) (/= ,cimg 0))
           (host-vkp-image-use ,cimg 0) (vk-emit-begin-rendering ,a ,cb ,vg 0) (vka-reset ,a)
           (setf (vgx-direct-pass-open ,cv) 1))
         (let ((,cs (gfx-clear-serial ,dgv)))
           (declare (type u32 ,cs))
           (when (/= ,cs ,clear-serial-place)
             (setf ,clear-serial-place ,cs)
             (let ((,asp (gfx-clear-aspects ,dgv)))
               (declare (type u32 ,asp))
               (when (/= (logand ,asp 1) 0)
                 (vk-op-case clear (:aspects 1) ("vkCmdClearAttachments" (vk-emit-clear ,a ,cb ,vg)))
                 (vka-reset ,a)))))
         (let ((,ds (gfx-draw-serial ,dgv)))
           (declare (type u32 ,ds))
           (when (/= ,ds ,draw-serial-place)
             (setf ,draw-serial-place ,ds)
             (when (or (= ,pso-dirty-place 1) (= (vgx-direct-pso ,cv) 0))
               (let ((,old (vgx-direct-pso ,cv))
                     (,np (vk-emit-graphics-pipeline ,a (pr-device ,p) (pr-layout ,p) ,vg (present-dynamic))))
                 (declare (type u64 ,old ,np))
                 (vka-reset ,a)
                 (when (/= ,np 0)
                   (when (/= ,old 0) (host-vkp-wait) (host-vk-destroy-pipeline (pr-device ,p) ,old 0))
                   (setf (vgx-direct-pso ,cv) ,np ,pso-dirty-place 0))))
             (when (/= (vgx-direct-pso ,cv) 0)
               (vk-emit-bind-pipeline ,a ,cb (vgx-direct-pso ,cv))
               (vk-emit-viewport ,a ,cb 0 (gfx-ref ,vg viewport 0 x) (gfx-ref ,vg viewport 0 y)
                                 (gfx-ref ,vg viewport 0 width) (gfx-ref ,vg viewport 0 height)
                                 (gfx-ref ,vg viewport 0 min-depth) (gfx-ref ,vg viewport 0 max-depth))
               (vk-emit-scissor ,a ,cb 0 (gfx-ref ,vg scissor 0 x) (gfx-ref ,vg scissor 0 y)
                                (gfx-ref ,vg scissor 0 width) (gfx-ref ,vg scissor 0 height))
               (vk-emit-depth ,a ,cb (gfx-depth-test ,vg) (gfx-depth-write ,vg) (gfx-depth-compare ,vg))
               (vk-emit-raster ,a ,cb (gfx-raster-cull-mode ,vg) (gfx-raster-front-face ,vg))
               (vk-emit-stencil-reference ,a ,cb 1 (gfx-ref ,vg stencil-face 0 reference))
               (vk-emit-blend-constants ,a ,cb (gfx-blend-constant-r ,vg) (gfx-blend-constant-g ,vg)
                                        (gfx-blend-constant-b ,vg) (gfx-blend-constant-a ,vg))
               (dotimes (,b (gfx-vertex-binding-count ,vg))
                 (when (/= (aref ,vb-bufs ,b) 0)
                   (present-emit-vertex-buffer ,p ,a ,cb ,b (aref ,vb-bufs ,b) (aref ,vb-offs ,b))))
               (vk-op-case draw (:kind 0)
                 ("vkCmdDraw" (vk-emit-draw ,a ,cb (gfx-draw-count ,vg) (max 1 (gfx-draw-instances ,vg))
                                            (gfx-draw-first ,vg) (gfx-draw-first-instance ,vg))))
               (vka-reset ,a)
               (setf (pr-draws ,p) (+ (pr-draws ,p) 1))))))
       0)))

(defun present-vkgfx-direct-end-frame (ctx)
  (declare (type vkgfx ctx))
  (let ((p *present*) (a *present-arena*))
    (when (= (vgx-direct-pass-open ctx) 1)
      (vk-emit-end-rendering a (pr-cb p))
      (host-vkp-pass-barrier)
      (vka-reset a)
      (setf (vgx-direct-pass-open ctx) 0))
    (present-frame-end p (vgx-direct-img ctx)))
  0)

(defmacro present-vkgfx-define-compute-shader (var-name count-name op-lambda-fn ops)
  "Compile guest SSA OPS via core:grv (isel::grv-ops -> grvspv-compile) into build-time SPIR-V words."
  `(progn
     (declaim (type (simple-array u32 (,(isa.spirv::spv-total-words))) ,var-name) (type u32 ,count-name))
     (defvar ,var-name
       (let ((a (isa.spirv::make-spv-words))
             (isel::*gs-sb-set* 1) (isel::*gs-sb-base* 2) (isel::*grv-group-log2* 0))
         (isel::grv-reset)
         (isel::grv-ops ,ops ,op-lambda-fn)
         (when (= (isel::grvspv-compile) 0) (error "vkgfx: no SPIR-V module (~D)" isel::*grvspv-why*))
         (dotimes (i isel::*gs-words-n* a) (setf (aref a i) (aref isel::*gs-words* i)))))
     (defconstant ,count-name isel::*gs-words-n*)))

(defun present-vkgfx-dispatch-spv (spv-words spv-nwords w0 w1 out-ea)
  "Create VkShaderModule + compute pipeline from SPIR-V words, seed SSBO[0..1]=(W0,W1), dispatch (1,1,1), copy SSBO[2] to OUT-EA."
  (declare (type (simple-array u32 (#.(isa.spirv::spv-total-words))) spv-words)
           (type u32 spv-nwords w0 w1 out-ea))
  (let* ((p *present*) (dev (pr-device p)))
    (declare (type u64 dev))
    (present-frame p)
    (let ((at (present-upload-block p 256)))
      (declare (type u32 at))
      (when (= at #xFFFFFFFF) (return-from present-vkgfx-dispatch-spv 0))
      (gfx-put-4x32 host-vkp-put32 at w0 w1 0 0)
      (let ((mod (present-vk-module dev spv-words spv-nwords)))
        (declare (type u64 mod))
        (when (= mod 0) (return-from present-vkgfx-dispatch-spv 0))
        (let ((pipe (host-vkp-compute-pipeline mod)))
          (declare (type u64 pipe))
          (host-vk-destroy-shader-module dev mod 0)
          (when (= pipe 0) (return-from present-vkgfx-dispatch-spv 0))
          (host-vkp-compute-dispatch pipe at 0 0 1 1 1)
          (present-flush p) (host-vkp-wait)
          (host-vk-destroy-pipeline dev pipe 0)
          (host-vkp-upload-to-guest out-ea (wrap 32 (+ at 8)) 4)
          1)))))

;;; ---- packed-vec4 batch, CPU-decoded RGBA8 textures & 2-MRT copy pass (envgx & fixed-function) ---

(defun present-vkgfx-swap-rgba (c)
  "swap #xRRGGBBAA <-> little-endian RGBA8 bytes"
  (declare (type u32 c))
  (logior (ldb (byte 8 24) c) (ash (ldb (byte 8 16) c) 8) (ash (ldb (byte 8 8) c) 16) (ash (ldb (byte 8 0) c) 24)))

(defun present-vkgfx-envgx-module (ctx p g kind)
  "cached envgx vertex (KIND 0) or fragment (KIND 1) module in CTX's pair-cache -> slot+1 or 0"
  (declare (type vkgfx ctx) (type present p) (type gfx g) (type u8 kind))
  (let* ((c (vgx-pc ctx)) (key (if (= kind 0) 1 (present-gx-key g))) (found (pair-module-find c key)))
    (declare (type pair-cache c) (type u64 key) (type u32 found))
    (unless (= found 0) (return-from present-vkgfx-envgx-module found))
    (let ((h (present-gx-module *present-arena* (pr-device p) g kind)))
      (declare (type u64 h))
      (vka-reset *present-arena*)
      (if (= h 0) 0 (pair-module-store c p key h)))))

(defun present-vkgfx-envgx-copy-module (ctx p mode)
  "cached envgx copy shader module for MODE in CTX's pair-cache -> slot+1 or 0"
  (declare (type vkgfx ctx) (type present p) (type u32 mode))
  (let* ((c (vgx-pc ctx)) (key (present-gx-copy-key mode)) (found (pair-module-find c key)))
    (declare (type pair-cache c) (type u64 key) (type u32 found))
    (unless (= found 0) (return-from present-vkgfx-envgx-copy-module found))
    (let ((h (present-gx-copy-module *present-arena* (pr-device p) mode)))
      (declare (type u64 h))
      (vka-reset *present-arena*)
      (if (= h 0) 0 (pair-module-store c p key h)))))

(defun present-vkgfx-vec4-vertex-input (pg count)
  "configure COUNT consecutive R32G32B32A32_SFLOAT vertex attributes at binding 0 into PG"
  (declare (type gfx pg) (type u32 count))
  (present-reset-vertex-input pg)
  (dotimes (loc count)
    (pair-vertex-binding-set pg loc 0 (vk-value VK_FORMAT_R32G32B32A32_SFLOAT) (* 16 count) (* 16 loc)))
  (setf (gfx-ref pg vertex-binding count) 1)
  nil)

(defun present-vkgfx-gcn-words (p)
  "reserve 64 u32 words in P's upload buffer for GCN/env data block -> offset or #xFFFFFFFF"
  (declare (type present p))
  (let ((at (present-reserve-gcn-data p)))
    (declare (type u32 at))
    (unless (= at #xFFFFFFFF) (setf (pr-upload p) (+ at 256)))
    at))

(defun present-vkgfx-bind-gcn (at)
  (declare (type u32 at))
  (host-vkp-bind-gcn at)
  nil)

(defmacro present-vkgfx-upload-f32-batch ((p arr nfloats))
  "Upload NFLOATS single-floats from ARR into P's upload buffer -> offset or #xFFFFFFFF."
  (let ((pv (gensym "P")) (av (gensym "ARR")) (nv (gensym "N")) (at (gensym "AT")) (i (gensym "I")))
    `(let* ((,pv ,p) (,av ,arr) (,nv ,nfloats) (,at (present-upload-block ,pv (* 4 ,nv))))
       (declare (type present ,pv) (type u32 ,nv ,at))
       (unless (= ,at #xFFFFFFFF) (dotimes (,i ,nv) (host-vkp-put32 (+ ,at (* 4 ,i)) (f32-bits (aref ,av ,i)))))
       ,at)))

(defun present-vkgfx-upload-fullscreen-tri (p stride-floats)
  "upload 3 fullscreen-triangle vertices of STRIDE-FLOATS each into P's upload buffer -> offset or #xFFFFFFFF"
  (declare (type present p) (type u32 stride-floats))
  (let ((at (present-upload-block p (* 4 3 stride-floats))))
    (declare (type u32 at))
    (unless (= at #xFFFFFFFF)
      (dotimes (i (* 3 stride-floats)) (host-vkp-put32 (+ at (* 4 i)) 0))
      (dotimes (v 3)
        (let ((o (+ at (* 4 stride-floats v))))
          (declare (type u32 o))
          (host-vkp-put32 o (f32-bits (if (= v 1) 3.0 -1.0)))
          (host-vkp-put32 (+ o 4) (f32-bits (if (= v 2) 3.0 -1.0)))
          (host-vkp-put32 (+ o 12) (f32-bits 1.0)))))
    at))

(defmacro present-vkgfx-load-rgba8-array ((p image w h arr swap-p))
  "Upload W*H u32 pixels from ARR (byte-swapped if SWAP-P) into Vulkan target IMAGE -> 1 ok, 0 fail."
  (let ((pv (gensym "P")) (imv (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H"))
        (av (gensym "ARR")) (at (gensym "AT")) (i (gensym "I")))
    `(let ((,pv ,p) (,imv ,image) (,wv ,w) (,hv ,h) (,av ,arr))
       (if (present-with-image-upload (,pv ,at ,imv 0 0 ,wv ,hv (* 4 ,wv ,hv))
             (dotimes (,i (* ,wv ,hv))
               (host-vkp-put32 (+ ,at (* 4 ,i)) ,(if swap-p `(present-vkgfx-swap-rgba (aref ,av ,i)) `(aref ,av ,i)))))
           1 0))))

(defmacro present-vkgfx-load-depth-array ((p image w h depth-code bits arr))
  "Upload W*H depth values (BITS wide) from ARR into Vulkan depth target IMAGE -> 1 ok, 0 fail."
  (let ((pv (gensym "P")) (imv (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H"))
        (av (gensym "ARR")) (vkf (gensym "VKF")) (tb (gensym "TB")) (at (gensym "AT")) (i (gensym "I")))
    `(let* ((,pv ,p) (,imv ,image) (,wv ,w) (,hv ,h) (,av ,arr)
            (,vkf (present-surface-vk-format ,depth-code)) (,tb (pair-depth-texel ,vkf)))
       (declare (type u32 ,vkf ,tb))
       (if (present-with-image-upload (,pv ,at ,imv 0 0 ,wv ,hv (* ,tb ,wv ,hv))
             (dotimes (,i (* ,wv ,hv)) (pair-put-depth-texel ,at ,i ,tb ,vkf (aref ,av ,i) ,bits)))
           1 0))))

(defun present-vkgfx-read-rgba8-pixel (i swap-p)
  (declare (type u32 i))
  (let ((w (host-vkp-get (* 4 i) 4)))
    (if swap-p (present-vkgfx-swap-rgba w) w)))

(defmacro present-vkgfx-read-depth-array ((p image w h depth-code bits arr))
  "Read back Vulkan depth target IMAGE into W*H u32 array ARR -> 1 ok, 0 fail."
  (let ((pv (gensym "P")) (imv (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H"))
        (av (gensym "ARR")) (vkf (gensym "VKF")) (tb (gensym "TB")) (i (gensym "I")))
    `(let* ((,pv ,p) (,imv ,image) (,wv ,w) (,hv ,h) (,av ,arr)
            (,vkf (present-surface-vk-format ,depth-code)) (,tb (pair-depth-texel ,vkf)))
       (declare (type u32 ,vkf ,tb))
       (if (= (present-read-image-wait ,pv ,imv ,wv ,hv ,tb) 0)
           (progn (dotimes (,i (* ,wv ,hv)) (setf (aref ,av ,i) (pair-get-depth-texel ,i ,tb ,vkf ,bits))) 1)
           0))))

(defmacro present-vkgfx-upload-rgba8-tex ((p image w h x-var y-var) pixel-form)
  "Upload W x H RGBA8 texels computed by PIXEL-FORM into IMAGE and transition to sampled -> 1 ok, 0 full."
  (let ((pv (gensym "P")) (imv (gensym "IMG")) (wv (gensym "W")) (hv (gensym "H")) (at (gensym "AT")))
    `(let ((,pv ,p) (,imv ,image) (,wv ,w) (,hv ,h))
       (if (present-with-image-upload (,pv ,at ,imv 0 0 ,wv ,hv (* 4 ,wv ,hv))
             (dotimes (,y-var ,hv)
               (dotimes (,x-var ,wv) (host-vkp-put32 (+ ,at (* 4 (+ ,x-var (* ,y-var ,wv)))) ,pixel-form))))
           (progn (host-vkp-image-use ,imv 1) 1)
           0))))

(defmacro present-vkgfx-ensure-rgba8-tex ((ctx p address key w h image-var &key hash-form decode-form))
  "Ensure CPU-decoded RGBA8 texture in CTX's pair-cache -> Vulkan image handle or 0."
  (let ((cv (gensym "CTX")) (pc (gensym "PC")) (pv (gensym "P")) (sl (gensym "SLOT")))
    `(block vkgfx-r8tex
       (let* ((,cv ,ctx) (,pc (vgx-pc ,cv)) (,pv ,p))
         (pair-texture-ensure
           (,pc ,pv ,address ,key (+ (pr-frames ,pv) 1) ,image-var ,sl
            :vkfmt (vk-value VK_FORMAT_R8G8B8A8_UNORM) :w ,w :h ,h :hash-form ,hash-form
            :on-upload-hit (when (= ,decode-form 0) (setf (aref (pc-tex-hash ,pc) ,sl) 0))
            :on-upload-new (when (= ,decode-form 0)
                             (setf (aref (pc-tex-address ,pc) ,sl) 0 (aref (pc-tex-key ,pc) ,sl) 0)
                             (return-from vkgfx-r8tex 0))))))))

(defmacro present-vkgfx-prepare-rgba8-units ((ctx p nunits used-mask u-var &key image-form sampler-form))
  "Populate NUNITS RGBA8 views/samplers in CTX's pair-cache (dummy white for unused) -> ready mask."
  (let ((cv (gensym "CTX")) (pc (gensym "PC")) (pv (gensym "P")) (um (gensym "MASK")) (img (gensym "IMG")))
    `(let* ((,cv ,ctx) (,pc (vgx-pc ,cv)) (,pv ,p) (,um ,used-mask))
       (declare (type vkgfx ,cv) (type pair-cache ,pc) (type present ,pv) (type u32 ,um))
       (dotimes (,u-var ,nunits)
         (let ((,img (if (logbitp ,u-var ,um) ,image-form 0)))
           (declare (type u32 ,img))
           (setf (aref (pc-layouts ,pc) ,u-var) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
                 (aref (pc-views ,pc) ,u-var) (if (= ,img 0) (pair-dummy ,pc ,pv #xFFFFFFFF) (pair-view ,pc ,pv ,img 1 0))
                 (aref (pc-samplers ,pc) ,u-var) ,sampler-form)))
       (pair-ready-mask ,pc ,nunits))))

(defun present-vkgfx-draw-simple (ctx p g pg vs-slot fs-slot tex-mask vertices vcount nvec4 w h)
  "prepare pipeline, bind textures, emit dynamic state over W x H, bind upload VB 0, draw VCOUNT -> 0 ok, 5 pipe, 8 desc"
  (declare (type vkgfx ctx) (type present p) (type gfx g pg) (type u32 vs-slot fs-slot tex-mask vertices vcount nvec4 w h))
  (let ((pc (vgx-pc ctx)) (a *present-arena*) (cb (pr-cb p)))
    (present-prepare-pipeline-gfx p pg g (pair-module-at pc (- vs-slot 1)) (pair-module-at pc (- fs-slot 1)))
    (present-vkgfx-vec4-vertex-input pg nvec4)
    (setf (gfx-ref pg primitive topology) (gfx-code topology triangle-list)
          (gfx-ref pg depth-target stencil-format) 0 (gfx-ref pg stencil test) 0
          (gfx-ref pg raster depth-negative-one) 0)
    (when (= (present-use-pipeline p a cb pg) 0) (return-from present-vkgfx-draw-simple 5))
    (when (= (pair-bind-textures pc p tex-mask) 0) (return-from present-vkgfx-draw-simple 8))
    (present-emit-dynamic-state
     p a cb 0.0 0.0 (float w 1.0) (float h 1.0) 0.0 1.0
     (gfx-ref g scissor 0 x) (gfx-ref g scissor 0 y) (gfx-ref g scissor 0 width) (gfx-ref g scissor 0 height)
     (gfx-ref pg depth test) (gfx-ref pg depth write) (gfx-ref g depth compare)
     (gfx-ref g raster cull-mode) (gfx-ref g raster front-face) 0 0 1 0.0 0.0 0.0 0.0)
    (present-emit-upload-vb p 0 vertices)
    (vk-emit-draw a cb vcount 1 0 0)
    (vka-reset a)
    (setf (vgx-draws ctx) (+ (vgx-draws ctx) 1) (pr-draws p) (+ (pr-draws p) 1))
    0))

(defun present-vkgfx-copy-pass (ctx p src-g cg cp vs-slot fs-slot src-img dst0-key dst1-key fmt-code ow oh words vertices nvec4)
  "sample SRC-IMG with nearest clamp and draw fullscreen triangle into 2-MRT DST0-KEY/DST1-KEY (OW x OH) -> 1 ok, 0 fail"
  (declare (type vkgfx ctx) (type present p) (type gfx src-g cg cp)
           (type u32 vs-slot fs-slot src-img fmt-code ow oh words vertices nvec4) (type u64 dst0-key dst1-key))
  (let ((pc (vgx-pc ctx)) (a *present-arena*))
    (present-end-pass p)
    (host-vkp-image-use src-img 1)
    (when (< src-img (present-max-images)) (setf (aref (pr-sampled p) src-img) 1))
    (let ((cl (gfx-code address-mode clamp-to-edge)) (nr (gfx-code filter nearest)))
      (present-set-sampler cg 0 cl cl nr nr)
      (setf (aref (pc-layouts pc) 0) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)
            (aref (pc-views pc) 0) (pair-view pc p src-img 1 0)
            (aref (pc-samplers pc) 0) (pair-sampler pc p cg 0)))
    (setf (gfx-ref cp pass width) ow (gfx-ref cp pass height) oh (gfx-ref cp color-target count) 2
          (gfx-ref cp attachment 0 address) dst0-key (gfx-ref cp color-target 0 format) fmt-code
          (gfx-ref cp attachment 1 address) dst1-key (gfx-ref cp color-target 1 format) fmt-code
          (gfx-ref cp depth-attachment address) 0 (gfx-ref cp depth-target format) 0)
    (when (= (present-pass p cp) 0) (return-from present-vkgfx-copy-pass 0))
    (host-vkp-bind-gcn words)
    (present-copy-gfx cg src-g)
    (present-vkgfx-vec4-vertex-input cg nvec4)
    (present-reset-blend-default cg)
    (dotimes (i 8) (setf (gfx-ref cg color-target i format) (if (< i 2) (present-surface-vk-format fmt-code) 0)))
    (setf (gfx-ref cg color-target count) 2 (gfx-ref cg blend count) 2
          (gfx-ref cg depth-target format) 0 (gfx-ref cg depth-target stencil-format) 0
          (gfx-ref cg program (gfx-code shade-stage vertex) identity) (pair-module-at pc (- vs-slot 1))
          (gfx-ref cg program (gfx-code shade-stage fragment) identity) (pair-module-at pc (- fs-slot 1))
          (gfx-ref cg primitive topology) (gfx-code topology triangle-list) (gfx-ref cg primitive restart) 0
          (gfx-ref cg raster discard) 0 (gfx-ref cg raster cull-mode) (gfx-code cull-mode none)
          (gfx-ref cg raster polygon-mode-front) (gfx-code polygon-mode fill)
          (gfx-ref cg raster polygon-mode-back) (gfx-code polygon-mode fill) (gfx-ref cg raster depth-negative-one) 0
          (gfx-ref cg depth test) 0 (gfx-ref cg depth write) 0 (gfx-ref cg depth bounds-test) 0
          (gfx-ref cg stencil test) 0 (gfx-ref cg alpha-test enable) 0 (gfx-ref cg logic-op enable) 0
          (gfx-ref cg multisample samples) 1 (gfx-ref cg multisample alpha-to-coverage) 0
          (gfx-ref cg viewport count) 1 (gfx-ref cg scissor count) 1)
    (let ((cb (pr-cb p)))
      (when (= (present-use-pipeline p a cb cg) 0) (return-from present-vkgfx-copy-pass 0))
      (when (= (pair-bind-textures pc p 1) 0) (return-from present-vkgfx-copy-pass 0))
      (present-emit-dynamic-state
       p a cb 0.0 0.0 (float ow 1.0) (float oh 1.0) 0.0 1.0 0 0 ow oh
       0 0 (gfx-code compare-op always) (gfx-code cull-mode none) (gfx-code front-face counter-clockwise)
       0 0 1 0.0 0.0 0.0 0.0)
      (present-emit-upload-vb p 0 vertices)
      (vk-emit-draw a cb 3 1 0 0))
    (vka-reset a)
    1))

(defun present-vkgfx-forget-target-keys (ctx p key0 key1)
  "forget views in CTX's pair-cache and targets in P for KEY0 and KEY1"
  (declare (type vkgfx ctx) (type present p) (type u64 key0 key1))
  (let ((pc (vgx-pc ctx)))
    (dotimes (k 2)
      (let ((key (if (= k 0) key0 key1)))
        (declare (type u64 key))
        (dotimes (t0 (pr-target-count p))
          (when (= (aref (pr-target-address p) t0) key) (pair-forget-views pc p (aref (pr-target-image p) t0))))
        (present-target-forget p key))))
  nil)

;;; ---- backend-neutral presenter replay facade (present-replay-*) ---------------------------------
;;; Keeps guest presenter bridges (such as src/sys/ps3/present.lisp) decoupled from Vulkan's
;;; vkgfx context struct and present-vkgfx-* symbols.

(defun present-replay-pc ()
  "active replay backend's pair-cache"
  (vgx-pc *vkgfx*))

(defun present-replay-stage-cache (frag-p)
  "active replay backend's shader stage cache (0 = vertex, 1 = fragment)"
  (declare (type u1 frag-p))
  (if (= frag-p 1) (vgx-fs-cache *vkgfx*) (vgx-vs-cache *vkgfx*)))

(defun present-replay-stage-inputs (frag-p slot)
  "input attribute bitmask stored for stage FRAG-P at SLOT"
  (declare (type u1 frag-p) (type u32 slot))
  (aref (sc-inputs (present-replay-stage-cache frag-p)) slot))

(defun present-replay-stage-samplers (frag-p slot)
  "sampler unit bitmask stored for stage FRAG-P at SLOT"
  (declare (type u1 frag-p) (type u32 slot))
  (aref (sc-samplers (present-replay-stage-cache frag-p)) slot))

(defun present-replay-stage-aux (frag-p slot)
  "auxiliary metadata stored for stage FRAG-P at SLOT"
  (declare (type u1 frag-p) (type u32 slot))
  (aref (sc-aux (present-replay-stage-cache frag-p)) slot))

(defun present-replay-made () (vgx-made *vkgfx*))
(defun present-replay-failed () (vgx-failed *vkgfx*))
(defun present-replay-untranslated () (vgx-untranslated *vkgfx*))
(defun present-replay-no-format () (vgx-no-format *vkgfx*))
(defun present-replay-tex-decoded () (vgx-tex-decoded *vkgfx*))

(defun present-replay-add-untranslated (n)
  (declare (type u32 n))
  (setf (vgx-untranslated *vkgfx*) (+ (vgx-untranslated *vkgfx*) n)))

(defun present-replay-inc-failed ()
  (setf (vgx-failed *vkgfx*) (+ (vgx-failed *vkgfx*) 1)))

(defun present-replay-vp-up () (vgx-vp-up *vkgfx*))
(defun present-replay-vp-off () (vgx-vp-off *vkgfx*))
(defun present-replay-fp-up () (vgx-fp-up *vkgfx*))
(defun present-replay-fp-off () (vgx-fp-off *vkgfx*))

(defun present-replay-set-vp-cache (up off)
  (declare (type u32 up off))
  (setf (vgx-vp-up *vkgfx*) up (vgx-vp-off *vkgfx*) off))

(defun present-replay-set-fp-cache (up off)
  (declare (type u32 up off))
  (setf (vgx-fp-up *vkgfx*) up (vgx-fp-off *vkgfx*) off))

(defun present-replay-set-vb-count (n)
  (declare (type u32 n))
  (setf (pc-vb-count (vgx-pc *vkgfx*)) n))

(defun present-replay-tex-image (slot)
  (declare (type u32 slot))
  (aref (pc-tex-image (vgx-pc *vkgfx*)) slot))

(defun present-replay-srgb-by-view (code srgb)
  (declare (type u32 code) (type u4 srgb))
  (present-vkgfx-srgb-by-view code srgb))

(defun present-replay-depth-target-at-p (p address want-w want-h)
  (declare (type present p) (type u64 address) (type u32 want-w want-h))
  (present-vkgfx-depth-target-at-p p address want-w want-h))

(defun present-replay-shade-debug ()
  (present-vkgfx-shade-debug))

(defun present-replay-stage-cache-load (p sc frag-p hash state-key guest-hash guest-bytes allow-fpow)
  (declare (type present p) (type stage-cache sc)
           (type u1 frag-p allow-fpow) (type u64 hash state-key guest-hash guest-bytes))
  (present-vkgfx-stage-cache-load *vkgfx* p sc frag-p hash state-key guest-hash guest-bytes allow-fpow))

(defun present-replay-compile-stage-cache (p sc frag-p hash aux allow-fpow
                                           &optional (state-key 0) (guest-hash 0) (guest-bytes 0))
  (declare (type present p) (type stage-cache sc)
           (type u1 frag-p allow-fpow) (type u64 hash state-key guest-hash guest-bytes) (type u32 aux))
  (present-vkgfx-compile-stage-cache *vkgfx* p sc frag-p hash aux allow-fpow state-key guest-hash guest-bytes))

(defmacro present-replay-put-constants (vp arr bytes)
  `(present-vkgfx-put-constants ,vp ,arr ,bytes))

(defun present-replay-put32 (at val)
  (declare (type u32 at val))
  (present-vkgfx-put32 at val))

(defun present-replay-viewport-params (g at)
  (declare (type gfx g) (type u32 at))
  (present-vkgfx-viewport-params g at))

(defun present-replay-bind-programs (up vp fp)
  (declare (type u32 up vp fp))
  (present-vkgfx-bind-programs *vkgfx* up vp fp))

(defmacro present-replay-upload-gfx-texture
    ((p g u use image &key face-bytes-form level-blocks-fn level-extent-fn level-offset-fn texel-offset-fn format-bytes-fn))
  `(present-vkgfx-upload-gfx-texture
     (*vkgfx* ,p ,g ,u ,use ,image
      :face-bytes-form ,face-bytes-form
      :level-blocks-fn ,level-blocks-fn
      :level-extent-fn ,level-extent-fn
      :level-offset-fn ,level-offset-fn
      :texel-offset-fn ,texel-offset-fn
      :format-bytes-fn ,format-bytes-fn)))

(defmacro present-replay-ensure-gfx-texture ((p g u use bytes-form upload-fn &key picture-hash-form))
  `(present-vkgfx-ensure-gfx-texture (*vkgfx* ,p ,g ,u ,use ,bytes-form ,upload-fn
                                              :picture-hash-form ,picture-hash-form)))

(defmacro present-replay-prepare-gfx-unit
    ((p g u ch-var &key depth-fmt-form rtt-channel-form ensure-tex-form face-bytes-form level-offset-fn))
  `(present-vkgfx-prepare-gfx-unit
     (*vkgfx* ,p ,g ,u ,ch-var
      :depth-fmt-form ,depth-fmt-form
      :rtt-channel-form ,rtt-channel-form
      :ensure-tex-form ,ensure-tex-form
      :face-bytes-form ,face-bytes-form
      :level-offset-fn ,level-offset-fn)))

(defun present-replay-texture-faces (g u)
  (declare (type gfx g) (type u8 u))
  (present-vkgfx-texture-faces g u))

(defun present-replay-texture-shadow-p (g u)
  (declare (type gfx g) (type u8 u))
  (present-vkgfx-texture-shadow-p g u))

(defun present-replay-host-block-bytes (code use)
  (declare (type u32 code) (type u8 use))
  (present-vkgfx-host-block-bytes code use))

(defun present-replay-convert-be (use code src dst n gbytes hbytes)
  (declare (type u8 use) (type u32 code src dst n gbytes hbytes))
  (present-vkgfx-convert-be use code src dst n gbytes hbytes))

(defun present-replay-upload-const4 (p w0 w1 w2 w3)
  (declare (type present p) (type u32 w0 w1 w2 w3))
  (present-vkgfx-upload-const4 p w0 w1 w2 w3))

(defun present-replay-vertex-format-ok-p (code)
  (declare (type u32 code))
  (present-vkgfx-vertex-format-ok-p code))

(defmacro present-replay-upload-imm4 ((p arr count attr-idx))
  `(present-vkgfx-upload-imm4 (,p ,arr ,count ,attr-idx)))

(defun present-replay-bind-vertex-attr (pg loc nbind code on imm-p stride at)
  (declare (type gfx pg) (type u8 loc) (type u32 nbind code stride at))
  (present-vkgfx-bind-vertex-attr *vkgfx* pg loc nbind code on imm-p stride at))

(defun present-replay-topology (topology)
  (declare (type u8 topology))
  (present-vkgfx-topology topology))

(defmacro present-replay-upload-indices ((p g topology indexed count first k-var) guest-index-form)
  `(present-vkgfx-upload-indices (,p ,g ,topology ,indexed ,count ,first ,k-var) ,guest-index-form))

(defun present-replay-commit-draw (p g pg topology indexed listed indices index-count count first-sub vertex-offset tex-mask)
  (declare (type present p) (type gfx g pg) (type u8 topology listed)
           (type u32 indices index-count count first-sub vertex-offset tex-mask))
  (present-vkgfx-commit-draw *vkgfx* p g pg topology indexed listed indices index-count count first-sub vertex-offset tex-mask))

(defmacro present-replay-note-main-targets ((p g local-base code-var) format-bytes-form)
  `(present-vkgfx-note-main-targets (*vkgfx* ,p ,g ,local-base ,code-var) ,format-bytes-form))

(defmacro present-replay-target-containing ((p address code-var) format-bytes-form)
  `(present-vkgfx-target-containing (,p ,address ,code-var) ,format-bytes-form))

(defun present-replay-target-at-for (p address want-depth &optional (want-w 0) (want-h 0))
  (declare (type present p) (type u64 address) (type u1 want-depth) (type u32 want-w want-h))
  (present-vkgfx-target-at-for p address want-depth want-w want-h))

(defun present-replay-mark-target (p address pitch row-bytes rows)
  (declare (type present p) (type u64 address) (type u32 pitch row-bytes rows))
  (present-vkgfx-mark-target *vkgfx* p address pitch row-bytes rows))

(defun present-replay-target-current-p (address)
  (declare (type u64 address))
  (present-vkgfx-target-current-p *vkgfx* address))

(defun present-replay-overwritten () (vgx-overwritten *vkgfx*))

(defun present-replay-record-readback (p slot bpp write-back)
  (declare (type present p) (type u32 slot bpp) (type u8 write-back))
  (present-vkgfx-record-readback p slot bpp write-back))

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
