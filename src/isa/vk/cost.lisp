;;;; cost.lisp - what Vulkan commands cost, and the cheapest way to make a state change.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every command has a cost class; *VK-COST-CLASSES* gives each class a
;;;; relative cost (the unit is one dynamic-state command recorded into a
;;;; command buffer). The numbers are rough, and meant to be tuned per
;;;; driver: *VK-COST-HOOK*, when set, is called as (hook command class
;;;; default) and returns the cost to use.
;;;;
;;;;   :dynamic   vkCmdSet*: a few words in the command buffer
;;;;   :bind      vertex, index and descriptor binds
;;;;   :draw      draws, clears, copies (actions)
;;;;   :pipeline  vkCmdBindPipeline: the GPU's whole state block reloads
;;;;   :pass      begin/end rendering: attachment loads, stores, barriers
;;;;   :create    vkCreateGraphicsPipelines: shader compilation, milliseconds
;;;;   :other     everything else
;;;;
;;;; A DEFINSN's (:cost class) wins; otherwise the class follows from the
;;;; registry: vkCmdBind* is :bind, a command of a dynamic state :dynamic,
;;;; vkCreate*Pipelines :create, a render pass begin/end :pass, a command
;;;; whose tasks include action :draw.
;;;;
;;;; VK-STATE-CHANGE-PLAN is the decision the RSX translation makes for each
;;;; state change: given the fields that change and the dynamic states of the
;;;; bound pipeline, the cheapest commands that make the change, or a
;;;; pipeline switch (and, if no cached pipeline has the new state, a
;;;; pipeline creation).

(in-package :isa.vk)

