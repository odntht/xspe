;;;; input3d.lisp - the vertex input of a graphics state as the methods of an NVIDIA card's 3D class.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The way from a console's registers to the state is MX-DERIVE-INPUT (draw.lisp); this is the way back, for a host.
;;;;
;;;;   (define-mx-vertex-key NAME ENGINE)    the function (NAME code): the class's own format, as MX-VERTEX-TEXFMT's key, for
;;;;                                         a vertex attribute of any machine's texel format CODE; 0: the card cannot read
;;;;                                         it as it lies in memory, and the vertices have to be written anew
;;;;   (mx-input-refusal (ENGINE GFX KEY))   why the card cannot take GFX's vertex input: 0 it can, 1 a format, 2 a stride,
;;;;                                         3 an attribute's place in its vertex, 4 more attributes than the state's streams
;;;;   (mx-input-methods (ENGINE GFX KEY ZEROS :stream (s FORM) :index FORM) head word)
;;;;                                         the streams, the attributes, the index buffer and the restart. FORM is an
;;;;                                         address of the card's (default: the state's BUFFER and OFFSET). HEAD and WORD as
;;;;                                         MX-STATE-METHODS has them. -> 0, or MX-INPUT-REFUSAL's reason, and then no
;;;;                                         method is sent: an attribute whose format the card lacks is never one switched off
;;;;   (mx-input-refusal-name WHY)           the reason in words
;;;;
;;;; A card reads no further than a stream's end: what lies behind it comes from ZEROS, the address of 16 bytes of 0 or more
;;;; (SET_VERTEX_STREAM_SUBSTITUTE). Without them a GTX 1050 and a GTX 1060 read address 0 there, and the channel is lost
;;;; (tests/hostisa/nvrm/input3d.lisp).
;;;; Pascal's table has a stream's last byte, Ampere's its size: the class's own table says which.

