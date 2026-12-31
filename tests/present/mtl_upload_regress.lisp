;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; mtl_upload_regress.lisp - regression test for present-upload-chunk-at, present-upload-room, and present-align.
(in-package :present)

;; Synthetic Metal upload-space regression: exercises the real shared helpers
;; from src/core/gfx/common.lisp with a 32 MiB total/chunk, an 11 184 640 limit,
;; and a cursor at 8 394 304, request 4 147 200 bytes.

;; S1 - slice-limit not exceeded: the request (4 147 200) does not fit in the
;;     remaining 2 790 336 bytes, but present-upload-room must NOT switch to a
;;     new chunk because pr-upload-size == pr-upload-limit (second guard fails).
;; S2 - exact-fit: a request of exactly 2 790 336 bytes (limit - cursor) fits
;;     precisely; pr-upload + bytes == pr-upload-size so the strict > test
;;     fails and no chunk switch happens.
;; S3 - 8-buffer vector chunk-switch: chunk = 16 KiB, limit = 32768, cursor
;;     16368, request 32. The chunk-end (16384) is crossed, so present-room
;;     moves pr-upload to 16384 and the buffer from vector index 0 to 1
;;     (the 8-u64 buffer vector is tagged aref k -> 1000 + k to see the switch).
;; S4 - present-align on an odd cursor: pr-upload at 8 394 305 (8 394 304 mod
;;     16 = 0, so 8 394 305 mod 16 = 1) rounds up to 8 394 320. The reservation
;;     bound (pr-upload-size) is untouched: padding /= reservation. An
;;     already-aligned cursor is unchanged by a second align call.

(let ((p (make-present)))
  ;; ---- base configuration -------------------------------------------
  (setf (pr-upload-total  p) 33554432   ; 32 MiB
        (pr-upload-chunk  p) 33554432   ; one chunk covers the whole space
        (pr-upload-limit  p) 11184640)  ; end of this frame's slice

  ;; ---- S1: request does not fit, slice limit not exceeded ------------
  (present-upload-chunk-at p 8394304)
  (assert (= (pr-upload p)      8394304) () "S1: cursor not placed")
  (assert (= (pr-upload-size p) 11184640) () "S1: reservation not set to limit")
  (present-upload-room p 4147200)
  (assert (= (pr-upload p)      8394304) () "S1: room switched the cursor")
  (assert (= (pr-upload-size p) 11184640) () "S1: room changed the reservation")

  ;; ---- S2: exact-fit (request == remaining room = 2 790 336) --------
  (present-upload-room p 2790336)
  (assert (= (pr-upload p)      8394304) () "S2: exact-fit moved the cursor")
  (assert (= (pr-upload-size p) 11184640) () "S2: exact-fit changed the reservation")

  ;; ---- S3: 8-buffer vector chunk-switch (buffer index 0 -> 1) -------
  ;; chunk = 16384; floor(16368 / 16384) = 0; chunk-end = 1 * 16384 = 16384
  ;; 16368 + 32 = 16400 > 16384 and 16384 < 32768 -> switch fires
  (setf (pr-upload-chunk  p) 16384)
  (setf (pr-upload-limit  p) 32768)
  ;; tag the 8-buffer vector so the chunk index is visible: aref k -> 1000 + k
  (dotimes (i 8) (setf (aref (pr-upload-buffers p) i) (+ 1000 i)))
  (present-upload-chunk-at p 16368)
  (assert (= (pr-upload p)      16368) () "S3: cursor not placed")
  (assert (= (pr-upload-size p) 16384) () "S3: reservation not min(limit, chunk-end)")
  (assert (= (pr-upload-buffer p) 1000) () "S3: buffer not chunk 0 of the 8-buffer vector")
  (present-upload-room p 32)
  ;; After switch: pr-upload = 16384; floor(16384/16384) = 1;
  ;; new chunk-end = 2 * 16384 = 32768; size = min(32768, 32768) = 32768
  (assert (= (pr-upload p)      16384) () "S3: switch did not move cursor to old size")
  (assert (= (pr-upload-size p) 32768) () "S3: new reservation wrong after switch")
  (assert (= (pr-upload-buffer p) 1001) () "S3: buffer did not advance to chunk 1 of the vector")

  ;; ---- S4: present-align on an odd cursor ----------------------------
  (setf (pr-upload-chunk  p) 33554432)  ;; restore original config
  (setf (pr-upload-limit  p) 11184640)  ;; S3 lowered it; restore the 32 MiB slice
  (present-upload-chunk-at p 8394304)
  (assert (= (pr-upload p)      8394304))
  (assert (= (pr-upload-size p) 11184640))
  ;; odd cursor: 8394305 (8394304 is 16-aligned; +1 makes 8394305 mod 16 = 1)
  (setf (pr-upload p) 8394305)
  ;; aligned = 8394305 + 15 = 8394320
  (let ((aligned (present-align p)))
    (assert (= aligned 8394320) () "S4: align returned wrong value")
    (assert (= (pr-upload p) 8394320) () "S4: cursor not advanced to aligned value")
    (assert (= (pr-upload-size p) 11184640) () "S4: reservation changed by align"))
  ;; already-aligned cursor stays put; reservation still untouched
  (assert (= (present-align p) 8394320) () "S4: aligned cursor moved on second align")
  (assert (= (pr-upload-size p) 11184640) () "S4: reservation changed on second align")

  ;; ---- S5: large space: request crosses the limit, but size == limit, so no switch
  (setf (pr-upload-total  p) 67108864
        (pr-upload-chunk  p) 67108864
        (pr-upload-limit  p) 33554432)
  (present-upload-chunk-at p 29409728)
  (assert (= (pr-upload p)      29409728) () "S5: cursor not placed")
  (assert (= (pr-upload-size p) 33554432) () "S5: reservation not set to limit")
  (present-upload-room p 8294400)
  (assert (= (pr-upload p)      29409728) () "S5: room switched the cursor")
  (assert (= (pr-upload-size p) 33554432) () "S5: room changed the reservation")

  ;; control: 4144704 = 33554432 - 29409728 fills the space exactly, no switch
  (assert (= (+ (pr-upload p) 4144704) (pr-upload-limit p)) () "S5: exact size wrong")
  (let ((buffer (pr-upload-buffer p)))
    (present-upload-room p 4144704)
    (assert (= (pr-upload p)      29409728) () "S5: exact-fit moved the cursor")
    (assert (= (pr-upload-size p) 33554432) () "S5: exact-fit changed the reservation")
    (assert (= (pr-upload-buffer p) buffer) () "S5: exact-fit switched the buffer")
    ;; one byte more does not fit, but there is no next chunk (size == limit):
    ;; room changes nothing and returns nil; it does not reject the request
    (assert (> (+ (pr-upload p) 4144705) (pr-upload-limit p)) () "S5: overflow size wrong")
    (assert (null (present-upload-room p 4144705)) () "S5: overflow return value")
    (assert (= (pr-upload p)      29409728) () "S5: overflow moved the cursor")
    (assert (= (pr-upload-size p) 33554432) () "S5: overflow changed the reservation")
    (assert (= (pr-upload-buffer p) buffer) () "S5: overflow switched the buffer")))

(format t "PASS present_mtl_upload_regress~%")
