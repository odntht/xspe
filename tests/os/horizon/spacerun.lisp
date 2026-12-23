;; A program's address space on a host whose processes have 39 bits of addresses themselves: lowered to C and run
;; under a limit of 2^39 bytes of address space (tests.cmake). With the build model of space37.lisp the space is
;; there, and each place that something lives in keeps what is written: the code, the regions' last pages, and the
;; kit's own windows, which end where the space ends. With no model the space is the console's 512 GiB, and the
;; reservation is refused by its size and the most that the host gives.
(in-package :os.horizon)

(defun place (what at)
  "the word written at AT read back, said with its place"
  (declare (type (unsigned-byte 64) at))
  (ww64 at (logxor at #x5A5A5A5A5A5A5A5A))
  (host-write-string what)
  (host-write-string " ")
  (host-write-hex at 10)
  (host-write-string (if (= (wr64 at) (logxor at #x5A5A5A5A5A5A5A5A)) " kept" " LOST"))
  (host-newline))

(define-entry main "main" ()
  (host-wmem-reserve +aspace-bits+)
  (host-write-string "bits ")
  (host-write-udec +aspace-bits+)
  (host-newline)
  (place "code" +code-base+)
  (place "alias region's end" (- (+ +alias-region-base+ +alias-region-size+) 8))
  (place "heap region's end" (- (+ +heap-region-base+ +heap-region-size+) 8))
  (place "stack region's end" (- (+ +stack-region-base+ +stack-region-size+) 8))
  (place "code region's end" (- +code-end+ 8))
  (place "allocator's window" +alloc-lo+)
  (place "allocator's window's end" (- +alloc-hi+ 8))
  (place "hooks" +hook-base+)
  (place "shared memory" +shm-base+)
  (place "space's end" (- +aspace-top+ 8)))
