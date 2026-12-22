;;;; registry.lisp - the Vulkan registry as compile-time tables.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; gen/*.lisp (generated from vk.xml by tools/isagen/vk.lisp) are calls to the macros
;;;; below, one per constant block, enum, type, struct, command and dynamic
;;;; state. Each call registers its entry at compile time and expands to
;;;; nothing at run time: the registry is compile-time data for the layouts
;;;; (layout.lisp), the semantics (defvk.lisp, sem.lisp) and the emitter
;;;; (emit.lisp), which turn names into values, sizes and offsets while they
;;;; expand.
;;;;
;;;; Names are the registry's ("VkViewport", "VK_COMPARE_OP_LESS",
;;;; "minDepth") and are looked up without case and without hyphens, so a
;;;; symbol works where it reads as one: VkViewport, VK_COMPARE_OP_LESS,
;;;; :min-depth.

(in-package :isa.vk)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defstruct (vk-type (:conc-name vkt-))
    name           ; "VkViewport"
    kind           ; :struct :union :enum :bitmask :flags :handle :basetype :funcpointer :alias
    base           ; :basetype the C type; :flags and :bitmask the width; :handle the kind;
                   ; :alias the type it names
    bits           ; :flags the FlagBits type, or nil
    parent         ; :handle the parent handle type
    members        ; :struct, :union a list of vk-member
    values         ; :enum, :bitmask ((name . value) ...) in registry order, aliases resolved
    stype          ; :struct the VK_STRUCTURE_TYPE_ name of its sType, or nil
    extends        ; :struct the structs whose pNext chain it may join
    returned       ; :struct only ever written by Vulkan
    in             ; the feature or extension that brought it in
    layout)        ; cached (size align offsets), see layout.lisp

  (defstruct (vk-member (:conc-name vkm-))
    name type const (ptr 0) array bits len optional optional-count sync)

  (defstruct (vk-command (:conc-name vkc-))
    name result params in queues pass levels tasks success errors
    insn)          ; its DEFINSN in the ISA vk (an INSN-INFO), or nil

  (defvar *vk-types* (make-hash-table :test 'equal) "key -> vk-type")
  (defvar *vk-type-list* nil "every type, newest first")
  (defvar *vk-values* (make-hash-table :test 'equal) "key of an enumerant or constant -> (value . type-name)")
  (defvar *vk-commands* (make-hash-table :test 'equal) "key -> vk-command (an alias maps to its target)")
  (defvar *vk-command-list* nil "every command, newest first")
  (defvar *vk-formats* nil
    "((\"VK_FORMAT_X\" :class c :block-size b :texels n :extent e :packed p :compressed c :chroma c
       :components ((\"R\" bits \"UNORM\" plane) ...)) ...), in registry order")
  (defvar *vk-format-support* nil
    "\"VK_FORMAT_X\" -> (feature ...) of the build's GPU model (support/<model>.lisp), :model -> its name")
  (defvar *vk-dynamic-states* nil
    "((name :substate s :rasterization r :conditions c :commands ((cmd dynamic-state pipeline-only) ...)) ...)")

  (defun vk-key (name)
    "The lookup key of a registry name: upper case, no hyphens"
    (remove #\- (string-upcase (if (symbolp name) (symbol-name name) name))))

  (defun vk-find-type (name &optional (errorp t))
    "the vk-type of NAME, aliases followed"
    (let ((ty (gethash (vk-key name) *vk-types*)))
      (loop while (and ty (eq (vkt-kind ty) :alias))
            do (setq ty (gethash (vk-key (vkt-base ty)) *vk-types*)))
      (or ty (and errorp (error "unknown Vulkan type ~A" name)))))

  (defun vk-find-command (name &optional (errorp t))
    (or (gethash (vk-key name) *vk-commands*)
        (and errorp (error "unknown Vulkan command ~A" name))))

  (defun vk-find-value (name &optional (errorp t))
    "-> the value of an enumerant or API constant, and the name of its type"
    (let ((v (gethash (vk-key name) *vk-values*)))
      (cond (v (values (car v) (cdr v)))
            (errorp (error "unknown Vulkan value ~A" name))
            (t nil))))

  (defun vk-find-member (ty name &optional (errorp t))
    (let ((ty (if (vk-type-p ty) ty (vk-find-type ty))) (key (vk-key name)))
      (or (find key (vkt-members ty) :key (lambda (m) (vk-key (vkm-name m))) :test #'string=)
          (and errorp (error "~A has no member ~A" (vkt-name ty) name)))))

  (defun vk-add-type (ty)
    (setf (gethash (vk-key (vkt-name ty)) *vk-types*) ty)
    (push ty *vk-type-list*)
    ty)

  (defun vk-add-values (type-name entries)
    "Register ((name value) or (name :alias other)) entries -> ((name . value) ...)"
    (let ((out nil))
      (dolist (e entries (nreverse out))
        (let ((v (if (eq (second e) :alias)
                     (or (cdr (assoc (third e) out :test #'string=))
                         (vk-find-value (third e)))
                     (second e))))
          (setf (gethash (vk-key (first e)) *vk-values*) (cons v type-name))
          (push (cons (first e) v) out)))))

  (defun vk-parse-member (m)
    (let ((o (cddr m)))
      (make-vk-member :name (first m) :type (second m)
                      :const (and (member :const o) t) :ptr (or (getf* o :ptr) 0)
                      :array (getf* o :array) :bits (getf* o :bits) :len (getf* o :len)
                      :optional (and (member :optional o) t)
                      :optional-count (and (member :optional-count o) t)
                      :sync (and (member :sync o) t))))

  (defun getf* (list key)
    "GETF on a list mixing flags (:const) and key value pairs (:ptr 1)"
    (let ((tail (member key list)))
      (and tail (second tail)))))

(defmacro vk-constants (&rest entries)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-values "API Constants" ',entries)
     nil))

(defmacro vk-enum (name &rest entries)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :enum :base 32
                                :values (vk-add-values ,name ',entries)))
     nil))

(defmacro vk-bitmask (name width &rest entries)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :bitmask :base ,width
                                :values (vk-add-values ,name ',entries)))
     nil))

(defmacro vk-enum-type (name)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (unless (gethash (vk-key ,name) *vk-types*)
       (vk-add-type (make-vk-type :name ,name :kind :enum :base 32)))
     nil))

(defmacro vk-basetype (name &optional ctype)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :basetype :base ,ctype))
     nil))

(defmacro vk-handle (name kind &optional parent)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :handle :base ,kind :parent ,parent))
     nil))

(defmacro vk-flags (name width &optional bits)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :flags :base ,width :bits ,bits))
     nil))

(defmacro vk-funcpointer (name)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :funcpointer))
     nil))

(defmacro vk-alias (name target)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :alias :base ,target))
     nil))

(defmacro vk-struct (name options &rest members)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :struct
                                :members (mapcar #'vk-parse-member ',members)
                                :stype ,(getf* options :stype) :extends ',(getf* options :extends)
                                :returned ,(and (member :returned options) t)
                                :in ,(getf* options :in)))
     nil))

(defmacro vk-union (name options &rest members)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (vk-add-type (make-vk-type :name ,name :kind :union
                                :members (mapcar #'vk-parse-member ',members)
                                :returned ,(and (member :returned options) t)
                                :in ,(getf* options :in)))
     nil))

(defmacro vk-command (name result options &rest params)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (let* ((old (gethash (vk-key ,name) *vk-commands*))
            (c (make-vk-command :name ,name :result ,result
                                :params (mapcar #'vk-parse-member ',params)
                                :in ,(getf options :in) :queues ,(getf options :queues)
                                :pass ,(getf options :pass) :levels ,(getf options :levels)
                                :tasks ,(getf options :tasks) :success ,(getf options :success)
                                :errors ,(getf options :errors)
                                :insn (and old (vkc-insn old)))))
       (setf (gethash (vk-key ,name) *vk-commands*) c)
       (unless old (push c *vk-command-list*)))
     nil))

(defmacro vk-command-alias (name target)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setf (gethash (vk-key ,name) *vk-commands*) (vk-find-command ,target))
     nil))

(defmacro vk-dynamic-state (name options &rest commands)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *vk-dynamic-states*
           (append (remove ,name *vk-dynamic-states* :key #'car :test #'string=)
                   (list (list ,name :substate ,(getf options :substate)
                               :rasterization ,(getf options :rasterization)
                               :conditions ',(getf options :conditions)
                               :commands ',(mapcar (lambda (c)
                                                     (list (first c) (second c)
                                                           (and (member :pipeline-only c) t)))
                                                   commands)))))
     nil))

(defmacro vk-format (name options &rest components)
  "a format description of the registry's <formats> (gen/formats.lisp)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *vk-formats*
           (append (remove ,name *vk-formats* :key #'car :test #'string=)
                   (list (list ,name ,@(mapcar (lambda (x) (if (consp x) `',x x)) options)
                               :components ',(mapcar (lambda (c)
                                                       (list (first c) (second c) (third c)
                                                             (getf (cdddr c) :plane)))
                                                     components)))))
     nil))

(defmacro vk-format-support (model &rest formats)
  "the format features of a GPU model (support/<model>.lisp): :sampled :filter :compare :color
   :blend :depth :transfer-dst :transfer-src (optimal tiling), :vertex (buffer)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *vk-format-support* (make-hash-table :test 'equal))
     (dolist (f '(,@formats))
       (setf (gethash (car f) *vk-format-support*) (append (gethash (car f) *vk-format-support*) (cdr f))))
     (setf (gethash :model *vk-format-support*) ,model)
     nil))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vk-format-feature-p (name feature)
    "does the build's GPU model have FEATURE for format NAME (the registry's spelling)?"
    (and (not (driver-banned :format name)) *vk-format-support* (member feature (gethash name *vk-format-support*)) t)))

;; compile-time constants for run-time code

(defmacro vk-value (&rest names)
  "the value of an enumerant or API constant; several (bits) are ORed"
  (if (null (cdr names))
      (vk-find-value (car names))       ; may be a float (VK_LOD_CLAMP_NONE)
      (let ((v 0))
        (dolist (n names v)
          (setq v (logior v (vk-find-value n)))))))
