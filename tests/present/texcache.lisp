;; The generic texture cache (src/core/gfx/texcache.lisp) with the Switch's GPU as the writer: entries by their key,
;; hits, the GPU engines' writes (MX-WROTE, defined again by src/sys/nx/gpudraw.lisp) that make an entry invalid, a
;; write beside it that does not, two pages that share a bucket, and the bound: one entry more than
;; +TEXCACHE-ENTRIES+ takes the first over and gives its image back.

(in-package :dev.gpu.nvgpu)

(host-wmem-reserve 39)

(defconstant +guest+ #x1000000000)
(maxwell-reset)
(gmmu-map 0 +guest+ #x100000 0)
(present::texcache-reset)

(defun find-tex (address format w h)
  (let ((i (present::texcache-find address format w h 1 1 10 2 (* 4 w) (* 4 w h))))
    (format t "find ~X ~Dx~D: entry ~D fresh ~D evicted ~D~%" address w h i present::*texcache-fresh*
            present::*texcache-evicted*)
    (when (= present::*texcache-fresh* 1)
      (present::texcache-set-image i (+ 100 i))
      (present::texcache-uploaded i))
    i))

;;; a 64 x 64 texture at GPU #x10000 (16 KiB: pages #x10 to #x13), then the same key again: a hit
(find-tex #x10000 #x18116 64 64)
(find-tex #x10000 #x18116 64 64)
;;; another format at the same address: another entry
(find-tex #x10000 #x18121 64 64)
;;; an engine's word at #x13FFC (the last page): both invalid; then a word at #x14000 (past it): still good
(mx-write32 #x13FFC 7)
(find-tex #x10000 #x18116 64 64)
(mx-write32 #x14000 7)
(find-tex #x10000 #x18116 64 64)
;;; a byte at #x1010000: page #x1010, the bucket of page #x10 (4096 buckets): invalid, an upload too many
(gmmu-map #x1000000 +guest+ #x100000 0)
(mx-write8 #x1010000 1)
(find-tex #x10000 #x18116 64 64)
;;; a write to an unmapped page goes to no texture
(mx-write32 #x2000000000 1)
(find-tex #x10000 #x18116 64 64)
;;; fill the remaining slots, then two textures more: entries 0 and 1 taken over, their images 100 and 101 given back
(defun small-at (k) (+ #x200000 (* k #x1000)))
(dotimes (k (- (present::+texcache-entries+) 2))
  (present::texcache-find (small-at k) #x18116 16 16 1 1 10 2 64 1024))
(find-tex (small-at (- (present::+texcache-entries+) 2)) #x18116 16 16)
(find-tex (small-at (- (present::+texcache-entries+) 1)) #x18116 16 16)
(find-tex #x10000 #x18116 64 64)
(present::texcache-say)