(in-package :dev.gpu.nvgpu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mx-has-method (engine name)
    (and (gethash (mx-key engine name) *mx-class-methods*) t))

  (defun mx-vertex-hosts (engine)
    "ENGINE's vertex formats as the formats of a host: texel formats that are in no register of the core's"
    (loop for (size kind swap key words) in (mx-vertex-formats engine)
          collect (core::make-texfmt :name (format nil "~A-~A~:[~;-SWAP~]" size kind swap) :code key :words words
                                     :block (list 1 1 (/ (reduce #'+ (mapcar #'first words)) 8))
                                     :channels (core::texfmt-default-channels words) :host t)))

  (defun mx-vertex-plans (engine)
    "((code . key) ...): each guest format of a vertex attribute that a format of ENGINE reads as it lies in memory"
    (let ((hosts (mx-vertex-hosts engine)))
      (loop for g in core::*texfmts*
            for plan = (and (not (core::tf-host g)) (member :vertex (core::tf-usage g)) (not (core::tf-codec g))
                            (core::texfmt-select g (remove (core::texfmt-block-bytes g) hosts :key #'core::texfmt-block-bytes :test #'/=)
                                                 :swizzle nil))
            when (and plan (eq (getf plan :transform) :copy))
              collect (cons (core::tf-code g) (core::tf-code (getf plan :host)))))))

(defmacro define-mx-vertex-key (name engine)
  (let ((by-key nil))
    (loop for (code . key) in (mx-vertex-plans engine)
          do (let ((e (assoc key by-key))) (if e (push code (cdr e)) (push (list key code) by-key))))
    `(defun ,name (code)
       "the card's own format of a vertex attribute of the texel format CODE, 0 when it has none"
       (declare (type (unsigned-byte 32) code))
       (case code
         ,@(loop for (key . codes) in (sort by-key #'< :key #'first) collect `(,(sort (copy-list codes) #'<) ,key))
         (otherwise 0)))))

(defmacro mx-input-refusal ((engine gfx key))
  (flet ((most (m f) (destructuring-bind (hi lo &rest v) (rest (mx-field-find engine m f)) (declare (ignore v)) (- (ash 1 (+ 1 (- hi lo))) 1))))
    `(let ((why 0))
       (declare (type (unsigned-byte 32) why))
       (dotimes (i 16)
         (when (= (gfx-ref ,gfx vertex-attribute i enable) 1)
           (cond ((= (,key (gfx-ref ,gfx vertex-attribute i format)) 0) (setq why 1))
                 ((> (gfx-ref ,gfx vertex-attribute i offset) ,(most 'set-vertex-attribute-a 'offset)) (setq why 3))
                 ((>= (gfx-ref ,gfx vertex-attribute i binding) 16) (setq why 4)))))
       (dotimes (i 16)
         (when (= (gfx-ref ,gfx vertex-attribute (+ i 16) enable) 1) (setq why 4))
         (when (and (< i (gfx-ref ,gfx vertex-binding count))
                    (> (gfx-ref ,gfx vertex-binding i stride) ,(most 'set-vertex-stream-a-format 'stride)))
           (setq why 2)))
       why)))

(defun mx-input-refusal-name (why)
  "MX-INPUT-REFUSAL's reason in words"
  (declare (type (unsigned-byte 32) why))
  (case why
    (0 "none")
    (1 "a vertex attribute's format is none of the card's")
    (2 "a vertex stream's stride is too large")
    (3 "a vertex attribute lies too far into its vertex")
    (t "more vertex attributes or streams than 16")))

(defmacro mx-input-methods ((engine gfx key zeros &key (stream `(s (wrap 64 (+ (gfx-ref ,gfx vertex-buffer s buffer) (gfx-ref ,gfx vertex-buffer s offset)))))
                                             (index `(wrap 64 (+ (gfx-ref ,gfx index buffer) (gfx-ref ,gfx index offset)))))
                            head word)
  (let ((sized (mx-has-method engine 'set-vertex-stream-size-a)))
    (labels ((at (m) (mx-method-index engine m)) (stride (m) (first (second (mx-method-find engine m))))
             (lo (m f) (third (mx-field-find engine m f)))
             (follow (&rest names)
               (loop for m in (rest names) for k from 1
                     unless (= (at m) (+ (at (first names)) k)) do (error "~A does not follow ~A" m (first names))))
             (address (form) `((,word (logand (wrap 32 (ash ,form -32)) #xFF)) (,word (wrap 32 ,form))))
             ;; an empty one ends before it begins
             (end (start size) (if sized size `(wrap 64 (- (+ ,start ,size) 1)))))
      (let ((end-of-stream (if sized 'set-vertex-stream-size-a 'set-vertex-stream-limit-a-a))
            (end-of-index (if sized 'set-index-buffer-size-a 'set-index-buffer-c)))
        (follow 'set-vertex-stream-a-format 'set-vertex-stream-a-location-a 'set-vertex-stream-a-location-b 'set-vertex-stream-a-frequency)
        (follow end-of-stream (if sized 'set-vertex-stream-size-b 'set-vertex-stream-limit-a-b))
        (follow end-of-index (if sized 'set-index-buffer-size-b 'set-index-buffer-d))
        (follow 'set-index-buffer-a 'set-index-buffer-b)
        (follow 'set-da-primitive-restart 'set-da-primitive-restart-index)
        (follow 'set-vertex-stream-substitute-a 'set-vertex-stream-substitute-b)
        (unless (and (= (stride 'set-vertex-attribute-a) 1) (= (stride 'set-vertex-stream-instance-a) 1)
                     (= (at 'set-vertex-attribute-b) (+ (at 'set-vertex-attribute-a) 16)))
          (error "the attributes, or the streams' instance switches, are not one after the other"))
        `(let ((why (mx-input-refusal (,engine ,gfx ,key))))
           (declare (type (unsigned-byte 32) why))
           (when (= why 0)
           (let ((zeros ,zeros))
             (declare (type (unsigned-byte 64) zeros))
             (,head ,(at 'set-vertex-stream-substitute-a) 2)
             ,@(address 'zeros))
           (dotimes (,(first stream) 16)
             (let* ((start ,(second stream)) (size (gfx-ref ,gfx vertex-buffer ,(first stream) size))
                    ;; a stream that begins at 0 and has no bytes is none: its end would be the last byte of all
                    (on (if (and (< ,(first stream) (gfx-ref ,gfx vertex-binding count)) (/= (logior start size) 0)) 1 0)))
               (declare (type (unsigned-byte 64) start size) (type (unsigned-byte 32) on))
               (,head (+ ,(at 'set-vertex-stream-a-format) (* ,(first stream) ,(stride 'set-vertex-stream-a-format))) 4)
               (,word (if (= on 1) (logior (logand (gfx-ref ,gfx vertex-binding ,(first stream) stride) #xFFF)
                                           ,(ash 1 (lo 'set-vertex-stream-a-format 'enable)))
                          0))
               ,@(address 'start)
               (,word (gfx-ref ,gfx vertex-binding ,(first stream) divisor))
               (when (= on 1)
                 (let ((end ,(end 'start 'size)))
                   (declare (type (unsigned-byte 64) end))
                   (,head (+ ,(at end-of-stream) (* ,(first stream) ,(stride end-of-stream))) 2)
                   ,@(address 'end)))))
           (,head ,(at 'set-vertex-stream-instance-a) 16)
           (dotimes (s 16) (,word (if (= (gfx-ref ,gfx vertex-binding s input-rate) (gfx-code input-rate instance)) 1 0)))
           (,head ,(at 'set-vertex-attribute-a) 32)
           (dotimes (i 32)
             (let ((key (if (and (< i 16) (= (gfx-ref ,gfx vertex-attribute i enable) 1)) (,key (gfx-ref ,gfx vertex-attribute i format)) 0)))
               (declare (type (unsigned-byte 32) key))
               ;; one that is off is (0 0 0 1)
               (,word (if (= key 0)
                          (mxw ,engine set-vertex-attribute-a (source inactive) (component-bit-widths r32-g32-b32-a32) (numerical-type num-float))
                          (logior (logand (gfx-ref ,gfx vertex-attribute i binding) 15)
                                  (ash (logand (gfx-ref ,gfx vertex-attribute i offset) #x3FFF) ,(lo 'set-vertex-attribute-a 'offset))
                                  (ash (logand key 63) ,(lo 'set-vertex-attribute-a 'component-bit-widths))
                                  (ash (ldb (byte 3 6) key) ,(lo 'set-vertex-attribute-a 'numerical-type))
                                  (ash (ldb (byte 1 9) key) ,(lo 'set-vertex-attribute-a 'swap-r-and-b)))))))
           (let* ((start ,index) (size (gfx-ref ,gfx index size)))
             (declare (type (unsigned-byte 64) start size))
             (,head ,(at 'set-index-buffer-a) 2)
             ,@(address 'start)
             (unless (= (logior start size) 0)
               (let ((end ,(end 'start 'size)))
                 (declare (type (unsigned-byte 64) end))
                 (,head ,(at end-of-index) 2)
                 ,@(address 'end)))
             (,head ,(at 'set-index-buffer-e) 1)
             (,word (cond ((= (gfx-ref ,gfx index type) (gfx-code index-type uint8)) (mxw ,engine set-index-buffer-e (index-size one-byte)))
                          ((= (gfx-ref ,gfx index type) (gfx-code index-type uint16)) (mxw ,engine set-index-buffer-e (index-size two-bytes)))
                          (t (mxw ,engine set-index-buffer-e (index-size four-bytes))))))
           (,head ,(at 'set-da-primitive-restart) 2)
           (,word (gfx-ref ,gfx primitive restart))
           (,word (gfx-ref ,gfx primitive restart-index)))
           why)))))
