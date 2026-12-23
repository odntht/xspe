;;;; libcwide.lisp - libc_wide: 32-bit UTF-32 wide string, wide memory, character class, and integer parsing hooks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; After ScarletNX's src/nx/nn/libc_wide.c ([SCARLETNX]). *(UNVERIFIED)*
;;;;
;;;; Switch's wchar_t is 32-bit UCS-4/UTF-32 in guest memory, independent of
;;;; the host's wchar_t width (16-bit on Windows). Character classes and case
;;;; cover ASCII/C locale; wcstod/wcstof live in libcfp.lisp.

(in-package :os.horizon.nn)

(defmacro wc-class (wc expr)
  `(if (> ,wc 127)
       0
       (let ((c (wrap 32 ,wc)))
         (declare (type (unsigned-byte 32) c))
         (if ,expr 1 0))))

(defun wlower-code (wc)
  (declare (type (unsigned-byte 32) wc))
  (if (and (>= wc 65) (<= wc 90)) (+ wc 32) wc))

(defun wupper-code (wc)
  (declare (type (unsigned-byte 32) wc))
  (if (and (>= wc 97) (<= wc 122)) (- wc 32) wc))

(defhook libc-iswdigit "iswdigit"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (and (>= c 48) (<= c 57))))
(defhook libc-iswupper "iswupper"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (and (>= c 65) (<= c 90))))
(defhook libc-iswlower "iswlower"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (and (>= c 97) (<= c 122))))
(defhook libc-iswalpha "iswalpha"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (or (and (>= c 65) (<= c 90)) (and (>= c 97) (<= c 122)))))
(defhook libc-iswalnum "iswalnum"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (or (and (>= c 48) (<= c 57)) (and (>= c 65) (<= c 90)) (and (>= c 97) (<= c 122)))))
(defhook libc-iswxdigit "iswxdigit"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (or (and (>= c 48) (<= c 57)) (and (>= c 65) (<= c 70)) (and (>= c 97) (<= c 102)))))
(defhook libc-iswspace "iswspace"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (or (= c 32) (and (>= c 9) (<= c 13)))))
(defhook libc-iswgraph "iswgraph"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (and (>= c 33) (<= c 126))))
(defhook libc-iswprint "iswprint"
  :family libc-wide :ret :i32 :args ((wc :u32))
  :effects :none
  (wc-class wc (and (>= c 32) (<= c 126))))
(defhook libc-towlower "towlower"
  :family libc-wide :ret :u32 :args ((wc :u32))
  :effects :none
  (wlower-code wc))
(defhook libc-towupper "towupper"
  :family libc-wide :ret :u32 :args ((wc :u32))
  :effects :none
  (wupper-code wc))

(defun wcs-len (s)
  (declare (type (unsigned-byte 64) s))
  (let ((n 0))
    (declare (type (unsigned-byte 64) n))
    (loop while (/= (wr32 (+ s (* n 4))) 0) do (setq n (+ n 1)))
    n))

(defun wcs-in-set-p (wc set)
  (declare (type (unsigned-byte 32) wc) (type (unsigned-byte 64) set))
  (let ((p set) (hit nil))
    (declare (type (unsigned-byte 64) p))
    (loop
      (let ((c (wr32 p)))
        (declare (type (unsigned-byte 32) c))
        (when (= c 0) (return))
        (when (= c wc) (setq hit t) (return))
        (setq p (+ p 4))))
    hit))

(defun wcs-cmp-step (a b limit fold-p)
  (declare (type (unsigned-byte 64) a b limit) (type (unsigned-byte 8) fold-p))
  (let ((i 0))
    (declare (type (unsigned-byte 64) i))
    (loop while (< i limit) do
      (let ((x (wr32 (+ a (* i 4))))
            (y (wr32 (+ b (* i 4)))))
        (declare (type (unsigned-byte 32) x y))
        (when (/= fold-p 0)
          (setq x (wlower-code x) y (wlower-code y)))
        (cond ((/= x y) (return-from wcs-cmp-step (if (< x y) -1 1)))
              ((= x 0) (return-from wcs-cmp-step 0))))
      (setq i (+ i 1))))
  0)

(defhook libc-wcslen "wcslen"
  :family libc-wide :ret :u64 :args ((s :addr))
  :effects :none
  (wcs-len s))

(defhook libc-wcsnlen "wcsnlen"
  :family libc-wide :ret :u64 :args ((s :addr) (n :u64))
  :effects :none
  (let ((i 0))
    (declare (type (unsigned-byte 64) i))
    (loop while (and (< i n) (/= (wr32 (+ s (* i 4))) 0)) do (setq i (+ i 1)))
    i))

(defhook libc-wcscmp "wcscmp"
  :family libc-wide :ret :i32 :args ((a :addr) (b :addr))
  :effects :none
  (wcs-cmp-step a b #xFFFFFFFFFFFFFFFF 0))

(defhook libc-wcsncmp "wcsncmp"
  :family libc-wide :ret :i32 :args ((a :addr) (b :addr) (n :u64))
  :effects :none
  (wcs-cmp-step a b n 0))

(defhook libc-wcscasecmp "wcscasecmp"
  :family libc-wide :ret :i32 :args ((a :addr) (b :addr))
  :effects :none
  (wcs-cmp-step a b #xFFFFFFFFFFFFFFFF 1))

(defhook libc-wcscpy "wcscpy"
  :family libc-wide :ret :addr :args ((dst :addr) (src :addr))
  :effects ((:writes dst (:text32 src)) (:reads src (:text32 src)))
  (let ((i 0))
    (declare (type (unsigned-byte 64) i))
    (loop
      (let ((w (wr32 (+ src (* i 4)))))
        (declare (type (unsigned-byte 32) w))
        (ww32 (+ dst (* i 4)) w)
        (when (= w 0) (return))
        (setq i (+ i 1)))))
  dst)

(defhook libc-wcsncpy "wcsncpy"
  :family libc-wide :ret :addr :args ((dst :addr) (src :addr) (n :u64))
  :effects ((:writes dst (* n 4)) (:reads src (* n 4)))
  (let ((i 0))
    (declare (type (unsigned-byte 64) i))
    (loop while (< i n) do
      (let ((w (wr32 (+ src (* i 4)))))
        (declare (type (unsigned-byte 32) w))
        (ww32 (+ dst (* i 4)) w)
        (setq i (+ i 1))
        (when (= w 0)
          (loop while (< i n) do
            (ww32 (+ dst (* i 4)) 0)
            (setq i (+ i 1)))
          (return)))))
  dst)

(defhook libc-wcscat "wcscat"
  :family libc-wide :ret :addr :args ((dst :addr) (src :addr))
  :effects ((:writes dst (:text32 dst src)) (:reads dst (:text32 dst)) (:reads src (:text32 src)))
  (let ((end (+ dst (* (wcs-len dst) 4)))
        (i 0))
    (declare (type (unsigned-byte 64) end i))
    (loop
      (let ((w (wr32 (+ src (* i 4)))))
        (declare (type (unsigned-byte 32) w))
        (ww32 (+ end (* i 4)) w)
        (when (= w 0) (return))
        (setq i (+ i 1)))))
  dst)

(defhook libc-wcsncat "wcsncat"
  :family libc-wide :ret :addr :args ((dst :addr) (src :addr) (n :u64))
  :effects ((:writes dst (:text32 dst src)) (:reads dst (:text32 dst)) (:reads src (:text32 src)))
  (let ((end (+ dst (* (wcs-len dst) 4)))
        (i 0))
    (declare (type (unsigned-byte 64) end i))
    (loop while (< i n) do
      (let ((w (wr32 (+ src (* i 4)))))
        (declare (type (unsigned-byte 32) w))
        (when (= w 0) (return))
        (ww32 (+ end (* i 4)) w)
        (setq i (+ i 1))))
    (ww32 (+ end (* i 4)) 0))
  dst)

(defhook libc-wcschr "wcschr"
  :family libc-wide :ret :addr :args ((s :addr) (wc :u32))
  :effects :none
  (let ((p s) (found 0))
    (declare (type (unsigned-byte 64) p found))
    (loop
      (let ((w (wr32 p)))
        (declare (type (unsigned-byte 32) w))
        (when (= w wc) (setq found p) (return))
        (when (= w 0) (return))
        (setq p (+ p 4))))
    found))

(defhook libc-wcsrchr "wcsrchr"
  :family libc-wide :ret :addr :args ((s :addr) (wc :u32))
  :effects :none
  (let ((p s) (found 0))
    (declare (type (unsigned-byte 64) p found))
    (loop
      (let ((w (wr32 p)))
        (declare (type (unsigned-byte 32) w))
        (when (= w wc) (setq found p))
        (when (= w 0) (return))
        (setq p (+ p 4))))
    found))

(defhook libc-wcsstr "wcsstr"
  :family libc-wide :ret :addr :args ((s :addr) (sub :addr))
  :effects :none
  (if (= (wr32 sub) 0)
      s
      (let ((p s) (found 0))
        (declare (type (unsigned-byte 64) p found))
        (loop
          (let ((w (wr32 p)))
            (declare (type (unsigned-byte 32) w))
            (when (= w 0) (return))
            (when (= w (wr32 sub))
              (let ((j 0) (ok t))
                (declare (type (unsigned-byte 64) j))
                (loop
                  (let ((b (wr32 (+ sub (* j 4)))))
                    (declare (type (unsigned-byte 32) b))
                    (when (= b 0) (return))
                    (when (/= (wr32 (+ p (* j 4))) b)
                      (setq ok nil)
                      (return))
                    (setq j (+ j 1))))
                (when ok (setq found p) (return))))
            (setq p (+ p 4))))
        found)))

(defhook libc-wcstok "wcstok"
  :family libc-wide :ret :addr :args ((s :addr) (delim :addr) (save :addr))
  (let ((p (if (/= s 0) s (if (/= save 0) (wr64 save) 0))))
    (declare (type (unsigned-byte 64) p))
    (when (= p 0)
      (return-from hk/libc-wcstok 0))
    (loop while (and (/= (wr32 p) 0) (wcs-in-set-p (wr32 p) delim))
          do (setq p (+ p 4)))
    (if (= (wr32 p) 0)
        (progn (when (/= save 0) (ww64 save 0)) 0)
        (let ((tok p))
          (declare (type (unsigned-byte 64) tok))
          (loop while (and (/= (wr32 p) 0) (not (wcs-in-set-p (wr32 p) delim)))
                do (setq p (+ p 4)))
          (if (/= (wr32 p) 0)
              (progn (ww32 p 0) (when (/= save 0) (ww64 save (+ p 4))))
              (when (/= save 0) (ww64 save 0)))
          tok))))

(defhook libc-wmemchr "wmemchr"
  :family libc-wide :ret :addr :args ((s :addr) (wc :u32) (n :u64))
  :effects :none
  (dotimes (i n 0)
    (let ((p (+ s (* i 4))))
      (declare (type (unsigned-byte 64) p))
      (when (= (wr32 p) wc) (return p)))))

(defhook libc-wmemcmp "wmemcmp"
  :family libc-wide :ret :i32 :args ((a :addr) (b :addr) (n :u64))
  :effects :none
  (dotimes (i n 0)
    (let ((x (wr32 (+ a (* i 4))))
          (y (wr32 (+ b (* i 4)))))
      (declare (type (unsigned-byte 32) x y))
      (when (/= x y) (return (if (< x y) -1 1))))))

(defhook libc-wmemcpy "wmemcpy"
  :family libc-wide :ret :addr :args ((dst :addr) (src :addr) (n :u64))
  :effects ((:writes dst (* n 4)) (:reads src (* n 4)))
  (dotimes (i n)
    (ww32 (+ dst (* i 4)) (wr32 (+ src (* i 4)))))
  dst)

(defhook libc-wmemmove "wmemmove"
  :family libc-wide :ret :addr :args ((dst :addr) (src :addr) (n :u64))
  :effects ((:writes dst (* n 4)) (:reads src (* n 4)))
  (cond ((or (= n 0) (= dst src)) nil)
        ((< dst src)
         (dotimes (i n)
           (ww32 (+ dst (* i 4)) (wr32 (+ src (* i 4))))))
        (t
         (let ((i n))
           (declare (type (unsigned-byte 64) i))
           (loop while (> i 0) do
             (setq i (- i 1))
             (ww32 (+ dst (* i 4)) (wr32 (+ src (* i 4))))))))
  dst)

(defhook libc-wmemset "wmemset"
  :family libc-wide :ret :addr :args ((dst :addr) (wc :u32) (n :u64))
  :effects ((:writes dst (* n 4)))
  (dotimes (i n)
    (ww32 (+ dst (* i 4)) wc))
  dst)

(defhook libc-wcstol "wcstol"
  :family libc-wide :ret :i64 :args ((s :addr) (end :addr) (base :i32))
  :effects ((:writes end 8) (:reads s (:text32 s)))
  (num-strto-step cpu s end base 1 4))
(defhook libc-wcstoll "wcstoll"
  :family libc-wide :ret :i64 :args ((s :addr) (end :addr) (base :i32))
  :effects ((:writes end 8) (:reads s (:text32 s)))
  (num-strto-step cpu s end base 1 4))
(defhook libc-wcstoul "wcstoul"
  :family libc-wide :ret :u64 :args ((s :addr) (end :addr) (base :i32))
  :effects ((:writes end 8) (:reads s (:text32 s)))
  (num-strto-step cpu s end base 0 4))
(defhook libc-wcstoull "wcstoull"
  :family libc-wide :ret :u64 :args ((s :addr) (end :addr) (base :i32))
  :effects ((:writes end 8) (:reads s (:text32 s)))
  (num-strto-step cpu s end base 0 4))
