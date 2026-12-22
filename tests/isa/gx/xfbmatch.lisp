;;;; xfbmatch.lisp - a display copy a GPU host kept, matched to what the VI scans out (XFB-KEPT-MATCH-P, copy.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.gx)

(flet ((b (x) (if x 1 0)))
  (let ((top #x00100000)
        (bot #x00100500))
    ;; Standard 640x480 interlaced double-field match
    (format t "exact-df: ~D~%"
            (b (xfb-kept-match-p top 1280 640 480 top bot 2560 640 480 1)))
    ;; 608x448 EFB copy placed in 640x480 VI XFB (diff 32 > old 15-px cap)
    (format t "width-608-in-640: ~D~%"
            (b (xfb-kept-match-p top 1280 608 448 top bot 2560 640 480 1)))
    ;; Interlaced with BFBL == TFBL and 2x stride
    (format t "int-bfbl-same-2x: ~D~%"
            (b (xfb-kept-match-p top 1280 640 480 top top 2560 640 480 1)))
    ;; Interlaced with BFBL == 0 (pre-init) and 1x stride
    (format t "int-bfbl-zero-1x: ~D~%"
            (b (xfb-kept-match-p top 1280 640 480 top 0 1280 640 480 1)))
    ;; Progressive 1x stride
    (format t "prog-1x: ~D~%"
            (b (xfb-kept-match-p top 1280 640 480 top 0 1280 640 480 0)))
    ;; Rejects: wrong top, zero lines, tiny width, unrelated stride, wrong bottom
    (format t "reject: top=~D lines=~D w=~D stride=~D bot=~D~%"
            (b (xfb-kept-match-p top 1280 640 480 #x00200000 bot 2560 640 480 1))
            (b (xfb-kept-match-p top 0 640 480 top 0 0 640 480 0))
            (b (xfb-kept-match-p top 1280 160 480 top bot 2560 640 480 1))
            (b (xfb-kept-match-p top 1280 640 480 top bot 1920 640 480 1))
            (b (xfb-kept-match-p top 1280 640 480 top #x00100800 2560 640 480 1)))))
