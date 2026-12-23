;;;; a8hosts.lisp - the platform's screen on an Adreno through KGSL (XSPE_GPU=adreno): a picture in GPU memory, copied by the 2D engine into the window's own scanout buffers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; vdhosts.lisp's interface (host-scr-*), with no CPU buffer of the window's and no Vulkan: the picture is written
;;;; into a KGSL buffer the CPU maps (bo 1, linear XB24, rows 64-byte aligned: an a6xx's source pitch counts 64
;;;; bytes), and each show copies it with the 2D engine (src/isa/adreno/present.lisp) into the next of the window's
;;;; three scanout buffers (android_sc's AHardwareBuffers, UBWC where the model bakes it, imported into KGSL). The
;;;; copy waits on the GPU for the display's release fence of that buffer and its sync file is the show's acquire
;;;; fence: the path of tests/isa/adreno/presentwin.lisp, which ran on the F8 and the M3. The buffers are the
;;;; picture's size; the window's composer scales them into it in their aspect (android_sc's geometry). The CPU waits
;;;; for the copy before it writes the next picture into the one source buffer.
;;;;
;;;; The buffers are taken at the first show (the activity's window may come after the presenter opens): a show
;;;; before there is a window shows nothing, said once. A window's surface can go (the activity behind another: an
;;;; overlay, the launcher) and its buffers with it: the show says so (-2) and the next one takes them again, the
;;;; old imports given back first. A step that fails turns the screen off for the run, said
;;;; with the step and its value; the run goes on without pictures. The device has 8 buffers: the commands, the
;;;; picture and 3 scanout buffers, given back and taken again at each change of the picture's size or the window.

(in-package :present)

(defconstant +a8-src-pitch-max+ 7680 "1920 pixels of 4 bytes")
(defconstant +a8-h-max+ 1080)
(defconstant +a8-xb24+ #x34324258 "DRM_FORMAT_XBGR8888: R in the low byte, as host-scr-put's pixels")

(declaim (type u8 *a8-open* *a8-on* *a8-said-wait* *a8-guest-ok*)
         (type u32 *a8-w* *a8-h* *a8-pitch* *a8-bw* *a8-bh* *a8-next* *a8-shown* *a8-nwin* *a8-shown-direct*))
(defparameter *a8-open* 0)
(defparameter *a8-on* 0 "1 while the screen takes pictures")
(defparameter *a8-said-wait* 0)
(defparameter *a8-guest-ok* 1 "1 while guest memory windows may be imported directly for 2D scanout")
(defparameter *a8-w* 0 "the picture being written")
(defparameter *a8-h* 0)
(defparameter *a8-pitch* 0 "its rows' bytes in bo 1")
(defparameter *a8-bw* 0 "the scanout buffers' size: 0 none taken yet")
(defparameter *a8-bh* 0)
(defparameter *a8-next* 0 "the scanout buffer the next show writes")
(defparameter *a8-shown* 0)
(defparameter *a8-shown-direct* 0 "pictures blitted directly from guest memory into scanout buffers")
(defparameter *a8-nwin* 0 "guest memory windows mapped on *a8-k* (BO 5 .. 12)")
(defvar *a8-win-ea* (make-array 8 :element-type 'u32 :initial-element 0))
(defvar *a8-win-size* (make-array 8 :element-type 'u32 :initial-element 0))
(declaim (type (simple-array u32 (8)) *a8-win-ea* *a8-win-size*))

(defvar *a8-k* (isa.adreno::make-kmd))
(declaim (type isa.adreno::kmd *a8-k*))
(declaim (type u32 *a8-losses*))
(defparameter *a8-losses* 0 "the times the window's buffers went with its surface")
;; each scanout buffer's bo, layout and pitch, and the release fence the display gave back for it (-1 none)
(declaim (type (simple-array u8 (3)) *a8-bo*) (type (simple-array u32 (3)) *a8-layout* *a8-bpitch*)
         (type (simple-array s32 (3)) *a8-release*))
(defvar *a8-bo* (make-array 3 :element-type 'u8 :initial-element 0))
(defvar *a8-layout* (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *a8-bpitch* (make-array 3 :element-type 'u32 :initial-element 0))
(defvar *a8-release* (make-array 3 :element-type 's32 :initial-element -1))

(defun a8-off (what value)
  "the screen off for the run: WHAT failed, VALUE its value"
  (declare (type string what) (type u64 value))
  (host-write-string "present: the Adreno screen: ") (host-write-string what) (host-write-string " (")
  (host-write-udec value) (host-write-string "): no more pictures this run") (host-newline)
  (setq *a8-on* 0)
  0)

(defun host-scr-open (width height mode)
  "the window (android_sc's scanout surface) and KGSL: the device, a context, the commands' and the picture's
   buffers -> 0, or -2 (said why). MODE 2 (offscreen) has no screen here"
  (declare (type u32 width height mode) (ignore width height))
  (when (= mode 2)
    (host-write-string "present: the Adreno screen has no offscreen mode (mode 2, --headless or a shot): no pictures")
    (host-newline)
    (return-from host-scr-open -2))
  (let ((k *a8-k*))
    (unless (= (lib:host-win-open 0 0 0 lib:win-open-scanout) 0)
      (host-write-string "present: the Adreno screen: the window did not open") (host-newline)
      (return-from host-scr-open -2))
    (unless (and (= (isa.adreno::kmd-open-kgsl k) 1) (= (isa.adreno::kmd-check-chip k) 1)
                 (= (isa.adreno::kmd-context k) 1) (= (isa.adreno::kmd-alloc k 16384) 0)
                 (= (isa.adreno::kmd-alloc k (* +a8-src-pitch-max+ +a8-h-max+)) 1))
      (host-write-string "present: the Adreno screen: no KGSL device, context or buffer (the kmd said which)")
      (host-newline)
      (lib:host-win-close 0)
      (return-from host-scr-open -2))
    (host-write-string "present: the Adreno screen: KGSL, the picture copied by the 2D engine into the window's ")
    (host-write-string (if (= isa.adreno::+apr-scanout-ubwc+ 1) "UBWC" "linear"))
    (host-write-string " scanout buffers") (host-newline)
    (setq *a8-open* 1 *a8-on* 1 *a8-guest-ok* 1 *a8-bw* 0 *a8-bh* 0 *a8-next* 0 *a8-shown* 0 *a8-shown-direct* 0
          *a8-nwin* 0 *a8-said-wait* 0)
    (dotimes (i 3) (setf (aref *a8-release* i) -1))
    0))

(defun host-scr-begin (width height)
  "the next picture is WIDTH x HEIGHT, written into bo 1 from here"
  (declare (type u32 width height))
  (setq *a8-w* (min width 1920) *a8-h* (min height +a8-h-max+)
        *a8-pitch* (logand (+ (* *a8-w* 4) 63) (lognot 63)))
  nil)

(defun host-scr-put (i rgba)
  "pixel I of the picture (rows packed): R in the low byte"
  (declare (type u32 i rgba))
  (when (and (= *a8-on* 1) (/= *a8-w* 0))
    (let* ((y (floor i *a8-w*)) (x (- i (* y *a8-w*))))
      (declare (type u32 y x))
      (when (< y *a8-h*)
        (isa.adreno::host-adreno-map-write32 (aref (isa.adreno::kmd-map *a8-k*) 1)
                                             (+ (* y *a8-pitch*) (* x 4)) rgba))))
  nil)

(defun host-scr-put-guest (i ea n)
  "N pixels of the picture from pixel I on, out of guest memory at EA (vdhosts.lisp's)"
  (declare (type u32 i ea n))
  (dotimes (k n) (host-scr-put (wrap 32 (+ i k)) (mem-read 32 (wrap 32 (+ ea (* 4 k))) :le)))
  nil)

(defun a8-buffers (w h)
  "the window's three scanout buffers of W x H XB24, in the model's layout, imported -> 1; 0 with no window yet;
   the screen off (said) when a step fails"
  (declare (type u32 w h))
  (let ((asked (if (= isa.adreno::+apr-scanout-ubwc+ 1) lib:win-mod-qcom-compressed lib:win-mod-linear)))
    ;; the imports of buffers taken before (another size, or a surface gone) given back: scanout 2..4 and any guest windows 5..12
    (when (= (isa.adreno::kmd-free-from *a8-k* 2) 0)
      (return-from a8-buffers (a8-off "the old scanout buffers were not given back, imports" 3)))
    (setq *a8-nwin* 0)
    (dotimes (i 3)
      (let ((fd (lib:host-win-scanout-get 0 i w h +a8-xb24+ asked)))
        (declare (type s32 fd))
        (when (< fd 0)
          (when (and (= i 0) (= *a8-bw* 0))
            ;; no surface yet: the activity's window comes after the presenter opens
            (when (= *a8-said-wait* 0)
              (setq *a8-said-wait* 1)
              (host-write-string "present: the Adreno screen: no window yet, pictures wait for it") (host-newline))
            (return-from a8-buffers 0))
          (return-from a8-buffers (a8-off "the window gave no scanout buffer, buffer" i)))
        (let* ((mod (lib:host-win-scanout-info 0 i lib:win-scanout-modifier))
               (size (lib:host-win-scanout-info 0 i lib:win-scanout-size))
               (ubwc (= mod lib:win-mod-qcom-compressed))
               (stride (lib:host-win-scanout-info 0 i lib:win-scanout-stride))
               (need (if ubwc (isa.adreno::ubwc-size w h 4) (* stride h))))
          (declare (type u64 mod size stride need))
          (when (< size need)
            (return-from a8-buffers (a8-off "a scanout buffer is smaller than its layout needs, bytes" size)))
          (let ((bo (isa.adreno::kmd-import-dmabuf *a8-k* fd)))
            (declare (type s32 bo))
            (when (< bo 0)
              (return-from a8-buffers (a8-off "a scanout buffer's import failed (8 buffers at most), buffer" i)))
            (setf (aref *a8-bo* i) bo
                  (aref *a8-layout* i) (if ubwc isa.adreno::+apr-ubwc+ isa.adreno::+apr-linear+)
                  (aref *a8-bpitch* i) (if ubwc (isa.adreno::ubwc-pitch w 4) stride))))))
    (setq *a8-bw* w *a8-bh* h)
    1))

(defun a8-guest-window (ea pitch h)
  "guest memory window (BO 5..12) on *a8-k* covering [EA, EA + PITCH*H) -> index 0..7, or 8 on failure"
  (declare (type u32 ea pitch h))
  (let* ((start (logand ea #xFFFFF000))
         (end (logand (+ ea (* pitch h) 4095) #x1FFFFF000)))
    (declare (type u32 start) (type (unsigned-byte 33) end))
    (dotimes (i *a8-nwin*)
      (when (and (<= (aref *a8-win-ea* i) start) (<= end (+ (aref *a8-win-ea* i) (aref *a8-win-size* i))))
        (return-from a8-guest-window i)))
    (when (= *a8-nwin* 8)
      (when (= (isa.adreno::kmd-free-from *a8-k* 5) 0)
        (setq *a8-guest-ok* 0)
        (return-from a8-guest-window 8))
      (setq *a8-nwin* 0))
    (let ((b (isa.adreno::kmd-import-useraddr *a8-k* (isa.adreno::host-adreno-guest-addr start) (- end start))))
      (declare (type (signed-byte 32) b))
      (when (< b 0)
        (setq *a8-guest-ok* 0)
        (return-from a8-guest-window 8))
      (setf (aref *a8-win-ea* *a8-nwin*) start (aref *a8-win-size* *a8-nwin*) (- end start))
      (setq *a8-nwin* (+ *a8-nwin* 1))
      (- *a8-nwin* 1))))

(defun a8-present-src (src-iova src-pitch w h argb)
  "2D-blit W x H from SRC-IOVA (SRC-PITCH bytes/row; ARGB 0 RGBA/WZYX, 1 guest A8R8G8B8/ZYXW) into the next scanout
   buffer and show -> 0, -2 (surface lost), or -1 (failed)"
  (declare (type u64 src-iova) (type u32 src-pitch w h argb))
  (let* ((k *a8-k*) (i *a8-next*) (bo (aref *a8-bo* i)) (scratch (+ (aref (isa.adreno::kmd-iova k) 0) 16380))
         (n (isa.adreno::adreno-present-init k scratch))
         (end (if (= n 0) 0
                  (if (= argb 1)
                      (isa.adreno::adreno-present-copy-argb k n scratch src-iova src-pitch w h
                                                            (aref (isa.adreno::kmd-iova k) bo) (aref *a8-bpitch* i)
                                                            (aref *a8-layout* i) (isa.adreno::ubwc-flag-pitch w 4)
                                                            (isa.adreno::ubwc-flag-size w h 4))
                      (isa.adreno::adreno-present-copy k n scratch src-iova src-pitch w h
                                                       (aref (isa.adreno::kmd-iova k) bo) (aref *a8-bpitch* i)
                                                       (aref *a8-layout* i) (isa.adreno::ubwc-flag-pitch w 4)
                                                       (isa.adreno::ubwc-flag-size w h 4))))))
    (declare (type u32 i bo n end) (type u64 scratch))
    (when (= end 0)
      (return-from a8-present-src (progn (a8-off "the 2D engine's copy was not written, width" w) -1)))
    (let ((drel (lib:host-win-scanout-release 0 i)))
      (declare (type s32 drel))
      (when (>= drel 0)
        (when (>= (aref *a8-release* i) 0) (isa.adreno::host-adreno-close (aref *a8-release* i)))
        (setf (aref *a8-release* i) drel)))
    (when (= (isa.adreno::kmd-submit-after k 0 end (aref *a8-release* i)) 0)
      (return-from a8-present-src (progn (a8-off "the copy's submission failed, buffer" i) -1)))
    (when (>= (aref *a8-release* i) 0)
      (isa.adreno::host-adreno-close (aref *a8-release* i))
      (setf (aref *a8-release* i) -1))
    ;; the display takes the copy's sync file; what it gives back frees the buffer shown before this one
    (let* ((fence (isa.adreno::kmd-fence-fd k)) (rel (lib:host-win-scanout-show 0 i fence))
           (before (mod (+ i 2) 3)))
      (declare (type s32 fence rel) (type u32 before))
      (when (= rel -2)
        ;; the window's surface went with the buffers: the next show takes them again
        (setq *a8-losses* (+ *a8-losses* 1) *a8-bw* 0 *a8-bh* 0 *a8-next* 0)
        (dotimes (j 3)
          (when (>= (aref *a8-release* j) 0)
            (isa.adreno::host-adreno-close (aref *a8-release* j))
            (setf (aref *a8-release* j) -1)))
        (host-write-string "present: the Adreno screen: the window's buffers went with its surface (loss ")
        (host-write-udec *a8-losses*) (host-write-string ", ") (host-write-udec *a8-shown*)
        (host-write-string " pictures shown): taken again at the next picture") (host-newline)
        (isa.adreno::kmd-wait k 2000)
        (return-from a8-present-src -2))
      (when (>= rel 0)
        (when (>= (aref *a8-release* before) 0) (isa.adreno::host-adreno-close (aref *a8-release* before)))
        (setf (aref *a8-release* before) rel)))
    ;; wait for the copy to retire before the source buffer is overwritten
    (when (= (isa.adreno::kmd-wait k 2000) 0)
      (return-from a8-present-src (progn (a8-off "the copy did not retire in 2 s, buffer" i) -1)))
    (setq *a8-next* (mod (+ i 1) 3) *a8-shown* (+ *a8-shown* 1))
    (when (= argb 1) (setq *a8-shown-direct* (+ *a8-shown-direct* 1)))
    0))

(defun host-scr-show (width height)
  "the picture copied into the next scanout buffer and shown -> 0, or -1 (nothing shown)"
  (declare (type u32 width height))
  (when (or (= *a8-on* 0) (= width 0) (= height 0))
    (return-from host-scr-show -1))
  (let ((w (min width *a8-w*)) (h (min height *a8-h*)))
    (declare (type u32 w h))
    (when (or (/= w *a8-bw*) (/= h *a8-bh*))
      (when (= (a8-buffers w h) 0)
        (return-from host-scr-show -1)))
    (if (= (a8-present-src (aref (isa.adreno::kmd-iova *a8-k*) 1) *a8-pitch* w h 0) 0) 0 -1)))

(defun host-scr-show-guest (ea pitch w h cpu)
  "show W x H guest A8R8G8B8 surface at EA (PITCH bytes/row) directly via 2D blit into the scanout buffer; CPU 1:
   the CPU wrote it, so its caches are cleaned for the GPU first ->
   0 shown, -2 no window/surface lost (skip CPU fallback), -1 unsupported (caller falls back)"
  (declare (type u32 ea pitch w h cpu))
  (when (or (= *a8-on* 0) (= *a8-guest-ok* 0) (= w 0) (= h 0) (> w 1920) (> h +a8-h-max+)
            (/= (logand pitch 63) 0) (/= (logand ea 63) 0))
    (return-from host-scr-show-guest -1))
  (when (or (/= w *a8-bw*) (/= h *a8-bh*))
    (when (= (a8-buffers w h) 0)
      (return-from host-scr-show-guest -2)))
  (let ((win (a8-guest-window ea pitch h)))
    (declare (type u32 win))
    (when (or (= win 8)
              (and (= cpu 1) (= (isa.adreno::kmd-sync-cache *a8-k* (+ 5 win) (- ea (aref *a8-win-ea* win))
                                                            (* pitch h) 1)
                                0)))
      (return-from host-scr-show-guest -1))
    (let ((src-iova (+ (aref (isa.adreno::kmd-iova *a8-k*) (+ 5 win)) (- ea (aref *a8-win-ea* win)))))
      (declare (type u64 src-iova))
      (a8-present-src src-iova pitch w h 1))))

(defun host-scr-poll ()
  "1 once the window was asked to close"
  (lib:host-win-pump)
  (if (/= (logand (lib:host-win-get 0 lib:win-flags) lib:win-close) 0) 1 0))

(defun host-scr-dump (path)
  "a shot: none on the Adreno screen yet (the picture is in GPU memory only): said, -1"
  (declare (type string path))
  (host-write-string "present: the Adreno screen takes no shots yet: ") (host-write-string path)
  (host-write-string " was not written") (host-newline)
  -1)

(defun host-scr-close ()
  "the fences given back, the window closed, the pictures shown said"
  (when (= *a8-open* 1)
    (dotimes (i 3)
      (when (>= (aref *a8-release* i) 0)
        (isa.adreno::host-adreno-close (aref *a8-release* i))
        (setf (aref *a8-release* i) -1)))
    (host-write-string "present: the Adreno screen showed ") (host-write-udec *a8-shown*)
    (host-write-string " pictures (") (host-write-udec *a8-shown-direct*) (host-write-string " direct)") (host-newline)
    (lib:host-win-close 0)
    (setq *a8-open* 0 *a8-on* 0))
  nil)

;; the window's title: an app's window has the APK's label, none of the run's
(defun host-scr-title (c) (declare (type u32 c) (ignore c)) nil)

;; the same as the run layer names it (src/run/machine.lisp, as on Vulkan)
(defun host-vkp-title (c) (declare (type u32 c)) (host-scr-title c))
(defun host-vkp-title-fact (which) (declare (type u32 which) (ignore which)) nil)

;; what the run layer reads of the presenter for the title: open, and the frames shown
(defstruct (present (:conc-name pr-))
  (open 0 :type u1)
  (frames 0 :type u64))
(declaim (type present *present*))
(defvar *present* (make-present))
