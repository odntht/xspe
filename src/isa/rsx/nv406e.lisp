;;;; nv406e.lisp - NV406E (the channel's DMA class): reference, semaphores; and the GCM driver methods.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A semaphore is a 32-bit word in the label area (or any DMA object's
;;;; memory). ACQUIRE stalls the FIFO until the word equals the value;
;;;; RELEASE writes it. RSX-RUN returns with status +RSX-BLOCKED+ on an
;;;; acquire that does not hold, and retries the whole command next time.
;;;;
;;;; The memory is the one that SET_CONTEXT_DMA_SEMAPHORE names. A channel
;;;; that was never told has none, and libgcm's set-up names it before any
;;;; label is used. The command processor stops there (RSX-FAIL) and
;;;; writes nowhere.
;;;;
;;;; One word of the device area is the display's: libgcm's flip releases it
;;;; with 0 once a buffer is queued and acquires 1, which the display writes
;;;; (RPCS3's nv406e.cpp: flip synchronization of the hardware, 1 from the
;;;; start). Our display takes a queued buffer at once.
;;;;
;;;; A PS3 shows no flip of a context before the second one whose commands
;;;; wait so, the driver's own flips (sys_rsx_context_attribute, package
;;;; 102h) among them: they are done and counted, and the screen is black
;;;; (README.md, "When a flip is shown"). RSX-DISPLAY-WAITS counts them; it is
;;;; 2 for a context that libgcm made.

(in-package :isa.rsx)

