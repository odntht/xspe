;;;; gsvk.lisp - the pair GS -> Vulkan: the PS2's local memory on the GPU, its transfers and its picture made there.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The GS's 4 MiB local memory (src/isa/gs) is kept on the device as the
;;;; presenter's raster memory opened 32 bits wide (src/present/raster.lisp):
;;;; an R32_UINT image of 1024 x 1024 words, word i at (i mod 1024, i div
;;;; 1024), so a page of 8 KiB is two rows. What the GS does to it is done
;;;; there by compute shaders written with SX (src/present/sx.lisp), integer
;;;; for integer as the reference does it, through the same gs-swizzle
;;;; layouts (src/core/texfmt.lisp, TEXFMT-GS-ADDR32 ...: the same bit
;;;; interleavings, as SX forms):
;;;;
;;;;   - a host to local transfer: its 64-bit words as they came through
;;;;     HWREG, appended to bulk data (binding 3); a dispatch unpacks the
;;;;     pixels they hold (32, 24, 16, 8 or 4 bits, packed from the low bits
;;;;     up across words) into the destination buffer, one invocation a pixel.
;;;;     A word shared by several pixels (16, 8, 4 bits, and the H formats'
;;;;     top bits) is changed by atomic AND and OR of each pixel's bits. The
;;;;     transfers are queued as chunks (a record each: its registers, its
;;;;     pixels, where its words start) and dispatched together (XQ-DISPATCH);
;;;;   - the picture: the display circuits' read of DISPFB1/2 and their merge
;;;;     by PMODE (src/isa/gs/priv.lisp, GS-DISPLAY-PIXEL), into the
;;;;     presenter's output image, shown without a read back; its hash, when
;;;;     asked, made by the device layer from a copy: at once, after a wait
;;;;     (GSVK-PICTURE-HASH), or once its frame has run, with none
;;;;     (GSVK-PICTURE-HASH-LATER);
;;;;   - a CLUT load: TEX0's entries read from the memory there, in the
;;;;     queue's order, into the GS's CLUT buffer, kept as a row of a ring
;;;;     (rows 1024 to 2047 of the image: the memory is opened 2048 rows
;;;;     high, a power of two; the GS's words are rows 0 to 1023). Each load
;;;;     makes the next row, its other entries the row's before, and each
;;;;     primitive reads the row that was the CLUT when it was queued;
;;;;   - the primitives: queued as records (their kind, their pixels' box,
;;;;     their set-up; the context's registers a state block, stored once a
;;;;     change), and drawn in batches, one dispatch each (GSVK-FLUSH).
;;;;
;;;; Order. The reference draws the primitives one after another, and what
;;;; a primitive writes at a pixel depends only on what the ones before it
;;;; left at that pixel's words of FRAME and ZBUF, and on the texels and
;;;; the CLUT it samples. A batch's invocation (x, y) walks the batch's
;;;; records in the queue's order and draws pixel (x, y) of each one whose
;;;; box holds it, so each pixel gets its primitives in the reference's
;;;; order with no barrier between them, and one barrier follows the batch.
;;;; For that, no invocation may touch words another one writes: in a
;;;; batch, the pages reached through FRAME or ZBUF are reached through one
;;;; buffer each and span fewer than 512 pages (so a pixel's words are its
;;;; own; the two pixels of a 16-bit word each change their own half
;;;; atomically and read only it), and no page a record samples is written
;;;; in the batch. A primitive that breaks this, a full queue, and every
;;;; other command on the memory (a transfer's chunk, pages uploaded, a
;;;; CLUT put, a read back, the picture, a frame's end) flush the batch
;;;; first. A CLUT load does not: it writes a row of the ring no queued
;;;; record reads, and the batch, drawn after it, reads its records' rows.
;;;; It flushes the batch only when the batch writes a page it reads (the
;;;; load must see those words), or a queued record reads the row it makes
;;;; (the ring went round in one batch). A line (invoked by its steps, not
;;;; its pixels) and a primitive drawn in bands are dispatches of their own
;;;; after a flush.
;;;;
;;;; The transfers' queue keeps their order the same way: one invocation a
;;;; pixel, and no two of its pixels on a word's same bits. A transfer's
;;;; own pixels never are (XFER-ALONE-P), nor two transfers' through one
;;;; buffer (base, width, format) onto other pixels of it, all on fewer
;;;; than 512 of its pages; a transfer that meets a queued one otherwise on
;;;; a page dispatches the queue first. The queue is dispatched
;;;; before each batch (which holds only primitives queued after its
;;;; transfers: a chunk flushes a batch that is not empty), before a CLUT
;;;; load that reads one of its pages, and before every other command.
;;;;
;;;; What the reference writes otherwise reaches the device as whole pages
;;;; from the machine's copy (GSVK-UPLOAD-PAGE); the machine decides when
;;;; (src/sys/ps2/show.lisp), and whether the reference stores a transfer
;;;; the device takes too (GSVK-XFER-PAGES lists its pages). Package GSVK.


(in-package :gsvk)

;;; ---- the pair's state ------------------------------------------------------------------------------

(defconstant +xfer-buffer-words+ 524288)  ; 4 MiB of a transfer's words held before they go to the device
                                          ; (+PUT-SPAN64-WORDS+: copied to the upload buffer in one call)

;; what drew a batch (GV-WHY's index): a command from outside (the picture, a read back, a frame's end), a
;; transfer's dispatch, pages uploaded, a CLUT load that reads pages the batch writes, a CLUT load into a
;; row the batch reads (the ring went round), a CLUT put, a full queue, a span of 512 pages, a page sampled
;; and written, a page reached through two buffers, a line or a primitive drawn in bands or page by page, a
;; primitive drawn from a copy of the pages it samples or page by page
(defconstant +why-end+ 0) (defconstant +why-xfer+ 1) (defconstant +why-upload+ 2) (defconstant +why-clut+ 3)
(defconstant +why-ring+ 4) (defconstant +why-put+ 5) (defconstant +why-full+ 6) (defconstant +why-span+ 7)
(defconstant +why-sample+ 8) (defconstant +why-key+ 9) (defconstant +why-own+ 10) (defconstant +why-copy+ 11)
;; what dispatched the transfer queue (GV-XWHY's index): a transfer on a page another queued one writes, no
;; room, a CLUT load of their pages, a batch or another command
(defconstant +xwhy-page+ 0) (defconstant +xwhy-full+ 1) (defconstant +xwhy-clut+ 2) (defconstant +xwhy-batch+ 3)

(defstruct (gsvk (:conc-name gv-))
  (open 0 :type u8)
  (xfer 0 :type u64) (picture 0 :type u64)                          ; pipelines
  (sprite 0 :type u64) (triangle 0 :type u64) (line 0 :type u64) (paged 0 :type u64) (copy 0 :type u64)
  ;; the last primitive drawn (GSVK-DRAW): the pixels it may have written, its buffers; counts
  (dx0 0 :type u32) (dy0 0 :type u32) (dx1 0 :type u32) (dy1 0 :type u32)
  (fbp 0 :type u32) (fbw 0 :type u32) (fpsm 0 :type u8) (zbp 0 :type u32) (zpsm 0 :type u8) (zw 0 :type u8)
  (drawn 0 :type u64) (declined-draws 0 :type u64)
  (decl-tex 0 :type u64) (decl-fz 0 :type u64)  ; declined: by sampling, by FRAME and ZBUF
  (tu0 0 :type u32) (tv0 0 :type u32) (tu1 0 :type u32) (tv1 0 :type u32)  ; the texels it may sample
  (box (make-array 4 :element-type '(signed-byte 32) :initial-element 0) :type (simple-array (signed-byte 32) (4)))  ; GS-PRIM-BOX's
  (tc (make-array 2 :element-type '(signed-byte 32) :initial-element 0) :type (simple-array (signed-byte 32) (2)))  ; GS-TEXEL-SET's
  (ru0 0 :type s32) (rv0 0 :type s32) (ru1 0 :type s32) (rv1 0 :type s32)  ; their coordinates' range, gathered
  ;; the primitive's parameters, written here and copied into a block a dispatch (a primitive drawn in bands
  ;; of rows is several dispatches of one set of them); banded 1: draw it so, 2: page by page (GS-PAGED-SHADER),
;; NPAGED of them; SNAP 1: its texels from a copy of the pages (GSVK-COPY-PAGES), COPIED of them
  (sh (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (256)))
  (banded 0 :type u8) (bands 0 :type u64) (npaged 0 :type u64) (snap 0 :type u8) (copied 0 :type u64)
  (clut 0 :type u64) (clut-loads 0 :type u64)                      ; the CLUT load's pipeline; loads made
  ;; the CLUT row now (+CLUT-ROW+ to +CLUT-ROW+ + +CLUT-ROWS+ - 1); for each row of the ring, the number of the
  ;; last batch a record of which reads it (QSER: the batch being queued's)
  (crow +clut-row+ :type u32) (qser 1 :type u32)
  (rowref (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)  ; +clut-rows+
   :type (simple-array (unsigned-byte 32) (1024)))
  ;; what the device last drew on each page: 0 32- or 24-bit colours, 1 16-bit colours, 2 32- or 24-bit depths,
  ;; 3 16-bit depths (a check's near words are counted by it)
  (page-kind (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (512)))
  (bp (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (512)))
  (bz (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (512)))
  (bt (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (512)))
  ;; the pages of the primitive's FRAME, ZBUF and texture, to find where they meet
  (pages (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (512)))
  (zpages (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (512)))
  (tpages (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (512)))
  ;; the same pages listed, each once (FPN, ZPN, TPN of them), and ZR's (RPN): the checks and the clearing go
  ;; over these, not over all 512 pages
  (fpl (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (512)))
  (zpl (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (512)))
  (tpl (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (512)))
  (rpl (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (512)))
  (fpn 0 :type u32) (zpn 0 :type u32) (tpn 0 :type u32) (rpn 0 :type u32)
  ;; the transfer being sent: on (0 none), its registers, its pixel count and bits, the pixels already
  ;; queued, the bits received after the first word held, and the bit of that word its next pixel starts
  ;; at; the words held are WORDS from BUF's word HS. The words are kept here and copied to the upload space
  ;; when they are dispatched, in one copy (HOST-VKP-PUT-SPAN64), so no space is kept between two of the
  ;; presenter's other uses of it (a frame's end resets it)
  (on 0 :type u8) (bb 0 :type u64) (pos 0 :type u64) (reg 0 :type u64)
  (total 0 :type u32) (bits 32 :type u32) (p0 0 :type u32) (got 0 :type u64) (sbit 0 :type u32)
  (buf (make-array 524288 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (524288)))
  (words 0 :type u32) (hs 0 :type u32)
  ;; scalar shadow of the last transfer word written (written alongside upload, never read back from WC memory)
  (tail-word 0 :type u64)
  (tail-pending 0 :type u8)
  ;; PR 6: written-in-place upload slices for transfer words, chunk records, and rows (#xFFFFFFFF = none open)
  (xbuf-at #xFFFFFFFF :type u32) (xbuf-cap 0 :type u32)
  (xrec-at #xFFFFFFFF :type u32) (xrec-cap 0 :type u32)
  (xrow-at #xFFFFFFFF :type u32) (xrow-cap 0 :type u32)
  ;; the transfer queue (XQ-ADD, XQ-DISPATCH): its chunks' records (XNR of them) and rows (XNROW), their words
  ;; BUF's first XW; for each page the number of the last transfer queued on it (XOWN; XSER the transfer's
  ;; now, XS0 the first one still queued); the pages of the transfer now (XPL, XPN of them) and of a CLUT load
  (xrec (make-array 262144 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (262144)))
  (xrow (make-array 262144 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (262144)))
  (xnr 0 :type u32) (xnrow 0 :type u32) (xw 0 :type u32)
  (xown (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (xser 0 :type u32) (xs0 1 :type u32)
  ;; for each page the buffer key of the transfers queued on it; the transfers queued (XTN): their keys,
  ;; rectangles and numbers (XTS; XTREG: the number of the last one listed)
  (xkey (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (xtk (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4096)))
  (xtx0 (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4096)))
  (xty0 (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4096)))
  (xtx1 (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4096)))
  (xty1 (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4096)))
  (xts (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4096)))
  (xtn 0 :type u32) (xtreg 0 :type u32)
  (xpl (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1024)))
  (xpn 0 :type u32)
  (cpl (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1024)))
  ;; the batch (GSVK-FLUSH): its pipeline; the queued records (QN of them, QW words) and state blocks (QS, QSW
  ;; words); the union of their boxes; what its pages hold (a page's buffer key in OWNER, 1 in WR when
  ;; written, in TEX when sampled; ZR the Z pages a primitive only tests), the span of buffer pages its targets
  ;; reach (QLO to QHI), DIRTY 1 when the marks are not clear
  (batch 0 :type u64)
  (recs (make-array 262144 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (262144)))
  (states (make-array 262144 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (262144)))
  (qn 0 :type u32) (qw 0 :type u32) (qs 0 :type u32) (qsw 0 :type u32)
  ;; PR 6: written-in-place batch records/states byte offsets in recs BO + CPU scalar shadow of last state block
  (r-base #xFFFFFFFF :type u32) (s-base #xFFFFFFFF :type u32)
  (last-state (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (qx0 0 :type s32) (qy0 0 :type s32) (qx1 0 :type s32) (qy1 0 :type s32)
  (owner (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (wr (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (512)))
  (tex (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (512)))
  (zr (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (512)))
  (qlo 0 :type s32) (qhi 0 :type s32) (dirty 0 :type u8)
  ;; counters
  (dispatches 0 :type u64) (uploaded 0 :type u64) (xfer-pixels 0 :type u64) (declined 0 :type u64)
  (batches 0 :type u64) (batched 0 :type u64) (xdispatches 0 :type u64) (xchunks 0 :type u64)
  ;; the batches drawn, by what drew them (+WHY-...+)
  (why (make-array 12 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (12)))
  ;; the transfer queue's dispatches, by what dispatched it (+XWHY-...+)
  (xwhy (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (4))))

(defmacro gv-bx0 (v) `(aref (gv-box ,v) 0))
(defmacro gv-by0 (v) `(aref (gv-box ,v) 1))
(defmacro gv-bx1 (v) `(aref (gv-box ,v) 2))
(defmacro gv-by1 (v) `(aref (gv-box ,v) 3))

(declaim (type gsvk *gv*))
(defvar *gv* (make-gsvk))

(defmacro built (name)
  "the pipeline of the module just built, or 0 after saying which shader it is and why it failed"
  `(let ((pipe (present-raster-module-pipeline)))
     (when (= pipe 0)
       (present-raster-module-failed ,name))
     pipe))

(defun gsvk-open ()
  "the local memory on the device and the shaders -> 0, or -1 without a device with shaderInt64, -2
   when the memory is not made, -3 when a shader is not"
  (let ((v *gv*))
    (cond ((= (gv-open v) 1) 0)
          ((= (present-raster-int64-p) 0) -1)
          ((/= (present-raster-memory 1024 4096 32) 0) -2)
          (t
           (gsvk-xfer-shader)
           (setf (gv-xfer v) (built "transfer"))
           (gsvk-picture-shader)
           (setf (gv-picture v) (built "picture"))
           (gs-sprite-shader)
           (setf (gv-sprite v) (built "sprite"))
           (gs-triangle-shader)
           (setf (gv-triangle v) (built "triangle"))
           (gs-line-shader)
           (setf (gv-line v) (built "line"))
           (gsvk-clut-shader)
           (setf (gv-clut v) (built "CLUT load"))
           (gsvk-batch-shader)
           (setf (gv-batch v) (built "batch"))
           (gs-paged-shader)
           (setf (gv-paged v) (built "paged"))
           (gsvk-copy-shader)
           (setf (gv-copy v) (built "copy"))
           (if (or (= (gv-xfer v) 0) (= (gv-picture v) 0) (= (gv-sprite v) 0) (= (gv-triangle v) 0) (= (gv-line v) 0)
                   (= (gv-clut v) 0) (= (gv-batch v) 0) (= (gv-paged v) 0) (= (gv-copy v) 0))
               -3
               (progn (setf (gv-open v) 1) 0))))))

(defun gsvk-open-p () (= (gv-open *gv*) 1))
(defun gsvk-dispatches () (gv-dispatches *gv*))
(defun gsvk-clut-loads () (gv-clut-loads *gv*))
(defun gsvk-uploaded-pages () (gv-uploaded *gv*))
(defun gsvk-xfer-pixels () (gv-xfer-pixels *gv*))
(defun gsvk-xfer-dispatches () (gv-xdispatches *gv*))
(defun gsvk-xfer-chunks () (gv-xchunks *gv*))
(defun gsvk-xfer-why (k) (declare (type u32 k)) (aref (gv-xwhy *gv*) k))
(defun gsvk-xfer-declined () (gv-declined *gv*))
(defun gsvk-batches () (gv-batches *gv*))
(defun gsvk-batched () (gv-batched *gv*))
(defun gsvk-batch-why (k) (declare (type u32 k)) (aref (gv-why *gv*) k))

(defmacro bp! (at name value)
  "parameter NAME of the block at AT"
  `(present-raster-put32 (+ ,at (* 4 (sx-param-index ,name))) (wrap 32 ,value)))

;;; ---- pages from the machine's copy ---------------------------------------------------------------

(defun gsvk-upload-pages (g first n)
  "pages FIRST .. FIRST + N - 1 of G's memory (the machine's copy) onto the device, after the transfer's
   pixels held so far (where the copy has those, the device must have them first, or they would land over
   what was written after them; where it does not, the machine has them back first, GSVK-READ)"
  (declare (type gsm g) (type u32 first n))
  (when (and (= (gv-open *gv*) 1) (> n 0))
    (gsvk-xfer-flush)
    (batch-flush *gv* +why-upload+)
    (let* ((m (gsm-mem g)) (at (present-raster-upload-begin 1024 (* 2 n))) (w0 (* first 2048)))
      (present-raster-put-pages at m w0 (* n 2048))
      (present-raster-upload 0 (* 2 first) 1024 (* 2 n) at)
      (setf (gv-uploaded *gv*) (+ (gv-uploaded *gv*) n))))
  nil)

;;; ---- host to local transfers -----------------------------------------------------------------------

(defun gsvk-xfer-active-p () (= (gv-on *gv*) 1))

(defun gsvk-xfer-pages (pages value)
  "set PAGES' entries (512, one a page) of the pages the transfer now writes to VALUE (none when no transfer
   is on: GSVK-XFER-ACTIVE-P)"
  (declare (type (simple-array (unsigned-byte 8) (512)) pages) (type u8 value))
  (let ((v *gv*))
    (when (= (gv-on v) 1)
      (dotimes (j (gv-xpn v)) (setf (aref pages (aref (gv-xpl v) j)) value))))
  nil)

(defun page-list (pl bp bw psm x0 y0 x1 y1)
  "the pages pixels X0..X1, Y0..Y1 of a buffer lie on (as GS-PAGES-OF finds them) into PL -> their count
   (at most 1024: the rest are not listed)"
  (declare (type (simple-array (unsigned-byte 32) (1024)) pl) (type u32 bp bw x0 y0 x1 y1) (type u8 psm))
  (let* ((pw (if (or (= psm #x13) (= psm #x14)) 128 64)) (ph (gs-page-h psm))
         (across (if (= pw 128) (ash bw -1) bw)) (base (ash bp -5)) (two (/= (logand bp 31) 0)) (n 0))
    (declare (type u32 n))
    (loop for py from (floor y0 ph) to (floor y1 ph) do
      (loop for px from (floor x0 pw) to (floor x1 pw) do
        (let ((p (logand (+ base (* py across) px) 511)))
          (when (< n 1024) (setf (aref pl n) p) (setq n (+ n 1)))
          (when (and two (< n 1024)) (setf (aref pl n) (logand (+ p 1) 511)) (setq n (+ n 1))))))
    n))

(defun xfer-open-slices (v need-words)
  "PR 6: open written-in-place xrec, xrow, and xbuf slices in the same upload chunk -> 1 or 0"
  (declare (type gsvk v) (type u32 need-words))
  (let* ((max-cap (present-raster-xfer-slice-cap))
         (xrec-w (if (>= max-cap 524288) 131072 (if (>= max-cap 65536) 16384 256)))
         (xrow-w (if (>= max-cap 524288) 131072 (if (>= max-cap 65536) 32768 512)))
         (init-cap (min max-cap (if (>= max-cap 524288)
                                    (max 65536 (+ need-words 2))
                                    (max 64 (+ need-words 2)))))
         (rat (present-raster-up-alloc (* 4 xrec-w) 16))
         (wat (if (= rat #xFFFFFFFF) #xFFFFFFFF (present-raster-up-alloc (* 4 xrow-w) 16)))
         (bat (if (= wat #xFFFFFFFF) #xFFFFFFFF (present-raster-up-alloc (* 8 init-cap) 16))))
    (declare (type u32 max-cap xrec-w xrow-w init-cap rat wat bat))
    ;; If xrow or xbuf crossed into a new upload chunk, re-allocate xrec/xrow/xbuf together in that fresh chunk
    (when (and (/= bat #xFFFFFFFF)
               (or (= (present-raster-up-same-chunk-p rat bat) 0)
                   (= (present-raster-up-same-chunk-p wat bat) 0)))
      (present-raster-up-shrink bat (* 8 init-cap) 0)
      (setq rat (present-raster-up-alloc (* 4 xrec-w) 16)
            wat (if (= rat #xFFFFFFFF) #xFFFFFFFF (present-raster-up-alloc (* 4 xrow-w) 16))
            bat (if (= wat #xFFFFFFFF) #xFFFFFFFF (present-raster-up-alloc (* 8 init-cap) 16))))
    (when (or (= rat #xFFFFFFFF) (= wat #xFFFFFFFF) (= bat #xFFFFFFFF)
              (= (present-raster-up-same-chunk-p rat bat) 0)
              (= (present-raster-up-same-chunk-p wat bat) 0))
      (return-from xfer-open-slices 0))
    (setf (gv-xrec-at v) rat (gv-xrec-cap v) xrec-w
          (gv-xrow-at v) wat (gv-xrow-cap v) xrow-w
          (gv-xbuf-at v) bat (gv-xbuf-cap v) init-cap)
    (when (= (gv-tail-pending v) 1)
      (present-raster-put64 bat (gv-tail-word v))
      (setf (gv-tail-pending v) 0))
    1))

(defun xfer-grow-xbuf (v)
  "PR 6: double the open xbuf slice in place up to PRESENT-RASTER-XFER-SLICE-CAP -> 1 or 0"
  (declare (type gsvk v))
  (let* ((max-cap (present-raster-xfer-slice-cap))
         (cur (gv-xbuf-cap v)))
    (declare (type u32 max-cap cur))
    (when (or (= (gv-xbuf-at v) #xFFFFFFFF) (>= cur max-cap))
      (return-from xfer-grow-xbuf 0))
    (let* ((want (min max-cap (max (+ cur 64) (* cur 2))))
           (extra (- want cur)))
      (declare (type u32 want extra))
      (if (= (present-raster-up-grow (gv-xbuf-at v) (* 8 cur) (* 8 extra)) 1)
          (progn (setf (gv-xbuf-cap v) want) 1)
          (let ((step (min extra 256)))
            (declare (type u32 step))
            (if (and (> step 0) (= (present-raster-up-grow (gv-xbuf-at v) (* 8 cur) (* 8 step)) 1))
                (progn (setf (gv-xbuf-cap v) (+ cur step)) 1)
                0))))))

(defun gsvk-xfer-begin (bb pos reg)
  "a host to local transfer begins with registers BITBLTBUF, TRXPOS and TRXREG (the one before is
   queued first) -> 0, or 1 when the device does not take it (XFER-ALONE-P): the machine's copy is then
   the one to upload its pages from"
  (declare (type u64 bb pos reg))
  (let ((v *gv*) (n (* (gsf reg 0 12) (gsf reg 32 12))))
    (gsvk-xfer-flush)
    ;; the words the one before left held (a pixel it did not complete) are dropped
    ;; under written-in-place, leave 1 guard u64 word after GV-XW so Transfer 1's 24-bit guard zeros
    ;; never overwrite Transfer 2's word 0 if Transfer 2 clashes in XQ-ADD
    (let ((next-hs (if (and (= (present-raster-xfer-in-place-p) 1) (> (gv-xw v) 0))
                       (+ (gv-xw v) 1)
                       (gv-xw v))))
      (declare (type u32 next-hs))
      (setf (gv-on v) 0 (gv-bb v) bb (gv-pos v) pos (gv-reg v) reg (gv-total v) n
            (gv-bits v) (gs-psm-bits (gsf bb 56 6)) (gv-p0 v) 0 (gv-got v) 0 (gv-sbit v) 0 (gv-words v) 0
            (gv-hs v) next-hs (gv-tail-word v) 0 (gv-tail-pending v) 0))
    (cond ((= n 0) 0)
          ((gs-xfer-alone-p bb pos reg)
           (let ((dx (gsf pos 32 11)) (dy (gsf pos 48 11)))
             (setf (gv-on v) 1 (gv-xser v) (+ (gv-xser v) 1)
                   (gv-xpn v) (page-list (gv-xpl v) (gsf bb 32 14) (gsf bb 48 6) (gsf bb 56 6) dx dy
                                         (+ dx (gsf reg 0 12) -1) (+ dy (gsf reg 32 12) -1))))
           0)
          (t (setf (gv-declined v) (+ (gv-declined v) 1)) 1))))

(defun gsvk-xfer-word (value)
  "the next 64-bit word of the transfer -> 0, or 1 when no transfer is on"
  (declare (type u64 value))
  (let ((v *gv*))
    (when (= (gv-on v) 0)
      (return-from gsvk-xfer-word 1))
    (if (= (present-raster-xfer-in-place-p) 1)
        (progn
          (when (= (gv-xbuf-at v) #xFFFFFFFF)
            (let* ((rem-px (if (> (gv-total v) (gv-p0 v)) (- (gv-total v) (gv-p0 v)) 1))
                   (rem-bits (* (wrap 64 rem-px) (wrap 64 (gv-bits v))))
                   (need-w (wrap 32 (min 524288 (floor (+ rem-bits 63) 64)))))
              (declare (type u32 rem-px need-w) (type u64 rem-bits))
              (when (= (xfer-open-slices v need-w) 0)
                (return-from gsvk-xfer-word 0))))
          ;; Leave 1 guard u64 word at the end of xbuf for 24-bit pixel read-past-end
          (when (>= (+ (gv-hs v) (gv-words v) 1) (gv-xbuf-cap v))
            (when (= (xfer-grow-xbuf v) 0)
              (gsvk-xfer-flush)
              (xq-dispatch v +xwhy-full+)
              (when (= (gv-xbuf-at v) #xFFFFFFFF)
                (let* ((rem-px (if (> (gv-total v) (gv-p0 v)) (- (gv-total v) (gv-p0 v)) 1))
                       (rem-bits (* (wrap 64 rem-px) (wrap 64 (gv-bits v))))
                       (need-w (wrap 32 (min 524288 (floor (+ rem-bits 63) 64)))))
                  (declare (type u32 rem-px need-w) (type u64 rem-bits))
                  (when (= (xfer-open-slices v need-w) 0)
                    (return-from gsvk-xfer-word 0))))))
          (present-raster-put64 (+ (gv-xbuf-at v) (* 8 (+ (gv-hs v) (gv-words v)))) value)
          (setf (gv-tail-word v) value
                (gv-words v) (+ (gv-words v) 1) (gv-got v) (+ (gv-got v) 64)))
        (progn
          (when (= (+ (gv-hs v) (gv-words v)) +xfer-buffer-words+)
            ;; the buffer full: what is complete queued, the queue dispatched (the words held move to its start)
            (gsvk-xfer-flush)
            (xq-dispatch v +xwhy-full+))
          (setf (aref (gv-buf v) (+ (gv-hs v) (gv-words v))) value
                (gv-tail-word v) value
                (gv-words v) (+ (gv-words v) 1) (gv-got v) (+ (gv-got v) 64))))
    0))

(defun gsvk-xfer-flush ()
  "queue the pixels the held words complete (XQ-ADD); the word a pixel not complete begins in stays held"
  (let* ((v *gv*))
    (when (and (= (gv-on v) 1) (> (gv-words v) 0))
      (let* ((bits (gv-bits v)) (have (min (gv-total v) (+ (gv-p0 v) (floor (- (gv-got v) (gv-sbit v)) bits))))
             (n (- have (gv-p0 v))))
        (when (> n 0)
          (xq-add v n))
        ;; XQ-ADD may have moved the words held to the buffer's start
        (let ((hs (gv-hs v)) (n-words (gv-words v)))
          (if (>= have (gv-total v))
              (setf (gv-on v) 0 (gv-hs v) (+ hs n-words) (gv-words v) 0)
              ;; the bits after pixel HAVE: fewer than a pixel's, all in the last word held; it stays, as the
              ;; first word of what comes next (the chunk just queued reads it too)
              (let ((left (- (gv-got v) (gv-sbit v) (* (- have (gv-p0 v)) bits))))
                (setf (gv-p0 v) have)
                (if (= left 0)
                    (setf (gv-hs v) (+ hs n-words) (gv-words v) 0 (gv-got v) 0 (gv-sbit v) 0)
                    (setf (gv-hs v) (+ hs n-words -1) (gv-words v) 1 (gv-got v) 64
                          (gv-sbit v) (- 64 left)))))))))
  nil)

;;; ---- the transfer queue: chunks of transfers dispatched together ------------------------------------
;;; A chunk is the pixels of a transfer its held words complete (GSVK-XFER-FLUSH). Chunks queue in the
;;; transfers' order and are drawn in one dispatch (XQ-DISPATCH), one invocation a pixel: that keeps the
;;; reference's order while no two of them write a word's same bits. A transfer's own pixels never do
;;; (XFER-ALONE-P), nor two transfers' through one buffer onto other pixels of it (SPAN-ALONE-P of the two);
;;; two transfers otherwise on one page are kept apart: the second's chunk dispatches the queue first.
;;; The queue is dispatched before the batch (BATCH-FLUSH), and a chunk draws a non-empty batch first: so
;;; each transfer is on the device before the primitives queued after it and after the ones before it.
;;; A CLUT load, dispatched at once, dispatches it first when it reads one of its pages.

(defun xq-add (v n)
  "the next N pixels of the transfer now, from the words held, as a chunk of the queue"
  (declare (type gsvk v) (type u32 n))
  ;; the primitives queued came before these pixels
  (when (> (gv-qn v) 0)
    (batch-flush v +why-xfer+))
  (let* ((rows (floor (+ n (- +gx-row+ 1)) +gx-row+)) (own (gv-xown v)) (pl (gv-xpl v)) (clash 0) (same 0)
         (bb (gv-bb v)) (pos (gv-pos v)) (bw (gsf bb 48 6)) (psm (gsf bb 56 6)) (key (batch-key (gsf bb 32 14) bw psm))
         (x0 (gsf pos 32 11)) (y0 (gsf pos 48 11)) (x1 (+ x0 (gsf (gv-reg v) 0 12) -1))
         (y1 (+ y0 (gsf (gv-reg v) 32 12) -1)))
    (declare (type u32 rows clash same key x0 y0 x1 y1))
    ;; another queued transfer on one of its pages: through another buffer, a clash; through the same one, a
    ;; clash when it holds one of these pixels or when the two lie on 512 pages or more (their pixels may then
    ;; share bits)
    (dotimes (j (gv-xpn v))
      (let ((p (aref pl j)))
        (when (and (>= (aref own p) (gv-xs0 v)) (/= (aref own p) (gv-xser v)))
          (if (= (aref (gv-xkey v) p) key) (setq same 1) (setq clash 1)))))
    (when (and (= clash 0) (= same 1))
      (let ((bx0 x0) (by0 y0) (bx1 x1) (by1 y1))
        (declare (type u32 bx0 by0 bx1 by1))
        (dotimes (k (gv-xtn v))
          (when (and (= (aref (gv-xtk v) k) key) (/= (aref (gv-xts v) k) (gv-xser v)))
            (let ((tx0 (aref (gv-xtx0 v) k)) (ty0 (aref (gv-xty0 v) k)) (tx1 (aref (gv-xtx1 v) k)) (ty1 (aref (gv-xty1 v) k)))
              (when (and (<= tx0 x1) (<= x0 tx1) (<= ty0 y1) (<= y0 ty1))
                (setq clash 1))
              (setq bx0 (min bx0 tx0) by0 (min by0 ty0) bx1 (max bx1 tx1) by1 (max by1 ty1)))))
        (unless (gs-span-alone-p bw psm bx0 by0 bx1 by1) (setq clash 1))))
    (cond ((= clash 1) (xq-dispatch v +xwhy-page+))
          ((= (present-raster-xfer-in-place-p) 1)
           (when (or (> (+ (gv-xnr v) 1) (floor (gv-xrec-cap v) +gx-rec-words+))
                     (> (+ (gv-xnrow v) rows) (gv-xrow-cap v))
                     (and (/= (gv-xtreg v) (gv-xser v)) (= (gv-xtn v) 4096)))
             (xq-dispatch v +xwhy-full+)))
          ((or (> (+ (gv-xnr v) 1) (floor +put-span-words+ +gx-rec-words+)) (> (+ (gv-xnrow v) rows) +put-span-words+)
               (and (/= (gv-xtreg v) (gv-xser v)) (= (gv-xtn v) 4096)))
           (xq-dispatch v +xwhy-full+)))
    (when (and (= (present-raster-xfer-in-place-p) 1) (= (gv-xbuf-at v) #xFFFFFFFF))
      (when (= (xfer-open-slices v (max 64 (+ (gv-words v) 2))) 0)
        (return-from xq-add nil)))
    ;; the transfer listed, once a queue
    (when (/= (gv-xtreg v) (gv-xser v))
      (let ((k (gv-xtn v)))
        (setf (aref (gv-xtk v) k) key (aref (gv-xtx0 v) k) x0 (aref (gv-xty0 v) k) y0 (aref (gv-xtx1 v) k) x1
              (aref (gv-xty1 v) k) y1 (aref (gv-xts v) k) (gv-xser v) (gv-xtn v) (+ k 1) (gv-xtreg v) (gv-xser v))))
    (let* ((w (* (gv-xnr v) +gx-rec-words+)) (r0 (gv-xnrow v)) (k (gv-xnr v)))
      (if (= (present-raster-xfer-in-place-p) 1)
          (let ((ra (+ (gv-xrec-at v) (* 4 w)))
                (wa (+ (gv-xrow-at v) (* 4 r0))))
            (declare (type u32 ra wa))
            (present-raster-put32 (+ ra 0)  (gs-psm-kind psm))
            (present-raster-put32 (+ ra 4)  (gs-psm-z psm))
            (present-raster-put32 (+ ra 8)  (gs-psm-s psm))
            (present-raster-put32 (+ ra 12) (gs-psm-shift psm))
            (present-raster-put32 (+ ra 16) (gs-psm-mask psm))
            (present-raster-put32 (+ ra 20) (gv-bits v))
            (present-raster-put32 (+ ra 24) (gsf bb 32 14))
            (present-raster-put32 (+ ra 28) (gsf bb 48 6))
            (present-raster-put32 (+ ra 32) (gsf pos 32 11))
            (present-raster-put32 (+ ra 36) (gsf pos 48 11))
            (present-raster-put32 (+ ra 40) (gsf (gv-reg v) 0 12))
            (present-raster-put32 (+ ra 44) (gv-p0 v))
            (present-raster-put32 (+ ra 48) (gv-sbit v))
            (present-raster-put32 (+ ra 52) (* 2 (gv-hs v)))
            (present-raster-put32 (+ ra (* 4 +gx-n+)) n)
            (present-raster-put32 (+ ra (* 4 +gx-row0+)) r0)
            (dotimes (r rows) (present-raster-put32 (+ wa (* 4 r)) k)))
          (let ((rc (gv-xrec v)) (xr (gv-xrow v)))
            (setf (aref rc w) (gs-psm-kind psm) (aref rc (+ w 1)) (gs-psm-z psm) (aref rc (+ w 2)) (gs-psm-s psm)
                  (aref rc (+ w 3)) (gs-psm-shift psm) (aref rc (+ w 4)) (gs-psm-mask psm) (aref rc (+ w 5)) (gv-bits v)
                  (aref rc (+ w 6)) (gsf bb 32 14) (aref rc (+ w 7)) (gsf bb 48 6) (aref rc (+ w 8)) (gsf pos 32 11)
                  (aref rc (+ w 9)) (gsf pos 48 11) (aref rc (+ w 10)) (gsf (gv-reg v) 0 12) (aref rc (+ w 11)) (gv-p0 v)
                  (aref rc (+ w 12)) (gv-sbit v) (aref rc (+ w 13)) (* 2 (gv-hs v)) (aref rc (+ w +gx-n+)) n
                  (aref rc (+ w +gx-row0+)) r0)
            (dotimes (r rows) (setf (aref xr (+ r0 r)) k))))
      (dotimes (j (gv-xpn v)) (setf (aref own (aref pl j)) (gv-xser v) (aref (gv-xkey v) (aref pl j)) key))
      (setf (gv-xnr v) (+ k 1) (gv-xnrow v) (+ r0 rows) (gv-xw v) (+ (gv-hs v) (gv-words v))
            (gv-xchunks v) (+ (gv-xchunks v) 1) (gv-xfer-pixels v) (+ (gv-xfer-pixels v) n))))
  nil)

(defun xq-dispatch (v why)
  "the queued chunks dispatched (their words, records and rows the bulk data), and the words held moved to
   the buffer's start; nothing is dispatched when none is queued. WHY (+XWHY-...+): the reason, counted"
  (declare (type gsvk v) (type u32 why))
  (if (= (present-raster-xfer-in-place-p) 1)
      (let ((nw (gv-words v)) (hs (gv-hs v)) (nr (* (gv-xnr v) +gx-rec-words+)) (nrow (gv-xnrow v)))
        (declare (type u32 nw hs nr nrow))
        (when (> (gv-xnr v) 0)
          (setf (aref (gv-xwhy v) why) (+ (aref (gv-xwhy v) why) 1))
          (let ((xw (gv-xw v)) (bat (gv-xbuf-at v)) (rat (gv-xrec-at v)) (wat (gv-xrow-at v)))
            (declare (type u32 xw bat rat wat))
            ;; two zero words past Transfer 1's words: a 24-bit pixel's second word is read, not used
            ;; only write them when bat[xw] is NOT occupied by live held words of the same continuing transfer
            (when (or (= nw 0) (> hs xw))
              (present-raster-put32 (+ bat (* 8 xw)) 0)
              (present-raster-put32 (+ bat (* 8 xw) 4) 0))
            ;; When nw <= 1, reclaim unused xbuf tail BEFORE allocating param block so no gap is left
            (when (<= nw 1)
              (when (= nw 1)
                (let ((tail (if (= (present-raster-tail-shadow-p) 1)
                                (gv-tail-word v)
                                (present-raster-up-get64 (+ bat (* 8 hs))))))
                  (declare (type u64 tail))
                  (setf (gv-tail-word v) tail (gv-tail-pending v) 1)))
              (present-raster-up-shrink bat (* 8 (gv-xbuf-cap v)) (* 8 (+ xw 1))))
            (let ((at (present-raster-block-data 0)))
              (declare (type u32 at))
              (unless (= at #xFFFFFFFF)
                (bp! at :gx-words (present-raster-up-word bat))
                (bp! at :gx-recs  (present-raster-up-word rat))
                (bp! at :gx-rows  (present-raster-up-word wat))
                (present-raster-dispatch (gv-xfer v) at +gx-row+ nrow)
                (setf (gv-dispatches v) (+ (gv-dispatches v) 1) (gv-xdispatches v) (+ (gv-xdispatches v) 1)))))
          (setf (gv-xnr v) 0 (gv-xnrow v) 0 (gv-xtn v) 0 (gv-xtreg v) 0
                (gv-xs0 v) (if (= (gv-on v) 1) (gv-xser v) (+ (gv-xser v) 1))))
        ;; Advance or close slices without EVER reading WC upload memory back for nw > 1!
        (cond
          ((and (> nw 1) (/= (gv-xbuf-at v) #xFFFFFFFF))
           (when (> hs 0)
             (setf (gv-xbuf-at v) (+ (gv-xbuf-at v) (* 8 hs))
                   (gv-xbuf-cap v) (- (gv-xbuf-cap v) hs)
                   (gv-hs v) 0))
           ;; Advance xrec/xrow sub-slices within the same chunk while >= +put-span-words+ remains (on Vulkan)
           (let* ((max-cap (present-raster-xfer-slice-cap))
                  (min-rec (if (>= max-cap 524288) 65536 +gx-rec-words+))
                  (min-row (if (>= max-cap 524288) 65536 64)))
             (declare (type u32 max-cap min-rec min-row))
             (if (and (>= (gv-xrec-cap v) (+ nr min-rec))
                      (>= (gv-xrow-cap v) (+ nrow min-row)))
                 (setf (gv-xrec-at v) (+ (gv-xrec-at v) (* 4 nr))
                       (gv-xrec-cap v) (- (gv-xrec-cap v) nr)
                       (gv-xrow-at v) (+ (gv-xrow-at v) (* 4 nrow))
                       (gv-xrow-cap v) (- (gv-xrow-cap v) nrow))
                 (let ((xrec-w (if (>= max-cap 524288) 131072 (if (>= max-cap 65536) 16384 256)))
                       (xrow-w (if (>= max-cap 524288) 131072 (if (>= max-cap 65536) 32768 512))))
                   (declare (type u32 xrec-w xrow-w))
                   (setf (gv-xrec-at v) (present-raster-up-alloc (* 4 xrec-w) 16)
                         (gv-xrec-cap v) xrec-w
                         (gv-xrow-at v) (present-raster-up-alloc (* 4 xrow-w) 16)
                         (gv-xrow-cap v) xrow-w)))))
          (t
           (when (and (= nw 1) (/= (gv-xbuf-at v) #xFFFFFFFF) (= (gv-tail-pending v) 0))
             (let ((tail (if (= (present-raster-tail-shadow-p) 1)
                             (gv-tail-word v)
                             (present-raster-up-get64 (+ (gv-xbuf-at v) (* 8 hs))))))
               (declare (type u64 tail))
               (setf (gv-tail-word v) tail (gv-tail-pending v) 1)))
           (setf (gv-hs v) 0
                 (gv-xbuf-at v) #xFFFFFFFF (gv-xbuf-cap v) 0
                 (gv-xrec-at v) #xFFFFFFFF (gv-xrec-cap v) 0
                 (gv-xrow-at v) #xFFFFFFFF (gv-xrow-cap v) 0)))
        (setf (gv-xw v) 0))
      (progn
        (when (> (gv-xnr v) 0)
          (setf (aref (gv-xwhy v) why) (+ (aref (gv-xwhy v) why) 1))
          (let* ((xw (gv-xw v)) (nr (* (gv-xnr v) +gx-rec-words+)) (nrow (gv-xnrow v))
                 (at (present-raster-block-data (* 4 (+ (* 2 xw) nr nrow 2)))))
            (declare (type u32 xw nr nrow at))
            (unless (= at #xFFFFFFFF)
              (present-raster-put-span64 (+ at 1024) (gv-buf v) 0 xw)
              (present-raster-put32 (+ at 1024 (* 8 xw)) 0) (present-raster-put32 (+ at 1028 (* 8 xw)) 0)
              (present-raster-put-span (+ at 1032 (* 8 xw)) (gv-xrec v) 0 nr)
              (present-raster-put-span (+ at 1032 (* 8 xw) (* 4 nr)) (gv-xrow v) 0 nrow)
              (let ((d (present-raster-data-word at)))
                (bp! at :gx-words d) (bp! at :gx-recs (+ d (* 2 xw) 2)) (bp! at :gx-rows (+ d (* 2 xw) 2 nr))
                (present-raster-dispatch (gv-xfer v) at +gx-row+ nrow)
                (setf (gv-dispatches v) (+ (gv-dispatches v) 1) (gv-xdispatches v) (+ (gv-xdispatches v) 1)))))
          (setf (gv-xnr v) 0 (gv-xnrow v) 0 (gv-xtn v) 0 (gv-xtreg v) 0
                (gv-xs0 v) (if (= (gv-on v) 1) (gv-xser v) (+ (gv-xser v) 1))))
        (let ((hs (gv-hs v)) (buf (gv-buf v)) (nw (gv-words v)))
          (when (> hs 0)
            (cond ((= nw 1) (setf (aref buf 0) (gv-tail-word v)))
                  ((> nw 1) (dotimes (i nw) (setf (aref buf i) (aref buf (+ hs i))))))
            (setf (gv-hs v) 0)))
        (setf (gv-xw v) 0)))
  nil)

;;; ---- the picture -----------------------------------------------------------------------------------

(defun circuit-params (at dispfb n)
  "circuit N's parameters from its DISPFB, into the block at AT"
  (declare (type u32 at) (type u64 dispfb) (type u8 n))
  (let ((psm (gsf dispfb 15 5)))
    (let ((kind (gs-psm-kind psm)) (z (gs-psm-z psm)) (s (gs-psm-s psm)) (shift (gs-psm-shift psm))
          (mask (gs-psm-mask psm)))
      (let ((c (case psm ((#x02 #x0A #x32 #x3A) 1) ((#x01 #x31) 2) (t 0))))
        (if (= n 1)
            (progn (bp! at :gp-bp1 (* 32 (gsf dispfb 0 9))) (bp! at :gp-bw1 (gsf dispfb 9 6))
                   (bp! at :gp-kind1 kind) (bp! at :gp-z1 z) (bp! at :gp-s1 s) (bp! at :gp-shift1 shift)
                   (bp! at :gp-mask1 mask) (bp! at :gp-c1 c)
                   (bp! at :gp-x1 (gsf dispfb 32 11)) (bp! at :gp-y1 (gsf dispfb 43 11)))
            (progn (bp! at :gp-bp2 (* 32 (gsf dispfb 0 9))) (bp! at :gp-bw2 (gsf dispfb 9 6))
                   (bp! at :gp-kind2 kind) (bp! at :gp-z2 z) (bp! at :gp-s2 s) (bp! at :gp-shift2 shift)
                   (bp! at :gp-mask2 mask) (bp! at :gp-c2 c)
                   (bp! at :gp-x2 (gsf dispfb 32 11)) (bp! at :gp-y2 (gsf dispfb 43 11)))))))
  nil)

(defun gsvk-picture (g w h)
  "G's picture, W x H, made on the device into the output image -> its image number, 0 on failure (the
   frame is not ended: the caller shows it, or reads it first)"
  (declare (type gsm g) (type u32 w h))
  (let ((v *gv*))
    (if (or (= (gv-open v) 0) (= w 0) (= h 0))
        0
        (let ((image (present-raster-output w h)))
          (unless (= image 0)
            (gsvk-xfer-flush)
            (gsvk-flush)
            (let ((at (present-raster-block)) (pmode (aref (gsm-priv g) 0)))
              (bp! at :gp-en1 (ldb (byte 1 0) pmode)) (bp! at :gp-en2 (ldb (byte 1 1) pmode))
              (bp! at :gp-mmod (ldb (byte 1 5) pmode)) (bp! at :gp-alpha (gsf pmode 8 8))
              (bp! at :gp-field (gs-display-field g)) (bp! at :gp-halves (gs-display-halves g))
              (circuit-params at (aref (gsm-priv g) 7) 1)
              (circuit-params at (aref (gsm-priv g) 9) 2)
              (present-raster-dispatch (gv-picture v) at w h)
              (setf (gv-dispatches v) (+ (gv-dispatches v) 1))))
          image))))

(defun gsvk-picture-hash (image w h)
  "the 64-bit FNV-1a of the picture IMAGE (W x H) as src/sys/ps2/present.lisp makes it of the CPU's (each
   pixel's R G B bytes, as the word R << 16 | G << 8 | B), read back: the frame is submitted and waited for,
   and the presenter hashes the pixels (PRESENT-RASTER-HASH-RGB)"
  (declare (type u32 image w h))
  (present-raster-hash-rgb image w h))

(defun gsvk-picture-hash-later (image w h)
  "GSVK-PICTURE-HASH of the picture IMAGE (W x H) without a wait: the frame copies it, and the device layer
   makes its hash once the frame has run (PRESENT-RASTER-HASH-LATER), after those asked before it -> 0, or
   -1 (then GSVK-PICTURE-HASH it now). GSVK-HASHES says how many are ready, GSVK-HASH-TAKE takes the oldest"
  (declare (type u32 image w h))
  (present-raster-hash-later image w h))

(defun gsvk-hashes ()
  "the hashes GSVK-PICTURE-HASH-LATER asked for that are made and not yet taken"
  (present-raster-hashes))

(defun gsvk-hash-take ()
  "the oldest hash GSVK-PICTURE-HASH-LATER asked for that is made, taken"
  (present-raster-hash-take))

(defun gsvk-hashes-settle ()
  "every frame submitted and run: every hash GSVK-PICTURE-HASH-LATER asked for is made"
  (present-raster-hashes-settle))

;;; ---- reading the device's memory back (checks, readbacks) --------------------------------------------

(defun gsvk-read (first n)
  "pages FIRST .. FIRST + N - 1 of the device's memory into the write-back buffer, waited for -> 0, or -1;
   then (gsvk-word i) is word FIRST * 2048 + I"
  (declare (type u32 first n))
  (if (= (gv-open *gv*) 0)
      -1
      (progn (gsvk-xfer-flush)
             (gsvk-flush)
             (present-raster-read 0 (* 2 first) 1024 (* 2 n)))))

(defun gsvk-read-older-pages (g want older)
  "PR 7 / PR 4: read back wanted & GPU-newer GS pages into G's memory via PRESENT-RASTER-READ-OLDER-PAGES -> 0 or -1"
  (declare (type gsm g) (type (simple-array (unsigned-byte 8) (512)) want older))
  (if (= (gv-open *gv*) 0)
      -1
      (progn (gsvk-xfer-flush)
             (gsvk-flush)
             (present-raster-read-older-pages (gsm-mem g) want older))))

(defun gsvk-word (i)
  "word I of the last GSVK-READ"
  (declare (type u32 i))
  (present-raster-get (* 4 i) 4))

(defun gsvk-get-span (dst from-dst from-wb count)
  "COUNT 32-bit words of the last GSVK-READ from word FROM-WB into DST from word FROM-DST"
  (declare (type (simple-array (unsigned-byte 32) (1048576)) dst) (type u32 from-dst from-wb count))
  (present-raster-get-span (* 4 from-wb) dst from-dst count))

;;; ---- pages a rectangle of a buffer lies on ----------------------------------------------------------

(defun gsvk-pages-of (pages bp bw psm x0 y0 x1 y1 value)
  (declare (type (simple-array (unsigned-byte 8) (512)) pages) (type u32 bp bw x0 y0 x1 y1 value) (type u8 psm))
  (gs-pages-of pages bp bw psm x0 y0 x1 y1 value))

(defun gsvk-page-mark (pages pl n bp bw psm x0 y0 x1 y1)
  (declare (type (simple-array (unsigned-byte 8) (512)) pages) (type (simple-array (unsigned-byte 32) (512)) pl)
           (type u32 n bp bw x0 y0 x1 y1) (type u8 psm))
  (gs-page-mark pages pl n bp bw psm x0 y0 x1 y1))

(defun gsvk-pages-clear (pages pl n)
  (declare (type (simple-array (unsigned-byte 8) (512)) pages) (type (simple-array (unsigned-byte 32) (512)) pl)
           (type u32 n))
  (gs-pages-clear pages pl n))

;;; ---- drawing a primitive the abstract state holds ----------------------------------------------------

(defun gsvk-drawn () (gv-drawn *gv*))

(defun gsvk-page-kind (p)
  "what the device last drew on page P: 0 32- or 24-bit colours, 1 16-bit colours, 2 and 3 depths (32/24, 16)"
  (declare (type u32 p))
  (aref (gv-page-kind *gv*) (logand p 511)))

(defun gsvk-near-kind-p (kind dev ref)
  "are the words DEV and REF of a page last drawn as KIND (GSVK-PAGE-KIND) a float step apart: 32- and 24-bit
   colours each byte within 2, 16-bit colours each 5-bit channel within 1 (the alpha bit either way: an alpha at
   128 may round over), depths within 1 (16-bit ones each half)"
  (declare (type u32 kind dev ref))
  (let ((ok 1))
    (case kind
      (1 (dotimes (h 2)
           (let ((a (ldb (byte 16 (* 16 h)) dev)) (b (ldb (byte 16 (* 16 h)) ref)))
             (dotimes (c 3)
               (when (> (gs-absdiff (ldb (byte 5 (* 5 c)) a) (ldb (byte 5 (* 5 c)) b)) 1) (setq ok 0))))))
      (2 (when (> (gs-absdiff dev ref) 1) (setq ok 0)))
      (3 (dotimes (h 2)
           (when (> (gs-absdiff (ldb (byte 16 (* 16 h)) dev) (ldb (byte 16 (* 16 h)) ref)) 1) (setq ok 0))))
      (t (dotimes (k 4)
           (when (> (gs-absdiff (ldb (byte 8 (* 8 k)) dev) (ldb (byte 8 (* 8 k)) ref)) 2) (setq ok 0)))))
    (= ok 1)))

(defun gsvk-near-p (word dev ref)
  "are the device's word DEV and the reference's REF of local memory word WORD a float step apart (HLE's
   expected difference), by what the device last drew on its page (GSVK-NEAR-KIND-P)"
  (declare (type u32 word dev ref))
  (gsvk-near-kind-p (gsvk-page-kind (ash word -11)) dev ref))
(defun gsvk-bands () (gv-bands *gv*))
(defun gsvk-paged () (gv-npaged *gv*))
(defun gsvk-copied () (gv-copied *gv*))
(defun gsvk-declined-sampling () (gv-decl-tex *gv*))
(defun gsvk-declined-targets () (gv-decl-fz *gv*))

(defun gsvk-pages-needed (want)
  "mark in WANT (512) the pages the last primitive GSVK-DRAW looked at reads or writes: FRAME's, ZBUF's, its
   texels'"
  (declare (type (simple-array (unsigned-byte 8) (512)) want))
  (let ((v *gv*))
    (dotimes (p 512)
      (when (or (= (aref (gv-pages v) p) 1) (= (aref (gv-zpages v) p) 1) (= (aref (gv-tpages v) p) 1))
        (setf (aref want p) 1))))
  nil)

(defun texel-span-begin (v)
  "an empty range of texel coordinates, for TEXEL-SPAN-NOTE"
  (declare (type gsvk v))
  (setf (gv-ru0 v) #x7FFFFFFF (gv-ru1 v) (- #x7FFFFFFF) (gv-rv0 v) #x7FFFFFFF (gv-rv1 v) (- #x7FFFFFFF))
  nil)

(defun texel-span-note (v fst s tt q tw th)
  "a point of the primitive into the range: S TT its U V (12.4) when FST is 1, else its S T, divided by Q"
  (declare (type gsvk v) (type u32 fst tw th) (type single-float s tt q))
  (let* ((qq (if (= q 0.0) 1.0e-30 q))
         (su (if (= fst 1) (ash (floor s) -4)
                 (let ((f (* (/ s qq) (float tw 1.0))))
                   (if (< (abs f) 1.0e6) (floor f) (if (> f 0) 1000000 -1000000)))))
         (sv (if (= fst 1) (ash (floor tt) -4)
                 (let ((f (* (/ tt qq) (float th 1.0))))
                   (if (< (abs f) 1.0e6) (floor f) (if (> f 0) 1000000 -1000000))))))
    (declare (type s32 su sv))
    (setf (gv-ru0 v) (min (gv-ru0 v) su) (gv-ru1 v) (max (gv-ru1 v) su)
          (gv-rv0 v) (min (gv-rv0 v) sv) (gv-rv1 v) (max (gv-rv1 v) sv))
    ;; a Q of no positive value: S / Q is not bounded by the points' values, so any texel may be read
    (when (and (= fst 0) (<= q 0.0))
      (setf (gv-ru0 v) -1000000 (gv-ru1 v) 1000000 (gv-rv0 v) -1000000 (gv-rv1 v) 1000000)))
  nil)

(defun texel-span-end (g v tw th)
  "the range gathered a texel wider, kept within the texture by the wrap modes, or all of the texture when a
   repeat may take it anywhere (or nothing was gathered), into (TU0 TV0 TU1 TV1)"
  (declare (type gfx g) (type gsvk v) (type u32 tw th))
  (let* ((none (> (gv-ru0 v) (gv-ru1 v)))
         (a (gs-clamp-texel (- (gv-ru0 v) 1) tw (gs-wrap-code (gfx-ref g sampler 0 address-u)) (gfx-ref g sampler 0 region-u0)
                            (gfx-ref g sampler 0 region-u1)))
         (b (gs-clamp-texel (+ (gv-ru1 v) 1) tw (gs-wrap-code (gfx-ref g sampler 0 address-u)) (gfx-ref g sampler 0 region-u0)
                            (gfx-ref g sampler 0 region-u1)))
         (c (gs-clamp-texel (- (gv-rv0 v) 1) th (gs-wrap-code (gfx-ref g sampler 0 address-v)) (gfx-ref g sampler 0 region-v0)
                            (gfx-ref g sampler 0 region-v1)))
         (d (gs-clamp-texel (+ (gv-rv1 v) 1) th (gs-wrap-code (gfx-ref g sampler 0 address-v)) (gfx-ref g sampler 0 region-v0)
                            (gfx-ref g sampler 0 region-v1))))
    ;; region repeat maps any coordinate inside the texture's region: all of it
    (if (or none (< a 0) (< b 0) (= (gs-wrap-code (gfx-ref g sampler 0 address-u)) 3))
        (setf (gv-tu0 v) 0 (gv-tu1 v) (- tw 1))
        (setf (gv-tu0 v) (min a b) (gv-tu1 v) (max a b)))
    (if (or none (< c 0) (< d 0) (= (gs-wrap-code (gfx-ref g sampler 0 address-v)) 3))
        (setf (gv-tv0 v) 0 (gv-tv1 v) (- th 1))
        (setf (gv-tv0 v) (min c d) (gv-tv1 v) (max c d))))
  nil)

(defun texel-note-vertex (g v i fst tw th)
  "immediate vertex I into the range (a sprite's coordinates divided by its second vertex's Q)"
  (declare (type gfx g) (type gsvk v) (type u32 i fst tw th))
  (if (= fst 1)
      (texel-span-note v 1 (float (gfx-ref g immediate i u) 1.0) (float (gfx-ref g immediate i v) 1.0) 1.0 tw th)
      (texel-span-note v 0 (gfx-ref g immediate i s) (gfx-ref g immediate i tt) (gfx-ref g immediate i q) tw th))
  nil)

(defun texel-rect (g n tw th)
  "the texels the primitive of N immediate vertices may sample, into (TU0 TV0 TU1 TV1): its vertices'
   coordinates' range a texel wider (a perspective coordinate's extremes are at the vertices), kept within
   the texture by the wrap modes, or all of the texture when a repeat may take it anywhere"
  (declare (type gfx g) (type u32 n tw th))
  (let ((v *gv*) (fst (- 1 (gfx-ref g coordinates perspective))))
    (texel-span-begin v)
    (dotimes (i n)
      (if (and (= n 2) (= fst 0))
          (texel-span-note v 0 (gfx-ref g immediate i s) (gfx-ref g immediate i tt) (gfx-ref g immediate 1 q) tw th)
          (texel-note-vertex g v i fst tw th)))
    (texel-span-end g v tw th))
  nil)
(defun gsvk-declined () (gv-declined-draws *gv*))
(defun gsvk-drawn-x0 () (gv-dx0 *gv*)) (defun gsvk-drawn-y0 () (gv-dy0 *gv*))
(defun gsvk-drawn-x1 () (gv-dx1 *gv*)) (defun gsvk-drawn-y1 () (gv-dy1 *gv*))
(defun gsvk-drawn-fbp () (gv-fbp *gv*)) (defun gsvk-drawn-fbw () (gv-fbw *gv*)) (defun gsvk-drawn-fpsm () (gv-fpsm *gv*))
(defun gsvk-drawn-zbp () (gv-zbp *gv*)) (defun gsvk-drawn-zpsm () (gv-zpsm *gv*)) (defun gsvk-drawn-z () (gv-zw *gv*))

(defmacro pv! (at name value)
  "parameter NAME of the primitive's parameters (AT names the block they go to, at its dispatch)"
  (declare (ignorable at))
  `(setf (aref (gv-sh *gv*) (sx-param-index ,name)) (wrap 32 ,value)))

(defun gsvk-draw (gs)
  "draw the primitive GS's abstract state holds (GS-STATE), as the reference would -> 1 drawn (or nothing
   to draw), 0 declined: a primitive that samples pages it writes, or writes FRAME and ZBUF on a page they
   share or tests ZBUF on one by GEQUAL or GREATER (the reference's pixel order decides those, which
   parallel invocations do not keep), but a sprite or a triangle where that happens only between bands of FRAME's page rows, drawn band
   after band, one whose FRAME and ZBUF have one base, drawn page by page (PAGED-P), and a point (its one
   pixel's depth, then its colour). Every PSM is drawn, those the GS does not name as the reference does
   (+PSM-NONE+)"
  (declare (type gsm gs))
  (let* ((v *gv*) (g (gsm-gfx gs)) (n (gfx-ref g immediate count)) (top (gfx-ref g primitive topology))
         (fpsm (gs-psm-of (gfx-ref g color-target 0 format) (gfx-ref g attachment 0 layout)))
         (zpsm (gs-psm-of (gfx-ref g depth-target format) (gfx-ref g depth-attachment layout)))
         (fbp (floor (gfx-ref g attachment 0 address) 256)) (fbw (floor (gfx-ref g attachment 0 pitch) 64))
         (zbp (floor (gfx-ref g depth-attachment address) 256))
         (zte (gfx-ref g depth test)) (zw (if (and (= zte 1) (= (gfx-ref g depth write) 1)) 1 0))
         ;; ZBUF read: written, or a test that compares (ALWAYS and NEVER read nothing that decides)
         (zt (if (or (= zw 1) (and (= zte 1) (>= (gs-compare-code (gfx-ref g depth compare) 1) 2))) 1 0))
         (tme (gfx-ref g texture 0 enable))
         (tpsm (gs-psm-of (gfx-ref g texture 0 format) (gfx-ref g texture 0 layout)))
         (tbp (floor (gfx-ref g texture 0 address) 256)) (tbw (floor (gfx-ref g texture 0 pitch) 64))
         (tw (gfx-ref g texture 0 width)) (th (gfx-ref g texture 0 height))
         (scx0 (gfx-ref g scissor 0 x)) (scy0 (gfx-ref g scissor 0 y))
         (scx1 (- (+ scx0 (gfx-ref g scissor 0 width)) 1)) (scy1 (- (+ scy0 (gfx-ref g scissor 0 height)) 1))
         (x0 #x7FFFFFFF) (y0 #x7FFFFFFF) (x1 (- #x7FFFFFFF)) (y1 (- #x7FFFFFFF)) (pages (gv-pages v)))
    (declare (type s32 x0 y0 x1 y1 scx0 scy0 scx1 scy1))
    (when (= (gv-open v) 0) (return-from gsvk-draw 0))
    ;; the pixels it may write: its vertices' box a pixel wider each way, within the scissor
    (dotimes (i n)
      (setq x0 (min x0 (gfx-ref g immediate i x)) x1 (max x1 (gfx-ref g immediate i x))
            y0 (min y0 (gfx-ref g immediate i y)) y1 (max y1 (gfx-ref g immediate i y))))
    (let ((px0 (max scx0 (- (ash x0 -4) 1))) (px1 (min scx1 (+ (ash x1 -4) 1)))
          (py0 (max scy0 (- (ash y0 -4) 1))) (py1 (min scy1 (+ (ash y1 -4) 1))))
      (when (or (> px0 px1) (> py0 py1) (= n 0))
        (setf (gv-dx0 v) 1 (gv-dx1 v) 0)
        (return-from gsvk-draw 1))
      (setf (gv-dx0 v) px0 (gv-dy0 v) py0 (gv-dx1 v) px1 (gv-dy1 v) py1 (gv-fbp v) fbp (gv-fbw v) fbw
            (gv-fpsm v) fpsm (gv-zbp v) zbp (gv-zpsm v) zpsm (gv-zw v) zw)
      ;; what the reference's order decides: its texture's pages among those it writes, FRAME's among ZBUF's
      (let ((zp (gv-zpages v)) (tp (gv-tpages v)) (fl (gv-fpl v)) (zl (gv-zpl v)) (tl (gv-tpl v)) (clash 0)
            (fmeet 0) (zmeet 0) (fz 0))
        (declare (type u32 clash fmeet zmeet fz))
        ;; the last primitive's pages cleared through their lists, then its own marked and listed
        (gs-pages-clear pages fl (gv-fpn v)) (gs-pages-clear zp zl (gv-zpn v)) (gs-pages-clear tp tl (gv-tpn v))
        (setf (gv-fpn v) (gs-page-mark pages fl 0 fbp fbw fpsm px0 py0 px1 py1) (gv-zpn v) 0 (gv-tpn v) 0)
        ;; ZBUF's pages where it is read (written, or tested GEQUAL or GREATER: ZT 1) or written (ZPAGES: those it
        ;; writes when ZW is 1)
        (when (= zt 1) (setf (gv-zpn v) (gs-page-mark zp zl 0 zbp fbw zpsm px0 py0 px1 py1)))
        (when (= tme 1)
          (texel-rect g n tw th)
          (setf (gv-tpn v) (gs-page-mark tp tl 0 tbp tbw tpsm (gv-tu0 v) (gv-tv0 v) (gv-tu1 v) (gv-tv1 v))))
        ;; 1 when a texture's page is one it writes, else 2 when FRAME's page is one of ZBUF's (tested: a
        ;; pixel's depth may be another's colour)
        (dotimes (j (gv-tpn v))
          (let ((p (aref tl j)))
            (when (= (aref pages p) 1) (setq fmeet 1))
            (when (and (= zw 1) (= (aref zp p) 1)) (setq zmeet 1))))
        (when (> (gv-zpn v) 0)
          (dotimes (j (gv-fpn v))
            (when (= (aref zp (aref fl j)) 1) (setq fz 1))))
        (setq clash (if (or (= fmeet 1) (= zmeet 1)) 1 (if (= fz 1) 2 0)))
        (setf (gv-banded v) 0 (gv-snap v) 0)
        ;; a sprite or a triangle whose pages meet only between its rows' bands: drawn band after band, as the
        ;; reference walks its rows, the order between them kept
        (when (and (or (= clash 1) (= clash 2))
                   (or (and (= top (gfx-code topology rectangle-list))
                            (= (sprite-bands-safe-p g v fbp fbw fpsm zbp zpsm zt tme tbp tbw tpsm th px0 py0 px1 py1) 1))
                       (and (= top (gfx-code topology triangle-list))
                            (= (triangle-bands-safe-p g v fbp fbw fpsm zbp zpsm zt tme tbp tbw tpsm tw th
                                                      px0 py0 px1 py1)
                               1))))
          (setf (gv-banded v) 1)
          (setq clash 0))
        ;; the texels the reference's order gives without it: as they are, or from a copy (FEEDBACK-WAY); then
        ;; FRAME's and ZBUF's pages as below
        (when (= clash 1)
          ;; the bands' test left a band's texels: the primitive's again
          (texel-rect g n tw th)
          (let ((way (feedback-way g v top fbp fbw fpsm zpsm zw fmeet zmeet tbp tbw tpsm tw th scx0 scy0 scx1 scy1)))
            (declare (type u32 way))
            (unless (= way 0)
              (setf (gv-snap v) (if (= way 2) 1 0))
              (setq clash (if (= fz 1) 2 0)))))
        ;; FRAME and ZBUF on their pages alone: a point (one pixel), or a sprite or triangle of one base for both,
        ;; drawn page by page
        (when (= clash 2)
          (cond ((= top (gfx-code topology point-list)) (setq clash 0))
                ((= (paged-p g v top fbp fbw fpsm zbp zpsm scx0 scy0 scx1 scy1) 1)
                 (setf (gv-banded v) 2)
                 (setq clash 0))))
        (unless (= clash 0)
          ;; the bands' test left a band's texels: the message names the primitive's
          (when (= tme 1) (texel-rect g n tw th))
          (setf (gv-declined-draws v) (+ (gv-declined-draws v) 1))
          (if (= clash 1)
              (setf (gv-decl-tex v) (+ (gv-decl-tex v) 1))
              (setf (gv-decl-fz v) (+ (gv-decl-fz v) 1)))
          ;; the first of each reason said once, with what it named
          (when (or (and (= clash 1) (= (gv-decl-tex v) 1)) (and (= clash 2) (= (gv-decl-fz v) 1)))
            (host-write-string (if (= clash 1) "gsvk: a primitive samples pages it writes"
                                   "gsvk: a primitive writes FRAME and ZBUF on a shared page"))
            (host-write-string " (the reference draws such ones; this one said once): pixels ")
            (host-write-udec px0) (host-write-string ",") (host-write-udec py0) (host-write-string " to ")
            (host-write-udec px1) (host-write-string ",") (host-write-udec py1)
            (host-write-string ", FRAME block ") (host-write-udec fbp) (host-write-string " width ") (host-write-udec fbw)
            (host-write-string " psm ") (host-write-hex fpsm 2)
            (host-write-string ", ZBUF block ") (host-write-udec zbp) (host-write-string " psm ") (host-write-hex zpsm 2)
            (host-write-string " written ") (host-write-udec zw)
            (host-write-string ", texture block ") (host-write-udec tbp) (host-write-string " width ") (host-write-udec tbw)
            (host-write-string " psm ") (host-write-hex tpsm 2) (host-write-string " texels ")
            (host-write-udec (gv-tu0 v)) (host-write-string ",") (host-write-udec (gv-tv0 v)) (host-write-string " to ")
            (host-write-udec (gv-tu1 v)) (host-write-string ",") (host-write-udec (gv-tv1 v))
            (host-write-string (if (= tme 1) "" " (not textured)")) (host-newline))
          (return-from gsvk-draw 0)))
      (gs-pages-of (gv-page-kind v) fbp fbw fpsm px0 py0 px1 py1
                   (case fpsm ((#x02 #x0A) 1) ((#x32 #x3A) 3) ((#x30 #x31) 2) (t 0)))
      (when (= zw 1)
        (gs-pages-of (gv-page-kind v) zbp fbw zpsm px0 py0 px1 py1 (if (or (= zpsm #x32) (= zpsm #x3A)) 3 2)))
      (gsvk-xfer-flush)
      ;; a primitive drawn from a copy: the batch first, then the copy of the pages it samples
      (when (= (gv-snap v) 1)
        (batch-flush v +why-copy+)
        (gsvk-copy-pages v))
      ;; a line, or a primitive drawn in bands or page by page, is a dispatch of its own (or several) after the
      ;; batch's; the rest join the batch, which is drawn first when it may not take them
      (if (or (/= (gv-banded v) 0) (= top (gfx-code topology line-list)))
          (batch-flush v +why-own+)
          (batch-admit v fbp fbw fpsm zbp zpsm zte zw tme px0 py0 px1 py1))
      (let* ((at 0) (dimx-lo 0) (dimx-hi 0))
        (declare (type u32 dimx-lo dimx-hi))
        (dotimes (k 8)
          (setq dimx-lo (logior dimx-lo (ash (logand (gfx-ref g dither-matrix k value) 7) (* 4 k)))
                dimx-hi (logior dimx-hi (ash (logand (gfx-ref g dither-matrix (+ k 8) value) 7) (* 4 k)))))
        (pv! at :gd-fbp fbp) (pv! at :gd-fbw fbw) (pv! at :gd-fkind (gs-psm-kind fpsm)) (pv! at :gd-fs (gs-psm-s fpsm))
        (pv! at :gd-fpsm fpsm) (pv! at :gd-fbmsk (lognot (gfx-ref g blend 0 write-bits)))
        (pv! at :gd-zbp zbp) (pv! at :gd-zkind (gs-psm-kind zpsm)) (pv! at :gd-zs (gs-psm-s zpsm)) (pv! at :gd-zpsm zpsm)
        (pv! at :gd-zwrite (gfx-ref g depth write)) (pv! at :gd-zte zte)
        (pv! at :gd-ztst (gs-compare-code (gfx-ref g depth compare) 1))
        (pv! at :gd-ate (gfx-ref g alpha-test enable)) (pv! at :gd-atst (gs-compare-code (gfx-ref g alpha-test compare) 0))
        (pv! at :gd-aref (floor (+ (* (gfx-ref g alpha-test reference) 255.0) 0.5))) (pv! at :gd-afail (gfx-ref g alpha-test fail))
        (pv! at :gd-date (gfx-ref g mask-bit test)) (pv! at :gd-datm (gfx-ref g mask-bit pass))
        (pv! at :gd-abe (gfx-ref g combine enable)) (pv! at :gd-ba (gfx-ref g combine a)) (pv! at :gd-bb (gfx-ref g combine b))
        (pv! at :gd-bc (gfx-ref g combine c)) (pv! at :gd-bd (gfx-ref g combine d)) (pv! at :gd-bfix (gfx-ref g combine fixed))
        (pv! at :gd-pabe (if (= (gfx-ref g combine select) (gfx-code combine-select all)) 0 1))
        (pv! at :gd-fba (gfx-ref g mask-bit force)) (pv! at :gd-clamp (gfx-ref g combine clamp))
        (pv! at :gd-dthe (gfx-ref g raster dither)) (pv! at :gd-dimx-lo dimx-lo) (pv! at :gd-dimx-hi dimx-hi)
        (pv! at :gd-fge (gfx-ref g fog enable))
        (pv! at :gd-fogcol (logior (gfx-ref g fog r) (ash (gfx-ref g fog g) 8) (ash (gfx-ref g fog b) 16)))
        (pv! at :gd-tme tme) (pv! at :gd-tfx (gfx-ref g texture 0 function)) (pv! at :gd-tcc (gfx-ref g texture 0 use-alpha))
        (pv! at :gd-tbp tbp) (pv! at :gd-tbw tbw) (pv! at :gd-tkind (gs-psm-kind tpsm)) (pv! at :gd-tz (gs-psm-z tpsm))
        (pv! at :gd-ts (gs-psm-s tpsm)) (pv! at :gd-tshift (gs-psm-shift tpsm)) (pv! at :gd-tmask (gs-psm-mask tpsm))
        (pv! at :gd-tpsm tpsm) (pv! at :gd-trow (if (= (gv-snap v) 1) +snap-row+ 0)) (pv! at :gd-tw tw) (pv! at :gd-th th)
        (pv! at :gd-cpsm (if (= (gfx-ref g texture 0 clut-format) (texfmt-code a8b8g8r8)) 0 2))
        (pv! at :gd-csa (floor (gfx-ref g texture 0 clut-offset) 16))
        (pv! at :gd-wms (gs-wrap-code (gfx-ref g sampler 0 address-u))) (pv! at :gd-wmt (gs-wrap-code (gfx-ref g sampler 0 address-v)))
        (pv! at :gd-minu (gfx-ref g sampler 0 region-u0)) (pv! at :gd-maxu (gfx-ref g sampler 0 region-u1))
        (pv! at :gd-minv (gfx-ref g sampler 0 region-v0)) (pv! at :gd-maxv (gfx-ref g sampler 0 region-v1))
        (pv! at :gd-ta0 (gfx-ref g texture 0 alpha0)) (pv! at :gd-ta1 (gfx-ref g texture 0 alpha1))
        (pv! at :gd-aem (gfx-ref g texture 0 black-clear)) (pv! at :gd-fst (- 1 (gfx-ref g coordinates perspective)))
        (pv! at :gd-iip (if (= (gfx-ref g raster shade-model) (gfx-code shade-model smooth)) 1 0))
        (pv! at :gd-mmag (if (= (gfx-ref g sampler 0 mag-filter) (gfx-code filter linear)) 1 0))
        (pv! at :gd-scx0 scx0) (pv! at :gd-scx1 scx1) (pv! at :gd-scy0 scy0) (pv! at :gd-scy1 scy1)
        (pv! at :gd-scanmsk (gfx-ref g raster line-skip))
        (pv! at :pv-tw16 (f32-bits (float (* 16 tw) 1.0))) (pv! at :pv-th16 (f32-bits (float (* 16 th) 1.0)))
        (pv! at :pv-crow (gv-crow v))
        (draw-primitive v g at top n scx0 scy0 scx1 scy1)))))

(defun put-vertex (at g dst src)
  "immediate vertex SRC of the state G as the primitive's vertex DST (0..2) (AT: as PV!)"
  (declare (type u32 at dst src) (type gfx g) (ignorable at))
  (let ((sh (gv-sh *gv*)))
    ;; the vertex words in DEFINE-SX-PARAMS's order: x0 y0 x1 y1 x2 y2, then z0 z1 z2, c0 c1 c2 ...
    (setf (aref sh (+ (sx-param-index :pv-x0) (* 2 dst))) (wrap 32 (gfx-ref g immediate src x))
          (aref sh (+ (sx-param-index :pv-y0) (* 2 dst))) (wrap 32 (gfx-ref g immediate src y))
          (aref sh (+ (sx-param-index :pv-z0) dst)) (gfx-ref g immediate src z)
          (aref sh (+ (sx-param-index :pv-c0) dst)) (gfx-ref g immediate src color)
          (aref sh (+ (sx-param-index :pv-f0) dst)) (gfx-ref g immediate src fog)
          (aref sh (+ (sx-param-index :pv-u0) dst)) (wrap 32 (gfx-ref g immediate src u))
          (aref sh (+ (sx-param-index :pv-v0) dst)) (wrap 32 (gfx-ref g immediate src v))
          (aref sh (+ (sx-param-index :pv-s0) dst)) (f32-bits (gfx-ref g immediate src s))
          (aref sh (+ (sx-param-index :pv-t0) dst)) (f32-bits (gfx-ref g immediate src tt))
          (aref sh (+ (sx-param-index :pv-q0) dst)) (f32-bits (gfx-ref g immediate src q))))
  nil)

(defun gsvk-copy-pages (v)
  "the pages the primitive samples (TPAGES) copied to the rows from +SNAP-ROW+ on, run by run"
  (declare (type gsvk v))
  (let ((tp (gv-tpages v)) (p 0))
    (declare (type u32 p))
    (loop while (< p 512) do
      (if (= (aref tp p) 0)
          (setq p (+ p 1))
          (let ((q p))
            (declare (type u32 q))
            (loop while (and (< q 512) (= (aref tp q) 1)) do (setq q (+ q 1)))
            (let ((at (present-raster-block-data 0)))
              (unless (= at #xFFFFFFFF)
                (bp! at :gk-row (* 2 p)) (bp! at :gk-to +snap-row+)
                (present-raster-dispatch (gv-copy v) at 1024 (* 2 (- q p)))
                (setf (gv-dispatches v) (+ (gv-dispatches v) 1))))
            (setq p q))))
    (setf (gv-copied v) (+ (gv-copied v) 1)))
  nil)

(defun sprite-feeds-back-p (g v tw th)
  "1 when a pixel of the sprite (its box BX0 .. BY1) samples a texel of its own box that a pixel before it in
   the reference's order (GS-SPRITE's rows, each left to right) wrote: the texture is its frame's buffer, so
   texel (u, v) is pixel (u, v)'s field. A sprite's texel column depends on its pixel's column alone and its
   row on its row, so a pass over each finds it: a row sampling a row above it, while some column samples a
   column of the box, or a row sampling itself, while some column samples one left of it"
  (declare (type gfx g) (type gsvk v) (type u32 tw th))
  (let* ((fst (- 1 (gfx-ref g coordinates perspective)))
         (mmag (if (= (gfx-ref g sampler 0 mag-filter) (gfx-code filter linear)) 1 0))
         (x0 (gfx-ref g immediate 0 x)) (y0 (gfx-ref g immediate 0 y)) (x1 (gfx-ref g immediate 1 x))
         (y1 (gfx-ref g immediate 1 y)) (q1 (max 1.0e-30 (gfx-ref g immediate 1 q)))
         (u0 (if (= fst 1) (float (gfx-ref g immediate 0 u) 1.0) (/ (gfx-ref g immediate 0 s) q1)))
         (v0 (if (= fst 1) (float (gfx-ref g immediate 0 v) 1.0) (/ (gfx-ref g immediate 0 tt) q1)))
         (u1 (if (= fst 1) (float (gfx-ref g immediate 1 u) 1.0) (/ (gfx-ref g immediate 1 s) q1)))
         (v1 (if (= fst 1) (float (gfx-ref g immediate 1 v) 1.0) (/ (gfx-ref g immediate 1 tt) q1)))
         (wms (gs-wrap-code (gfx-ref g sampler 0 address-u))) (wmt (gs-wrap-code (gfx-ref g sampler 0 address-v)))
         (c (gv-tc v)) (bx0 (gv-bx0 v)) (by0 (gv-by0 v)) (bx1 (gv-bx1 v)) (by1 (gv-by1 v))
         (any 0) (left 0) (above 0) (self 0))
    (declare (type s32 x0 y0 x1 y1 bx0 by0 bx1 by1) (type single-float q1 u0 v0 u1 v1) (type u32 any left above self))
    (when (> x0 x1) (let ((tx x0) (tu u0)) (setq x0 x1 x1 tx u0 u1 u1 tu)))
    (when (> y0 y1) (let ((ty y0) (tv v0)) (setq y0 y1 y1 ty v0 v1 v1 tv)))
    (let ((dx (float (max 1 (- x1 x0)) 1.0)) (dy (float (max 1 (- y1 y0)) 1.0)))
      (declare (type single-float dx dy))
      ;; the columns: GS-SPRITE's U at each
      (loop for px from bx0 below bx1 do
        (let* ((tu (+ u0 (* (- u1 u0) (/ (float (the s32 (- (* px 16) x0)) 1.0) dx))))
               (iu (if (= fst 1) (floor tu) (gs-texel-floor16 (* tu (float (* 16 tw) 1.0))))))
          (gs-texel-set c iu mmag tw wms (gfx-ref g sampler 0 region-u0) (gfx-ref g sampler 0 region-u1))
          (dotimes (k 2)
            (let ((u (aref c k)))
              (when (and (>= u bx0) (< u bx1))
                (setq any 1)
                (when (< u px) (setq left 1)))))))
      ;; the rows: its V at each
      (loop for py from by0 below by1 do
        (let* ((tv (+ v0 (* (- v1 v0) (/ (float (the s32 (- (* py 16) y0)) 1.0) dy))))
               (iv (if (= fst 1) (floor tv) (gs-texel-floor16 (* tv (float (* 16 th) 1.0))))))
          (gs-texel-set c iv mmag th wmt (gfx-ref g sampler 0 region-v0) (gfx-ref g sampler 0 region-v1))
          (dotimes (k 2)
            (let ((r (aref c k)))
              (when (and (>= r by0) (< r py)) (setq above 1))
              (when (= r py) (setq self 1)))))))
    (if (or (and (= above 1) (= any 1)) (and (= self 1) (= left 1))) 1 0)))

(defun triangle-feeds-back-p (g v tw th)
  "1 unless every pixel of the triangle (UV coordinates; its box BX0 .. BY1) samples a texel in a row below
   its own, or in its own row and not left of it (the texture its frame's buffer: texel (u, v) is pixel (u,
   v)'s field), the wrap mode changing none of them. Its texel's offset from its pixel, U / 16 - X, is
   affine over the triangle, so the vertices bound it; rounded down (a 256th of a texel each way for the
   floats' steps), and a texel more where it is bilinear"
  (declare (type gfx g) (type gsvk v) (type u32 tw th))
  (if (= (gfx-ref g coordinates perspective) 1)
      1
      (let* ((mmag (if (= (gfx-ref g sampler 0 mag-filter) (gfx-code filter linear)) 1 0))
             (half (if (= mmag 1) 0.5d0 0.0d0)) (eps (/ 1.0d0 256.0d0))
             (fu0 1.0d30) (fu1 -1.0d30) (fv0 1.0d30) (fv1 -1.0d30))
        (declare (type double-float half eps fu0 fu1 fv0 fv1))
        (dotimes (i 3)
          (let ((du (/ (float (- (gfx-ref g immediate i u) (gfx-ref g immediate i x)) 1.0d0) 16.0d0))
                (dv (/ (float (- (gfx-ref g immediate i v) (gfx-ref g immediate i y)) 1.0d0) 16.0d0)))
            (declare (type double-float du dv))
            (setq fu0 (min fu0 du) fu1 (max fu1 du) fv0 (min fv0 dv) fv1 (max fv1 dv))))
        (let ((du0 (floor (- fu0 half eps))) (du1 (+ (floor (+ (- fu1 half) eps)) mmag))
              (dv0 (floor (- fv0 half eps))) (dv1 (+ (floor (+ (- fv1 half) eps)) mmag)))
          (declare (type s32 du0 du1 dv0 dv1))
          (if (and (= (wrap-keeps-p (+ (gv-bx0 v) du0) (+ (gv-bx1 v) -1 du1) tw
                                    (gs-wrap-code (gfx-ref g sampler 0 address-u))
                                    (gfx-ref g sampler 0 region-u0) (gfx-ref g sampler 0 region-u1))
                      1)
                   (= (wrap-keeps-p (+ (gv-by0 v) dv0) (+ (gv-by1 v) -1 dv1) th
                                    (gs-wrap-code (gfx-ref g sampler 0 address-v))
                                    (gfx-ref g sampler 0 region-v0) (gfx-ref g sampler 0 region-v1))
                      1)
                   (or (>= dv0 1) (and (>= dv0 0) (>= du0 0))))
              0 1)))))

(defun wrap-keeps-p (c0 c1 size mode lo hi)
  "1 when CLAMP's MODE leaves each texel coordinate C0 .. C1 as it is"
  (declare (type s32 c0 c1) (type u32 size mode lo hi))
  (case mode
    ((0 1) (if (and (>= c0 0) (< c1 size)) 1 0))
    (2 (if (and (>= c0 lo) (<= c1 hi)) 1 0))
    (t 0)))

(defun feedback-way (g v top fbp fbw fpsm zpsm zw fmeet zmeet tbp tbw tpsm tw th scx0 scy0 scx1 scy1)
  "how a primitive that samples pages it writes (FRAME's: FMEET 1, ZBUF's: ZMEET 1) is drawn with the texels
   the reference's order gives each pixel (each reads its texels before it writes, the pixels row by row) ->
   1 as they are: the bits it samples are none it writes, a point (one pixel), or its texels lie outside its
   pixels in its own frame buffer; 2 from a copy of the pages made before it: its texture is its frame's
   buffer and no pixel samples a texel a pixel before it wrote (FEEDS-BACK-P); 0 when the reference's order
   would give a texel a pixel of it wrote first, or the texture is another layout of those pages"
  (declare (type gfx g) (type gsvk v) (type u32 top fbp fbw zw fmeet zmeet tbp tbw tw th) (type u8 fpsm zpsm tpsm)
           (type s32 scx0 scy0 scx1 scy1))
  (let* ((rbits (if (= (gs-psm-kind tpsm) 0) (wrap 32 (ash (gs-psm-mask tpsm) (gs-psm-shift tpsm))) #xFFFFFFFF))
         (fbits (if (= fmeet 1) (gs-written-bits fpsm (wrap 32 (lognot (gfx-ref g blend 0 write-bits)))) 0))
         (zbits (if (= zmeet 1) (case zpsm (#x31 #xFFFFFF) (t #xFFFFFFFF)) 0))
         (kind (gs-psm-kind fpsm)) (ph (gs-page-h fpsm)))
    (declare (type u32 rbits fbits zbits kind ph))
    (cond
      ((= (logand rbits (logior fbits zbits)) 0) 1)
      ((= top (gfx-code topology point-list)) 1)
      ;; the texture another layout of the pages, or ZBUF's words among its texels' bits
      ((or (/= (logand rbits zbits) 0) (/= tbp fbp) (/= tbw fbw) (/= (gs-psm-kind tpsm) kind) (> kind 1)
           (/= (gs-psm-z tpsm) (gs-psm-z fpsm)) (/= (gs-psm-s tpsm) (gs-psm-s fpsm)) (= fbw 0)
           (not (or (= top (gfx-code topology rectangle-list)) (= top (gfx-code topology triangle-list))))
           (= (gs-prim-box g (gv-box v) top scx0 scy0 scx1 scy1) 0))
       0)
      ;; a pixel and a texel of one place one field: pixels and texels within the width, on fewer than 512
      ;; pages
      ((let ((c0 (min (gv-bx0 v) (gv-tu0 v))) (c1 (max (- (gv-bx1 v) 1) (gv-tu1 v)))
             (r0 (min (gv-by0 v) (gv-tv0 v))) (r1 (max (- (gv-by1 v) 1) (gv-tv1 v))))
         (declare (type s32 c0 c1 r0 r1))
         (or (>= c1 (* 64 fbw))
             (>= (- (+ (* (floor r1 ph) fbw) (ash c1 -6)) (+ (* (floor r0 ph) fbw) (ash c0 -6))) 512)))
       0)
      ;; no texel among its pixels
      ((or (< (gv-tu1 v) (gv-bx0 v)) (>= (gv-tu0 v) (gv-bx1 v)) (< (gv-tv1 v) (gv-by0 v)) (>= (gv-tv0 v) (gv-by1 v))) 1)
      ((= top (gfx-code topology rectangle-list)) (if (= (sprite-feeds-back-p g v tw th) 0) 2 0))
      (t (if (= (triangle-feeds-back-p g v tw th) 0) 2 0)))))

(defun paged-p (g v top fbp fbw fpsm zbp zpsm scx0 scy0 scx1 scy1)
  "1 when a sprite or a triangle whose FRAME and ZBUF share pages may be drawn page by page (GS-PAGED-SHADER):
   one base for both (FBP and ZBP are pages' first blocks), formats of one page size (32-bit, 24-bit and the
   PSMs the GS does not name, 64 x 32; 16-bit, 64 x 64), its pixels within the buffer's width and on fewer
   than 512 pages, so that each page's words are its pixels' alone, the colour's and the depth's (a Z
   format's blocks are another order of the same page's). 0 otherwise: a pixel's two words on two pages,
   each another pixel's, where only the reference's order over the whole primitive decides"
  (declare (type gfx g) (type gsvk v) (type u32 top fbp fbw zbp) (type u8 fpsm zpsm) (type s32 scx0 scy0 scx1 scy1))
  (let ((ph (gs-page-h fpsm)))
    (if (and (or (= top (gfx-code topology rectangle-list)) (= top (gfx-code topology triangle-list)))
             (= fbp zbp) (= ph (gs-page-h zpsm)) (/= fpsm #x13) (/= fpsm #x14) (> fbw 0)
             (= (gs-prim-box g (gv-box v) top scx0 scy0 scx1 scy1) 1)
             (<= (gv-bx1 v) (* 64 fbw))
             (< (- (+ (* (floor (- (gv-by1 v) 1) ph) fbw) (ash (- (gv-bx1 v) 1) -6))
                   (+ (* (floor (gv-by0 v) ph) fbw) (ash (gv-bx0 v) -6)))
                512))
        1 0)))

(defun paged-dispatch (v at kind)
  "the primitive drawn page by page over the box BX0 .. BY1 (PRIM-BOX's) -> 1"
  (declare (type gsvk v) (type u32 at kind))
  (let* ((ph (gs-page-h (gv-fpsm v))) (x0 (gv-bx0 v)) (y0 (gv-by0 v)) (x1 (gv-bx1 v)) (y1 (gv-by1 v)))
    (declare (type s32 x0 y0 x1 y1))
    (pv! at :gd-ox x0) (pv! at :gd-oy y0) (pv! at :ps-x1 x1) (pv! at :ps-y1 y1) (pv! at :ps-kind kind)
    (dispatch v (gv-paged v) at (+ 1 (- (ash (- x1 1) -6) (ash x0 -6))) (+ 1 (- (floor (- y1 1) ph) (floor y0 ph))))
    (setf (gv-npaged v) (+ (gv-npaged v) 1)))
  1)

(defun sprite-bands-safe-p (g v fbp fbw fpsm zbp zpsm zw tme tbp tbw tpsm th px0 py0 px1 py1)
  "1 when the sprite's FRAME, ZBUF and texel pages meet only between bands of FRAME's page rows (rows PY0..PY1,
   the texel rows each band samples from the sprite's V by its rows, as GS-SPRITE maps them, a texel wider), 0
   when they meet within a band, where the reference's order of pixels in a row would decide"
  (declare (type gfx g) (type gsvk v) (type u32 fbp fbw zbp zw tme tbp tbw th) (type u8 fpsm zpsm tpsm)
           (type s32 px0 py0 px1 py1))
  (let* ((fst (- 1 (gfx-ref g coordinates perspective)))
         (ya (gfx-ref g immediate 0 y)) (yb (gfx-ref g immediate 1 y)) (q1 (max 1.0e-30 (gfx-ref g immediate 1 q)))
         (va (if (= fst 1) (float (gfx-ref g immediate 0 v) 1.0) (/ (gfx-ref g immediate 0 tt) q1)))
         (vb (if (= fst 1) (float (gfx-ref g immediate 1 v) 1.0) (/ (gfx-ref g immediate 1 tt) q1)))
         (y0 (min ya yb)) (y1 (max ya yb)) (v0 (if (<= ya yb) va vb)) (v1 (if (<= ya yb) vb va))
         (dy (float (max 1 (- y1 y0)) 1.0)) (ph (gs-page-h fpsm)) (r py0) (ok 1))
    (declare (type s32 ya yb y0 y1 r) (type single-float va vb v0 v1 dy q1))
    (loop while (and (= ok 1) (<= r py1)) do
      (let* ((e (min py1 (- (* ph (+ 1 (floor r ph))) 1))))
        (when (= tme 1) (sprite-band-texel-rows g v v0 v1 y0 dy fst th r e))
        (when (= (gs-band-pages-meet-p (gv-bp v) (gv-bz v) (gv-bt v) fbp fbw fpsm zbp zpsm zw
                                        tme tbp tbw tpsm (gv-tu0 v) (gv-tv0 v) (gv-tu1 v) (gv-tv1 v) px0 r px1 e)
                 1)
          (setq ok 0))
        (setq r (+ e 1))))
    ok))

(defun triangle-point (g v fst a b y tw th)
  "the point of the triangle's edge from immediate vertex A to B at Y (12.4, strictly between their Ys) into
   the texel range: the coordinates are affine along the edge, a perspective one's S, T and Q each"
  (declare (type gfx g) (type gsvk v) (type u32 fst a b tw th) (type s32 y))
  (let* ((ya (gfx-ref g immediate a y)) (yb (gfx-ref g immediate b y))
         (k (/ (float (- y ya) 1.0) (float (- yb ya) 1.0))))
    (declare (type s32 ya yb) (type single-float k))
    (if (= fst 1)
        (let ((ua (float (gfx-ref g immediate a u) 1.0)) (va (float (gfx-ref g immediate a v) 1.0)))
          (texel-span-note v 1 (+ ua (* k (- (float (gfx-ref g immediate b u) 1.0) ua)))
                           (+ va (* k (- (float (gfx-ref g immediate b v) 1.0) va))) 1.0 tw th))
        (let ((sa (gfx-ref g immediate a s)) (ta (gfx-ref g immediate a tt)) (qa (gfx-ref g immediate a q)))
          (texel-span-note v 0 (+ sa (* k (- (gfx-ref g immediate b s) sa))) (+ ta (* k (- (gfx-ref g immediate b tt) ta)))
                           (+ qa (* k (- (gfx-ref g immediate b q) qa))) tw th))))
  nil)

(defun triangle-band-texels (g v r e tw th)
  "the texels pixel rows R..E of the triangle sample, into TU0..TV1: the coordinates' range over its part
   between rows R - 1 and E + 1 (its corners: the vertices within, the edges' crossings of the two rows; an
   affine coordinate's extremes, and a perspective one's where Q stays positive, are at the corners), a texel
   wider, kept by the wrap modes"
  (declare (type gfx g) (type gsvk v) (type s32 r e) (type u32 tw th))
  (let ((fst (- 1 (gfx-ref g coordinates perspective))) (lo (* 16 (- r 1))) (hi (* 16 (+ e 1))))
    (declare (type s32 lo hi))
    (texel-span-begin v)
    (dotimes (i 3)
      (let ((y (gfx-ref g immediate i y)))
        (when (and (>= y lo) (<= y hi)) (texel-note-vertex g v i fst tw th))))
    (dotimes (i 3)
      (let* ((a i) (b (if (= i 2) 0 (+ i 1))) (ya (gfx-ref g immediate a y)) (yb (gfx-ref g immediate b y)))
        (declare (type s32 ya yb))
        (when (or (and (< ya lo) (< lo yb)) (and (< yb lo) (< lo ya))) (triangle-point g v fst a b lo tw th))
        (when (or (and (< ya hi) (< hi yb)) (and (< yb hi) (< hi ya))) (triangle-point g v fst a b hi tw th))))
    (texel-span-end g v tw th))
  nil)

(defun triangle-bands-safe-p (g v fbp fbw fpsm zbp zpsm zw tme tbp tbw tpsm tw th px0 py0 px1 py1)
  "1 when the triangle's FRAME, ZBUF and texel pages meet only between bands of FRAME's page rows (rows
   PY0..PY1, each band's texels from TRIANGLE-BAND-TEXELS), 0 when they meet within a band"
  (declare (type gfx g) (type gsvk v) (type u32 fbp fbw zbp zw tme tbp tbw tw th) (type u8 fpsm zpsm tpsm)
           (type s32 px0 py0 px1 py1))
  (let ((ph (gs-page-h fpsm)) (r py0) (ok 1))
    (declare (type s32 r))
    (loop while (and (= ok 1) (<= r py1)) do
      (let ((e (min py1 (- (* ph (+ 1 (floor r ph))) 1))))
        (when (= tme 1) (triangle-band-texels g v r e tw th))
        (when (= (gs-band-pages-meet-p (gv-bp v) (gv-bz v) (gv-bt v) fbp fbw fpsm zbp zpsm zw
                                        tme tbp tbw tpsm (gv-tu0 v) (gv-tv0 v) (gv-tu1 v) (gv-tv1 v) px0 r px1 e)
                 1)
          (setq ok 0))
        (setq r (+ e 1))))
    ok))

(defun sprite-texel-row (pr v0 v1 y0 dy fst th)
  "the texel row GS-SPRITE samples at pixel row PR"
  (declare (type s32 pr y0) (type single-float v0 v1 dy) (type u32 fst th))
  (let ((tv (+ v0 (* (- v1 v0) (/ (float (- (* pr 16) y0) 1.0) dy)))))
    ;; past 2^30 sixteenths held there, unordered 0 (GS-TEXEL-FLOOR)
    (if (= fst 1)
        (ash (floor tv) -4)
        (let ((t16 (* tv (float (* 16 th) 1.0))))
          (cond ((< (abs t16) 1073741824.0) (floor (* tv (float th 1.0))))
                ((> t16 0.0) #x4000000)
                ((< t16 0.0) #x-4000000)
                (t 0))))))

(defun sprite-band-texel-rows (g v v0 v1 y0 dy fst th r e)
  "the texel rows pixel rows R..E of a sprite sample (V0 V1 its coordinates at rows Y0 and Y0 + DY, 12.4),
   a texel wider, kept by the wrap mode, into TV0 TV1 (all of the texture when a repeat may take it anywhere)"
  (declare (type gfx g) (type gsvk v) (type single-float v0 v1 dy) (type s32 y0 r e) (type u32 fst th))
  (progn
    (let* ((a (sprite-texel-row r v0 v1 y0 dy fst th)) (b (sprite-texel-row e v0 v1 y0 dy fst th))
           (mode (gs-wrap-code (gfx-ref g sampler 0 address-v)))
           (lo (gs-clamp-texel (- (min a b) 1) th mode (gfx-ref g sampler 0 region-v0) (gfx-ref g sampler 0 region-v1)))
           (hi (gs-clamp-texel (+ (max a b) 1) th mode (gfx-ref g sampler 0 region-v0) (gfx-ref g sampler 0 region-v1))))
      (if (or (< lo 0) (< hi 0) (= mode 3))
          (setf (gv-tv0 v) 0 (gv-tv1 v) (- th 1))
          (setf (gv-tv0 v) (min lo hi) (gv-tv1 v) (max lo hi)))))
  nil)

(defun top-left-p (ax ay bx by)
  "draw.lisp's GS-TOP-LEFT-P"
  (declare (type s32 ax ay bx by))
  (or (and (= ay by) (> bx ax)) (> ay by)))

(defun draw-primitive (v g at top n scx0 scy0 scx1 scy1)
  "the set-up of the reference's GS-SPRITE, GS-TRIANGLE, GS-LINE or the point, and the dispatch -> 1"
  (declare (type gsvk v) (type gfx g) (type u32 at top n) (type s32 scx0 scy0 scx1 scy1))
  (dotimes (i n) (put-vertex at g i i))
  (cond
    ((= top (gfx-code topology rectangle-list))
     (let* ((fst (- 1 (gfx-ref g coordinates perspective)))
            (x0 (gfx-ref g immediate 0 x)) (y0 (gfx-ref g immediate 0 y)) (x1 (gfx-ref g immediate 1 x))
            (y1 (gfx-ref g immediate 1 y)) (q1 (max 1.0e-30 (gfx-ref g immediate 1 q)))
            (u0 (if (= fst 1) (float (gfx-ref g immediate 0 u) 1.0) (/ (gfx-ref g immediate 0 s) q1)))
            (v0 (if (= fst 1) (float (gfx-ref g immediate 0 v) 1.0) (/ (gfx-ref g immediate 0 tt) q1)))
            (u1 (if (= fst 1) (float (gfx-ref g immediate 1 u) 1.0) (/ (gfx-ref g immediate 1 s) q1)))
            (v1 (if (= fst 1) (float (gfx-ref g immediate 1 v) 1.0) (/ (gfx-ref g immediate 1 tt) q1))))
       (declare (type s32 x0 y0 x1 y1) (type single-float q1 u0 v0 u1 v1))
       (when (> x0 x1) (let ((tx x0) (tu u0)) (setq x0 x1 x1 tx u0 u1 u1 tu)))
       (when (> y0 y1) (let ((ty y0) (tv v0)) (setq y0 y1 y1 ty v0 v1 v1 tv)))
       (let ((px0 (max scx0 (ash (+ x0 15) -4))) (px1 (min (+ 1 scx1) (ash (+ x1 15) -4)))
             (py0 (max scy0 (ash (+ y0 15) -4))) (py1 (min (+ 1 scy1) (ash (+ y1 15) -4))))
         (when (and (< px0 px1) (< py0 py1))
           (pv! at :pv-x0 x0) (pv! at :pv-y0 y0) (pv! at :pv-x1 x1) (pv! at :pv-y1 y1)
           (pv! at :pv-fu0 (f32-bits u0)) (pv! at :pv-fu1 (f32-bits u1)) (pv! at :pv-fv0 (f32-bits v0))
           (pv! at :pv-fv1 (f32-bits v1)) (pv! at :pv-fdx (f32-bits (float (max 1 (- x1 x0)) 1.0)))
           (pv! at :pv-fdy (f32-bits (float (max 1 (- y1 y0)) 1.0)))
           (pv! at :gd-ox px0)
           (cond
             ((= (gv-banded v) 0) (pv! at :gd-oy py0) (queue v +gb-sprite+ px0 py0 px1 py1))
             ((= (gv-banded v) 2) (paged-dispatch v at +gb-sprite+))
             (t
               ;; in the bands of FRAME's page rows, top first: the reference's row order between them
               (let ((ph (gs-page-h (gv-fpsm v))) (r py0))
                 (declare (type s32 r))
                 (loop while (< r py1) do
                   (let ((e (min py1 (* ph (+ 1 (floor r ph))))))
                     (pv! at :gd-oy r)
                     (dispatch v (gv-sprite v) at (- px1 px0) (- e r))
                     (setf (gv-bands v) (+ (gv-bands v) 1))
                     (setq r e))))))))))
    ((= top (gfx-code topology triangle-list))
     (let* ((ax (gfx-ref g immediate 0 x)) (ay (gfx-ref g immediate 0 y)) (i1 1) (i2 2)
            (area (- (* (- (gfx-ref g immediate 1 x) ax) (- (gfx-ref g immediate 2 y) ay))
                     (* (- (gfx-ref g immediate 1 y) ay) (- (gfx-ref g immediate 2 x) ax)))))
       (declare (type s64 area) (type u8 i1 i2))
       (unless (= area 0)
         (when (< area 0) (setq i1 2 i2 1 area (- area)))
         (put-vertex at g 1 i1) (put-vertex at g 2 i2)
         (let* ((x0 ax) (y0 ay) (x1 (gfx-ref g immediate i1 x)) (y1 (gfx-ref g immediate i1 y))
                (x2 (gfx-ref g immediate i2 x)) (y2 (gfx-ref g immediate i2 y))
                (bx0 (max scx0 (ash (+ (min x0 x1 x2) 15) -4))) (bx1 (min scx1 (ash (max x0 x1 x2) -4)))
                (by0 (max scy0 (ash (+ (min y0 y1 y2) 15) -4))) (by1 (min scy1 (ash (max y0 y1 y2) -4))))
           (declare (type s32 x0 y0 x1 y1 x2 y2))
           (when (and (<= bx0 bx1) (<= by0 by1))
             (pv! at :pv-tl0 (if (top-left-p x1 y1 x2 y2) 1 0)) (pv! at :pv-tl1 (if (top-left-p x2 y2 x0 y0) 1 0))
             (pv! at :pv-tl2 (if (top-left-p x0 y0 x1 y1) 1 0))
             (pv! at :pv-area-lo (ldb (byte 32 0) area)) (pv! at :pv-area-hi (ldb (byte 32 32) area))
             ;; flat: the kicking vertex's colour, the last queued, before the winding's swap (GS-TRIANGLE)
             (pv! at :pv-cf (gfx-ref g immediate 2 color))
             (pv! at :gd-ox bx0)
             (cond
               ((= (gv-banded v) 0) (pv! at :gd-oy by0) (queue v +gb-triangle+ bx0 by0 (+ bx1 1) (+ by1 1)))
               ((= (gv-banded v) 2) (paged-dispatch v at +gb-triangle+))
               (t
                 ;; in the bands of FRAME's page rows, top first, as the sprite's
                 (let ((ph (gs-page-h (gv-fpsm v))) (r by0))
                   (declare (type s32 r))
                   (loop while (<= r by1) do
                     (let ((e (min by1 (- (* ph (+ 1 (floor r ph))) 1))))
                       (pv! at :gd-oy r)
                       (dispatch v (gv-triangle v) at (+ 1 (- bx1 bx0)) (+ 1 (- e r)))
                       (setf (gv-bands v) (+ (gv-bands v) 1))
                       (setq r (+ e 1))))))))))))
    ((= top (gfx-code topology line-list))
     (let ((steps (max 1 (ash (max (abs (- (gfx-ref g immediate 1 x) (gfx-ref g immediate 0 x)))
                                   (abs (- (gfx-ref g immediate 1 y) (gfx-ref g immediate 0 y))))
                              -4))))
       (pv! at :pv-n steps)
       (dispatch v (gv-line v) at steps 1)))
    (t
     ;; a point: its pixel, when the scissor (within 0 to 2047) may take it
     (let ((x (ash (+ (gfx-ref g immediate 0 x) 8) -4)) (y (ash (+ (gfx-ref g immediate 0 y) 8) -4)))
       (declare (type s32 x y))
       (pv! at :pv-n 0)
       (when (and (>= x 0) (< x 2048) (>= y 0) (< y 2048))
         (queue v +gb-point+ x y (+ x 1) (+ y 1))))))
  (setf (gv-drawn v) (+ (gv-drawn v) 1))
  1)

(defun dispatch (v pipeline at w h)
  "PIPELINE over W x H invocations with a block of the primitive's parameters -> 1, or 0 when the upload
   space has no room (said by PRESENT-RASTER-BLOCK-DATA)"
  (declare (type gsvk v) (type u64 pipeline) (type u32 at w h) (ignorable at))
  (let ((sh (gv-sh v)) (b (present-raster-block-data 0)))
    (declare (type u32 b))
    (when (= b #xFFFFFFFF) (return-from dispatch 0))
    (present-raster-put-words (+ b 20) sh 5 (- (sx-param-index :pv-crow) 4))
    (present-raster-dispatch pipeline b w h)
    (setf (gv-dispatches v) (+ (gv-dispatches v) 1)))
  1)

;;; ---- the batch: queued primitives drawn in one dispatch ---------------------------------------------
;;; The order and when a batch is drawn: the header, "Order". BATCH-ADMIT keeps the batch's rules over its
;;; pages: OWNER (the buffer each page is reached through), WR and TEX (pages written and sampled), QLO and
;;; QHI (the span of the targets' pages); QUEUE writes the record; GSVK-FLUSH dispatches the batch.

(defun batch-key (bp bw psm)
  "the key of a buffer: base, width and format (a page reached through one key has its pixels' words)"
  (declare (type u32 bp bw) (type u8 psm))
  (+ 1 bp (ash bw 14) (ash psm 20)))

(defun buf-page (bw psm x y)
  "the page pixel (X, Y) of a buffer lies on, counted from the buffer's first"
  (declare (type u32 bw) (type u8 psm) (type s32 x y))
  (let* ((pw (if (or (= psm #x13) (= psm #x14)) 128 64)) (across (if (= pw 128) (ash bw -1) bw)))
    (+ (* (floor y (gs-page-h psm)) across) (floor x pw))))

(defun batch-reset (v)
  "the batch's marks cleared"
  (declare (type gsvk v))
  (when (= (gv-dirty v) 1)
    (let ((owner (gv-owner v)) (wr (gv-wr v)) (tex (gv-tex v)))
      (dotimes (p 512) (setf (aref owner p) 0 (aref wr p) 0 (aref tex p) 0)))
    (setf (gv-dirty v) 0))
  nil)

(defun batch-admit (v fbp fbw fpsm zbp zpsm zte zw tme px0 py0 px1 py1)
  "the primitive GSVK-DRAW looked at (its pages in PAGES, ZPAGES, TPAGES and their lists) into the batch: the
   batch is drawn first when it samples a page the batch writes, writes a page the batch samples, reaches a
   page the batch reaches through another buffer, takes the targets' pages to a span of 512 or more, or when
   the queue is full; then its pages are the batch's"
  (declare (type gsvk v) (type u32 fbp fbw zbp zte zw tme) (type u8 fpsm zpsm) (type s32 px0 py0 px1 py1))
  (let* ((fkey (batch-key fbp fbw fpsm)) (zkey (batch-key zbp fbw zpsm))
         (zread (if (and (= zte 1) (= zw 0)) 1 0))
         (zr (gv-zr v)) (fl (gv-fpl v)) (zl (gv-zpl v)) (tl (gv-tpl v)) (rl (gv-rpl v))
         (fn (gv-fpn v)) (zn (if (= zw 1) (gv-zpn v) 0)) (tn (if (= tme 1) (gv-tpn v) 0))
         (owner (gv-owner v)) (wr (gv-wr v)) (tex (gv-tex v))
         (lo (buf-page fbw fpsm px0 py0)) (hi (buf-page fbw fpsm px1 py1)) (clash 0))
    (declare (type u32 fkey zkey fn zn tn clash) (type s32 lo hi))
    (when (or (= zw 1) (= zread 1))
      (setq lo (min lo (buf-page fbw zpsm px0 py0)) hi (max hi (buf-page fbw zpsm px1 py1))))
    (gs-pages-clear zr rl (gv-rpn v))
    (setf (gv-rpn v) (if (= zread 1) (gs-page-mark zr rl 0 zbp fbw zpsm px0 py0 px1 py1) 0))
    (when (= (present-raster-recs-in-place-p) 1)
      (when (= (gv-qn v) 0)
        (present-raster-recs-begin))
      (when (= (present-raster-recs-room-p +gb-rec-words+ +gb-state-words+) 0)
        (when (> (gv-qn v) 0)
          (batch-flush v +why-full+))
        (present-raster-recs-flush)))
    (if (= (gv-qn v) 0)
        (progn (batch-reset v) (setf (gv-qlo v) lo (gv-qhi v) hi))
        (progn
          (cond ((or (> (+ (gv-qw v) +gb-rec-words+) +put-span-words+)
                     (> (+ (gv-qsw v) +gb-state-words+) +put-span-words+))
                 (setq clash +why-full+))
                ((>= (- (max hi (gv-qhi v)) (min lo (gv-qlo v))) 512)
                 (setq clash +why-span+)))
          ;; the reason a page of its lists gives, the lowest page's (a sweep of the pages in order finds it):
          ;; its number and its reason in one, the lowest of them kept
          (when (= clash 0)
            (let ((low (* 512 16)) (rn (gv-rpn v)))
              (declare (type u32 low rn))
              (dotimes (j fn) (setq low (page-cause-low v (aref fl j) fkey zkey zw tme low)))
              (dotimes (j zn) (setq low (page-cause-low v (aref zl j) fkey zkey zw tme low)))
              (dotimes (j rn) (setq low (page-cause-low v (aref rl j) fkey zkey zw tme low)))
              (dotimes (j tn) (setq low (page-cause-low v (aref tl j) fkey zkey zw tme low)))
              (setq clash (logand low 15))))
          (if (/= clash 0)
              (progn (batch-flush v clash) (setf (gv-qlo v) lo (gv-qhi v) hi))
              (setf (gv-qlo v) (min lo (gv-qlo v)) (gv-qhi v) (max hi (gv-qhi v))))))
    ;; then its pages are the batch's: a page ZBUF's (written or tested) owned by ZBUF's key over FRAME's
    (dotimes (j tn) (setf (aref tex (aref tl j)) 1))
    (dotimes (j fn) (let ((p (aref fl j))) (setf (aref owner p) fkey (aref wr p) 1)))
    (dotimes (j zn) (let ((p (aref zl j))) (setf (aref owner p) zkey (aref wr p) 1)))
    (dotimes (j (gv-rpn v)) (setf (aref owner (aref rl j)) zkey))
    (setf (gv-dirty v) 1))
  nil)

(defun page-cause-low (v p fkey zkey zw tme low)
  "LOW, or page P's number and reason (P * 16 + +WHY-SAMPLE+ or +WHY-KEY+) when it has one and is lower: the
   primitive BATCH-ADMIT looks at samples a page the batch writes or writes one it samples (sample, before
   key), or reaches a page the batch reaches through another buffer"
  (declare (type gsvk v) (type u32 p fkey zkey zw tme low))
  (let ((f (aref (gv-pages v) p)) (z (if (= zw 1) (aref (gv-zpages v) p) 0)) (r (aref (gv-zr v) p))
        (tt (if (= tme 1) (aref (gv-tpages v) p) 0)) (o (aref (gv-owner v) p)) (why 0))
    (declare (type u32 why))
    (cond ((or (and (= tt 1) (= (aref (gv-wr v) p) 1))
               (and (or (= f 1) (= z 1)) (= (aref (gv-tex v) p) 1)))
           (setq why +why-sample+))
          ((or (and (= f 1) (/= o 0) (/= o fkey))
               (and (or (= z 1) (= r 1)) (/= o 0) (/= o zkey)))
           (setq why +why-key+)))
    (if (and (/= why 0) (< (+ (* p 16) why) low)) (+ (* p 16) why) low)))

(defun queue (v kind x0 y0 x1 y1)
  "the primitive whose words GV-SH holds as the batch's next record: KIND (+GB-SPRITE+ ...), its pixels X0 to
   X1 - 1 and Y0 to Y1 - 1; its context's words a new state block when they are not the last one's"
  (declare (type gsvk v) (type u32 kind) (type s32 x0 y0 x1 y1))
  (let* ((sh (gv-sh v)) (s0 (sx-param-index :gd-fbp)) (k (gv-qs v)) (same (if (= k 0) 0 1)) (i 0))
    (declare (type u32 same i))
    (if (= (present-raster-recs-in-place-p) 1)
        (let ((ls (gv-last-state v)) (p0 (sx-param-index :pv-x0)))
          (loop while (and (= same 1) (< i +gb-state-words+)) do
            (unless (= (aref ls i) (aref sh (+ s0 i))) (setq same 0))
            (setq i (+ i 1)))
          (when (= same 0)
            (let ((sat (present-raster-recs-alloc-state +gb-state-words+)))
              (declare (type u32 sat))
              (unless (= sat #xFFFFFFFF)
                (when (= k 0) (setf (gv-s-base v) sat))
                (dotimes (j +gb-state-words+)
                  (let ((val (aref sh (+ s0 j))))
                    (declare (type u32 val))
                    (setf (aref ls j) val)
                    (present-raster-recs-put32 (+ sat (* 4 j)) val)))
                (setf (gv-qs v) (+ k 1) (gv-qsw v) (+ (gv-qsw v) +gb-state-words+)))))
          (let ((rat (present-raster-recs-alloc +gb-rec-words+)))
            (declare (type u32 rat))
            (unless (= rat #xFFFFFFFF)
              (when (= (gv-qn v) 0) (setf (gv-r-base v) rat))
              (present-raster-recs-put32 (+ rat 0)  kind)
              (present-raster-recs-put32 (+ rat 4)  (wrap 32 x0))
              (present-raster-recs-put32 (+ rat 8)  (wrap 32 y0))
              (present-raster-recs-put32 (+ rat 12) (wrap 32 x1))
              (present-raster-recs-put32 (+ rat 16) (wrap 32 y1))
              (present-raster-recs-put32 (+ rat 20) (- (gv-qs v) 1))
              (dotimes (j (- +gb-rec-words+ +gb-head+))
                (present-raster-recs-put32 (+ rat (* 4 (+ +gb-head+ j))) (aref sh (+ p0 j))))
              (setf (gv-qw v) (+ (gv-qw v) +gb-rec-words+)))))
        (let ((st (gv-states v)) (rc (gv-recs v)) (b (if (= k 0) 0 (* (- k 1) +gb-state-words+))))
          (loop while (and (= same 1) (< i +gb-state-words+)) do
            (unless (= (aref st (+ b i)) (aref sh (+ s0 i))) (setq same 0))
            (setq i (+ i 1)))
          (when (= same 0)
            (let ((w (gv-qsw v)))
              (dotimes (j +gb-state-words+) (setf (aref st (+ w j)) (aref sh (+ s0 j))))
              (setf (gv-qs v) (+ k 1) (gv-qsw v) (+ w +gb-state-words+))))
          (let ((w (gv-qw v)) (p0 (sx-param-index :pv-x0)))
            (setf (aref rc w) kind (aref rc (+ w 1)) (wrap 32 x0) (aref rc (+ w 2)) (wrap 32 y0)
                  (aref rc (+ w 3)) (wrap 32 x1) (aref rc (+ w 4)) (wrap 32 y1) (aref rc (+ w 5)) (- (gv-qs v) 1))
            (dotimes (j (- +gb-rec-words+ +gb-head+))
              (setf (aref rc (+ w +gb-head+ j)) (aref sh (+ p0 j))))
            (setf (gv-qw v) (+ w +gb-rec-words+)))))
    (if (= (gv-qn v) 0)
        (setf (gv-qx0 v) x0 (gv-qy0 v) y0 (gv-qx1 v) x1 (gv-qy1 v) y1)
        (setf (gv-qx0 v) (min x0 (gv-qx0 v)) (gv-qy0 v) (min y0 (gv-qy0 v))
              (gv-qx1 v) (max x1 (gv-qx1 v)) (gv-qy1 v) (max y1 (gv-qy1 v))))
    (setf (aref (gv-rowref v) (- (gv-crow v) +clut-row+)) (gv-qser v)
          (gv-qn v) (+ (gv-qn v) 1) (gv-batched v) (+ (gv-batched v) 1)))
  1)

(defun gsvk-flush ()
  "the queued primitives drawn before a command from outside (the picture, a frame's end)"
  (batch-flush *gv* +why-end+))

(defun batch-flush (v why)
  "the queued transfers dispatched (XQ-DISPATCH), then the queued primitives drawn: one dispatch over their
   boxes' union (GSVK-BATCH-SHADER), its records and state blocks as its bulk data; nothing when none is
   queued. WHY (+WHY-...+): the reason, counted"
  (declare (type gsvk v) (type u32 why))
  (progn
    (xq-dispatch v +xwhy-batch+)
    (when (> (gv-qn v) 0)
      (setf (aref (gv-why v) why) (+ (aref (gv-why v) why) 1) (gv-qser v) (+ (gv-qser v) 1))
      (if (and (= (present-raster-recs-in-place-p) 1) (/= (gv-r-base v) #xFFFFFFFF) (/= (gv-s-base v) #xFFFFFFFF))
          (let ((at (present-raster-block-data 0)))
            (declare (type u32 at))
            (unless (= at #xFFFFFFFF)
              (bp! at :gb-n (gv-qn v))
              (bp! at :gb-base (present-raster-recs-word (gv-r-base v)))
              (bp! at :gb-sbase (present-raster-recs-word (gv-s-base v)))
              (bp! at :gb-ox (gv-qx0 v)) (bp! at :gb-oy (gv-qy0 v))
              (present-raster-dispatch-recs (gv-batch v) at (- (gv-qx1 v) (gv-qx0 v)) (- (gv-qy1 v) (gv-qy0 v)))
              (setf (gv-dispatches v) (+ (gv-dispatches v) 1) (gv-batches v) (+ (gv-batches v) 1))))
          (let* ((rw (gv-qw v)) (sw (gv-qsw v)) (at (present-raster-block-data (* 4 (+ rw sw)))))
            (declare (type u32 rw sw at))
            (unless (= at #xFFFFFFFF)
              (present-raster-put-span (+ at 1024) (gv-recs v) 0 rw)
              (present-raster-put-span (+ at 1024 (* 4 rw)) (gv-states v) 0 sw)
              (let ((base (present-raster-data-word at)))
                (bp! at :gb-n (gv-qn v)) (bp! at :gb-base base) (bp! at :gb-sbase (+ base rw))
                (bp! at :gb-ox (gv-qx0 v)) (bp! at :gb-oy (gv-qy0 v))
                (present-raster-dispatch (gv-batch v) at (- (gv-qx1 v) (gv-qx0 v)) (- (gv-qy1 v) (gv-qy0 v)))
                (setf (gv-dispatches v) (+ (gv-dispatches v) 1) (gv-batches v) (+ (gv-batches v) 1))))))
      (setf (gv-qn v) 0 (gv-qw v) 0 (gv-qs v) 0 (gv-qsw v) 0 (gv-r-base v) #xFFFFFFFF (gv-s-base v) #xFFFFFFFF))
    (batch-reset v))
  nil)

;;; ---- the CLUT buffer: loaded there, read back or put there when the reference has it ----------------------

(defun gsvk-clut-load (csm bp bw psm x y four base)
  "a CLUT load (GS-CLUT-LOADED-ELSEWHERE's arguments: PSM is the entries' format, PSMCT32, PSMCT16 or
   PSMCT16S) from the device's memory into the next CLUT row of the ring, after what was sent before it -> 1,
   or 0 when the upload space has no room for its block (said by PRESENT-RASTER-BLOCK-DATA). The queued
   primitives read the rows before it, so the batch stays queued, but is drawn first when it writes a page
   the load reads, or reads the row the ring comes back to"
  (declare (type u32 csm bp bw x y four base) (type u8 psm))
  (let ((v *gv*))
    (if (= (gv-open v) 0)
        0
        (let* ((n (if (= four 1) 16 256)) (next (logand (+ (- (gv-crow v) +clut-row+) 1) (- +clut-rows+ 1)))
               (pl (gv-cpl v)) (wr (gv-wr v)) (own (gv-xown v))
               ;; the pages it reads, as the reference's GS-READING names them
               (np (if (= csm 0)
                       (page-list pl bp bw psm 0 0 (if (= four 1) 7 15) (if (= four 1) 1 15))
                       (page-list pl bp bw psm x y (+ x n -1) y))))
          (declare (type u32 np))
          (gsvk-xfer-flush)
          ;; the queued transfers first when it reads one of their pages
          (when (> (gv-xnr v) 0)
            (let ((meet 0))
              (dotimes (j np) (when (>= (aref own (aref pl j)) (gv-xs0 v)) (setq meet 1)))
              (when (= meet 1) (xq-dispatch v +xwhy-clut+))))
          (when (> (gv-qn v) 0)
            (let ((clash 0))
              (dotimes (j np)
                (when (= (aref wr (aref pl j)) 1) (setq clash 1)))
              (cond ((= clash 1) (batch-flush v +why-clut+))
                    ((= (aref (gv-rowref v) next) (gv-qser v)) (batch-flush v +why-ring+)))))
          (let ((at (present-raster-block-data 0)))
            (if (= at #xFFFFFFFF)
                0
                (progn
                  (bp! at :gc-csm csm) (bp! at :gc-kind (gs-psm-kind psm)) (bp! at :gc-s (gs-psm-s psm))
                  (bp! at :gc-mask (gs-psm-mask psm)) (bp! at :gc-bp bp) (bp! at :gc-bw bw) (bp! at :gc-x x)
                  (bp! at :gc-y y) (bp! at :gc-four four) (bp! at :gc-base base)
                  (bp! at :gc-prev (gv-crow v)) (bp! at :gc-row (+ +clut-row+ next))
                  (present-raster-dispatch (gv-clut v) at 256 1)
                  (setf (gv-crow v) (+ +clut-row+ next)
                        (gv-dispatches v) (+ (gv-dispatches v) 1) (gv-clut-loads v) (+ (gv-clut-loads v) 1))
                  1)))))))

(defun gsvk-clut-read (g)
  "the device's CLUT row now into G's CLUT, read back (a wait) -> 0, or -1"
  (declare (type gsm g))
  (if (or (= (gv-open *gv*) 0) (/= (present-raster-read 0 (gv-crow *gv*) 256 1) 0))
      -1
      (let ((c (gsm-clut g)))
        (dotimes (i 256) (setf (aref c i) (present-raster-get (* 4 i) 4)))
        0)))

(defun gsvk-clut-put (g)
  "G's CLUT onto the device's CLUT row now (the machine's memory became the truth: a state loaded), after the
   queued primitives, which may read that row"
  (declare (type gsm g))
  (when (= (gv-open *gv*) 1)
    (gsvk-xfer-flush)
    (batch-flush *gv* +why-put+)
    (let ((at (present-raster-upload-begin 256 1)) (c (gsm-clut g)))
      (present-raster-put-words at c 0 256)
      (present-raster-upload 0 (gv-crow *gv*) 256 1 at)))
  nil)
