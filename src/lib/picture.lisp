;;;; picture.lisp - a machine's picture given pixel by pixel: its hash, and the picture shown through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine that knows its picture's size (width + 65536 x height, 0 for
;;;; none) and each pixel's value at X, Y defines with these
;;;;
;;;;   (DEFINE-PICTURE-HASH NAME SIZE (X Y) PIXEL)  NAME: a 64-bit FNV-1a hash
;;;;       of the pixels, row by row (what --frame-hash prints and the tests
;;;;       compare); PIXEL a value of up to 64 bits
;;;;   (DEFINE-PICTURE-SHOW NAME SIZE (X Y) PIXEL)  NAME: the picture through
;;;;       the presenter (src/present: present-picture, its pixels #xRRGGBBAA
;;;;       here), or black when it has no size or the presenter refuses it;
;;;;       only where the presenter is loaded (a machine's show.lisp)
;;;;   (PICTURE-FRAME-END FRAMES PRESENT-EVERY SHOW HASH-EVERY HASH SIZE)  at
;;;;       a frame's end: (SHOW) one frame in PRESENT-EVERY, and every
;;;;       HASH-EVERY frames (0: never) the line `frame F hash H size WxH'
;;;;       with (HASH)'s value (--frame-hash)
;;;;
;;;; SIZE and PIXEL are forms, PIXEL over X and Y. The N64, the PS1 and the
;;;; GameCube use them (src/sys/*/present.lisp, show.lisp); the PS1's frame
;;;; line also counts its draws, so it says its own.

(in-package :lib)

(defun rgb565-to-rgb888 (c)
  "widen a 16-bit RGB565 pixel C to #x00RRGGBB"
  (declare (type u16 c))
  (let* ((r5 (ldb (byte 5 11) c)) (g6 (ldb (byte 6 5) c)) (b5 (ldb (byte 5 0) c))
         (r8 (logior (ash r5 3) (ash r5 -2)))
         (g8 (logior (ash g6 2) (ash g6 -4)))
         (b8 (logior (ash b5 3) (ash b5 -2))))
    (declare (type u8 r5 g6 b5 r8 g8 b8))
    (logior (ash r8 16) (ash g8 8) b8)))

(defmacro define-picture-hash (name size (x y) pixel)
  (let ((s (gensym "S")) (w (gensym "W")) (h (gensym "H")) (w4 (gensym "W4")) (hash (gensym "HASH")))
    `(defun ,name ()
       (let* ((,s ,size) (,w (logand ,s #xFFFF)) (,h (ash ,s -16))
              (,w4 (logand ,w #xFFFFFFFC)) (,hash #xCBF29CE484222325))
         (declare (type u32 ,s ,w ,h ,w4) (type u64 ,hash))
         (dotimes (,y ,h ,hash)
           (let ((,x 0))
             (declare (type u32 ,x))
             (loop while (< ,x ,w4) do
               (setq ,hash (wrap 64 (* (logxor ,hash ,pixel) #x100000001B3)) ,x (+ ,x 1))
               (setq ,hash (wrap 64 (* (logxor ,hash ,pixel) #x100000001B3)) ,x (+ ,x 1))
               (setq ,hash (wrap 64 (* (logxor ,hash ,pixel) #x100000001B3)) ,x (+ ,x 1))
               (setq ,hash (wrap 64 (* (logxor ,hash ,pixel) #x100000001B3)) ,x (+ ,x 1)))
             (loop while (< ,x ,w) do
               (setq ,hash (wrap 64 (* (logxor ,hash ,pixel) #x100000001B3)) ,x (+ ,x 1)))))))))

;; With :ROWS (DEFINE-PICTURE-ROWS) and :NODES (its pixel's, XSPE_MACHINE_PIXELS) the graphics chip makes the picture from
;; the machine's own rules, and the processor's is shown when it does not
(defmacro define-picture-show (name size (x y) pixel &key nodes rows)
  (flet ((present (s)
           (or (and (find-package :present) (find-symbol s :present))
               (error "define-picture-show ~S: the presenter (~A) is not loaded" name s)))
         (named (suffix) (intern (format nil "~A-~A" name suffix) (symbol-package name))))
    (if rows
        `(progn
           (,(present "DEFINE-PIXEL-PICTURE") ,(named "CARD") :nodes ,nodes :rows ,rows)
           (define-picture-show ,(named "PROCESSOR") ,size (,x ,y) ,pixel)
           (defun ,name ()
             (when (= (,(named "CARD")) 0) (,(named "PROCESSOR")))
             nil))
        (let ((s (gensym "S")) (w (gensym "W")) (h (gensym "H")) (w4 (gensym "W4")) (row (gensym "ROW")))
          `(defun ,name ()
             (let* ((,s ,size) (,w (logand ,s #xFFFF)) (,h (ash ,s -16)))
               (declare (type u32 ,s ,w ,h))
               (if (or (= ,w 0) (= ,h 0) (/= (,(present "PRESENT-PICTURE") ,w ,h) 1))
                   (,(present "PRESENT-SHOW-BLACK"))
                   (let ((,w4 (logand ,w #xFFFFFFFC)) (,row 0))
                     (declare (type u32 ,w4 ,row))
                     (dotimes (,y ,h)
                       (let ((,x 0))
                         (declare (type u32 ,x))
                         (loop while (< ,x ,w4) do
                           ;; #xRRGGBBAA to R G B A bytes (#xAABBGGRR)
                           (,(present "PRESENT-PICTURE-PUT") (+ ,row ,x) (bswap 32 ,pixel))
                           (setq ,x (+ ,x 1))
                           (,(present "PRESENT-PICTURE-PUT") (+ ,row ,x) (bswap 32 ,pixel))
                           (setq ,x (+ ,x 1))
                           (,(present "PRESENT-PICTURE-PUT") (+ ,row ,x) (bswap 32 ,pixel))
                           (setq ,x (+ ,x 1))
                           (,(present "PRESENT-PICTURE-PUT") (+ ,row ,x) (bswap 32 ,pixel))
                           (setq ,x (+ ,x 1)))
                         (loop while (< ,x ,w) do
                           (,(present "PRESENT-PICTURE-PUT") (+ ,row ,x) (bswap 32 ,pixel))
                           (setq ,x (+ ,x 1))))
                       (setq ,row (+ ,row ,w)))
                     (,(present "PRESENT-SHOW")))))
             nil)))))

(defun picture-hash-rgba8-span (ea w h pitch)
  "64-bit FNV-1a hash of a W x H 32-bit LE pixel picture at guest EA (PITCH bytes/row), matching DEFINE-PICTURE-HASH
   over (mem-read 32 ... :le) with 4x unrolled sequential span reads."
  (declare (type u64 ea) (type u32 w h pitch))
  (let ((hash #xCBF29CE484222325)
        (w4 (logand w #xFFFFFFFC)))
    (declare (type u64 hash) (type u32 w4))
    (if (= pitch (* w 4))
        (let* ((total (* w h)) (n4 (logand total #xFFFFFFFC)) (i 0) (p ea))
          (declare (type u32 total n4 i) (type u64 p))
          (loop while (< i n4) do
            (let ((p0 (mem-read 32 p :le))
                  (p1 (mem-read 32 (wrap 64 (+ p 4)) :le))
                  (p2 (mem-read 32 (wrap 64 (+ p 8)) :le))
                  (p3 (mem-read 32 (wrap 64 (+ p 12)) :le)))
              (declare (type u32 p0 p1 p2 p3))
              (setq hash (wrap 64 (* (logxor hash p0) #x100000001B3)))
              (setq hash (wrap 64 (* (logxor hash p1) #x100000001B3)))
              (setq hash (wrap 64 (* (logxor hash p2) #x100000001B3)))
              (setq hash (wrap 64 (* (logxor hash p3) #x100000001B3))))
            (setq p (wrap 64 (+ p 16)) i (+ i 4)))
          (loop while (< i total) do
            (setq hash (wrap 64 (* (logxor hash (mem-read 32 p :le)) #x100000001B3)))
            (setq p (wrap 64 (+ p 4)) i (+ i 1))))
        (dotimes (y h)
          (let ((p (wrap 64 (+ ea (* (the u64 y) pitch)))) (x 0))
            (declare (type u64 p) (type u32 x))
            (loop while (< x w4) do
              (let ((p0 (mem-read 32 p :le))
                    (p1 (mem-read 32 (wrap 64 (+ p 4)) :le))
                    (p2 (mem-read 32 (wrap 64 (+ p 8)) :le))
                    (p3 (mem-read 32 (wrap 64 (+ p 12)) :le)))
                (declare (type u32 p0 p1 p2 p3))
                (setq hash (wrap 64 (* (logxor hash p0) #x100000001B3)))
                (setq hash (wrap 64 (* (logxor hash p1) #x100000001B3)))
                (setq hash (wrap 64 (* (logxor hash p2) #x100000001B3)))
                (setq hash (wrap 64 (* (logxor hash p3) #x100000001B3))))
              (setq p (wrap 64 (+ p 16)) x (+ x 4)))
            (loop while (< x w) do
              (setq hash (wrap 64 (* (logxor hash (mem-read 32 p :le)) #x100000001B3)))
              (setq p (wrap 64 (+ p 4)) x (+ x 1))))))
    hash))

(defun picture-blit-rgba8 (dst-ea src-ea w h dst-pitch src-pitch)
  "Bulk-blit a W x H 32-bit pixel rectangle from SRC-EA to DST-EA via 64-bit loads/stores."
  (declare (type u64 dst-ea src-ea) (type u32 w h dst-pitch src-pitch))
  (let ((row-bytes (* w 4)))
    (declare (type u32 row-bytes))
    (if (and (= dst-pitch row-bytes) (= src-pitch row-bytes))
        (let ((total (* w h)) (i 0) (s src-ea) (d dst-ea))
          (declare (type u32 total i) (type u64 s d))
          (let ((n4 (logand total #xFFFFFFFC)))
            (declare (type u32 n4))
            (loop while (< i n4) do
              (mem-write 64 d (mem-read 64 s))
              (mem-write 64 (wrap 64 (+ d 8)) (mem-read 64 (wrap 64 (+ s 8))))
              (setq s (wrap 64 (+ s 16)) d (wrap 64 (+ d 16)) i (+ i 4)))
            (loop while (< i total) do
              (mem-write 32 d (mem-read 32 s))
              (setq s (wrap 64 (+ s 4)) d (wrap 64 (+ d 4)) i (+ i 1)))))
        (let ((w4 (logand w #xFFFFFFFC)))
          (declare (type u32 w4))
          (dotimes (y h)
            (let ((s (wrap 64 (+ src-ea (* (the u64 y) src-pitch))))
                  (d (wrap 64 (+ dst-ea (* (the u64 y) dst-pitch))))
                  (x 0))
              (declare (type u64 s d) (type u32 x))
              (loop while (< x w4) do
                (mem-write 64 d (mem-read 64 s))
                (mem-write 64 (wrap 64 (+ d 8)) (mem-read 64 (wrap 64 (+ s 8))))
                (setq s (wrap 64 (+ s 16)) d (wrap 64 (+ d 16)) x (+ x 4)))
              (loop while (< x w) do
                (mem-write 32 d (mem-read 32 s))
                (setq s (wrap 64 (+ s 4)) d (wrap 64 (+ d 4)) x (+ x 1))))))))
  nil)

(defun picture-blit-rgb565-rgba8 (dst-ea src-ea w h dst-pitch src-pitch)
  "Bulk-blit a W x H 16-bit LE RGB565 picture at SRC-EA to 32-bit LE RGBA8888 at DST-EA via 64-bit SWAR."
  (declare (type u64 dst-ea src-ea) (type u32 w h dst-pitch src-pitch))
  (if (and (= src-pitch (* w 2)) (= dst-pitch (* w 4)))
      (texfmt-convert-rgb565-rgba8 src-ea dst-ea (* w h))
      (dotimes (y h)
        (texfmt-convert-rgb565-rgba8 (wrap 64 (+ src-ea (* (the u64 y) src-pitch)))
                                     (wrap 64 (+ dst-ea (* (the u64 y) dst-pitch)))
                                     w)))
  nil)

(defun picture-blit-rgba5551-rgba8 (dst-ea src-ea w h dst-pitch src-pitch)
  "Bulk-blit a W x H 16-bit LE RGBA5551 picture at SRC-EA to 32-bit LE RGBA8888 at DST-EA via 64-bit SWAR."
  (declare (type u64 dst-ea src-ea) (type u32 w h dst-pitch src-pitch))
  (if (and (= src-pitch (* w 2)) (= dst-pitch (* w 4)))
      (texfmt-convert-rgba5551-rgba8 src-ea dst-ea (* w h))
      (dotimes (y h)
        (texfmt-convert-rgba5551-rgba8 (wrap 64 (+ src-ea (* (the u64 y) src-pitch)))
                                       (wrap 64 (+ dst-ea (* (the u64 y) dst-pitch)))
                                       w)))
  nil)

(declaim (type u32 *picture-hash-due*) (type u64 *picture-hash-made*))
(defparameter *picture-hash-due* 0 "1 while a frame is shown whose hash is wanted")
(defparameter *picture-hash-made* 0
  "that hash, when the graphics chip made the picture and what showed it hashed the chip's own pixels; 0 when not")

(defmacro picture-frame-end (frames present-every show hash-every hash size)
  `(let ((due (and (/= ,hash-every 0) (= (mod ,frames ,hash-every) 0))))
     (setq *picture-hash-made* 0 *picture-hash-due* (if due 1 0))
     (when (= (mod ,frames ,present-every) 0)
       (,show))
     (setq *picture-hash-due* 0)
     (when due
       (let ((s ,size))
         (say 0 "frame " (udec ,frames) " hash " (hex (if (= *picture-hash-made* 0) (,hash) *picture-hash-made*) 16) " size "
              (udec (logand s #xFFFF)) "x" (udec (ash s -16)))))))
