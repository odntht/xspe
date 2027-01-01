;;;; texcache_center.lisp - centre-only CPU write on a stable texture: stale reuse vs. full-hash recheck (texcache.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

;; Deterministic FNV-1a 64-bit hash over a typed byte array.
(defun center-fnv1a (bytes)
  (let ((h #xcbf29ce484222325))
    (loop for b across bytes
          do (setf h (logand (* (logxor h b) #x100000001B3) #xFFFFFFFFFFFFFFFF)))
    h))

(defun center-main ()
  (let ((c *texcache*))
    (texcache-reset)
    (let* ((base #x10000000)
           (size (* 16 16))
           (bytes (make-array size :element-type '(unsigned-byte 8) :initial-element 0))
           (old-hash (center-fnv1a bytes)) ; taken from the bytes before any write
           (slot (texcache-find base #x18116 16 16 1 1 0 0 128 size)))
      (texcache-set-image slot 42)
      (texcache-set-hash slot old-hash)
      (texcache-uploaded slot)
      ;; 1. CONTROL, no write: the real macro (texcache.lisp) rehashes the bytes, which match
      (texcache-find base #x18116 16 16 1 1 0 0 128 size)
      (texcache-recheck-hash slot size 1 (center-fnv1a bytes))
      (check "control: no write, recheck keeps entry clean"
             (list *texcache-fresh* (texcache-image slot) (= (texcache-hash slot) old-hash))
             '(0 42 t))
      ;; 2. CPU writes only the centre byte, WITHOUT texcache-wrote: a lookup alone still hits,
      ;;    so a presenter that uses the image when fresh is 0 and the image is not 0 reuses the stale image
      (setf (aref bytes (ash size -1)) #x42)
      (texcache-find base #x18116 16 16 1 1 0 0 128 size)
      (check "untracked centre write: lookup reuses stale image"
             (list *texcache-fresh* (texcache-image slot) (= (center-fnv1a bytes) old-hash))
             '(0 42 nil))
      ;; 3. recheck when due: the current bytes no longer match the old hash -> invalidate
      (texcache-recheck-hash slot size 2 (center-fnv1a bytes))
      (check "hash recheck mismatch invalidates entry"
             (list *texcache-fresh* (= (texcache-hash slot) old-hash))
             '(1 t))
      ;; 4. re-upload with the new bytes' hash, then a due recheck matches
      (texcache-set-image slot 43)
      (texcache-set-hash slot (center-fnv1a bytes))
      (texcache-uploaded slot)
      (texcache-find base #x18116 16 16 1 1 0 0 128 size)
      (texcache-recheck-hash slot size 3 (center-fnv1a bytes))
      (check "hash recheck match keeps entry clean"
             (list *texcache-fresh* (texcache-image slot) (= (texcache-hash slot) (center-fnv1a bytes)))
             '(0 43 t)))
    ;; 5. texcache-wrote bumps the counter for tracked writes (contrast with untracked centre write)
    (texcache-reset)
    (let* ((base2 #x20000000)
           (size2 (* 32 32))
           (slot2 (texcache-find base2 #x18116 32 32 1 1 0 0 256 size2)))
      (texcache-set-image slot2 100)
      (texcache-uploaded slot2)
      (texcache-wrote base2 64)
      (check "tracked write bumps counter"
             (list (texcache-now) (tcx-bumped c) (tcx-skipped c))
             '(2 1 0))))
  nil)

(center-main)
