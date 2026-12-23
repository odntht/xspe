;;;; show.lisp - the PS2's picture through the presenter, and the GS's local memory on the GPU (--gs).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded by the binary only (XSPE_MACHINE_MAIN), after the presenter and
;;;; the host-neutral GS compute-raster queue (src/sys/ps2/gsqueue.lisp).
;;;;
;;;; --gs cpu: the picture present.lisp made in staging memory, R G B A
;;;; bytes, becomes a picture of its size (src/present/picture.lisp), blitted
;;;; to the window or, offscreen, to the image the device layer reads back
;;;; and, with --dump-frames, writes as a PPM.
;;;;
;;;; --gs gpu: the GS's local memory is kept on the device, the truth for
;;;; what it draws. The primitives are drawn there (GSVK-DRAW, with this
;;;; build's float semantics: HLE, docs/gfx.md), and their pages marked newer
;;;; there (*GS-OLDER*: the machine's copy is behind); a primitive the device
;;;; declines (it samples a texel it wrote, or writes FRAME and ZBUF on a
;;;; shared page) is drawn by the reference after those pages come back. A
;;;; host to local transfer the device takes goes there alone: the pages
;;;; newer here go up first (or each side would hold half of a page), its
;;;; words go to the device as they come, the reference stores none of its
;;;; pixels (XFER-THERE) and its pages are marked newer on the device, as a
;;;; primitive's are (so a game that reads back what it just sent pays a
;;;; read back: the summary counts those). One the device declines (its
;;;; pixels may share bits) is stored by the reference alone, after the
;;;; device's newer pages came back. What the reference writes (a declined
;;;; primitive or transfer, a copy) marks its pages newer here
;;;; (*GS-NEWER*), and those go up whole before the device next draws or
;;;; shows. A CLUT load is made on
;;;; the device, from its memory, in the queue's order, into the CLUT the
;;;; device's primitives read (GS-CLUT-LOADED-ELSEWHERE): the reference's
;;;; CLUT comes back only when the reference draws with it, or before a state
;;;; is saved. What the reference reads otherwise (a local to host transfer,
;;;; a copy's source and destination) comes back first when it is newer
;;;; there: one wait for the device each time. The picture is made on the
;;;; device and shown without a read back; its hash only when asked
;;;; (--frame-hashes, the summary's). --frame-hashes does not wait for it:
;;;; the frame copies the picture, the device layer hashes the copy once the
;;;; frame has run (its slot's next wait: two frames are in flight, so
;;;; usually two pictures later; GSVK-PICTURE-HASH-LATER), and each picture's
;;;; line is said when its hash is there (GS-HASHES-SAY), in the pictures'
;;;; order. The summary waits for those still to come first (PS2-FRAME-HASH),
;;;; and a picture the device layer cannot defer is hashed at once, after
;;;; the lines before it. --gs check and the summary's last picture hash read
;;;; theirs back at once (GSVK-PICTURE-HASH: a wait).
;;;;
;;;; --gs check: both draw every primitive and store every transfer; at every picture the CPU's picture
;;;; is made too, and the device's memory read back and compared word for
;;;; word, each differing word near (a float step apart, by what the device
;;;; last drew on its page: 32- and 24-bit colours each byte within 2, 16-bit
;;;; colours each 5-bit channel within 1, depths within 1; GSVK-NEAR-P) or
;;;; far (the rest: a texel or a pixel one over, as a quotient a float step
;;;; under an integer gives), said with where it is;
;;;; then the device's
;;;; memory is set to the machine's, so each picture's differences are its
;;;; own.

(in-package :sys.ps2)

(declaim (type u8 *gs-mode* *gs-hash-stale*) (type u32 *gs-image*)
         (type u64 *gs-checks* *gs-check-words* *gs-check-pictures* *gs-check-far* *gs-pulls*)
         (type u64 *gs-pulls-sent*)
         (type (simple-array (unsigned-byte 8) (512)) *gs-newer* *gs-older* *gs-want* *gs-sent*))
(defparameter *gs-mode* 0)                ; 0 cpu, 1 gpu, 2 check: the --gs in effect (main.lisp)
(defvar *gs-newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *gs-older* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)) ; newer on the device
(defvar *gs-want* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))  ; pages a read needs
;; pages a transfer the device took wrote since they last came back (the reference did not store its pixels)
(defvar *gs-sent* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(declaim (type u8 *gs-any-newer*))
(defparameter *gs-any-newer* 1)           ; 0: no page is newer here (GS-SYNC has nothing to look for)
(defparameter *gs-check-far* 0)           ; of the words that differed, those beyond the float bounds
(defparameter *gs-pulls* 0)               ; reads back of pages newer on the device (a wait each)
(defparameter *gs-pulls-sent* 0)          ; of those, the ones that brought back a page of *GS-SENT*
(defparameter *gs-image* 0)               ; the device's last picture
(defparameter *gs-hash-stale* 0)          ; 1: *PIC-HASH* is not the device's last picture's yet
(defparameter *gs-checks* 0)              ; pictures checked
(defparameter *gs-check-words* 0)         ; words of local memory that differed, over every check
(defparameter *gs-check-pictures* 0)      ; pictures whose hashes differed
;; --frame-hashes: the pictures whose hashes the device layer makes once their frames have run, oldest first
;; (GS-HASH-LATER): each one's number and its size W + 65536 H. Not the machine's state (main.lisp)
(declaim (type (simple-array u32 (8)) *gs-hash-pics* *gs-hash-sizes*) (type u32 *gs-hash-head* *gs-hash-n*))
(defvar *gs-hash-pics* (make-array 8 :element-type 'u32 :initial-element 0))
(defvar *gs-hash-sizes* (make-array 8 :element-type 'u32 :initial-element 0))
(defparameter *gs-hash-head* 0)
(defparameter *gs-hash-n* 0)
;; the run's, not the machine's: a loaded state leaves the --gs in effect, who makes the picture (present.lisp) and
;; this run's own image as they are
(define-run-variables *gs-mode* *pic-cpu* *gs-image*)

(defun gs-loaded ()
  "a save state was loaded: mark all GS pages newer on the CPU so they re-upload to the device"
  (unless (= *gs-mode* 0)
    (dotimes (p 512) (setf (aref *gs-newer* p) 1 (aref *gs-older* p) 0 (aref *gs-sent* p) 0))
    (setq *gs-any-newer* 1)
    ;; a transfer the state was saved in the middle of: the reference stores the rest of its pixels
    (setf (gsm-xfer-there *gsm*) 0)
    (gsvk:gsvk-clut-put *gsm*))
  nil)

(defun gs-open ()
  "the local memory on the device -> 0, or what GSVK-OPEN refused with"
  (let ((r (gsvk:gsvk-open)))
    (when (= r 0)
      ;; the device's memory starts as the machine's: all of it goes up before the first read; its CLUT too
      (dotimes (p 512) (setf (aref *gs-newer* p) 1))
      (setq *gs-any-newer* 1)
      (gsvk:gsvk-clut-put *gsm*)
      (setq *pic-cpu* (if (= *gs-mode* 2) 1 0)))
    r))

;;; ---- what the reference wrote: pages newer here ------------------------------------------------------

(defun gs-written (g bp bw psm x0 y0 x1 y1)
  "the reference wrote these pixels: their pages are newer here than on the device"
  (declare (type gsm g) (type u32 bp bw x0 y0 x1 y1) (type u8 psm) (ignorable g))
  (unless (= *gs-mode* 0)
    ;; pages across a buffer: BW, or half of it for the 8- and 4-bit formats, whose pages are 128 wide
    (let ((pw (gs-page-w psm)) (ph (gs-page-h psm)) (across (if (= (gs-page-w psm) 128) (ash bw -1) bw))
          (base (ash bp -5)) (two (/= (logand bp 31) 0)))
      (loop for py from (floor y0 ph) to (floor y1 ph) do
        (loop for px from (floor x0 pw) to (floor x1 pw) do
          (let ((p (logand (+ base (* py across) px) 511)))
            (setf (aref *gs-newer* p) 1)
            (setq *gs-any-newer* 1)
            ;; a buffer that starts within a page reaches into the next one
            (when two (setf (aref *gs-newer* (logand (+ p 1) 511)) 1)))))))
  nil)

(defun gs-sync ()
  "the pages newer here onto the device, runs of them together"
  (when (= *gs-any-newer* 0)
    (return-from gs-sync nil))
  (setq *gs-any-newer* 0)
  (let ((p 0))
    (declare (type u32 p))
    (loop while (< p 512) do
      (if (= (aref *gs-newer* p) 0)
          (setq p (+ p 1))
          (let ((q p))
            (declare (type u32 q))
            (loop while (and (< q 512) (= (aref *gs-newer* q) 1)) do
              (setf (aref *gs-newer* q) 0)
              (setq q (+ q 1)))
            (gsvk:gsvk-upload-pages *gsm* p (- q p))
            (setq p q)))))
  nil)

;;; ---- pages newer on the device: back before the reference reads them ------------------------------------

(defun gs-pull ()
  "the pages *GS-WANT* marks that are newer on the device into the machine's copy, in one read back"
  (let ((lo 512) (hi 0) (sent 0))
    (declare (type u32 lo hi) (type u8 sent))
    (dotimes (p 512)
      (when (and (= (aref *gs-want* p) 1) (= (aref *gs-older* p) 1))
        (setq lo (min lo p) hi (max hi p))
        (when (= (aref *gs-sent* p) 1) (setq sent 1))))
    (when (<= lo hi)
      (setq *gs-pulls* (+ *gs-pulls* 1) *gs-pulls-sent* (+ *gs-pulls-sent* sent))
      (if (/= (gsvk:gsvk-read-older-pages *gsm* *gs-want* *gs-older*) 0)
          (say 0 "gs: pages " (udec lo) " to " (udec hi) " were not read back from the device: the reference reads "
               "older words there")
          (progn
            (dotimes (p 512)
              (when (and (= (aref *gs-want* p) 1) (= (aref *gs-older* p) 0))
                (setf (aref *gs-sent* p) 0)))
            ;; a transfer the device takes still going on: its pixels still to come are the device's alone
            (when (and (= (gsm-xfer-there *gsm*) 1) (= (gsm-xfer-dir *gsm*) 0))
              (gsvk:gsvk-xfer-pages *gs-older* 1)
              (gsvk:gsvk-xfer-pages *gs-sent* 1))))))
  nil)

(defun gs-want-all ()
  (dotimes (p 512) (setf (aref *gs-want* p) 1))
  nil)

(defun gs-reading (g bp bw psm x0 y0 x1 y1)
  "the reference reads these pixels: their pages come back first where the device has them newer"
  (declare (type gsm g) (type u32 bp bw x0 y0 x1 y1) (type u8 psm) (ignorable g))
  (when (= *gs-mode* 1)
    (dotimes (p 512) (setf (aref *gs-want* p) 0))
    (gsvk:gsvk-pages-of *gs-want* bp bw psm x0 y0 x1 y1 1)
    (gs-pull))
  nil)

(defun gs-drawn-elsewhere (g)
  "the primitive drawn on the device (gpu: and not by the reference; check: by both), or by the reference
   alone when the device declines it"
  (declare (type gsm g))
  (if (= *gs-mode* 0)
      0
      (progn
        (gs-sync)
        (if (= (gsvk:gsvk-draw g) 1)
            (progn
              (when (and (= *gs-mode* 1) (<= (gsvk:gsvk-drawn-x0) (gsvk:gsvk-drawn-x1)))
                (let ((x0 (gsvk:gsvk-drawn-x0)) (y0 (gsvk:gsvk-drawn-y0)) (x1 (gsvk:gsvk-drawn-x1))
                      (y1 (gsvk:gsvk-drawn-y1)))
                  (gsvk:gsvk-pages-of *gs-older* (gsvk:gsvk-drawn-fbp) (gsvk:gsvk-drawn-fbw) (gsvk:gsvk-drawn-fpsm)
                                      x0 y0 x1 y1 1)
                  (when (= (gsvk:gsvk-drawn-z) 1)
                    (gsvk:gsvk-pages-of *gs-older* (gsvk:gsvk-drawn-zbp) (gsvk:gsvk-drawn-fbw) (gsvk:gsvk-drawn-zpsm)
                                        x0 y0 x1 y1 1))))
              (if (= *gs-mode* 1) 1 2))
            ;; declined: the reference draws it, over the device's newest pages of what it reads and writes
            (progn
              (when (= *gs-mode* 1)
                (dotimes (p 512) (setf (aref *gs-want* p) 0))
                (gsvk:gsvk-pages-needed *gs-want*)
                (gs-pull))
              0)))))

;;; ---- the CLUT ------------------------------------------------------------------------------------------

(defun gs-clut-loaded-elsewhere (g csm bp bw psm x y four base)
  "a CLUT load made on the device, from its memory, after the pages newer here went up (gpu: and not by the
   reference, whose CLUT is then behind; check: by both)"
  (declare (type gsm g) (type u32 bp bw x y base) (type u8 csm psm four) (ignorable g))
  (if (= *gs-mode* 0)
      0
      (progn
        (gs-sync)
        ;; no room for its block is said by the presenter
        (gsvk:gsvk-clut-load csm bp bw psm x y four base)
        (if (= *gs-mode* 1) 1 2))))

(defun gs-clut-wanted (g)
  "the reference reads the CLUT the device loaded: read back (a wait)"
  (declare (type gsm g))
  (setq *gs-pulls* (+ *gs-pulls* 1))
  (unless (= (gsvk:gsvk-clut-read g) 0)
    (say 0 "gs: the CLUT was not read back from the device: the reference reads an older one"))
  nil)

;;; ---- host to local transfers -------------------------------------------------------------------------

(defun gs-transfer-begun (g)
  "a host to local transfer: its words to the device (gpu: its pixels there alone, its pages newer there), or,
   when the device does not take it, its pixels marked"
  (declare (type gsm g))
  (unless (= *gs-mode* 0)
    (let ((bb (aref (gsm-reg g) #x50)) (pos (aref (gsm-reg g) #x51)) (reg (aref (gsm-reg g) #x52)))
      ;; gpu: a page newer here goes up before the device stores the transfer's pixels on it, or the device
      ;; would hold those and the machine the rest
      (when (= *gs-mode* 1)
        (gs-sync))
      (if (= (gsvk:gsvk-xfer-begin bb pos reg) 0)
          (when (and (= *gs-mode* 1) (gsvk:gsvk-xfer-active-p))
            (setf (gsm-xfer-there g) 1)
            (gsvk:gsvk-xfer-pages *gs-older* 1)
            (gsvk:gsvk-xfer-pages *gs-sent* 1))
        (progn
          (when (= *gs-mode* 1)
            (gs-want-all)
            (gs-pull))
          (let* ((dbp (gs-field BITBLTBUF dbp bb)) (dbw (gs-field BITBLTBUF dbw bb)) (dpsm (gs-field BITBLTBUF dpsm bb))
                 (dx (gs-field TRXPOS dsax pos)) (dy (gs-field TRXPOS dsay pos))
                 (w (gs-field TRXREG rrw reg)) (h (gs-field TRXREG rrh reg))
                 (w0 (min w (- 2048 dx))) (h0 (min h (- 2048 dy))) (w1 (- (min w 2048) w0)) (h1 (- (min h 2048) h0)))
            (gs-written g dbp dbw dpsm dx dy (+ dx w0 -1) (+ dy h0 -1))
            (when (> w1 0) (gs-written g dbp dbw dpsm 0 dy (- w1 1) (+ dy h0 -1)))
            (when (> h1 0) (gs-written g dbp dbw dpsm dx 0 (+ dx w0 -1) (- h1 1)))
            (when (and (> w1 0) (> h1 0)) (gs-written g dbp dbw dpsm 0 0 (- w1 1) (- h1 1))))))))
  nil)

(defun gs-transfer-word (g value)
  (declare (type gsm g) (type u64 value) (ignorable g))
  (unless (= *gs-mode* 0)
    (gsvk:gsvk-xfer-word value))
  nil)

;;; ---- the picture ---------------------------------------------------------------------------------------

(defun gs-check ()
  "--gs check: the device's memory against the machine's (near and far words), its picture's hash against
   the CPU's; then the device's memory is set to the machine's"
  (setq *gs-checks* (+ *gs-checks* 1))
  (let ((hash (gsvk:gsvk-picture-hash *gs-image* *pic-w* *pic-h*)) (bad 0) (far 0) (first 0))
    (declare (type u64 hash) (type u32 bad far first))
    (if (/= (gsvk:gsvk-read 0 512) 0)
        (say 0 "gs check picture " (udec *pictures*) ": the device's memory was not read back")
        (let ((m (gsm-mem *gsm*)))
          (dotimes (i 1048576)
            (let ((d (gsvk:gsvk-word i)) (r (aref m i)))
              (unless (= d r)
                (setq bad (+ bad 1))
                (unless (gsvk:gsvk-near-p i d r)
                  (when (= far 0) (setq first i))
                  (setq far (+ far 1))))))
          (unless (= bad 0)
            (setq *gs-check-words* (+ *gs-check-words* bad) *gs-check-far* (+ *gs-check-far* far))
            (if (= far 0)
                (say 1 "gs check picture " (udec *pictures*) ": " (udec bad) " words of local memory differ, all near")
                (progn
                  (host-write-string "gs check picture ") (host-write-udec *pictures*) (host-write-string ": ")
                  (host-write-udec bad) (host-write-string " words of local memory differ, ") (host-write-udec far)
                  (host-write-string " far, the first far word ") (host-write-hex first 5)
                  (host-write-string " (page ") (host-write-udec (ash first -11))
                  (case (gsvk:gsvk-page-kind (ash first -11))
                    (1 (host-write-string ", last drawn there as 16-bit colours"))
                    (2 (host-write-string ", last drawn there as 32- or 24-bit depths"))
                    (3 (host-write-string ", last drawn there as 16-bit depths"))
                    (t (host-write-string ", last drawn there as 32- or 24-bit colours, or never")))
                  (host-write-string "): device ") (host-write-hex (gsvk:gsvk-word first) 8)
                  (host-write-string " machine ") (host-write-hex (aref m first) 8) (host-newline))))))
    (unless (= hash *pic-hash*)
      (setq *gs-check-pictures* (+ *gs-check-pictures* 1))
      (say 1 "gs check picture " (udec *pictures*) ": the device's picture hashes " (hex hash 16)
           ", the machine's " (hex *pic-hash* 16)))
    ;; each picture's differences its own: the device starts the next from the machine's memory and CLUT
    (dotimes (p 512) (setf (aref *gs-newer* p) 1))
    (setq *gs-any-newer* 1)
    (gsvk:gsvk-clut-put *gsm*))
  nil)

(defun gs-hash-later ()
  "--frame-hashes: the last picture's hash asked of the device layer for once its frame has run -> 1, or 0
   (none deferred: the queue is full, or the device layer hashes it only now)"
  (if (and (< *gs-hash-n* 8) (= (gsvk:gsvk-picture-hash-later *gs-image* *pic-w* *pic-h*) 0))
      (let ((i (logand (+ *gs-hash-head* *gs-hash-n*) 7)))
        (setf (aref *gs-hash-pics* i) *pictures* (aref *gs-hash-sizes* i) (logior *pic-w* (ash *pic-h* 16)))
        (setq *gs-hash-n* (+ *gs-hash-n* 1))
        1)
      0))

(defun gs-hashes-say ()
  "--frame-hashes: the line of each deferred picture whose hash the device layer has made, in order; the last
   picture's becomes *PIC-HASH*"
  (loop while (and (> *gs-hash-n* 0) (> (gsvk:gsvk-hashes) 0)) do
    (let* ((i *gs-hash-head*) (n (aref *gs-hash-pics* i)) (size (aref *gs-hash-sizes* i)) (hash (gsvk:gsvk-hash-take)))
      (declare (type u64 hash))
      (setq *gs-hash-head* (logand (+ i 1) 7) *gs-hash-n* (- *gs-hash-n* 1))
      (when (= n *pictures*)
        (setq *pic-hash* hash *gs-hash-stale* 0))
      (pic-say-of n (ldb (byte 16 0) size) (ldb (byte 16 16) size) hash)))
  nil)

(defun gs-hashes-settle ()
  "--frame-hashes: the device runs every frame submitted, and the deferred pictures' lines are said"
  (unless (= *gs-hash-n* 0)
    (gsvk:gsvk-hashes-settle)
    (gs-hashes-say)
    ;; a hash the device layer lost (it keeps 8): its picture is not said
    (setq *gs-hash-n* 0))
  nil)

(defun ps2-show ()
  "show the last picture: the CPU's (--gs cpu), or the device's"
  (ps2-video-mode)
  (if (= *gs-mode* 0)
      (when (= (present:present-picture *pic-w* *pic-h*) 1)
        (present:present-picture-guest *pic-buf*)
        (present:present-show))
      (progn
        (gs-sync)
        (setq *gs-image* (gsvk:gsvk-picture *gsm* *pic-w* *pic-h*) *gs-hash-stale* 1)
        (when (and (= *gs-mode* 2) (/= *gs-image* 0))
          (gs-check))
        (when (and (= *pic-log* 1) (= *gs-mode* 1) (/= *gs-image* 0) (= (gs-hash-later) 0))
          ;; hashed now: its wait makes those deferred before it, said first
          (setq *pic-hash* (gsvk:gsvk-picture-hash *gs-image* *pic-w* *pic-h*) *gs-hash-stale* 0)
          (gs-hashes-say)
          (pic-say))
        ;; the queued primitives before the frame ends (the picture drew them first when there was one)
        (gsvk:gsvk-flush)
        (present:present-frame-end present:*present* *gs-image*)
        ;; the deferred pictures whose frames the device has run since
        (gs-hashes-say)))
  nil)

(defun ps2-frame-hash ()
  "the last picture's hash: the device's, read back when it was not yet; the deferred pictures' lines first"
  (gs-hashes-settle)
  (when (and (= *gs-mode* 1) (= *gs-hash-stale* 1) (/= *gs-image* 0))
    (setq *pic-hash* (gsvk:gsvk-picture-hash *gs-image* *pic-w* *pic-h*) *gs-hash-stale* 0))
  *pic-hash*)

(defun ps2-gs-summary ()
  "Print the GPU GS summary when running on Vulkan gsvk"
  (say 0 "run: gs on the GPU: " (udec (gsvk:gsvk-drawn)) " primitives drawn there, " (udec (gsvk:gsvk-declined))
       " left to the CPU (" (udec (gsvk:gsvk-declined-sampling)) " sample pages they write, " (udec (gsvk:gsvk-declined-targets))
       " write FRAME and ZBUF on a shared page), "
       (udec (gsvk:gsvk-dispatches))
       " dispatches (" (udec (gsvk:gsvk-clut-loads)) " of them CLUT loads, " (udec (gsvk:gsvk-batches)) " batches of "
       (udec (gsvk:gsvk-batched)) " primitives, " (udec (gsvk:gsvk-xfer-dispatches)) " of transfers' "
       (udec (gsvk:gsvk-xfer-chunks)) " chunks), " (udec (gsvk:gsvk-xfer-pixels)) " pixels transferred there, " (udec (gsvk:gsvk-xfer-declined))
       " transfers left to the CPU's copy (their pixels may share words), " (udec (gsvk:gsvk-uploaded-pages))
       " pages uploaded from it, " (udec *gs-pulls*) " reads back")
  ;; the batches by what drew them (gsqueue.lisp's +WHY-...+)
  (say 0 "run: gs batches drawn before: " (udec (gsvk:gsvk-batch-why 0)) " the picture, a read back or a frame's end, "
       (udec (gsvk:gsvk-batch-why 1)) " a transfer, " (udec (gsvk:gsvk-batch-why 2)) " pages uploaded, "
       (udec (gsvk:gsvk-batch-why 3)) " a CLUT load of pages they write, " (udec (gsvk:gsvk-batch-why 4))
       " a CLUT load into a row they read, " (udec (gsvk:gsvk-batch-why 5)) " a CLUT put, "
       (udec (gsvk:gsvk-batch-why 6)) " a full queue, " (udec (gsvk:gsvk-batch-why 7)) " a span of 512 pages, "
       (udec (gsvk:gsvk-batch-why 8)) " a page sampled and written, " (udec (gsvk:gsvk-batch-why 9))
       " a page reached through two buffers, " (udec (gsvk:gsvk-batch-why 10)) " a line or a primitive in bands or page by page, "
       (udec (gsvk:gsvk-batch-why 11)) " a copy of pages a primitive samples and writes")
  (say 0 "run: gs transfers dispatched before: " (udec (gsvk:gsvk-xfer-why 0)) " a transfer that may write bits another one writes, "
       (udec (gsvk:gsvk-xfer-why 1)) " no room, " (udec (gsvk:gsvk-xfer-why 2)) " a CLUT load of their pages, "
       (udec (gsvk:gsvk-xfer-why 3)) " a batch or another command")
  ;; the device keeps the transfers it takes alone: a game that reads back what it sent waits for it
  (say 0 "run: gs reads back of pages a transfer sent to the device: " (udec *gs-pulls-sent*) " of "
       (udec *gs-pulls*))
  nil)