(define-rsx-registers
  (NV406E_SET_CONTEXT_DMA_SEMAPHORE #x0060)
  (NV406E_SEMAPHORE_OFFSET #x0064))

(defmethod-rsx NV406E_SET_REFERENCE #x0050 (value)
  "the value at REF of the control registers (once everything before is done)"
  (rsx-tell (+ (rsx-control rsx) 8) value))

(defun rsx-semaphore-406e (rsx)
  (declare (type rsx rsx))
  (rsx-address rsx (mreg NV406E_SET_CONTEXT_DMA_SEMAPHORE) (mreg NV406E_SEMAPHORE_OFFSET)))

(defconstant rsx-display-label #x30)

(defun rsx-display-label-p (rsx addr)
  (declare (type rsx rsx) (type u32 addr))
  (and (/= (rsx-device-base rsx) 0) (= addr (wrap 32 (+ (rsx-device-base rsx) rsx-display-label)))))

(defmethod-rsx NV406E_SEMAPHORE_ACQUIRE #x0068 (value)
  (let ((addr (rsx-semaphore-406e rsx)))
    (rsx-with-label (rsx (mreg NV406E_SET_CONTEXT_DMA_SEMAPHORE) (mreg NV406E_SEMAPHORE_OFFSET) addr)
      (cond ((= (mem-read 32 addr) value)
             (order-accesses :ll :ls)   ; what the PPU wrote before it is there to see
             (rsx-stream-note-wait rsx +rsx-q-sync+ addr value))
            (t (setf (rsx-status rsx) +rsx-blocked+))))))

(defmethod-rsx NV406E_SEMAPHORE_RELEASE #x006C (value)
  (let ((addr (rsx-semaphore-406e rsx)))
    (rsx-with-label (rsx (mreg NV406E_SET_CONTEXT_DMA_SEMAPHORE) (mreg NV406E_SEMAPHORE_OFFSET) addr)
      (let* ((display (and (= value 0) (rsx-display-label-p rsx addr)))
             (word (if display 1 value)))
        (when (and display (< (rsx-display-waits rsx) 2))
          (setf (rsx-display-waits rsx) (+ (rsx-display-waits rsx) 1)))
        (rsx-tell addr word)
        (rsx-stream-note-signal rsx +rsx-q-sync+ addr word)))))

;;; ---- the GCM driver's methods (the hypervisor's, in the real system) --------------------------------

(defmethod-rsx GCM_SET_DRIVER_OBJECT #xE000 (value)
  "bind the GCM driver object on subchannel 7 (stored in its register)")

(defconstant rsx-user-max 16)

(defmethod-rsx GCM_SET_USER_COMMAND #xEB00 (cause)
  "raise the user interrupt: the user handler (cellGcmSetUserHandler) is owed
   a call with CAUSE; with 16 owed already, the FIFO waits for the PPU"
  (if (= (rsx-user-count rsx) rsx-user-max)
      (setf (rsx-status rsx) +rsx-blocked+)
      (progn
        (setf (aref (rsx-user-causes rsx) (mod (+ (rsx-user-head rsx) (rsx-user-count rsx)) rsx-user-max)) cause)
        (setf (rsx-user-count rsx) (+ (rsx-user-count rsx) 1)))))

(defun rsx-take-user-cause (rsx)
  "the cause of the oldest user interrupt owed (one must be), which is no longer owed"
  (declare (type rsx rsx))
  (let ((cause (aref (rsx-user-causes rsx) (rsx-user-head rsx))))
    (setf (rsx-user-head rsx) (mod (+ (rsx-user-head rsx) 1) rsx-user-max)
          (rsx-user-count rsx) (- (rsx-user-count rsx) 1))
    cause))

;; What a display shows is hashed whole: a program that draws a little at a time with the CPU changes a few words
;; of a buffer, and each must be seen. The presenter takes the hash over, as it is made here once a flip. Four lanes of
;; HOST-MEM-HASH's step, so that a core runs them side by side; each step and the fold are one-to-one in each lane,
;; so a change in one lane always gives another hash, and the fold goes lane by lane in order, so the same change in
;; two lanes, or two words that change places, do not cancel.
(defun rsx-picture-hash (address bytes)
  "a hash of all BYTES of guest memory at ADDRESS, for a picture the display shows"
  (declare (type u32 address bytes))
  (let ((a #xCBF29CE484222325) (b #x9E3779B97F4A7C15) (c #xC2B2AE3D27D4EB4F) (d #x165667B19E3779F9)
        (rows (ash bytes -5)) (rest (logand bytes 31)))
    (declare (type u64 a b c d) (type u32 rows rest))
    (macrolet ((lane (h offset)
                 `(let ((x (wrap 64 (* (logxor ,h (mem-read 64 (wrap 32 (+ at ,offset)) :le)) #x9E3779B97F4A7C15))))
                    (declare (type u64 x))
                    (setq ,h (logxor x (ash x -32))))))
      (dotimes (i rows)
        (let ((at (wrap 32 (+ address (* 32 i)))))
          (declare (type u32 at))
          (lane a 0) (lane b 8) (lane c 16) (lane d 24))))
    (let ((h (gfx-mix (gfx-mix (gfx-mix (gfx-mix bytes a) b) c) d)))
      (declare (type u64 h))
      (if (= rest 0) h (gfx-mix h (host-mem-hash (wrap 32 (+ address (* 32 rows))) rest))))))

(defun rsx-display-check (rsx b)
  "display buffer B is shown: the first flip with more than one colour, and a flip whose bytes
   changed since B's last one with no RSX write into it (the CPU's: a PPU thread or an SPU)"
  (declare (type rsx rsx) (type u32 b))
  (setf (rsx-display-hashed rsx) (logand (rsx-display-hashed rsx) (logxor #xFF (wrap 8 (ash 1 b)))))
  (let ((w (aref (rsx-display-width rsx) b)) (h (aref (rsx-display-height rsx) b)))
    (unless (or (>= b (rsx-display-count rsx)) (= w 0) (= h 0))
      (let* ((base (wrap 32 (+ (rsx-local-base rsx) (aref (rsx-display-offset rsx) b))))
             (pitch (aref (rsx-display-pitch rsx) b))
             (span (* h (max pitch (* w 4)))))
        (declare (type u32 base pitch span))
        ;; large buffers written by the RSX/presenter cannot be CPU frames: avoid scanning megabytes per flip
        (when (and (> span #x10000) (/= (aref (rsx-display-written rsx) b) 0))
          (setf (aref (rsx-display-written rsx) b) 0
                (rsx-display-shown rsx) (logior (rsx-display-shown rsx) (ash 1 b)))
          (return-from rsx-display-check nil))
        (setf (rsx-display-hashed rsx) (logior (rsx-display-hashed rsx) (ash 1 b)))
        ;; large buffers with no RSX write: every byte hashed; until the first content, sampled uniformity
        (when (> span #x10000)
          (let ((first (logand (mem-read 32 base :le) #xFFFFFF00))
                (one 1) (hash (rsx-picture-hash base span)))
            (declare (type u64 first hash) (type u1 one))
            (when (= (rsx-first-content rsx) 0)
              (loop for o of-type u32 from 0 below span by #x1000 do
                (when (/= (logand (mem-read 32 (wrap 32 (+ base o)) :le) #xFFFFFF00) first) (setq one 0))))
            (when (and (= one 0) (= (rsx-first-content rsx) 0))
              (setf (rsx-first-content rsx) (rsx-flips rsx)))
            (when (and (logbitp b (rsx-display-shown rsx)) (/= hash (aref (rsx-display-hash rsx) b)))
              (setf (rsx-cpu-frames rsx) (wrap 32 (+ (rsx-cpu-frames rsx) 1))))
            (setf (aref (rsx-display-hash rsx) b) hash (aref (rsx-display-written rsx) b) 0
                  (rsx-display-shown rsx) (logior (rsx-display-shown rsx) (ash 1 b)))
            (return-from rsx-display-check nil)))
        ;; pixels as the host reads them (A R G B bytes, little-endian), two at a time: RGB is
        ;; #xFFFFFF00 of each half
        (let* ((first (logand (mem-read 32 base :le) #xFFFFFF00)) (first2 (logior first (ash first 32)))
               (one 1) (hash #xCBF29CE484222325))
          (declare (type u64 first first2 hash) (type u1 one))
          (dotimes (y h)
            (let ((row (wrap 32 (+ base (* y pitch)))))
              (dotimes (k (ash w -1))
                (let ((v (mem-read 64 (wrap 32 (+ row (* k 8))) :le)))
                  (setq hash (wrap 64 (* (logxor hash v) #x100000001B3)))
                  (unless (= (logand v #xFFFFFF00FFFFFF00) first2) (setq one 0))))
              (when (logbitp 0 w)
                (let ((v (mem-read 32 (wrap 32 (+ row (* (- w 1) 4))) :le)))
                  (setq hash (wrap 64 (* (logxor hash v) #x100000001B3)))
                  (unless (= (logand v #xFFFFFF00) first) (setq one 0))))))
          (when (and (= one 0) (= (rsx-first-content rsx) 0))
            (setf (rsx-first-content rsx) (rsx-flips rsx)))
          (when (and (logbitp b (rsx-display-shown rsx)) (/= hash (aref (rsx-display-hash rsx) b))
                     (= (aref (rsx-display-written rsx) b) 0))
            (setf (rsx-cpu-frames rsx) (wrap 32 (+ (rsx-cpu-frames rsx) 1))))
          (setf (aref (rsx-display-hash rsx) b) hash (aref (rsx-display-written rsx) b) 0
                (rsx-display-shown rsx) (logior (rsx-display-shown rsx) (ash 1 b))))))))

(defun rsx-flip-done (rsx)
  "the display took the last flip: the flip is done (cellGcmGetFlipStatus), label 1 (what cellGcmSetWaitFlip waits
   on) is cleared, the flip handler is owed a call, the buffer is the one shown (cellGcmGetCurrentDisplayBufferId).
   From then the game may write the buffer shown before it"
  (declare (type rsx rsx))
  (setf (rsx-flip-latch rsx) 0
        (rsx-shown-buffer rsx) (rsx-flip-buffer rsx)
        (rsx-flip-status rsx) 0
        (rsx-flip-handlers rsx) (wrap 32 (+ (rsx-flip-handlers rsx) 1)))
  (unless (= (rsx-label-base rsx) 0)
    (order-accesses :ls :ss)
    (dotimes (i 4)
      (mem-write 32 (+ (rsx-label-base rsx) #x10 (* 4 i)) 0)))
  nil)

(defun rsx-flip (rsx buffer)
  "show display buffer BUFFER: the presenter is told (the flip event), and the flip is done (RSX-FLIP-DONE) at
   once; or, when it waits for the vblank (RSX-FLIP-WAIT) or the machine's display takes it later (the event set
   RSX-FLIP-LATCH), then: label 1 is -1 until it is, the value the system library gives it before its flip method
   [PS3GCMSYS]. A flip before the last one was taken completes the last one first"
  (declare (type rsx rsx) (type u32 buffer))
  (when (= (rsx-flip-latch rsx) 1)
    (rsx-flip-done rsx))
  (setf (rsx-flip-buffer rsx) (ldb (byte 3 0) buffer)
        (rsx-flips rsx) (wrap 32 (+ (rsx-flips rsx) 1)))
  ;; a dark display's flip is done like any other, and nobody is told of a picture
  (unless (< (rsx-display-waits rsx) 2)
    ;; the abstract state's flip: a display buffer is A8R8G8B8 (CELL_GCM_SURFACE_A8R8G8B8)
    (let ((b (ldb (byte 3 0) buffer)))
      (gfx-flip (rsx-gfx rsx) b (wrap 32 (+ (rsx-local-base rsx) (aref (rsx-display-offset rsx) b)))
                (aref (rsx-display-width rsx) b) (aref (rsx-display-height rsx) b) (aref (rsx-display-pitch rsx) b)
                (rsx-color-format-code 8)))
    (rsx-display-check rsx (rsx-flip-buffer rsx))
    (rsx-event rsx +rsx-event-flip+))
  (cond ((and (= (rsx-flip-latch rsx) 0) (= (rsx-flip-wait rsx) 0)) (rsx-flip-done rsx))
        ((/= (rsx-label-base rsx) 0) (mem-write 32 (+ (rsx-label-base rsx) #x10) #xFFFFFFFF)))
  nil)

;; the driver info area: 8 heads of #x40 bytes from #x10B8, each with its
;; flip flags word at +8
(defconstant rsx-driver-head-flags #x10C0)
(defconstant rsx-driver-head-size #x40)

(defmethod-rsx GCM_DRIVER_QUEUE (#xE940 8 4) (value i)
  "queue display buffer VALUE for a flip of head I: the head's flip flags get
   bit 30 (queued) and bit VALUE (none for VALUE >= 32), as a PS3 shows; the
   queue handler is owed a call for head 0 or 1, the two whose queue
   interrupt the system library answers"
  (unless (= (rsx-driver-info rsx) 0)
    (let ((a (+ (rsx-driver-info rsx) rsx-driver-head-flags (* rsx-driver-head-size i))))
      (mem-write 32 a (logior (mem-read 32 a) #x40000000 (if (< value 32) (ash 1 value) 0)))))
  (when (< i 2)
    (setf (aref (rsx-queue-handlers rsx) i) (wrap 32 (+ (aref (rsx-queue-handlers rsx) i) 1)))))

;; The FIFO does not stand at a flip that waits for the vblank. The system library sets label 1 before the flip
;; method, and what makes the RSX wait for the flip is cellGcmSetWaitFlip, the wait for label 1 to be 0
;; [PS3GCMSYS]: a FIFO that stood at the flip would need neither. A game counts on it: it writes its frame's number
;; to a label just before the flip, and once it reads that number it writes the next frame over the same commands,
;; those after the flip too.
;;
;; A flip method while one waits takes its place: the later picture is shown, and the two have one end at the vblank,
;; with one call of the flip handler.
;;
;; A PS3 does the same (README.md, "When a flip is shown"): the FIFO passes the flip 14 ms before its end, and two flips
;; in a row have one end and one call. Which of the two pictures it shows was not looked at; RPCS3 shows the later one
;; (RSXDisplayEngine.cpp [RPCS3], facts only).
(defun rsx-flip-synced (rsx buffer)
  "a flip method of display buffer BUFFER: the picture is the buffer's as the FIFO passes the method. With
   FLIP-SYNC 1 the flip is done at the display's next vblank (RSX-VBLANK), and the FIFO goes on meanwhile"
  (declare (type rsx rsx) (type u32 buffer))
  (rsx-stream-flush rsx)
  (setf (rsx-flip-wait rsx) (rsx-flip-sync rsx))
  (rsx-flip rsx buffer))

(defun rsx-vblank (rsx)
  "the display's vertical blank: the flip that waited for it is done, or left to the machine's display when that
   takes it later (RSX-FLIP-LATCH) -> 1 when a flip waited, else 0"
  (declare (type rsx rsx))
  (if (= (rsx-flip-wait rsx) 1)
      (progn (setf (rsx-flip-wait rsx) 0)
             (when (= (rsx-flip-latch rsx) 0) (rsx-flip-done rsx))
             1)
      0))

(defun rsx-resolve-flip-buffer (rsx head value)
  "resolve GCM_FLIP_HEAD VALUE (queued flag 0x80000000 | id, display buffer offset, or id 0..7) -> buffer id 0..7"
  (declare (type rsx rsx) (type u32 head value))
  (cond ((logbitp 31 value)
         (let ((idx (logand value #xF)))
           (if (and (> idx 7) (/= (rsx-driver-info rsx) 0) (< head 2))
               (ldb (byte 3 0) (mem-read 32 (+ (rsx-driver-info rsx) #x10B8 (* head #x40) #x14)))
               (ldb (byte 3 0) idx))))
        ((< value 8) value)
        (t (let ((cnt (rsx-display-count rsx)))
             (dotimes (b cnt 0)
               (when (= (aref (rsx-display-offset rsx) b) value)
                 (return b)))))))

(defmethod-rsx GCM_FLIP_HEAD (#xE920 2 4) (value i)
  "flip head I to display buffer VALUE (offset, queued 0x80000000|id, or id 0..7)"
  (rsx-flip-synced rsx (rsx-resolve-flip-buffer rsx i value)))

(defmethod-rsx GCM_FLIP_COMMAND #xFEAC (value)
  "the flip that cellGcmSetFlipCommand writes: display buffer VALUE"
  (rsx-flip-synced rsx value))
