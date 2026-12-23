;;;; fmtname.lisp - a format of the 3D class read from its name in NVIDIA's header: the words of a texel, each component's place and kind.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; fmtgfx.lisp says how a name is read, and registers what a console's GPU has as a guest's formats. A host's NVIDIA card
;;;; has the same vertex formats by the table of its own class (input3d.lisp).

(in-package :dev.gpu.nvgpu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mx-name-components (part)
    "the components of one part of a header's format name: ((letter type bits) ...), nil when it does not parse"
    (let ((i 0) (n (length part)) (out nil))
      (loop while (< i n)
            do (let ((letter (char part i)) (type nil) (start 0))
                 (unless (alpha-char-p letter) (return-from mx-name-components nil))
                 (incf i)
                 (when (and (< i n) (alpha-char-p (char part i)))
                   (setq type (char part i))
                   (incf i))
                 (setq start i)
                 (loop while (and (< i n) (digit-char-p (char part i))) do (incf i))
                 (when (= start i) (return-from mx-name-components nil))
                 (push (list letter type (parse-integer part :start start :end i)) out)))
      (nreverse out)))

  (defun mx-name-words (kind name &key vertex-kind swap)
    "the DEFTEXFMT words of format NAME of KIND (:color or :zeta; a vertex format is :color with VERTEX-KIND, the
     kind of every component, and SWAP, R and B exchanged), nil when the name has no description"
    (let* ((s (symbol-name name)) (parts nil) (pad 0))
      (when (search "--" s) (return-from mx-name-words nil))
      (loop for start = 0 then (1+ dash)
            for dash = (position #\- s :start start)
            do (push (subseq s start dash) parts)
            while dash)
      (labels ((channel (letter)
                 (if (eq kind :color)
                     (case letter (#\R (if swap 'b 'r)) (#\G 'g) (#\B (if swap 'r 'b)) (#\A 'a))
                     (case letter (#\Z 'd) (#\S 's))))
               (kind-of (channel type bits)
                 (cond ((eq channel 's) 'uint)
                       (vertex-kind (if (eq vertex-kind 'sfloat)
                                        (case bits ((16 32) 'sfloat) ((10 11) 'ufloat)
                                          (t (return-from mx-name-words nil)))
                                        vertex-kind))
                       ((eql type #\F) (if (>= bits 16) 'sfloat 'ufloat))
                       ((eq kind :zeta) 'unorm)
                       ((null type) 'unorm)
                       ((eql type #\N) 'snorm)
                       ((eql type #\S) 'sint)
                       ((eql type #\U) 'uint)
                       ((eql type #\L) 'srgb)
                       (t (return-from mx-name-words nil)))))
        (let* ((parsed (mapcar (lambda (part) (or (mx-name-components part) (return-from mx-name-words nil)))
                               (reverse parts)))
               (first (find-if (lambda (c) (channel (first c))) (apply #'append parsed)))
               (pad-kind (cond (vertex-kind 'uint)
                               ((and (eq kind :color) first)
                                (let ((k (kind-of 'r (second first) (third first)))) (if (eq k 'srgb) 'unorm k)))
                               (t 'uint))))
          (when (and vertex-kind (not (eq vertex-kind 'sfloat)) (some (lambda (c) (= (third c) 11)) (apply #'append parsed)))
            (return-from mx-name-words nil))        ; B10G11R11 is a float only
          (mapcar (lambda (cs)
                    (cons (reduce #'+ (mapcar #'third cs))
                          (mapcar (lambda (c)
                                    (destructuring-bind (letter type bits) c
                                      (let ((ch (channel letter)))
                                        (if ch
                                            (list ch bits (kind-of ch type bits))
                                            (list (intern (format nil "~C~D" letter (incf pad)) :dev.gpu.nvgpu) bits
                                                  pad-kind)))))
                                  cs)))
                  parsed)))))

  (defun mx-color-channels (words)
    "R G B A of a colour format's WORDS: each channel's field, 0 for a missing colour; A the first padding field
     when the format has no A, else 1"
    (let ((fields (apply #'append (mapcar #'cdr words))))
      (flet ((named (c) (let ((f (find c fields :key #'first))) (and f (first f)))))
        (list (or (named 'r) 0) (or (named 'g) 0) (or (named 'b) 0)
              (or (named 'a)
                  (let ((pad (find-if-not (lambda (f) (member (first f) '(r g b a))) fields))) (and pad (first pad)))
                  1)))))

  (defun mx-header-values (engine method field)
    "the ((name value) ...) of FIELD of METHOD"
    (cdddr (mx-field-find engine method field)))

  (defparameter *mx-vertex-kinds*
    '((num-snorm snorm) (num-unorm unorm) (num-sint sint) (num-uint uint) (num-uscaled uscaled)
      (num-sscaled sscaled) (num-float sfloat))
    "NUMERICAL_TYPE's values (by name) and the kind of a component")

  (defun mx-vertex-formats (engine)
    "((widths kind swap key words) ...) of every vertex format that ENGINE's class describes; KEY as MX-VERTEX-TEXFMT takes it"
    (loop for (size scode) in (mx-header-values engine 'set-vertex-attribute-a 'component-bit-widths)
          nconc (loop for (type tcode) in (mx-header-values engine 'set-vertex-attribute-a 'numerical-type)
                      for kind = (second (assoc (symbol-name type) *mx-vertex-kinds* :key #'symbol-name :test #'string=))
                      when kind
                        nconc (loop for swap in '(nil t)
                                    for words = (mx-name-words :color size :vertex-kind kind :swap swap)
                                    when (and words (or (not swap)
                                                        (let ((fs (apply #'append (mapcar #'cdr words))))
                                                          (and (assoc 'r fs) (assoc 'b fs)))))
                                      collect (list size kind swap (logior scode (ash tcode 6) (if swap #x200 0)) words))))))
