;;;; nvcommon.lisp - OS-independent NVIDIA presenter packing, PRMT, texel-clamp and triangle edge helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Shared by XSPE_GPU=d3dkmt_nv and XSPE_GPU=nvrm (nvframe.lisp, nvgrv.lisp).

(in-package :present)

(defun nv-bswap32 (v)
  "Byte-swap a 32-bit integer between big-endian guest layout and little-endian GPU layout."
  (declare (type u32 v))
  (logior (ash (logand v #xFF) 24)
          (ash (logand v #xFF00) 8)
          (logand (ash v -8) #xFF00)
          (logand (ash v -24) #xFF)))

(defun nv-bswap16 (v)
  "Byte-swap a 16-bit integer between big-endian guest layout and little-endian GPU layout."
  (declare (type u32 v))
  (logior (ash (logand v #xFF) 8) (logand (ash v -8) #xFF)))

(declaim (notinline present-nv-pack-color present-nv-pack-color16 present-nv-pack-mask present-nv-pack-mask16
                    present-nv-pack-depth present-nv-pack-depth-mask
                    present-nv-prmt-sel present-nv-prmt-alpha-or))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun nv-color-texfmt-p (f &optional (bytes 4))
    "True when F in core:*texfmts* is a plain 1-word BYTES-byte colour format (no depth/stencil, no codec)."
    (let* ((wo (and (null (tf-codec f)) (= (texfmt-block-bytes f) bytes) (core::texfmt-word-offsets f)))
           (fields (and (= (length wo) 1) (= (second (first wo)) (* bytes 8)) (third (first wo)))))
      (and fields
           (some (lambda (fl) (member (symbol-name (first fl)) '("R" "G" "B" "A") :test #'string=)) fields)
           (notany (lambda (fl) (member (symbol-name (first fl)) '("D" "S") :test #'string=)) fields)
           (texfmt-store-form f (lambda (k) (nth k '(r g b a))) (lambda (o b expr) (declare (ignore o b)) expr)
                              :channels '(r g b a)))))

  (defun nv-depth-texfmt-p (f &optional (bytes 4))
    "Return a store-form when F in core:*texfmts* is a 1-word BYTES-byte depth/stencil format, else NIL."
    (let* ((wo (and (null (tf-codec f)) (= (texfmt-block-bytes f) bytes) (core::texfmt-word-offsets f)))
           (fields (and (= (length wo) 1) (= (second (first wo)) (* bytes 8)) (third (first wo)))))
      (and fields
           (some (lambda (fl) (member (symbol-name (first fl)) '("D" "S") :test #'string=)) fields)
           (notany (lambda (fl) (member (symbol-name (first fl)) '("R" "G" "B" "A") :test #'string=)) fields)
           (texfmt-store-form f (lambda (k) (if (= k 0) 'd '(int-to-f :f32 :rne s)))
                              (lambda (o b expr) (declare (ignore o b)) expr)
                              :channels '(d s)))))

  (defun nv-texfmt-big-endian-p (f)
    "True when texel format F stores its word in guest big-endian order."
    (not (eq (getf (tf-props f) :endian (if (tf-host f) :little :big)) :little)))

  (defun nv-depth-mask-arms (f aspects-sym smask-sym)
    "Build a 32-bit write-mask form for depth/stencil F from ASPECTS-SYM (bit 1=D, bit 2=S) and SMASK-SYM."
    (let ((hi 32) (parts nil))
      (dolist (fl (third (first (core::texfmt-word-offsets f))))
        (let ((bits (second fl))
              (fn (symbol-name (first fl))))
          (setq hi (- hi bits))
          (let ((fmask (ash (1- (ash 1 bits)) hi)))
            (cond
              ((string= fn "D") (push `(if (logbitp 1 ,aspects-sym) ,fmask 0) parts))
              ((string= fn "S")
               (push `(if (logbitp 2 ,aspects-sym) (ash (logand ,smask-sym ,(1- (ash 1 bits))) ,hi) 0) parts))
              (t (push 0 parts))))))
      (let ((raw `(logior 0 ,@(nreverse parts))))
        (if (nv-texfmt-big-endian-p f) `(nv-bswap32 ,raw) raw))))

  (defun nv-texfmt-mask-arms (f ch mask4-sym &optional (bits 32))
    "Build a 16- or 32-bit write-mask form for F from 4-bit RGBA MASK4-SYM (bits 0..3 = R,G,B,A)."
    (let ((hi bits) (parts nil))
      (dolist (fl (third (first (core::texfmt-word-offsets f))))
        (setq hi (- hi (second fl)))
        (let* ((fn (symbol-name (first fl)))
               (fmask (ash (1- (ash 1 (second fl))) hi))
               (bit-idx (position fn '("R" "G" "B" "A") :test #'string=)))
          (declare (ignore ch))
          (cond
            (bit-idx (push `(if (logbitp ,bit-idx ,mask4-sym) ,fmask 0) parts))
            (t (push `(if (= ,mask4-sym #xF) ,fmask 0) parts)))))
      (let ((raw `(logior 0 ,@(nreverse parts))))
        (if (nv-texfmt-big-endian-p f)
            (if (= bits 16) `(nv-bswap16 ,raw) `(nv-bswap32 ,raw))
            raw))))

  (defun nv-texfmt-prmt-info (f)
    "Return (values to-sel to-alpha-or from-sel from-alpha-or) when F is byte-aligned 4x8bpc colour, else NIL."
    (let* ((wo (and (null (tf-codec f)) (= (texfmt-block-bytes f) 4) (core::texfmt-word-offsets f)))
           (fields (and (= (length wo) 1) (= (second (first wo)) 32) (third (first wo)))))
      (when (and fields
                 (some (lambda (fl) (member (symbol-name (first fl)) '("R" "G" "B" "A") :test #'string=)) fields)
                 (notany (lambda (fl) (member (symbol-name (first fl)) '("D" "S") :test #'string=)) fields)
                 (every (lambda (fl)
                          (and (= (second fl) 8)
                               (member (symbol-name (third fl)) '("UNORM" "SRGB" "UINT" "NONE" "PAD" "X") :test #'string=)))
                        fields))
        (let ((hi 32) (be (nv-texfmt-big-endian-p f))
              (bytes (vector nil nil nil nil)))
          (dolist (fl fields)
            (setq hi (- hi 8))
            (let ((b (if be (- 3 (ash hi -3)) (ash hi -3)))
                  (fn (symbol-name (first fl))))
              (setf (aref bytes b) fn)))
          (let ((rb (position "R" bytes :test #'string=))
                (gb (position "G" bytes :test #'string=))
                (bb (position "B" bytes :test #'string=))
                (ab (position "A" bytes :test #'string=)))
            (when (and rb gb bb)
              (let* ((to-sel (logior #x80000 rb (ash gb 4) (ash bb 8) (ash (or ab 0) 12)))
                     (to-aor (if ab 0 #xFF000000))
                     (from-sel #x80000)
                     (from-aor 0))
                (dotimes (b 4)
                  (let* ((fn (aref bytes b))
                         (src-idx (position fn '("R" "G" "B" "A") :test #'string=)))
                    (if src-idx
                        (setq from-sel (logior from-sel (ash src-idx (* b 4))))
                        (setq from-aor (logior from-aor (ash #xFF (* b 8)))))))
                (values to-sel to-aor from-sel from-aor)))))))))

(defmacro define-nv-clear-pack ()
  "Derive PRESENT-NV-PACK-COLOR{,16}, PRESENT-NV-PACK-MASK{,16}, PRESENT-NV-PACK-DEPTH{,-MASK}, and PRMT from core:*texfmts*."
  (let ((color-arms nil)
        (color16-arms nil)
        (mask-arms nil)
        (mask16-arms nil)
        (depth-arms nil)
        (depth-mask-arms nil)
        (prmt-to-sel-arms nil)
        (prmt-to-aor-arms nil)
        (prmt-from-sel-arms nil)
        (prmt-from-aor-arms nil)
        (seen32 nil)
        (seen16 nil)
        (seen-depth nil))
    (dolist (f *texfmts*)
      (let ((store32 (nv-color-texfmt-p f 4)))
        (when (and store32 (not (member (tf-code f) seen32 :test #'=)))
          (push (tf-code f) seen32)
          (let ((code (tf-code f))
                (be (nv-texfmt-big-endian-p f)))
            (push `(,code ,(if be `(nv-bswap32 ,store32) store32)) color-arms)
            (push `(,code ,(nv-texfmt-mask-arms f (tf-channels f) 'mask4)) mask-arms)
            (multiple-value-bind (tsel taor fsel faor) (nv-texfmt-prmt-info f)
              (when tsel
                (push `(,code ,tsel) prmt-to-sel-arms)
                (push `(,code ,taor) prmt-to-aor-arms)
                (push `(,code ,fsel) prmt-from-sel-arms)
                (push `(,code ,faor) prmt-from-aor-arms))))))
      (let ((store16 (nv-color-texfmt-p f 2)))
        (when (and store16 (not (member (tf-code f) seen16 :test #'=)))
          (push (tf-code f) seen16)
          (let ((code (tf-code f))
                (be (nv-texfmt-big-endian-p f)))
            (push `(,code ,(if be `(nv-bswap16 ,store16) store16)) color16-arms)
            (push `(,code ,(nv-texfmt-mask-arms f (tf-channels f) 'mask4 16)) mask16-arms))))
      (let ((store-d (nv-depth-texfmt-p f 4)))
        (when (and store-d (not (member (tf-code f) seen-depth :test #'=)))
          (push (tf-code f) seen-depth)
          (let ((code (tf-code f))
                (be (nv-texfmt-big-endian-p f)))
            (push `(,code ,(if be `(nv-bswap32 ,store-d) store-d)) depth-arms)
            (push `(,code ,(nv-depth-mask-arms f 'aspects 'smask)) depth-mask-arms)))))
    `(progn
       (defun present-nv-pack-color (fmt r g b a)
         "Pack single-float bit patterns R G B A into little-endian 32-bit pixel for FMT -> u32."
         (declare (type u32 fmt r g b a))
         (declare (ignorable r g b a))
         (case fmt ,@(nreverse color-arms) (otherwise 0)))
       ;; UNVERIFIED: 16-bit format packing validated on ref simulator; not yet exercised on RTX 4090 HW.
       (defun present-nv-pack-color16 (fmt r g b a)
         "Pack single-float bit patterns R G B A into little-endian 16-bit pixel for FMT -> u32."
         (declare (type u32 fmt r g b a))
         (declare (ignorable r g b a))
         (case fmt ,@(nreverse color16-arms) (otherwise 0)))
       (defun present-nv-pack-mask (fmt mask4)
         "Pack 4-bit RGBA colour write mask into little-endian 32-bit pixel mask for FMT -> u32 (0 = unsupported)."
         (declare (type u32 fmt mask4))
         (declare (ignorable mask4))
         (case fmt ,@(nreverse mask-arms) (otherwise 0)))
       (defun present-nv-pack-mask16 (fmt mask4)
         "Pack 4-bit RGBA colour write mask into little-endian 16-bit pixel mask for FMT -> u32 (0 = unsupported)."
         (declare (type u32 fmt mask4))
         (declare (ignorable mask4))
         (case fmt ,@(nreverse mask16-arms) (otherwise 0)))
       ;; UNVERIFIED: Depth/stencil packing verified on :nv ref and selected RTX 4090 depth formats; other *texfmts* layouts unverified.
       (defun present-nv-pack-depth (fmt d s)
         "Pack single-float depth bit pattern D and stencil S into little-endian 32-bit word for FMT -> u32."
         (declare (type u32 fmt d s))
         (declare (ignorable d s))
         (case fmt ,@(nreverse depth-arms) (otherwise 0)))
       (defun present-nv-pack-depth-mask (fmt aspects smask)
         "Pack depth/stencil aspect bits (bit 1=D, bit 2=S) and 8-bit SMASK into 32-bit mask for FMT -> u32."
         (declare (type u32 fmt aspects smask))
         (declare (ignorable aspects smask))
         (case fmt ,@(nreverse depth-mask-arms) (otherwise 0)))
       ;; UNVERIFIED: Only RGBA8888/BGRA8888/ARGB8888/XRGB8888 PRMT verified on RTX 4090; other 8bpc layouts ref-only.
       (defun present-nv-prmt-sel (fmt &optional (to-rgba8 1))
         "Derive SM89 PRMT selector (bits 0..15) + #x80000 supported bit for 32-bit 8bpc FMT -> u32 (0 if unsupported)."
         (declare (type u32 fmt to-rgba8))
         (if (/= to-rgba8 0)
             (case fmt ,@(nreverse prmt-to-sel-arms) (otherwise 0))
             (case fmt ,@(nreverse prmt-from-sel-arms) (otherwise 0))))
       (defun present-nv-prmt-alpha-or (fmt &optional (to-rgba8 1))
         "Derive post-PRMT alpha/padding byte #xFF fill mask for 32-bit 8bpc FMT -> u32."
         (declare (type u32 fmt to-rgba8))
         (if (/= to-rgba8 0)
             (case fmt ,@(nreverse prmt-to-aor-arms) (otherwise 0))
             (case fmt ,@(nreverse prmt-from-aor-arms) (otherwise 0)))))))

(define-nv-clear-pack)

(defun present-nv-prmt-compose (src-sel dst-sel)
  "Compose two 16-bit 4-nibble SM89 PRMT selectors (SRC->RGBA8, RGBA8->DST) into one selector -> u32."
  (declare (type u32 src-sel dst-sel))
  (let ((out 0) (k 0))
    (declare (type u32 out k))
    (loop while (< k 4) do
      (let* ((d-nib (logand (ash dst-sel (- (* k 4))) #xF))
             (s-nib (logand (ash src-sel (- (* (logand d-nib 3) 4))) #xF)))
        (declare (type u32 d-nib s-nib))
        (setq out (logior out (ash s-nib (* k 4)))))
      (incf k))
    out))

(defun present-nv-prmt-dst-aor (src-fmt dst-fmt)
  "Compute combined alpha/pad OR mask in DST-FMT byte order when blitting SRC-FMT -> DST-FMT -> u32."
  (declare (type u32 src-fmt dst-fmt))
  (let ((dst-aor (present-nv-prmt-alpha-or dst-fmt 0))
        (src-aor (present-nv-prmt-alpha-or src-fmt 1)))
    (declare (type u32 dst-aor src-aor))
    (when (= src-aor 0) (return-from present-nv-prmt-dst-aor dst-aor))
    (let ((fsel (present-nv-prmt-sel dst-fmt 0))
          (k 0)
          (out dst-aor))
      (declare (type u32 fsel k out))
      (loop while (< k 4) do
        (when (= (logand (ash fsel (- (* k 4))) #xF) 3)
          (setq out (logior out (ash #xFF (* k 8)))))
        (incf k))
      out)))

(defun nv-clamp-tex-row (v-q16 src-h)
  "Clamp signed 16.16 V-Q16 texel row coordinate into [0, SRC-H - 1]."
  (declare (type s32 v-q16) (type u32 src-h))
  (let ((vy (ash v-q16 -16))
        (hi (if (> src-h 0) (the s32 (- (the s32 src-h) 1)) 0)))
    (declare (type s32 vy hi))
    (cond ((< vy 0) 0)
          ((> vy hi) hi)
          (t vy))))

(defun nv-tri-edge-c (vx-q4 vy-q4 wx-q4 wy-q4)
  "Compute 28.4 top-left biased half-space edge C for edge (V -> W) evaluated at pixel center (16x+8, 16y+8)."
  (declare (type s32 vx-q4 vy-q4 wx-q4 wy-q4))
  (let* ((dx (- wx-q4 vx-q4))
         (dy (- wy-q4 vy-q4))
         (tl (if (or (> dy 0) (and (= dy 0) (< dx 0))) 0 1))
         (c (- (* dx (- 8 vy-q4)) (* dy (- 8 vx-q4)) tl)))
    (declare (type s32 dx dy tl c))
    c))

(defun nv-imm-coord-q4 (val xy-frac)
  "Convert GFX IMMEDIATE X/Y with XY-FRAC fractional bits to 28.4 fixed-point s32."
  (declare (type s32 val) (type u32 xy-frac))
  (cond ((= xy-frac 4) val)
        ((< xy-frac 4) (ash val (- 4 xy-frac)))
        (t (ash val (- 4 xy-frac)))))

;;; ---- Shared GRV compute-shader presenter bridge (d3dkmt_nv + nvrm) ------------------------------

(defmacro define-nv-grv-presenter ()
  "Generate the GRV compile/upload/dispatch bridge of the raw NVIDIA presenter (nvframe.lisp). An offset is one in the
workspace. Code is for SM89 (128-bit words, SM75 and later) or for SM61 (Pascal), and CODE-SM says which."
  (let ((code-var '*nv-grv-code*) (bytes-var '*nv-grv-bytes*) (gprs-var '*nv-grv-gprs*) (why-var '*nv-grv-why*)
        (said-var '*nv-grv-said*) (upload-fn 'nv-grv-upload) (runs-fn 'nv-grv-runs-here)
        (compiler-mac 'define-nv-grv-compiler) (dst-type 'u32) (kern-slot '(present-nv-kern-off)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (export '(present-nv-compile-grv present-nv-compile-grv-at present-nv-dispatch-grv
                   present-nv-grv-bytes present-nv-grv-gprs present-nv-grv-why
                   present-nv-upload-grv-bytes present-nv-dispatch-grv-bytes)))

       (declaim (type (simple-array u8 (3072)) ,code-var)
                (type u32 ,bytes-var ,gprs-var ,why-var ,said-var))
       (defvar ,code-var (make-array 3072 :element-type 'u8 :initial-element 0))
       (defparameter ,bytes-var 0)
       (defparameter ,gprs-var 0)
       (defparameter ,why-var 0)
       (defparameter ,said-var 0)

       (defun ,upload-fn (dst bytes)
         (declare (type ,dst-type dst) (type u32 bytes))
         (let ((off 0))
           (declare (type u32 off))
           (loop while (< off bytes) do
             (let* ((rem (wrap 32 (- bytes off)))
                    (chunk (if (< rem 256) rem 256))
                    (nw (ash (+ chunk 3) -2))
                    (w 0))
               (declare (type u32 rem chunk nw w))
               (nv-words-clear 256)
               (loop while (< w nw) do
                 (let ((b0 (wrap 32 (+ off (* w 4)))) (dw 0) (k 0))
                   (declare (type u32 b0 dw k))
                   (loop while (< k 4) do
                     (when (< (+ b0 k) bytes)
                       (setq dw (logior dw (ash (aref ,code-var (+ b0 k)) (* 8 k)))))
                     (incf k))
                   (nv-words-set32 (* 4 w) dw))
                 (incf w))
               (nv-put-words (+ dst off) chunk)
               (setq off (wrap 32 (+ off chunk))))))
         bytes)

       (defun ,runs-fn (bytes code-sm)
         "1 when the device's SM runs the code in the buffer, else 0, with the reason said once"
         (declare (type u32 bytes code-sm))
         (let ((sm hostisa.nvrm:*nvrm-sass-sm*) (i 0))
           (declare (type u32 sm i))
           (when (/= (if (< sm 75) 1 0) (if (< code-sm 75) 1 0))
             (when (= ,said-var 0)
               (setq ,said-var 1)
               (host-write-string "present: ") (host-write-string (nv-label)) (host-write-string ": a GRV kernel for ")
               (hostisa.nvrm:nvrm-say-sm code-sm)
               (host-write-string " refused on ")
               (hostisa.nvrm:nvrm-say-sm sm)
               (host-write-string ": the two have different SASS encodings")
               (host-newline))
             (return-from ,runs-fn 0))
           (when (< sm 75) (return-from ,runs-fn 1))
           (loop while (< (+ i 16) (+ bytes 1)) do
             (let ((op (logior (aref ,code-var i) (ash (logand (aref ,code-var (+ i 1)) #xF) 8))))
               (declare (type u32 op))
               (when (= (hostisa.nvrm:nvrm-sass-sm89-op-runs-p sm op) 0)
                 (when (= ,said-var 0)
                   (setq ,said-var 1)
                   (host-write-string "present: ") (host-write-string (nv-label)) (host-write-string ": GRVSM89 kernel refused on ")
                   (hostisa.nvrm:nvrm-say-sm sm)
                   (host-write-string ": its global atomic (opcode ")
                   (host-write-hex op 3)
                   (host-write-string ") has memory order [80:77] 0, .WEAK on SM89 but .CONSTANT before SM80")
                   (host-newline))
                 (return-from ,runs-fn 0)))
             (incf i 16)))
         1)

       (defun present-nv-upload-grv-bytes (bytes gprs &optional (code-sm 89))
         (declare (type u32 bytes gprs code-sm))
         (when (and (> bytes 0) (<= bytes 3072) (= (,runs-fn bytes code-sm) 0))
           (setq ,bytes-var 0 ,gprs-var 0 ,why-var 3)
           (return-from present-nv-upload-grv-bytes 0))
         (if (and (= (present-nv-gpu) 1) (/= ,kern-slot 0) (> bytes 0) (<= bytes 3072))
             (progn
               (,upload-fn ,kern-slot bytes)
               (setq ,bytes-var bytes ,gprs-var gprs ,why-var 0)
               bytes)
             (progn
               (setq ,bytes-var 0 ,gprs-var 0 ,why-var 2)
               0)))

       (defun present-nv-dispatch-grv-bytes (bytes gprs gx gy gz bx by bz cb0-bytes &optional (shared 0) (code-sm 89))
         (declare (type u32 bytes gprs gx gy gz bx by bz cb0-bytes shared code-sm))
         (let ((up (present-nv-upload-grv-bytes bytes gprs code-sm)))
           (declare (type u32 up))
           (if (= up 0) 0 (present-nv-compute gx gy gz bx by bz cb0-bytes gprs shared))))

       (defmacro ,compiler-mac ()
         (let* ((pkg (find-package :isel))
                ;; the compiler of the build's nvsass model (src/isel/grvnv.lisp)
                (pascal (and pkg (find-symbol "GRVSM6X-COMPILE-BYTES" pkg)))
                (compile-fn (or pascal (and pkg (find-symbol "GRVSM89-COMPILE-BYTES" pkg))))
                (gpr-fn (and pkg (find-symbol (if pascal "GRVSM6X-GPR-COUNT" "GRVSM89-GPR-COUNT") pkg)))
                (code-sm (if pascal 61 89)))
           (when (and compile-fn gpr-fn)
             `(progn
                (defun present-nv-compile-grv-at (dst max-bytes)
                  (declare (type ,',dst-type dst) (type u32 max-bytes))
                  (let ((bytes (,compile-fn ,',code-var 0)))
                    (declare (type u32 bytes))
                    (cond
                      ((= bytes 0)
                       (setq ,',bytes-var 0 ,',gprs-var 0 ,',why-var 1) 0)
                      ((or (= (present-nv-gpu) 0) (= dst 0) (> bytes max-bytes))
                       (setq ,',bytes-var 0 ,',gprs-var 0 ,',why-var 2) 0)
                      ((= (,',runs-fn bytes ,code-sm) 0)
                       (setq ,',bytes-var 0 ,',gprs-var 0 ,',why-var 3) 0)
                      (t
                       (,',upload-fn dst bytes)
                       (setq ,',bytes-var bytes ,',gprs-var (wrap 32 (,gpr-fn)) ,',why-var 0)
                       bytes))))

                (defun present-nv-compile-grv ()
                  (present-nv-compile-grv-at ,',kern-slot 3072))

                (defun present-nv-dispatch-grv (gx gy gz bx by bz cb0-bytes &optional (shared 0))
                  (declare (type u32 gx gy gz bx by bz cb0-bytes shared))
                  (let ((bytes (present-nv-compile-grv)))
                    (declare (type u32 bytes))
                    (if (= bytes 0) 0 (present-nv-compute gx gy gz bx by bz cb0-bytes ,',gprs-var shared))))))))

       (,compiler-mac)

       (defun present-nv-grv-bytes () ,bytes-var)
       (defun present-nv-grv-gprs () ,gprs-var)
       (defun present-nv-grv-why () ,why-var))))