(defparameter *vk-cost-classes*
  '((:dynamic . 1) (:bind . 2) (:draw . 4) (:other . 4) (:pipeline . 25) (:pass . 60) (:create . 100000)))

(defvar *vk-cost-hook* nil "nil, or a function (command class default-cost) -> cost")

(defun vk-dynamic-command-p (name)
  (let ((key (vk-key name)))
    (some (lambda (d) (string= (vk-key (cdr d)) key)) (vk-dynamic-list))))

(defun vk-cost-class (name)
  (let* ((c (vk-find-command name)) (n (vkc-name c)) (tasks (or (vkc-tasks c) "")))
    (flet ((starts (prefix) (and (>= (length n) (length prefix)) (string= prefix (subseq n 0 (length prefix))))))
      (or (vk-fact c :cost)
          (cond ((string= n "vkCmdBindPipeline") :pipeline)
                ((starts "vkCmdBind") :bind)
                ((vk-dynamic-command-p n) :dynamic)
                ((and (starts "vkCreate") (search "Pipelines" n)) :create)
                ((or (starts "vkCmdBeginRender") (starts "vkCmdEndRender")) :pass)
                ((search "action" tasks) :draw)
                (t :other))))))

(defun vk-cost (name)
  "the relative cost of one call of command NAME"
  (let* ((class (vk-cost-class name))
         (default (or (cdr (assoc class *vk-cost-classes*)) 4)))
    (if *vk-cost-hook* (funcall *vk-cost-hook* (vkc-name (vk-find-command name)) class default) default)))

(defun vk-field-writers (group field)
  "the commands with semantics whose DEFINSN assigns (gs GROUP ... FIELD)"
  (let ((key (list (symbol-name group) (symbol-name field))) (out nil))
    (dolist (c *vk-command-list* (nreverse out))
      (when (member key (mapcar (lambda (w) (mapcar #'symbol-name w)) (vk-fact c :writes)) :test #'equal)
        (push (vkc-name c) out)))))

(defun vk-command-dynamic-state (name)
  "the VK_DYNAMIC_STATE_ that lets command NAME override a pipeline, or nil"
  (car (find (vk-key name) (vk-dynamic-list) :key (lambda (d) (vk-key (cdr d))) :test #'string=)))

;; Where a field that changes goes:
;;   a dynamic-state command   when the bound pipeline enables its state
;;   a plain state command     a command with no dynamic state (an
;;                             extension's, like vkCmdSetPrimitiveRestartIndexEXT),
;;                             when the device has it (:COMMANDS)
;;   a bind                    binding fields (buffers, sets)
;;   a pass restart            fields only vkCmdBeginRendering sets (the
;;                             attachments and the render area): end the
;;                             rendering and begin it again
;;   a pipeline                fields pipeline creation sets
;;   the shader key            fields no Vulkan object holds, outside the
;;                             vertex input (alpha test, shade model, point
;;                             size): they select the shaders, so a pipeline too
;;   the data                  such fields of the vertex input (a programmable
;;                             restart index): the vertex or index data is
;;                             converted when it is uploaded

(defun vk-pipeline-field-p (gf)
  "does pipeline creation set field GF (group field)?"
  (member (mapcar #'symbol-name gf) (mapcar (lambda (w) (mapcar #'symbol-name w)) *vk-pipeline-writes*)
          :test #'equal))

(defun vk-state-command-p (name)
  "a state command outside every dynamic state (it never interacts with a pipeline)?"
  (and (not (vk-command-dynamic-state name))
       (member (vk-cost-class name) '(:other :dynamic))
       (search "state" (or (vkc-tasks (vk-find-command name)) ""))))

(defun vk-state-change-plan (fields &key dynamic (pipeline-cached t) commands)
  "FIELDS: ((group field) ...) that change; DYNAMIC: the VK_DYNAMIC_STATE_
   names the bound pipeline enables; PIPELINE-CACHED: whether a pipeline
   with the new baked state exists; COMMANDS: the state commands outside
   dynamic states the device has (extensions). -> (:cost n :commands
   (names...) :pipeline nil, :switch or :create :pass nil or :restart
   :shader-key (fields) :data (fields)). Each field goes to its cheapest
   allowed writer; a baked field that no enabled dynamic state covers
   needs a pipeline switch."
  (let ((commands-out nil) (pipeline nil) (pass nil) (shader-key nil) (data nil))
    (dolist (gf fields)
      (let* ((f (gfx-find-field (first gf) (second gf)))
             (all (vk-field-writers (first gf) (second gf)))
             (writers (remove-if-not
                       (lambda (c)
                         (and (not (member (vk-cost-class c) '(:pipeline :create :pass)))
                              (or (gff-binding f)
                                  (let ((d (vk-command-dynamic-state c)))
                                    (if d
                                        (member d dynamic :test #'string-equal)
                                        (and (vk-state-command-p c)
                                             (member c commands :test #'string-equal)))))))
                       all))
             (best (car (stable-sort (copy-list writers) #'< :key #'vk-cost)))
             (pipeline-needed (if pipeline-cached :switch :create)))
        (cond (best
               (unless (some (lambda (w) (member w commands-out :test #'string=)) writers) ; already chosen
                 (push best commands-out)))
              ((and all (every (lambda (c) (eq (vk-cost-class c) :pass)) all))
               (setq pass :restart))
              ((vk-pipeline-field-p gf)
               (setq pipeline pipeline-needed))
              ((eq (gff-part f) :vertex-input)
               (push gf data))
              (t
               (push gf shader-key)
               (setq pipeline pipeline-needed)))))
    (setq commands-out (nreverse commands-out))
    (list :cost (+ (reduce #'+ (mapcar #'vk-cost commands-out) :initial-value 0)
                   (case pipeline
                     (:switch (vk-cost "vkCmdBindPipeline"))
                     (:create (+ (vk-cost "vkCmdBindPipeline") (vk-cost "vkCreateGraphicsPipelines")))
                     (t 0))
                   (if pass (+ (vk-cost "vkCmdEndRendering") (vk-cost "vkCmdBeginRendering")) 0))
          :commands commands-out :pipeline pipeline :pass pass
          :shader-key (nreverse shader-key) :data (nreverse data))))

;;; ---- operations ------------------------------------------------------------------------------------
;;;
;;; The graphics machine's operations (DEFGFXOP: draw, clear, flip...) are
;;; matched to the commands whose DEFINSN calls them: vkCmdDraw is
;;; (gfx-draw gfx direct vertex-count instance-count first-vertex 0
;;; first-instance), so it makes a draw whose kind is direct and whose
;;; vertex offset is 0, the rest given by its parameters. VK-OP-PLAN picks
;;; the cheapest command that makes a given operation; an operation no
;;; command makes (flip) is the presenter's own, at run time.

(defun vk-op-constant (form)
  "FORM's value when it is a constant (a number, a GFX-CODE), else :free"
  (cond ((numberp form) form)
        ((and (consp form) (eq (car form) 'gfx-code)) (gfx-enum-code (second form) (third form)))
        (t :free)))

(defun vk-op-calls (op body)
  "the calls of operation OP in BODY: each its argument forms (the state's left out)"
  (let ((fn (gop-fn op)) (out nil))
    (labels ((walk (x)
               (when (consp x)
                 (when (eq (car x) fn) (push (cddr x) out))
                 (mapc #'walk x))))
      (walk body))
    (nreverse out)))

(defun vk-op-commands (name)
  "the commands that make operation NAME: ((command (param value ...)) ...), each call of the
   operation in a command's DEFINSN, with the parameters it fixes (constants) and their values"
  (let ((op (gfx-op name)) (out nil))
    (dolist (c *vk-command-list* (nreverse out))
      (when (vkc-insn c)
        (dolist (args (vk-op-calls op (insn-body (vkc-insn c))))
          (push (list (vkc-name c)
                      (loop for p in (gop-params op) for a in args
                            for v = (vk-op-constant a)
                            unless (eq v :free) append (list (intern (symbol-name (first p)) :keyword) v)))
                out))))))

(defparameter *vk-format-op-uses*
  '(("TEXEL" :texture :shadow) ("VERTEX-ELEMENT" :vertex) ("WRITE-BACK" :color :depth))
  "the format primitives (src/isa/vk/format.lisp) and the plan uses each is matched for")

(defun vk-format-op-plan (name format use)
  "the host plan of format primitive NAME for guest FORMAT (a code) and USE (its first by default)"
  (let* ((uses (cdr (assoc (symbol-name name) *vk-format-op-uses* :test #'string=)))
         (use (or use (first uses)))
         (g (texfmt-find format nil)))
    (unless (member use uses)
      (error "~A is matched for ~{~S~^ and ~}, not ~S" name uses use))
    (let ((p (and g (vk-plan g use))))
      (if p
          (list :op name :format format :use use :host (tf-name (getf p :host)) :transform (getf p :transform)
                :cost (texfmt-cost p))
          (list :op name :format format :use use :host nil)))))

(defun vk-command-inputs (name)
  "the commands that make the objects command NAME's parameters name (its DEFINSN's :inputs)"
  (vk-fact name :inputs))

(defun vk-plan-cost (name)
  "what making an operation with command NAME costs: the command, and the commands that make its inputs"
  (+ (vk-cost name) (reduce #'+ (mapcar #'vk-cost (vk-command-inputs name)) :initial-value 0)))

(defun vk-command-requires (name)
  "the extensions command NAME, or one of its inputs, needs: those of its registry entry
   (\"VK_KHR_push_descriptor\"), none for a core command"
  (remove-duplicates
   (loop for c in (cons name (vk-command-inputs name))
         append (remove-if-not (lambda (e) (and (> (length e) 3) (string= "VK_" e :end2 3)
                                                (not (search "_VERSION_" e))))
                               (vk-split-list (or (vkc-in (vk-find-command c)) ""))))
   :test #'string=))

(defun vk-split-list (text)
  "\"a,b+c\" -> (\"a\" \"b\" \"c\")"
  (let ((out nil) (start 0))
    (dotimes (i (1+ (length text)) (nreverse (remove "" out :test #'string=)))
      (when (or (= i (length text)) (member (char text i) '(#\, #\+ #\( #\))))
        (push (subseq text start i) out)
        (setq start (1+ i))))))

(defun vk-op-plans (name &rest values)
  "every command that makes operation NAME with the parameter VALUES given (:param value ...),
   cheapest first: ((:op name :command c :cost n :fixes (...) :requires (extension ...)) ...).
   The cost holds the commands that make the command's inputs (VK-PLAN-COST)"
  (let ((out nil))
    (dolist (m (vk-op-commands name))
      (when (loop for (k v) on values by #'cddr
                  always (let ((fixed (getf (second m) k :free))) (or (eq fixed :free) (eql fixed v))))
        (unless (find (first m) out :key (lambda (p) (getf p :command)) :test #'string=)
          (push (list :op name :command (first m) :cost (vk-plan-cost (first m)) :fixes (second m)
                      :requires (vk-command-requires (first m)))
                out))))
    (stable-sort (nreverse out) #'< :key (lambda (p) (getf p :cost)))))

(defun vk-op-plan (name &rest values)
  "the cheapest command that makes operation NAME with the parameter VALUES given
   (:param value ...): one that fixes none of them otherwise. -> (:op name :command c
   :cost n :fixes (...) :requires (...)), or (:op name :command nil :host :presenter) when
   no command makes it: the presenter's run time does. A format primitive (texel,
   vertex-element, write-back: :format code [:use u]) is matched by the format plans
   (VK-FORMAT-OP-PLAN). :WITHOUT (command or extension ...) leaves out the commands a
   device has not, or that need such an extension"
  (when (assoc (symbol-name name) *vk-format-op-uses* :test #'string=)
    (return-from vk-op-plan (vk-format-op-plan name (getf values :format) (getf values :use))))
  (let* ((without (getf values :without))
         (values (loop for (k v) on values by #'cddr unless (eq k :without) append (list k v)))
         (best (find-if (lambda (p)
                          (not (or (member (getf p :command) without :test #'string=)
                                   (intersection (getf p :requires) without :test #'string=))))
                        (apply #'vk-op-plans name values))))
    (or best (list :op name :command nil :host :presenter))))

;;; ---- the plan at run time ---------------------------------------------------------------------------
;;;
;;; A device has some commands and extensions, and its driver table (the presenter's) can turn
;;; some off. VK-OP-CASE makes an operation with the cheapest of its plans the device takes: the
;;; plans are ranked when the kit is built (VK-OP-PLANS), and each is tried in that order, as the
;;; device has the command and the extensions it needs (VK-ON: the presenter answers at run time).
;;; Each clause is (\"vkCommand\" form): the form that records the command (and its inputs). A
;;; clause whose command does not make the operation is an error; a plan with no clause is left out.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vk-key-hash (key)
    "the FNV-1a hash (32 bits) of a key's name, as the presenter hashes it (vk_key_hash)"
    (cost-key-hash key)))

(defmacro vk-on (key)
  "1 when the device takes KEY (an extension, a command, a feature, a form: what the driver table
   names), else 0: the presenter's answer at run time (host-vk-on)"
  `(host-vk-on ,(vk-key-hash key)))

(defmacro vk-op-case (op (&rest values) &body clauses)
  "the cheapest plan of operation OP (with VALUES fixed) that the device takes, as its clause records it;
   OTHERWISE (a clause (t form)) when it takes none"
  (let* ((plans (apply #'vk-op-plans op values))
         (otherwise (cdr (assoc t clauses)))
         (named (remove t clauses :key #'car)))
    (dolist (c named)
      (unless (find (vk-key (car c)) plans :key (lambda (p) (vk-key (getf p :command))) :test #'string=)
        (error "vk-op-case ~(~a~): ~a does not make it (~{~a~^, ~})" op (car c)
               (mapcar (lambda (p) (getf p :command)) plans))))
    `(cond ,@(loop for p in plans
                   for c = (find (vk-key (getf p :command)) named :key (lambda (c) (vk-key (car c))) :test #'string=)
                   when c
                     collect `((and (= (vk-on ,(getf p :command)) 1)
                                    ,@(mapcar (lambda (e) `(= (vk-on ,e) 1)) (getf p :requires)))
                               ,@(cdr c)))
           (t ,@(or otherwise '(nil))))))

;;; ---- heterogeneous DAG placement, pass & barrier planner host models (src/core/passplan.lisp) ------
;;;
;;; Derived from *VK-COST-CLASSES* (:draw 4, :pass 60 = :begin 30 + :end 30), Vulkan 1.3 dynamic
;;; rendering / synchronization2 primitives, and host CPU + GPU execution domains:
;;;   - :vk      discrete PCIe GPU (:memory :device) paired with host :cpu (:memory :host), with
;;;              explicit host<->device upload/readback transfer latency + per-KiB PCIe bandwidth cost.
;;;   - :vk-tbdr unified-memory tile-based GPU (:memory :host) paired with host :cpu (:memory :host),
;;;              with low-latency zero-copy coherency and high on-chip tile load/store costs.

(define-pass-host :vk
  :architecture :imr
  :engines ((:cpu      :memory :host :pass-capable nil
                       :ops (:draw :clear :clear-masked :dispatch :copy :fill :resolve :write-back :flip :shade-vp :shade-fp)
                       :base-cost 20 :launch-cost 0 :per-item-cost 24
                       :op-item-cost ((:clear . 1) (:copy . 1) (:fill . 1) (:write-back . 1) (:shade-vp . 24) (:shade-fp . 24))
                       :switch-cost 0 :async-with (:graphics :compute :copy))
            (:graphics :memory :device :pass-capable t
                       :ops (:draw :draw-indirect :clear :clear-masked :copy :fill :resolve :write-back :flip :shade-vp :shade-fp)
                       :base-cost 4 :op-cost ((:copy . 8) (:fill . 6))
                       :launch-cost 60000 :per-item-cost 1 :op-item-cost ((:clear . 0) (:fill . 0) (:shade-vp . 1) (:shade-fp . 1))
                       :switch-cost 15 :async-with (:cpu :copy))
            (:compute  :memory :device :pass-capable nil
                       :ops (:dispatch :dispatch-indirect :copy :fill :resolve :write-back :shade-vp :shade-fp)
                       :base-cost 4 :op-cost ((:copy . 6) (:fill . 5))
                       :launch-cost 55000 :per-item-cost 1 :op-item-cost ((:copy . 0) (:fill . 0) (:shade-vp . 1) (:shade-fp . 1))
                       :switch-cost 15 :async-with (:cpu :copy))
            (:copy     :memory :device :pass-capable nil
                       :ops (:copy :fill :write-back)
                       :base-cost 3 :launch-cost 35000 :per-item-cost 0
                       :switch-cost 10 :async-with (:cpu :graphics :compute)))
  :transfers ((:host   :device :launch 25000 :per-kib 80  :domains (:copy :host))
              (:device :host   :launch 45000 :per-kib 90  :domains (:copy :host)))
  :pass-cost (:begin 30 :end 30 :load-ram 40 :store-ram 40 :load-clear 6
              :tile-read nil :pixel-interlock 12)
  :barriers ((:vk-barrier-color     :cost 16  :domains (:color))
             (:vk-barrier-depth     :cost 16  :domains (:depth))
             (:vk-barrier-tex       :cost 14  :domains (:texture))
             (:vk-barrier-shader    :cost 18  :domains (:shader))
             (:vk-barrier-vertex    :cost 12  :domains (:vertex))
             (:vk-barrier-transfer  :cost 14  :domains (:copy))
             (:vk-barrier-host      :cost 28  :domains (:host))
             (:vk-barrier-color-tex :cost 24  :domains (:color :texture))
             (:vk-barrier-depth-tex :cost 24  :domains (:depth :texture))
             (:vk-barrier-all       :cost 120 :domains (:all))))

(define-pass-host :vk-tbdr
  :architecture :tbdr
  :engines ((:cpu      :memory :host :pass-capable nil
                       :ops (:draw :clear :clear-masked :dispatch :copy :fill :resolve :write-back :flip :shade-vp :shade-fp)
                       :base-cost 20 :launch-cost 0 :per-item-cost 28
                       :op-item-cost ((:clear . 1) (:copy . 1) (:fill . 1) (:write-back . 1) (:shade-vp . 24) (:shade-fp . 28))
                       :switch-cost 0 :async-with (:graphics :compute :copy))
            (:graphics :memory :host :pass-capable t
                       :ops (:draw :draw-indirect :clear :clear-masked :copy :fill :resolve :write-back :flip :shade-vp :shade-fp)
                       :base-cost 4 :op-cost ((:copy . 8) (:fill . 6))
                       :launch-cost 18000 :per-item-cost 2 :op-item-cost ((:clear . 0) (:fill . 0) (:shade-vp . 2) (:shade-fp . 2))
                       :switch-cost 15 :async-with (:cpu :copy))
            (:compute  :memory :host :pass-capable nil
                       :ops (:dispatch :dispatch-indirect :copy :fill :resolve :write-back :shade-vp :shade-fp)
                       :base-cost 4 :op-cost ((:copy . 6) (:fill . 5))
                       :launch-cost 16000 :per-item-cost 2 :op-item-cost ((:copy . 0) (:fill . 0) (:shade-vp . 2) (:shade-fp . 2))
                       :switch-cost 15 :async-with (:cpu :copy))
            (:copy     :memory :host :pass-capable nil
                       :ops (:copy :fill :write-back)
                       :base-cost 3 :launch-cost 12000 :per-item-cost 0
                       :switch-cost 10 :async-with (:cpu :graphics :compute)))
  :pass-cost (:begin 80 :end 80 :load-ram 200 :store-ram 200 :load-clear 8
              :tile-read 6 :pixel-interlock nil)
  :barriers ((:vk-barrier-color     :cost 16  :domains (:color))
             (:vk-barrier-depth     :cost 16  :domains (:depth))
             (:vk-barrier-tex       :cost 14  :domains (:texture))
             (:vk-barrier-shader    :cost 18  :domains (:shader))
             (:vk-barrier-vertex    :cost 12  :domains (:vertex))
             (:vk-barrier-transfer  :cost 14  :domains (:copy))
             (:vk-barrier-host      :cost 28  :domains (:host))
             (:vk-barrier-color-tex :cost 24  :domains (:color :texture))
             (:vk-barrier-depth-tex :cost 24  :domains (:depth :texture))
             (:vk-barrier-all       :cost 120 :domains (:all))))
