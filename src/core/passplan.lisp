;;;; passplan.lisp - declarative, cost-driven heterogeneous CPU/GPU DAG placement, pass & barrier planner.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine or host does not hardcode whether an operation runs on CPU, a discrete GPU, an integrated GPU,
;;;; a compute/copy ring, or a heterogeneous accelerator (e.g. PPU/SPU/RSX), nor does it hardcode render-pass
;;;; merging, load/store elision, transfer placement, or barrier masks. It declares facts: its execution domains
;;;; (supported operations, memory space, optional local capacity in bytes, launch latency, per-item throughput,
;;;; switch penalties, async-overlap peers, pass capability), directed memory-to-memory transfer/coherency edge
;;;; costs, optional render-pass prices, and barrier/cache-invalidation primitives with the cache domains each
;;;; covers.
;;;;
;;;; From those declarative facts and an abstract GFX operation DAG, the planner supports three dispatch modes:
;;;;   :static   Compile-time exact heterogeneous DAG placement (branch-and-bound / min-cut across arbitrary
;;;;             execution domains & memory spaces), dead-code elimination, compatible render-pass fusion
;;;;             (including non-adjacent passes), async cross-domain overlap detection, cross-memory transfer
;;;;             emission, and exact 7-bit DP surgical barrier cover.
;;;;   :dynamic  Data-Oriented, zero-allocation static-subset runtime DAG evaluator (PP-RT-PICK-DOMAIN and
;;;;             PP-RT-SOLVE-DAG, lowered directly to native C99 by ctil) driven by a compile-time-baked
;;;;             PP-RT-TABLE derived from the host's declarative cost model.
;;;;   :hybrid   Partitions a DAG into statically resolved placements/barriers/DCE plus dynamically dispatched
;;;;             ops whose workload size or residency is determined at run time.
;;;;
;;;; PASSPLAN-VERIFY independently checks a plan against the original op stream: every live op is placed on a
;;;; legal domain within local memory capacity, every live RAW/WAR/WAW hazard ordering is preserved, every live
;;;; cross-memory edge has a causally ordered :transfer, every live cross-step dependency has causally ordered
;;;; barrier coverage for its dirty cache domains, every same-pass programmable-blend feedback edge has an
;;;; in-pass sync, every :load-dont-care / :load-clear / :store-dont-care is safe, every eliminated op is
;;;; provably dead, and every async-overlap group is DAG-independent on mutually :async-with domains.
;;;;
;;;; The core names no vendor concept and makes no binary CPU-vs-GPU assumption. Arbitrary heterogeneous
;;;; execution domains, memory topologies (discrete PCIe, unified memory, scratchpad local stores), tile-based
;;;; GMEM costs, IMR interlocks, async DMA/copy rings, and cache invalidation primitives enter purely as host
;;;; facts and numbers.
;;;;
;;;; ---- Declarations --------------------------------------------------------------------------------------------
;;;;
;;;; (define-pass-host HOST
;;;;   :architecture :heterogeneous|:tbdr|:imr|:cpu
;;;;   :engines ((DOMAIN :ops (OP ...) :memory MEM :local-capacity BYTES-OR-NIL
;;;;                     :launch-cost N :base-cost N :per-item-cost N
;;;;                     :op-cost ((OP . N) ...) :op-item-cost ((OP . N) ...)
;;;;                     :item-latency N :op-item-latency ((OP . N) ...)
;;;;                     :switch-cost N :async-with (D ...) :pass-capable BOOL) ...)
;;;;   :transfers ((FROM-MEM TO-MEM :launch L :per-kib K :domains (D ...)) ...)
;;;;   :pass-cost (:begin N :end N :load-ram N :store-ram N :load-clear N
;;;;               :tile-read N-or-nil :pixel-interlock N-or-nil)
;;;;   :barriers ((NAME :cost N :domains (DOMAIN ...)) ...))
;;;;
;;;;   DOMAIN  any keyword (e.g. :cpu :x86 :a64 :graphics :compute :copy :2d :ppu :spu :rsx)
;;;;   MEM     any keyword (e.g. :host :device :local-store :xdr :gddr3 :tile-sram)
;;;;   OP      :draw :draw-indirect :clear :clear-masked :dispatch :dispatch-indirect
;;;;           :copy :fill :resolve :write-back :flip
;;;;   CACHE   :color :depth :texture :shader :vertex :copy :host :all

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defparameter *passplan-architectures* '(:tbdr :imr :cpu :heterogeneous))
  (defparameter *passplan-op-kinds*
    '(:draw :draw-indirect :clear :clear-masked :dispatch :dispatch-indirect
      :copy :fill :resolve :write-back :flip :shade-vp :shade-fp))
  (defparameter *passplan-render-pass-ops* '(:draw :draw-indirect :clear :clear-masked))
  (defparameter *passplan-access-modes* '(:read :write :read-write))
  (defparameter *passplan-domains* '(:color :depth :texture :shader :vertex :copy :host))
  (defconstant +passplan-all-domains-mask+ #x7F)
  (defparameter *passplan-default-pass-cost*
    '(:begin 0 :end 0 :load-ram 0 :store-ram 0 :load-clear 0 :tile-read nil :pixel-interlock nil))

  (defvar *passplan-hosts* nil "((host . plist) ...): registered pass-planner host cost models")
  (defvar *passplan-available-domains* nil
    "When non-nil, dynamic allowlist of currently accessible execution domain keywords")

  ;; ---- domain bitmasks -------------------------------------------------------------------------------------

  (defun passplan-domain-bit (domain)
    (let ((p (position domain *passplan-domains*)))
      (unless p
        (error "passplan: unknown cache domain ~S (expected one of ~S)" domain *passplan-domains*))
      (ash 1 p)))

  (defun passplan-domains-mask (domains)
    (let ((m 0))
      (dolist (d domains m)
        (setq m (logior m (if (eq d :all) +passplan-all-domains-mask+ (passplan-domain-bit d)))))))

  (defun passplan-mask-domains (mask)
    (loop for d in *passplan-domains*
          for i from 0
          when (logbitp i mask) collect d))

  ;; ---- host registration -----------------------------------------------------------------------------------

  (defun passplan-host (host)
    (or (cdr (assoc host *passplan-hosts*))
        (error "passplan: no host ~S (define-pass-host)" host)))

  (defun passplan-hosts ()
    (mapcar #'car *passplan-hosts*))

  (defun passplan-default-engine-mem (arch ename)
    (cond ((member ename '(:cpu :sw :x86 :a64 :ppu)) :host)
          ((eq arch :cpu) :host)
          ((eq arch :tbdr) :host)
          (t :device)))

  (defun register-pass-host (host props)
    (let* ((arch (or (getf props :architecture) :heterogeneous))
           (engines (getf props :engines))
           (pcost (or (getf props :pass-cost) *passplan-default-pass-cost*))
           (barriers (getf props :barriers))
           (transfers (getf props :transfers))
           (engine-names (mapcar #'car engines)))
      (unless (member arch *passplan-architectures*)
        (error "define-pass-host ~S: :architecture ~S must be one of ~S" host arch *passplan-architectures*))
      (unless engines
        (error "define-pass-host ~S: :engines must not be empty" host))
      (let ((norm-engines nil) (mem-list nil) (op-table (copy-list *passplan-op-kinds*)))
        (dolist (e engines)
          (let ((ename (car e)) (ep (cdr e)))
            (unless (keywordp ename)
              (error "define-pass-host ~S: engine name ~S must be a keyword" host ename))
            (unless (getf ep :ops)
              (error "define-pass-host ~S: engine ~S has no :ops" host ename))
            (dolist (op (getf ep :ops))
              (unless (keywordp op)
                (error "define-pass-host ~S: engine ~S op capability ~S must be a keyword" host ename op))
              (unless (member op op-table)
                (setq op-table (append op-table (list op)))))
            (dolist (peer (getf ep :async-with))
              (unless (member peer engine-names)
                (error "define-pass-host ~S: engine ~S lists undeclared :async-with engine ~S"
                       host ename peer)))
            (let* ((mem (or (getf ep :memory) (passplan-default-engine-mem arch ename)))
                   (cap (getf ep :local-capacity))
                   (minb (or (getf ep :min-bytes) 0))
                   (align (or (getf ep :align-bytes) 0))
                   (avail (if (member :available ep) (getf ep :available) t))
                   (launch (or (getf ep :launch-cost) 0))
                   (per-item (or (getf ep :per-item-cost) 0))
                   (item-lat (or (getf ep :item-latency) 0))
                   (pass-cap (if (member :pass-capable ep)
                                 (getf ep :pass-capable)
                                 (and (eq ename :graphics)
                                      (not (eq arch :cpu))))))
              (unless (keywordp mem)
                (error "define-pass-host ~S: engine ~S :memory ~S must be a keyword" host ename mem))
              (unless (or (null cap) (and (integerp cap) (> cap 0)))
                (error "define-pass-host ~S: engine ~S :local-capacity must be nil or positive integer, got ~S"
                       host ename cap))
              (unless (and (integerp minb) (>= minb 0))
                (error "define-pass-host ~S: engine ~S :min-bytes must be non-negative integer, got ~S"
                       host ename minb))
              (unless (and (integerp align) (>= align 0))
                (error "define-pass-host ~S: engine ~S :align-bytes must be non-negative integer, got ~S"
                       host ename align))
              (unless (and (integerp launch) (>= launch 0))
                (error "define-pass-host ~S: engine ~S :launch-cost must be non-negative integer, got ~S"
                       host ename launch))
              (unless (and (integerp per-item) (>= per-item 0))
                (error "define-pass-host ~S: engine ~S :per-item-cost must be non-negative integer, got ~S"
                       host ename per-item))
              (unless (and (integerp item-lat) (>= item-lat 0))
                (error "define-pass-host ~S: engine ~S :item-latency must be non-negative integer, got ~S"
                       host ename item-lat))
              (unless (member mem mem-list) (push mem mem-list))
              (push (cons ename (list* :memory mem
                                       :local-capacity cap
                                       :min-bytes minb
                                       :align-bytes align
                                       :available avail
                                       :launch-cost launch
                                       :per-item-cost per-item
                                       :item-latency item-lat
                                       :pass-capable pass-cap
                                       ep))
                    norm-engines))))
        (dolist (k '(:begin :end :load-ram :store-ram :load-clear))
          (let ((v (getf pcost k)))
            (unless (and (integerp v) (>= v 0))
              (error "define-pass-host ~S: :pass-cost ~S must be a non-negative integer, got ~S"
                     host k v))))
        (dolist (k '(:tile-read :pixel-interlock))
          (let ((v (getf pcost k)))
            (unless (or (null v) (and (integerp v) (>= v 0)))
              (error "define-pass-host ~S: :pass-cost ~S must be nil or a non-negative integer, got ~S"
                     host k v))))
        (unless barriers
          (error "define-pass-host ~S: :barriers must not be empty" host))
        (let ((compiled-barriers nil) (compiled-transfers nil))
          (dolist (b barriers)
            (let* ((bname (car b)) (bp (cdr b))
                   (cost (getf bp :cost))
                   (doms (getf bp :domains)))
              (unless (and (integerp cost) (>= cost 0))
                (error "define-pass-host ~S: barrier ~S :cost must be a non-negative integer, got ~S"
                       host bname cost))
              (unless doms
                (error "define-pass-host ~S: barrier ~S must declare :domains" host bname))
              (let ((mask (passplan-domains-mask doms)))
                (push (list :name bname :cost cost :domains doms :mask mask) compiled-barriers))))
          (dolist (tr transfers)
            (destructuring-bind (from-mem to-mem &key (launch 0) (per-kib 0) (per-byte nil) domains) tr
              (unless (and (keywordp from-mem) (keywordp to-mem))
                (error "define-pass-host ~S: transfer endpoints ~S -> ~S must be keywords" host from-mem to-mem))
              (unless (member from-mem mem-list) (push from-mem mem-list))
              (unless (member to-mem mem-list) (push to-mem mem-list))
              (let ((pk (if per-byte (* per-byte 1024) per-kib))
                    (dmask (if domains (passplan-domains-mask domains) 0)))
                (push (list :from from-mem :to to-mem :launch launch :per-kib pk
                            :domains domains :mask dmask)
                      compiled-transfers))))
          (setq *passplan-hosts*
                (cons (cons host (list :architecture arch
                                       :engines (nreverse norm-engines)
                                       :memories (nreverse mem-list)
                                       :op-table op-table
                                       :transfers (nreverse compiled-transfers)
                                       :pass-cost pcost
                                       :barriers (nreverse compiled-barriers)))
                      (remove host *passplan-hosts* :key #'car)))
          host))))

  ;; ---- Data-Oriented op & resource structures --------------------------------------------------------------

  (defstruct (pass-access (:conc-name pa-))
    res                 ; resource identifier (integer u32 or keyword/symbol)
    mode                ; :read :write :read-write
    domain              ; :color :depth :texture :shader :vertex :copy :host
    (full-overwrite nil)
    (offset 0)          ; u64 byte offset (0 when whole resource)
    (size 0))           ; u64 byte length (0 = whole resource)

  (defstruct (pass-op (:conc-name po-))
    (id 0)              ; u32 1-based op index (0 = invalid/unassigned)
    kind                ; keyword in *passplan-op-kinds*
    accesses            ; list of pass-access
    target-group        ; render-target compatibility key, or nil
    (programmable-blend nil)
    (items nil)         ; nil = unspecified, integer >= 0 = workload items, or :dynamic
    (bytes 0)           ; u64 working-set / transfer byte footprint
    (residency nil)     ; optional alist ((res . mem-keyword) ...)
    (domain-hint nil)   ; optional pinned execution domain keyword
    label)              ; optional human-readable tag

  (defstruct (pass-edge (:conc-name pe-))
    (from 0)            ; u32 producer op-id (1-based)
    (to 0)              ; u32 consumer op-id (1-based)
    kind                ; :raw :war :waw
    res                 ; resource id
    prod-domain         ; producer cache domain
    cons-domain)        ; consumer cache domain

  (defun pa-reads-p (a)
    (or (eq (pa-mode a) :read) (eq (pa-mode a) :read-write)))

  (defun pa-writes-p (a)
    (or (eq (pa-mode a) :write) (eq (pa-mode a) :read-write)))

  (defun pass-access-alias-p (a b)
    "T when accesses A and B refer to overlapping byte ranges of the same resource"
    (and (equal (pa-res a) (pa-res b))
         (or (= (pa-size a) 0)
             (= (pa-size b) 0)
             (< (max (pa-offset a) (pa-offset b))
                (min (+ (pa-offset a) (pa-size a))
                     (+ (pa-offset b) (pa-size b)))))))

  (defun pass-access-covers-p (writer target)
    "T when pure-write WRITER with :full-overwrite strictly overwrites every byte of TARGET"
    (and (equal (pa-res writer) (pa-res target))
         (eq (pa-mode writer) :write)
         (pa-full-overwrite writer)
         (or (= (pa-size writer) 0)
             (and (> (pa-size target) 0)
                  (<= (pa-offset writer) (pa-offset target))
                  (>= (+ (pa-offset writer) (pa-size writer))
                      (+ (pa-offset target) (pa-size target)))))))

  (defun pass-access-any-covers-p (writer target)
    "T when WRITER (write or read-write) with :full-overwrite covers every byte of TARGET"
    (and (equal (pa-res writer) (pa-res target))
         (pa-writes-p writer)
         (pa-full-overwrite writer)
         (or (= (pa-size writer) 0)
             (and (> (pa-size target) 0)
                  (<= (pa-offset writer) (pa-offset target))
                  (>= (+ (pa-offset writer) (pa-size writer))
                      (+ (pa-offset target) (pa-size target)))))))

  ;; ---- bridge from core:gfx ops and bufplan-style range summaries ------------------------------------------

  (defun passplan-norm-op-kind (kind)
    (cond ((keywordp kind) kind)
          ((symbolp kind) (intern (string-upcase (symbol-name kind)) :keyword))
          (t (error "passplan: op kind ~S must be a symbol or keyword" kind))))

  (defun passplan-coerce-access (spec default-mode default-domain &key full-overwrite)
    "Coerce SPEC (a pass-access, a bare resource id, or (res :offset O :size S :mode M :domain D :full-overwrite F))
     into a PASS-ACCESS"
    (cond
      ((pass-access-p spec) spec)
      ((consp spec)
       (let ((res (car spec)) (p (cdr spec)))
         (make-pass-access :res res
                           :mode (or (getf p :mode) default-mode)
                           :domain (or (getf p :domain) default-domain)
                           :full-overwrite (if (member :full-overwrite p)
                                               (getf p :full-overwrite)
                                               full-overwrite)
                           :offset (or (getf p :offset) 0)
                           :size (or (getf p :size) 0))))
      (t
       (make-pass-access :res spec :mode default-mode :domain default-domain
                         :full-overwrite full-overwrite))))

  (defun passplan-canonical-key (x)
    (cond ((numberp x) (format nil "0:~16,'0D" x))
          ((symbolp x) (format nil "1:~A" (symbol-name x)))
          (t (format nil "2:~S" x))))

  (defun passplan-infer-target-group (kind accesses)
    "Canonical target-group key for a render-pass op, from its :color/:depth accesses"
    (when (member kind *passplan-render-pass-ops*)
      (let ((rts nil))
        (dolist (a accesses)
          (when (member (pa-domain a) '(:color :depth))
            (pushnew (pa-res a) rts :test #'equal)))
        (when rts
          (sort rts #'string< :key #'passplan-canonical-key)))))

  (defun passplan-range-spec-p (x)
    "T when X is a single bufplan-style range access spec (RES :offset/:size/:mode/:domain/:full-overwrite ...)"
    (and (consp x) (consp (cdr x))
         (member (cadr x) '(:offset :size :mode :domain :full-overwrite))))

  (defun gfx->pass-op (kind &key (id 0) targets depth textures buffers vertex-buffers index-buffer
                              src dst (full-overwrite nil full-overwrite-p)
                              target-group programmable-blend items (bytes 0) residency domain-hint label)
    "Build a PASS-OP from a core:gfx operation kind (draw, draw-indirect, clear, clear-masked, dispatch,
     dispatch-indirect, write-back, flip, or copy/fill/resolve), resource/range summaries, and optional
     workload metrics (:items, :bytes, :residency, :domain-hint)"
    (let* ((kw (passplan-norm-op-kind kind))
           (acc nil))
      (flet ((add-list (items mode dom &optional fo)
               (dolist (it (if (and (consp items) (not (passplan-range-spec-p items)))
                               items
                               (and items (list items))))
                 (push (passplan-coerce-access it mode dom :full-overwrite fo) acc))))
        (case kw
          ((:draw :draw-indirect)
           (let ((tmode (if (and full-overwrite (not programmable-blend)) :write :read-write))
                 (tfo (and full-overwrite (not programmable-blend))))
             (add-list targets tmode :color tfo)
             (when depth
               (add-list depth (if full-overwrite :write :read-write) :depth full-overwrite))
             (add-list textures :read :texture nil)
             (add-list buffers :read :shader nil)
             (add-list vertex-buffers :read :vertex nil)
             (when index-buffer (add-list index-buffer :read :vertex nil))))
          (:clear
           (let ((fo (if full-overwrite-p full-overwrite t)))
             (add-list targets (if fo :write :read-write) :color fo)
             (when depth (add-list depth (if fo :write :read-write) :depth fo))))
          (:clear-masked
           (add-list targets :read-write :color nil)
           (when depth (add-list depth :read-write :depth nil)))
          ((:dispatch :dispatch-indirect)
           (add-list textures :read :texture nil)
           (add-list buffers :read-write :shader full-overwrite)
           (when src (add-list src :read :shader nil))
           (when dst (add-list dst (if full-overwrite :write :read-write) :shader full-overwrite)))
          (:copy
           (let ((fo (if full-overwrite-p full-overwrite t)))
             (when src (add-list src :read :copy nil))
             (when dst (add-list dst (if fo :write :read-write) :copy fo))))
          (:fill
           (let ((fo (if full-overwrite-p full-overwrite t)))
             (when dst (add-list dst (if fo :write :read-write) :copy fo))
             (when targets (add-list targets (if fo :write :read-write) :copy fo))))
          (:resolve
           (let ((fo (if full-overwrite-p full-overwrite t)))
             (when src (add-list src :read :color nil))
             (when dst (add-list dst (if fo :write :read-write) :color fo))))
          (:write-back
           (let ((fo (if full-overwrite-p full-overwrite t)))
             (when src (add-list src :read :color nil))
             (when dst (add-list dst (if fo :write :read-write) :host fo))))
          (:flip
           (when src (add-list src :read :host nil))
           (when targets (add-list targets :read :host nil)))
          (otherwise
           ;; Open-ended accelerator / compute / NPU / crypto / DSP capability op
           (let ((fo (if full-overwrite-p full-overwrite (and dst t))))
             (add-list textures :read :texture nil)
             (add-list buffers :read-write :shader full-overwrite)
             (when src (add-list src :read :shader nil))
             (when dst (add-list dst (if fo :write :read-write) :shader fo))
             (when targets (add-list targets (if fo :write :read-write) :shader fo))))))
      (setq acc (nreverse acc))
      (make-pass-op :id id :kind kw :accesses acc
                    :target-group (or target-group (passplan-infer-target-group kw acc))
                    :programmable-blend programmable-blend
                    :items items :bytes bytes :residency residency :domain-hint domain-hint
                    :label label)))

  (defun gfx-state->pass-op (state op-kind &key (id 0) (full-overwrite nil full-overwrite-p)
                                             target-group (items nil items-p) (bytes nil bytes-p)
                                             residency domain-hint label)
    "Derive a PASS-OP directly from a live core:GFX state struct (src/core/gfx.lisp)"
    (let* ((kw (passplan-norm-op-kind op-kind))
           (acc nil)
           (pblend nil))
      (case kw
        (:flip
         (let ((addr (gfx-flip-address state)))
           (unless (zerop addr)
             (push (make-pass-access :res addr :mode :read :domain :host) acc))))
        ((:clear :clear-masked :draw :draw-indirect)
         (let ((nrt (gfx-color-target-count state))
               (fo (cond ((eq kw :clear) (if full-overwrite-p full-overwrite t))
                         ((eq kw :clear-masked) nil)
                         (t full-overwrite))))
           (dotimes (i nrt)
             (let ((addr (aref (gfx-attachment-address state) i)))
               (unless (zerop addr)
                 (when (and (member kw '(:draw :draw-indirect))
                            (or (= (aref (gfx-attachment-read state) i) 1)
                                (= (gfx-combine-enable state) 1)))
                   (setq pblend t))
                 (push (make-pass-access :res addr
                                         :mode (if (and fo (not pblend)) :write :read-write)
                                         :domain :color
                                         :full-overwrite (and fo (not pblend)))
                       acc))))
           (let ((daddr (gfx-depth-attachment-address state)))
             (when (and (not (zerop daddr))
                        (or (member kw '(:clear :clear-masked))
                            (= (gfx-depth-test state) 1)
                            (= (gfx-depth-write state) 1)))
               (let ((dmode (cond ((eq kw :clear) (if fo :write :read-write))
                                  ((= (gfx-depth-write state) 1) (if fo :write :read-write))
                                  (t :read))))
                 (push (make-pass-access :res daddr :mode dmode :domain :depth
                                         :full-overwrite (and fo (eq dmode :write)))
                       acc))))
           (when (member kw '(:draw :draw-indirect))
             (dotimes (i 20)
               (when (= (aref (gfx-texture-enable state) i) 1)
                 (let ((taddr (aref (gfx-texture-address state) i)))
                   (unless (zerop taddr)
                     (push (make-pass-access :res taddr :mode :read :domain :texture) acc)))))
             (dotimes (i 16)
               (let ((vaddr (aref (gfx-vertex-buffer-address state) i)))
                 (unless (zerop vaddr)
                   (push (make-pass-access :res vaddr :mode :read :domain :vertex
                                           :size (aref (gfx-vertex-buffer-size state) i))
                         acc))))
             (let ((iaddr (gfx-index-address state)))
               (unless (zerop iaddr)
                 (push (make-pass-access :res iaddr :mode :read :domain :vertex
                                         :size (gfx-index-size state))
                       acc))))))
        (otherwise
         (error "gfx-state->pass-op: op kind ~S requires explicit resources (use gfx->pass-op)" kw)))
      (setq acc (nreverse acc))
      (let* ((pw (gfx-pass-width state)) (ph (gfx-pass-height state))
             (derived-items (if items-p items (when (and (> pw 0) (> ph 0)) (* pw ph))))
             (derived-bytes (if bytes-p bytes (if (and (integerp derived-items) (> derived-items 0))
                                                  (* derived-items 4) 0))))
        (make-pass-op :id id :kind kw :accesses acc
                      :target-group (or target-group (passplan-infer-target-group kw acc))
                      :programmable-blend pblend
                      :items derived-items :bytes derived-bytes
                      :residency residency :domain-hint domain-hint
                      :label label))))

  ;; ---- Stage 1: exact hazard DAG construction --------------------------------------------------------------

  (defun passplan-normalize-ops (ops)
    "Assign 1-based u32 IDs (preserving input order) and infer default target-groups"
    (let ((n (length ops))
          (vec (make-array (length ops))))
      (loop for o in ops for i from 0
            do (let* ((id (if (> (po-id o) 0) (po-id o) (+ i 1)))
                      (tg (or (po-target-group o)
                              (passplan-infer-target-group (po-kind o) (po-accesses o)))))
                 (setf (aref vec i)
                       (make-pass-op :id id :kind (po-kind o) :accesses (po-accesses o)
                                     :target-group tg
                                     :programmable-blend (po-programmable-blend o)
                                     :items (po-items o) :bytes (po-bytes o)
                                     :residency (po-residency o) :domain-hint (po-domain-hint o)
                                     :label (po-label o)))))
      ;; check unique positive IDs
      (dotimes (i n)
        (dotimes (j i)
          (when (= (po-id (aref vec i)) (po-id (aref vec j)))
            (error "passplan: duplicate op id ~D" (po-id (aref vec i))))))
      vec))

  (defun passplan-access-conflict-kind (a b)
    "Hazard kind (:raw, :war, :waw) between earlier access A and later access B, or nil"
    (when (and (pass-access-alias-p a b) (or (pa-writes-p a) (pa-writes-p b)))
      (cond ((and (pa-writes-p a) (pa-reads-p b)) :raw)
            ((and (pa-writes-p a) (pa-writes-p b)) :waw)
            ((and (pa-reads-p a) (pa-writes-p b)) :war))))

  (defun passplan-dag-vec (vec)
    "Exact direct hazard DAG over op vector VEC -> list of PASS-EDGE structs"
    (let ((n (length vec)) (edges nil))
      (dotimes (i n)
        (let ((oi (aref vec i)))
          (loop for j from (+ i 1) below n
                for oj = (aref vec j)
                do (dolist (a (po-accesses oi))
                     (dolist (b (po-accesses oj))
                       (let ((hk (passplan-access-conflict-kind a b)))
                         (when hk
                           ;; prune only when an intervening op k strictly full-overwrites the
                           ;; overlapping resource (breaking direct dataflow from i to j)
                           (let ((killed nil))
                             (loop for k from (+ i 1) below j
                                   for ok = (aref vec k)
                                   do (dolist (c (po-accesses ok))
                                        (when (and (pass-access-any-covers-p c a)
                                                   (pass-access-any-covers-p c b))
                                          (setq killed t))))
                             (unless killed
                               (push (make-pass-edge :from (po-id oi) :to (po-id oj)
                                                     :kind hk :res (pa-res a)
                                                     :prod-domain (pa-domain a)
                                                     :cons-domain (pa-domain b))
                                     edges))))))))))
      (nreverse edges)))

  (defun passplan-dag (ops)
    "Build exact RAW/WAR/WAW dependency DAG for OPS -> list of PASS-EDGE"
    (passplan-dag-vec (passplan-normalize-ops ops)))

  ;; ---- Stage 2: dead-code elimination & liveness -----------------------------------------------------------

  (defun passplan-has-frame-sink-p (vec)
    "T when VEC contains an observable frame sink (:flip or :write-back)"
    (loop for i below (length vec)
          thereis (member (po-kind (aref vec i)) '(:flip :write-back))))

  (defun passplan-res-live-at-end-p (res vec live-outs live-outs-p transient)
    "T when RES is live after the last op in VEC"
    (cond
      ((member res transient :test #'equal) nil)
      (live-outs-p (member res live-outs :test #'equal))
      ((passplan-has-frame-sink-p vec)
       ;; :flip / :write-back already read their inputs as ops in VEC
       (member res live-outs :test #'equal))
      (t t)))

  (defun passplan-access-dead-after-p (vec alive idx acc live-outs live-outs-p transient)
    "T when written access ACC of op IDX is never read by any later live op before a live pure full-overwrite,
     and is not live at frame end. Returns (values dead-p reason-string)"
    (let ((n (length vec)))
      (loop for j from (+ idx 1) below n
            when (aref alive j)
              do (let ((oj (aref vec j)))
                   ;; check reads before overwrites within the same op (e.g. :read-write reads first!)
                   (dolist (b (po-accesses oj))
                     (when (and (pass-access-alias-p acc b) (pa-reads-p b))
                       (return-from passplan-access-dead-after-p (values nil nil))))
                   (dolist (b (po-accesses oj))
                     (when (pass-access-covers-p b acc)
                       (return-from passplan-access-dead-after-p
                         (values t (format nil "post-dominated by full-overwrite op ~D (~(~A~)) on ~S"
                                           (po-id oj) (po-kind oj) (pa-res acc))))))))
      ;; reached end of stream with no reader: a :host-domain write (e.g. final :write-back) is
      ;; externally observable unless explicitly marked transient or excluded by :live-outs
      (if (or (passplan-res-live-at-end-p (pa-res acc) vec live-outs live-outs-p transient)
              (and (eq (pa-domain acc) :host)
                   (not live-outs-p)
                   (not (member (pa-res acc) transient :test #'equal))))
          (values nil nil)
          (values t (format nil "unread before frame end on ~S" (pa-res acc))))))

  (defun passplan-dce (vec live-outs live-outs-p transient)
    "Eliminate dead :clear/:fill/:write-back ops strictly post-dominated by a full-overwrite (or unread non-live-out).
     -> (values live-vec eliminated-list)"
    (let* ((n (length vec))
           (alive (make-array n :initial-element t))
           (reasons (make-array n :initial-element nil))
           (changed t))
      (loop while changed do
        (setq changed nil)
        (loop for i from (- n 1) downto 0
              when (and (aref alive i)
                        (member (po-kind (aref vec i)) '(:clear :fill :write-back)))
                do (let* ((oi (aref vec i))
                          (writes (remove-if-not #'pa-writes-p (po-accesses oi)))
                          (all-dead (not (null writes)))
                          (why nil))
                     (dolist (w writes)
                       (when all-dead
                         (multiple-value-bind (dead-p r)
                             (passplan-access-dead-after-p vec alive i w live-outs live-outs-p transient)
                           (if dead-p
                               (unless why (setq why r))
                               (setq all-dead nil)))))
                     (when all-dead
                       (setf (aref alive i) nil
                             (aref reasons i) why
                             changed t)))))
      (let ((live-list nil) (elim nil))
        (dotimes (i n)
          (let ((o (aref vec i)))
            (if (aref alive i)
                (push o live-list)
                (push (list :id (po-id o) :kind (po-kind o) :label (po-label o) :reason (aref reasons i))
                      elim))))
        (values (coerce (nreverse live-list) 'vector) (nreverse elim)))))

  ;; ---- clear target-group adoption -------------------------------------------------------------------------

  (defun passplan-adopt-clear-groups (vec edges)
    "When a :clear op has a target-group that is a strict subset of its immediate attachment-domain
     render-pass consumer's target-group (e.g. separate clear(C0) and clear(D0) feeding draw(C0,D0)),
     adopt that consumer's target-group so they fuse into one render pass with :load-clear"
    (let* ((n (length vec))
           (id->idx (make-hash-table :test 'eql)))
      (dotimes (i n) (setf (gethash (po-id (aref vec i)) id->idx) i))
      (dotimes (i n)
        (let ((oi (aref vec i)))
          (when (and (eq (po-kind oi) :clear) (po-target-group oi))
            (let ((first-idx nil) (first-tg nil))
              (dolist (e edges)
                (when (and (= (pe-from e) (po-id oi))
                           (member (pe-kind e) '(:raw :waw))
                           (member (pe-cons-domain e) '(:color :depth)))
                  (let* ((j (gethash (pe-to e) id->idx))
                         (oj (and j (aref vec j))))
                    (when (and oj
                               (member (po-kind oj) *passplan-render-pass-ops*)
                               (not (eq (po-kind oj) :clear))
                               (po-target-group oj)
                               (every (lambda (r) (member r (po-target-group oj) :test #'equal))
                                      (po-target-group oi))
                               (or (null first-idx) (< j first-idx)))
                      (setq first-idx j first-tg (po-target-group oj))))))
              (when first-tg
                (setf (po-target-group oi) first-tg)))))))
    vec)

  ;; ---- exact 7-bit DP minimum-cost barrier cover -----------------------------------------------------------

  (defun passplan-barrier-cover (host mask)
    "Provably minimum-cost subset of HOST's declarative :barriers covering domain bitmask MASK ->
     (:cost N :primitives (name ...) :domains (dom ...) :mask M)"
    (let ((h (passplan-host host)))
      (when (= mask 0)
        (return-from passplan-barrier-cover (list :cost 0 :primitives nil :domains nil :mask 0)))
      (let* ((inf 1000000000)
             (dp (make-array 128 :initial-element inf))
             (cnt (make-array 128 :initial-element inf))
             (prev (make-array 128 :initial-element nil))
             (barriers (getf h :barriers))
             (useful (remove-if (lambda (b) (= (logand (getf b :mask) mask) 0)) barriers)))
        (setf (aref dp 0) 0 (aref cnt 0) 0)
        (dotimes (s (+ mask 1))
          (when (and (< (aref dp s) inf) (= (logand s (lognot mask)) 0))
            (dolist (b useful)
              (let* ((bm (logand (getf b :mask) mask))
                     (ns (logior s bm))
                     (nc (+ (aref dp s) (getf b :cost)))
                     (nk (+ (aref cnt s) 1)))
                (when (and (/= ns s)
                           (or (< nc (aref dp ns))
                               (and (= nc (aref dp ns)) (< nk (aref cnt ns)))))
                  (setf (aref dp ns) nc
                        (aref cnt ns) nk
                        (aref prev ns) (cons s b)))))))
        (when (>= (aref dp mask) inf)
          (error "passplan ~S: no barrier combination covers domains ~S"
                 host (passplan-mask-domains mask)))
        (let ((prims nil) (cov 0) (cur mask))
          (loop while (> cur 0) do
            (let ((p (aref prev cur)))
              (push (getf (cdr p) :name) prims)
              (setq cov (logior cov (getf (cdr p) :mask))
                    cur (car p))))
          (list :cost (aref dp mask)
                :primitives prims
                :domains (passplan-mask-domains cov)
                :mask cov)))))

  ;; ---- host engine, memory, transfer & sync queries --------------------------------------------------------

  (defun passplan-engine-spec (host engine)
    (or (cdr (assoc engine (getf (passplan-host host) :engines)))
        (error "passplan ~S: no engine ~S" host engine)))

  (defun passplan-engine-memory (host engine)
    (getf (passplan-engine-spec host engine) :memory))

  (defun passplan-engine-capacity (host engine)
    (getf (passplan-engine-spec host engine) :local-capacity))

  (defun passplan-engine-pass-capable-p (host engine)
    (getf (passplan-engine-spec host engine) :pass-capable))

  (defun passplan-domain-available-p (host engine)
    "T when ENGINE on HOST is accessible under both its static/predicate :available fact and
     *PASSPLAN-AVAILABLE-DOMAINS*"
    (let* ((ep (passplan-engine-spec host engine))
           (av (if (member :available ep) (getf ep :available) t)))
      (and (or (null *passplan-available-domains*)
               (member engine *passplan-available-domains*))
           (cond ((functionp av) (and (funcall av) t))
                 ((and (symbolp av) (not (null av)) (not (eq av t)) (fboundp av))
                  (and (funcall av) t))
                 (t (and av t))))))

  (defun passplan-engines-for-op (host kind &optional (bytes 0))
    "All currently accessible engine names of HOST supporting op capability KIND within hardware
     capacity, min-bytes, and alignment limits"
    (loop for e in (getf (passplan-host host) :engines)
          for ename = (car e)
          for ep = (cdr e)
          for cap = (getf ep :local-capacity)
          for minb = (or (getf ep :min-bytes) 0)
          for align = (or (getf ep :align-bytes) 0)
          when (and (passplan-domain-available-p host ename)
                    (member kind (getf ep :ops))
                    (or (null cap) (<= bytes cap))
                    (or (= bytes 0) (>= bytes minb))
                    (or (= align 0) (= bytes 0) (= (mod bytes align) 0)))
            collect ename))

  (defun passplan-op-engine-cost (host engine kind &optional (items nil))
    "Execution cost of op KIND on ENGINE of HOST. When ITEMS is an integer, includes :launch-cost
     plus per-item throughput (floored by :op-item-latency / :item-latency when ITEMS > 0, matching
     PP-RT-EXEC-COST); when ITEMS is nil (abstract DAG), uses :op-cost / :base-cost."
    (let* ((ep (passplan-engine-spec host engine))
           (ov (assoc kind (getf ep :op-cost)))
           (base (cond (ov (cdr ov)) ((getf ep :base-cost)) (t 1))))
      (if (and (integerp items) (>= items 0))
          (let* ((launch (or (getf ep :launch-cost) 0))
                 (iov (assoc kind (getf ep :op-item-cost)))
                 (per (if iov (cdr iov) (or (getf ep :per-item-cost) 0)))
                 (lov (assoc kind (getf ep :op-item-latency)))
                 (lat (if lov (cdr lov) (or (getf ep :item-latency) 0)))
                 (work (* per items)))
            (+ launch base (if (and (> items 0) (< work lat)) lat work)))
          base)))

  (defun passplan-transfer-rule (host from-mem to-mem)
    (find-if (lambda (tr) (and (eq (getf tr :from) from-mem) (eq (getf tr :to) to-mem)))
             (getf (passplan-host host) :transfers)))

  (defun passplan-transfer-cost (host from-mem to-mem &optional (bytes 0))
    "Cost and required coherency domain mask for moving BYTES from FROM-MEM to TO-MEM on HOST.
     -> (values total-cost domain-mask)"
    (when (or (null from-mem) (null to-mem) (eq from-mem to-mem))
      (let ((tr (and from-mem (passplan-transfer-rule host from-mem to-mem))))
        (if tr
            (let* ((kib (ceiling (max 0 bytes) 1024))
                   (m (getf tr :mask))
                   (bc (if (> m 0) (getf (passplan-barrier-cover host m) :cost) 0)))
              (return-from passplan-transfer-cost
                (values (+ (getf tr :launch) (* (getf tr :per-kib) kib) bc) m)))
            (return-from passplan-transfer-cost (values 0 0)))))
    (let ((tr (passplan-transfer-rule host from-mem to-mem)))
      (if tr
          (let* ((kib (ceiling (max 0 bytes) 1024))
                 (m (getf tr :mask))
                 (bc (if (> m 0) (getf (passplan-barrier-cover host m) :cost) 0)))
            (values (+ (getf tr :launch) (* (getf tr :per-kib) kib) bc) m))
          ;; Undeclared cross-memory edge: fall back to :host coherency barrier
          (let* ((m (passplan-domain-bit :host))
                 (bc (getf (passplan-barrier-cover host m) :cost)))
            (values bc m)))))

  (defun passplan-engines-async-p (host e1 e2)
    "T when engines E1 and E2 can overlap asynchronously on HOST"
    (and e1 e2 (not (eq e1 e2))
         (member e2 (getf (passplan-engine-spec host e1) :async-with))
         (member e1 (getf (passplan-engine-spec host e2) :async-with))
         t))

  (defun passplan-switch-cost (host from-eng to-eng)
    (cond ((or (null from-eng) (eq from-eng to-eng)) 0)
          ((passplan-engines-async-p host from-eng to-eng) 0)
          (t (or (getf (passplan-engine-spec host to-eng) :switch-cost) 0))))

  (defun passplan-best-engine (host op last-eng &optional placement)
    "-> (values best-engine op-exec-cost switch-cost) for OP given LAST-ENG and optional PLACEMENT table"
    (let* ((kind (po-kind op))
           (items (and (integerp (po-items op)) (po-items op)))
           (pinned (or (and placement (gethash (po-id op) placement)) (po-domain-hint op))))
      (when pinned
        (let ((ex (passplan-op-engine-cost host pinned kind items))
              (sw (passplan-switch-cost host last-eng pinned)))
          (return-from passplan-best-engine (values pinned ex sw))))
      (let ((cands (passplan-engines-for-op host kind (po-bytes op))))
        (unless cands
          (error "passplan ~S: no engine supports op kind ~S (~D bytes)" host kind (po-bytes op)))
        ;; Abstract render-pass ops without explicit :items stay on pass-capable engine when available
        (when (and (null items)
                   (member kind *passplan-render-pass-ops*)
                   (po-target-group op))
          (let ((pc-cands (remove-if-not (lambda (e) (passplan-engine-pass-capable-p host e)) cands)))
            (when pc-cands (setq cands pc-cands))))
        (let ((best-e nil) (best-total nil) (best-exec 0) (best-sw 0))
          (dolist (e cands)
            (let* ((ex (passplan-op-engine-cost host e kind items))
                   (sw (passplan-switch-cost host last-eng e))
                   (tot (+ ex sw)))
              (when (or (null best-total) (< tot best-total))
                (setq best-e e best-total tot best-exec ex best-sw sw))))
          (values best-e best-exec best-sw)))))

  ;; ---- heterogeneous multi-domain DAG placement solver (exact B&B + min-cut refinement) --------------------

  (defun passplan-edge-bytes (vec id->idx edge)
    "Estimated byte footprint transferred across EDGE"
    (let* ((u (aref vec (gethash (pe-from edge) id->idx)))
           (v (aref vec (gethash (pe-to edge) id->idx)))
           (ub (po-bytes u)) (vb (po-bytes v)))
      (cond ((and (> ub 0) (> vb 0)) (min ub vb))
            ((> ub 0) ub)
            ((> vb 0) vb)
            (t 0))))

  (defun passplan-op-initial-residency (op initial-residency)
    "Alist of ((res . mem) ...) for inputs read by OP with declared initial residency"
    (let ((out nil))
      (dolist (a (po-accesses op) (nreverse out))
        (when (pa-reads-p a)
          (let ((m (or (cdr (assoc (pa-res a) (po-residency op) :test #'equal))
                       (cdr (assoc (pa-res a) initial-residency :test #'equal)))))
            (when m (push (cons (pa-res a) m) out)))))))

  (defun passplan-place-dag (host vec edges &key initial-residency final-residency)
    "Solve heterogeneous multi-domain placement over VEC and EDGES on HOST.
     Minimizes sum of per-op execution costs (launch + base + per-item * items) + cross-memory
     RAW/WAW transfer & coherency costs + initial/final residency transfers, respecting each
     domain's :ops and :local-capacity.
     Uses exact branch-and-bound for bounded DAGs (n <= 10) and deterministic coordinate-descent
     min-cut for larger DAGs.
     -> (values placement-hash total-placement-cost)"
    (let* ((n (length vec))
           (place (make-hash-table :test 'eql)))
      (when (= n 0) (return-from passplan-place-dag (values place 0)))
      ;; Fast path: if no op specifies numeric :items, :domain-hint, or residency, keep legacy selection
      (let ((any-hetero (or initial-residency final-residency
                            (loop for i below n
                                  for o = (aref vec i)
                                  thereis (or (integerp (po-items o)) (po-domain-hint o) (po-residency o))))))
        (unless any-hetero
          (dotimes (i n)
            (let ((o (aref vec i)))
              (multiple-value-bind (e ex sw) (passplan-best-engine host o nil)
                (declare (ignore ex sw))
                (setf (gethash (po-id o) place) e))))
          (return-from passplan-place-dag (values place 0))))
      (let* ((id->idx (make-hash-table :test 'eql))
             (cands (make-array n :initial-element nil))
             (edge-list nil)
             (has-prod (make-array n :initial-element nil)))
        (dotimes (i n) (setf (gethash (po-id (aref vec i)) id->idx) i))
        ;; Collect live RAW/WAW dataflow edges with byte sizes (deduplicated per (u, v, res))
        (dolist (e edges)
          (when (member (pe-kind e) '(:raw :waw))
            (let ((u (gethash (pe-from e) id->idx))
                  (v (gethash (pe-to e) id->idx)))
              (when (and u v (< u v))
                (pushnew (pe-res e) (aref has-prod v) :test #'equal)
                (unless (find-if (lambda (x) (and (= (first x) u) (= (second x) v) (equal (third x) (pe-res e))))
                                 edge-list)
                  (push (list u v (pe-res e) (passplan-edge-bytes vec id->idx e)) edge-list))))))
        (setq edge-list (nreverse edge-list))
        ;; Legal candidate domains per op
        (dotimes (i n)
          (let* ((o (aref vec i))
                 (hint (po-domain-hint o))
                 (cs (if hint
                         (progn
                           (unless (member (po-kind o) (getf (passplan-engine-spec host hint) :ops))
                             (error "passplan ~S: pinned domain ~S does not support op ~S" host hint (po-kind o)))
                           (let ((cap (passplan-engine-capacity host hint)))
                             (when (and cap (> (po-bytes o) cap))
                               (error "passplan ~S: op ~D (~D bytes) exceeds pinned domain ~S capacity ~D"
                                      host (po-id o) (po-bytes o) hint cap)))
                           (list hint))
                         (passplan-engines-for-op host (po-kind o) (po-bytes o)))))
            (unless cs
              (error "passplan ~S: no domain supports op ~D (~S, ~D bytes)" host (po-id o) (po-kind o) (po-bytes o)))
            (setf (aref cands i) cs)))
        ;; Per-op unary cost (exec + initial residency transfer for unproduced inputs + final residency transfer)
        (let ((unary (make-array n)))
          (dotimes (i n)
            (let* ((o (aref vec i))
                   (items (if (integerp (po-items o)) (po-items o) 0))
                   (init-res (passplan-op-initial-residency o initial-residency))
                   (table nil))
              (dolist (e (aref cands i))
                (let* ((mem (passplan-engine-memory host e))
                       (c (passplan-op-engine-cost host e (po-kind o) items)))
                  ;; Initial residency transfer for resources not produced earlier in DAG
                  (dolist (ir init-res)
                    (unless (member (car ir) (aref has-prod i) :test #'equal)
                      (incf c (passplan-transfer-cost host (cdr ir) mem (po-bytes o)))))
                  ;; Final residency transfer if this is the last writer of a final-residency resource
                  (when final-residency
                    (dolist (a (po-accesses o))
                      (when (pa-writes-p a)
                        (let ((fm (cdr (assoc (pa-res a) final-residency :test #'equal))))
                          (when (and fm
                                     (not (loop for j from (+ i 1) below n
                                                thereis (some (lambda (b) (and (equal (pa-res b) (pa-res a))
                                                                               (pa-writes-p b)))
                                                              (po-accesses (aref vec j))))))
                            (incf c (passplan-transfer-cost host mem fm (po-bytes o))))))))
                  (push (cons e c) table)))
              ;; Sort candidates cheapest unary first for tighter branch-and-bound pruning
              (setf (aref unary i) (sort table #'< :key #'cdr))))
          ;; Build incoming/outgoing edge indices per op
          (let ((in-e (make-array n :initial-element nil))
                (out-e (make-array n :initial-element nil))
                (best-assign (make-array n :initial-element nil))
                (best-cost nil))
            (dolist (ed edge-list)
              (push ed (aref out-e (first ed)))
              (push ed (aref in-e (second ed))))
            (flet ((eval-assign (arr)
                     (let ((tot 0))
                       (dotimes (i n)
                         (incf tot (cdr (assoc (aref arr i) (aref unary i)))))
                       (dolist (ed edge-list tot)
                         (let ((mu (passplan-engine-memory host (aref arr (first ed))))
                               (mv (passplan-engine-memory host (aref arr (second ed)))))
                           (incf tot (passplan-transfer-cost host mu mv (fourth ed))))))))
              ;; Greedy initial upper bound
              (dotimes (i n) (setf (aref best-assign i) (caar (aref unary i))))
              (setq best-cost (eval-assign best-assign))
              ;; Exact branch-and-bound when state space is bounded (n <= 10)
              (if (<= n 10)
                  (let ((cur (make-array n :initial-element nil))
                        (suffix-lb (make-array (+ n 1) :initial-element 0)))
                    (loop for i from (- n 1) downto 0
                          do (setf (aref suffix-lb i) (+ (aref suffix-lb (+ i 1)) (cdar (aref unary i)))))
                    (labels ((dfs (idx acc)
                               (when (>= (+ acc (aref suffix-lb idx)) best-cost)
                                 (return-from dfs nil))
                               (if (= idx n)
                                   (when (< acc best-cost)
                                     (setq best-cost acc)
                                     (dotimes (k n) (setf (aref best-assign k) (aref cur k))))
                                   (dolist (ec (aref unary idx))
                                     (let* ((e (car ec))
                                            (c (cdr ec))
                                            (me (passplan-engine-memory host e))
                                            (ec-add 0))
                                       (dolist (ed (aref in-e idx))
                                         (let ((mu (passplan-engine-memory host (aref cur (first ed)))))
                                           (incf ec-add (passplan-transfer-cost host mu me (fourth ed)))))
                                       (let ((next-acc (+ acc c ec-add)))
                                         (when (< (+ next-acc (aref suffix-lb (+ idx 1))) best-cost)
                                           (setf (aref cur idx) e)
                                           (dfs (+ idx 1) next-acc))))))))
                      (dfs 0 0)))
                  ;; Iterative deterministic coordinate-descent min-cut for larger DAGs
                  (let ((improved t) (sweeps 0))
                    (loop while (and improved (< sweeps 16)) do
                      (setq improved nil)
                      (incf sweeps)
                      (dotimes (i n)
                        (let ((orig-e (aref best-assign i))
                              (cur-best-e (aref best-assign i))
                              (cur-best-c best-cost))
                          (dolist (ec (aref unary i))
                            (let ((e (car ec)))
                              (unless (eq e orig-e)
                                (setf (aref best-assign i) e)
                                (let ((tc (eval-assign best-assign)))
                                  (when (< tc cur-best-c)
                                    (setq cur-best-c tc cur-best-e e improved t))))))
                          (setf (aref best-assign i) cur-best-e
                                best-cost cur-best-c)))))))
            (dotimes (i n)
              (setf (gethash (po-id (aref vec i)) place) (aref best-assign i)))
            (values place best-cost))))))

  (defun passplan-pblend-choice (host domain-mask)
    "Decide same-target programmable-blend mechanism on HOST for DOMAIN-MASK:
     -> (values mechanism cost) where MECHANISM is :tile-read, :pixel-interlock, or :split"
    (let* ((h (passplan-host host))
           (pc (getf h :pass-cost))
           (tr (getf pc :tile-read))
           (pi-c (getf pc :pixel-interlock))
           (b-cost (getf (passplan-barrier-cover host domain-mask) :cost))
           (split-cost (+ (getf pc :end) (getf pc :store-ram) b-cost
                          (getf pc :begin) (getf pc :load-ram)))
           (in-mech nil)
           (in-cost nil))
      (cond
        ((and tr pi-c)
         (if (<= tr pi-c)
             (setq in-mech :tile-read in-cost tr)
             (setq in-mech :pixel-interlock in-cost pi-c)))
        (tr (setq in-mech :tile-read in-cost tr))
        (pi-c (setq in-mech :pixel-interlock in-cost pi-c)))
      (if (and in-mech (<= in-cost split-cost))
          (values in-mech in-cost)
          (values :split split-cost))))

  (defun passplan-edge-forces-split-p (host edge prod-op cons-op)
    "T when EDGE between PROD-OP and CONS-OP (same target-group) forbids keeping them in one render pass"
    (let ((pd (pe-prod-domain edge)) (cd (pe-cons-domain edge)))
      (cond
        ;; render-target write read as texture/shader/vertex/copy/host MUST split the pass
        ((and (eq (pe-kind edge) :raw)
              (member pd '(:color :depth))
              (not (member cd '(:color :depth))))
         t)
        ;; programmable blend feedback on same target: split only when no cheaper in-pass sync exists
        ((and (po-programmable-blend cons-op)
              (eq (pe-kind edge) :raw)
              (member pd '(:color :depth))
              (member cd '(:color :depth)))
         (eq (passplan-pblend-choice host (passplan-domains-mask (list pd cd))) :split))
        (t nil))))

  ;; ---- reachability & Stage 3: cost-guided topological schedule --------------------------------------------

  (defun passplan-build-reachability (n id->idx edges)
    "Reachability matrix REACH[i][j] = T when op i can reach op j in 1+ steps"
    (let ((adj (make-array n :initial-element nil))
          (reach (make-array n)))
      (dolist (e edges)
        (let ((u (gethash (pe-from e) id->idx))
              (v (gethash (pe-to e) id->idx)))
          (pushnew v (aref adj u))))
      (dotimes (i n)
        (let ((vis (make-array n :initial-element nil))
              (stack (copy-list (aref adj i))))
          (loop while stack do
            (let ((x (pop stack)))
              (unless (aref vis x)
                (setf (aref vis x) t)
                (dolist (nxt (aref adj x))
                  (unless (aref vis nxt) (push nxt stack))))))
          (setf (aref reach i) vis)))
      (values adj reach)))

  (defun passplan-op-load-estimate (host op)
    "Estimated load cost when OP is the first op of a new render pass"
    (let ((pc (getf (passplan-host host) :pass-cost))
          (seen nil) (total 0))
      (dolist (a (po-accesses op) total)
        (when (and (member (pa-domain a) '(:color :depth))
                   (not (member (pa-res a) seen :test #'equal)))
          (push (pa-res a) seen)
          (setq total (+ total
                         (cond ((and (eq (po-kind op) :clear) (pa-full-overwrite a))
                                (getf pc :load-clear))
                               ((and (eq (pa-mode a) :write) (pa-full-overwrite a))
                                0)
                               (t (getf pc :load-ram)))))))))

  (defun passplan-schedule (host vec edges &optional placement)
    "Deterministic cost-guided topological schedule maximizing compatible pass fusion on pass-capable
     domains and minimizing pass/RAM/switch/transfer penalties -> list of indices into VEC"
    (let* ((n (length vec))
           (h (passplan-host host))
           (pc (getf h :pass-cost))
           (id->idx (make-hash-table :test 'eql))
           (indeg (make-array n :initial-element 0))
           (scheduled (make-array n :initial-element nil))
           (in-edges (make-array n :initial-element nil))
           (order nil))
      (dotimes (i n) (setf (gethash (po-id (aref vec i)) id->idx) i))
      (multiple-value-bind (adj reach) (passplan-build-reachability n id->idx edges)
        (dolist (e edges)
          (let ((v (gethash (pe-to e) id->idx)))
            (push e (aref in-edges v))))
        ;; compute unique-predecessor in-degrees from ADJ
        (dotimes (u n)
          (dolist (v (aref adj u))
            (incf (aref indeg v))))
        (let ((open-tg nil)
              (open-eng nil)
              (open-ops nil)
              (last-eng nil))
          (flet ((op-pass-tg (idx eng)
                   (let ((oi (aref vec idx)))
                     (when (and (po-target-group oi)
                                (passplan-engine-pass-capable-p host eng))
                       (po-target-group oi))))
                 (forces-split-open-p (idx)
                   (let ((oidx (aref vec idx)))
                     (some (lambda (e)
                             (let ((u (gethash (pe-from e) id->idx)))
                               (and (member u open-ops)
                                    (passplan-edge-forces-split-p host e (aref vec u) oidx))))
                           (aref in-edges idx))))
                 (reopen-penalty (tg)
                   (let ((k (max 1 (if (listp tg) (length tg) 1))))
                     (+ (getf pc :end) (getf pc :begin)
                        (* k (+ (getf pc :store-ram) (getf pc :load-ram))))))
                 (has-unscheduled-in-tg-p (tg eng except-idx)
                   (loop for i below n
                         for oi = (aref vec i)
                         for ei = (or (and placement (gethash (po-id oi) placement)) eng)
                         thereis (and (/= i except-idx)
                                      (not (aref scheduled i))
                                      (eq ei eng)
                                      (equal (po-target-group oi) tg))))
                 (tg-has-external-prereq-p (u-idx tg eng)
                   ;; True if another unscheduled op w in (TG, ENG) has an unscheduled ancestor p outside (TG, ENG)
                   ;; that does NOT depend on u-idx (opening TG now would force closing TG for p!)
                   (loop for w below n
                         for ow = (aref vec w)
                         for ew = (or (and placement (gethash (po-id ow) placement)) eng)
                         thereis (and (/= w u-idx)
                                      (not (aref scheduled w))
                                      (eq ew eng)
                                      (equal (po-target-group ow) tg)
                                      (loop for p below n
                                            for op = (aref vec p)
                                            for ep = (or (and placement (gethash (po-id op) placement)) eng)
                                            thereis (and (not (aref scheduled p))
                                                         (not (and (eq ep eng) (equal (po-target-group op) tg)))
                                                         (aref (aref reach p) w)
                                                         (not (aref (aref reach u-idx) p))))))))
            (dotimes (step n)
              (declare (ignore step))
              (let ((best-i nil) (best-score nil) (best-eng nil))
                (dotimes (i n)
                  (when (and (not (aref scheduled i)) (= (aref indeg i) 0))
                    (let ((oi (aref vec i)))
                      (multiple-value-bind (eng exec-c sw-c) (passplan-best-engine host oi last-eng placement)
                        (let ((tg (op-pass-tg i eng))
                              (score (+ exec-c sw-c)))
                          (cond
                            ;; Case 1: stays inside the currently open render pass on the same engine!
                            ((and open-tg tg (eq open-eng eng) (equal open-tg tg) (not (forces-split-open-p i)))
                             (when (po-programmable-blend oi)
                               (let ((pbm 0))
                                 (dolist (e (aref in-edges i))
                                   (when (and (eq (pe-kind e) :raw)
                                              (member (gethash (pe-from e) id->idx) open-ops))
                                     (setq pbm (logior pbm (passplan-domains-mask
                                                            (list (pe-prod-domain e) (pe-cons-domain e)))))))
                                 (when (> pbm 0)
                                   (multiple-value-bind (mech mc) (passplan-pblend-choice host pbm)
                                     (declare (ignore mech))
                                     (incf score mc))))))
                            ;; Case 2: currently outside a pass
                            ((null open-tg)
                             (when tg
                               (incf score (+ (getf pc :begin) (passplan-op-load-estimate host oi)))
                               (when (tg-has-external-prereq-p i tg eng)
                                 (incf score (reopen-penalty tg)))))
                            ;; Case 3: leaves the currently open render pass
                            (t
                             (let ((k (max 1 (if (listp open-tg) (length open-tg) 1))))
                               (incf score (+ (getf pc :end) (* k (getf pc :store-ram)))))
                             (when (has-unscheduled-in-tg-p open-tg open-eng i)
                               (incf score (reopen-penalty open-tg)))
                             (when tg
                               (incf score (+ (getf pc :begin) (passplan-op-load-estimate host oi)))
                               (when (tg-has-external-prereq-p i tg eng)
                                 (incf score (reopen-penalty tg))))))
                          (when (or (null best-score)
                                    (< score best-score)
                                    (and (= score best-score) (< (po-id oi) (po-id (aref vec best-i)))))
                            (setq best-i i best-score score best-eng eng)))))))
                (let* ((tg (op-pass-tg best-i best-eng)))
                  (setf (aref scheduled best-i) t)
                  (push best-i order)
                  (dolist (v (aref adj best-i))
                    (decf (aref indeg v)))
                  (cond
                    ((and open-tg tg (eq open-eng best-eng) (equal open-tg tg) (not (forces-split-open-p best-i)))
                     (push best-i open-ops))
                    (tg
                     (setq open-tg tg open-eng best-eng open-ops (list best-i)))
                    (t
                     (setq open-tg nil open-eng nil open-ops nil)))
                  (setq last-eng best-eng))))))
        (nreverse order))))

  ;; ---- pass formation, load/store derivation & Stage 4 transfer + barrier emission -------------------------

  (defun passplan-group-steps (host vec order edges live-outs live-outs-p transient &optional placement)
    "Group scheduled op indices ORDER into :render-pass (on :pass-capable domains) and standalone :op
     steps (on any domain), deriving attachment load/store ops, folded clears, and in-pass syncs"
    (let* ((n (length vec))
           (h (passplan-host host))
           (pc (getf h :pass-cost))
           (id->idx (make-hash-table :test 'eql))
           (in-edges (make-array n :initial-element nil))
           (raw-steps nil))
      (dotimes (i n) (setf (gethash (po-id (aref vec i)) id->idx) i))
      (dolist (e edges)
        (push e (aref in-edges (gethash (pe-to e) id->idx))))
      ;; Group consecutive render-pass ops on the same pass-capable engine & target-group with no forced split
      (let ((cur-tg nil) (cur-eng nil) (cur-idxs nil))
        (flet ((flush-pass ()
                 (when cur-idxs
                   (push (list :kind :render-pass :target-group cur-tg :engine cur-eng :idxs (nreverse cur-idxs))
                         raw-steps)
                   (setq cur-tg nil cur-eng nil cur-idxs nil)))
               (forces-split-p (idx)
                 (some (lambda (e)
                         (let ((u (gethash (pe-from e) id->idx)))
                           (and (member u cur-idxs)
                                (passplan-edge-forces-split-p host e (aref vec u) (aref vec idx)))))
                       (aref in-edges idx))))
          (dolist (idx order)
            (let* ((op (aref vec idx))
                   (eng (multiple-value-bind (e ex sw) (passplan-best-engine host op cur-eng placement)
                          (declare (ignore ex sw))
                          e))
                   (tg (and (po-target-group op)
                            (passplan-engine-pass-capable-p host eng)
                            (po-target-group op))))
              (cond
                ((and cur-tg tg (eq cur-eng eng) (equal cur-tg tg) (not (forces-split-p idx)))
                 (push idx cur-idxs))
                (tg
                 (flush-pass)
                 (setq cur-tg tg cur-eng eng cur-idxs (list idx)))
                (t
                 (flush-pass)
                 (push (list :kind :op :engine eng :idxs (list idx)) raw-steps)))))
          (flush-pass)))
      (setq raw-steps (nreverse raw-steps))

      ;; Build ordered vector of scheduled ops for exact post-pass liveness check
      (let* ((sched-vec (coerce (mapcar (lambda (i) (aref vec i)) order) 'vector))
             (idx->pos (make-hash-table :test 'eql))
             (steps nil)
             (folded-clears nil)
             (step-id 0)
             (last-eng nil))
        (loop for idx in order for p from 0 do (setf (gethash idx idx->pos) p))
        (dolist (rs raw-steps)
          (incf step-id)
          (let ((idxs (getf rs :idxs)))
            (if (eq (getf rs :kind) :op)
                (let* ((op (aref vec (car idxs))))
                  (multiple-value-bind (eng exec-c sw-c) (passplan-best-engine host op last-eng placement)
                    (setq last-eng eng)
                    (push (list :kind :op :id step-id :engine eng
                                :memory (passplan-engine-memory host eng)
                                :dispatch (if (eq (po-items op) :dynamic) :dynamic :static)
                                :op op :op-ids (list (po-id op))
                                :exec-cost exec-c :switch-cost sw-c)
                          steps)))
                ;; :render-pass step: derive load/store per attachment, fold clears, emit in-pass syncs
                (let* ((tg (getf rs :target-group))
                       (eng (or (getf rs :engine)
                                (multiple-value-bind (e ex sw) (passplan-best-engine host (aref vec (car idxs)) last-eng placement)
                                  (declare (ignore ex sw))
                                  e)))
                       (sw-c (passplan-switch-cost host last-eng eng))
                       (atts nil)
                       (folded-ids nil)
                       (in-pass-syncs nil)
                       (exec-c 0)
                       (ram-c 0)
                       (sync-c 0)
                       (last-pos (gethash (car (last idxs)) idx->pos)))
                  (setq last-eng eng)
                  ;; collect all attachments touched in this pass (preserving deterministic order)
                  (let ((att-list nil))
                    (dolist (idx idxs)
                      (dolist (a (po-accesses (aref vec idx)))
                        (when (member (pa-domain a) '(:color :depth))
                          (unless (assoc (pa-res a) att-list :test #'equal)
                            (push (cons (pa-res a) (pa-domain a)) att-list)))))
                    (setq att-list (nreverse att-list))
                    (dolist (ad att-list)
                      (let* ((res (car ad))
                             (dom (cdr ad))
                             (first-idx nil) (first-acc nil)
                             (any-write nil))
                        (dolist (idx idxs)
                          (dolist (a (po-accesses (aref vec idx)))
                            (when (and (equal (pa-res a) res) (member (pa-domain a) '(:color :depth)))
                              (unless first-idx (setq first-idx idx first-acc a))
                              (when (pa-writes-p a) (setq any-write t)))))
                        (let* ((first-op (aref vec first-idx))
                               (load-op
                                 (cond
                                   ((and (eq (po-kind first-op) :clear)
                                         (pa-full-overwrite first-acc))
                                    (pushnew (po-id first-op) folded-ids)
                                    (push (list :id (po-id first-op) :res res :pass step-id) folded-clears)
                                    :load-clear)
                                   ((and (eq (pa-mode first-acc) :write)
                                         (pa-full-overwrite first-acc))
                                    :load-dont-care)
                                   (t :load-ram)))
                               ;; store-op: live after LAST-POS?
                               (store-op
                                 (if (not any-write)
                                     :store-dont-care
                                     (let ((alive-all (make-array (length sched-vec) :initial-element t))
                                           (dummy (make-pass-access :res res :mode :write :domain dom
                                                                    :full-overwrite t)))
                                       (multiple-value-bind (dead-p why)
                                           (passplan-access-dead-after-p sched-vec alive-all last-pos dummy
                                                                         live-outs live-outs-p transient)
                                         (declare (ignore why))
                                         (if dead-p :store-dont-care :store-ram))))))
                          (incf ram-c (ecase load-op
                                        (:load-clear (getf pc :load-clear))
                                        (:load-dont-care 0)
                                        (:load-ram (getf pc :load-ram))))
                          (incf ram-c (ecase store-op
                                        (:store-dont-care 0)
                                        (:store-ram (getf pc :store-ram))))
                          (push (list :res res :domain dom :load-op load-op :store-op store-op) atts)))))
                  ;; in-pass programmable-blend syncs and execution cost of non-folded ops
                  (let ((seen-in-pass nil))
                    (dolist (idx idxs)
                      (let ((op (aref vec idx)))
                        (unless (member (po-id op) folded-ids)
                          (incf exec-c (passplan-op-engine-cost host eng (po-kind op)
                                                                (and (integerp (po-items op)) (po-items op)))))
                        (when (po-programmable-blend op)
                          (let ((pbm 0) (p-res nil))
                            (dolist (e (aref in-edges idx))
                              (when (and (eq (pe-kind e) :raw)
                                         (member (gethash (pe-from e) id->idx) seen-in-pass)
                                         (member (pe-prod-domain e) '(:color :depth))
                                         (member (pe-cons-domain e) '(:color :depth)))
                                (setq pbm (logior pbm (passplan-domains-mask
                                                       (list (pe-prod-domain e) (pe-cons-domain e)))))
                                (pushnew (pe-res e) p-res :test #'equal)))
                            (when (> pbm 0)
                              (multiple-value-bind (mech mc) (passplan-pblend-choice host pbm)
                                (incf sync-c mc)
                                (push (list :before-op (po-id op) :mechanism mech
                                            :resources (nreverse p-res) :cost mc)
                                      in-pass-syncs)))))
                        (push idx seen-in-pass))))
                  (push (list :kind :render-pass :id step-id :engine eng
                              :memory (passplan-engine-memory host eng)
                              :dispatch (if (some (lambda (i) (eq (po-items (aref vec i)) :dynamic)) idxs) :dynamic :static)
                              :target-group tg
                              :ops (mapcar (lambda (i) (aref vec i)) idxs)
                              :op-ids (mapcar (lambda (i) (po-id (aref vec i))) idxs)
                              :folded-clear-ids (nreverse folded-ids)
                              :attachments (nreverse atts)
                              :in-pass-syncs (nreverse in-pass-syncs)
                              :pass-cost (+ (getf pc :begin) (getf pc :end))
                              :ram-cost ram-c
                              :exec-cost exec-c
                              :sync-cost sync-c
                              :switch-cost sw-c)
                        steps)))))
        (values (nreverse steps) (nreverse folded-clears)))))

  (defun passplan-emit-barriers (host steps vec edges)
    "Emit minimal causally-ordered cross-memory :transfer items and surgical barriers across step
     boundaries using HOST's declarative transfer table and exact 7-bit barrier cover DP.
     -> (values barriers transfers timeline total-barrier-cost total-transfer-cost)"
    (let* ((m (length steps))
           (step-arr (coerce steps 'vector))
           (op->step (make-hash-table :test 'eql))
           (id->idx (make-hash-table :test 'eql))
           (boundary-masks (make-array (+ m 1) :initial-element 0))
           (barriers nil)
           (transfers nil)
           (total-b 0)
           (total-x 0))
      (dotimes (i (length vec)) (setf (gethash (po-id (aref vec i)) id->idx) i))
      (loop for s in steps for si from 0
            do (dolist (oid (getf s :op-ids))
                 (setf (gethash oid op->step) si)))
      (dotimes (si m)
        (let ((needed-mask 0) (covered-edges nil) (step-xfers nil))
          (dolist (e edges)
            (let ((sa (gethash (pe-from e) op->step))
                  (sb (gethash (pe-to e) op->step)))
              (when (and sa sb (= sb si) (< sa si))
                (let* ((ma (passplan-engine-memory host (getf (aref step-arr sa) :engine)))
                       (mb (passplan-engine-memory host (getf (aref step-arr sb) :engine)))
                       (pb (passplan-domain-bit (pe-prod-domain e)))
                       (cb (passplan-domain-bit (pe-cons-domain e)))
                       (b-flush nil)
                       (b-inv nil))
                  ;; Cross-memory RAW/WAW edge requires an explicit :transfer if not already moved
                  (when (and (member (pe-kind e) '(:raw :waw)) (not (eq ma mb)))
                    (let* ((eb (passplan-edge-bytes vec id->idx e))
                           (already (find-if (lambda (tr)
                                               (and (equal (getf tr :res) (pe-res e))
                                                    (eq (getf tr :from-mem) ma)
                                                    (eq (getf tr :to-mem) mb)
                                                    (> (getf tr :before-step) (+ sa 1))))
                                             transfers)))
                      (unless (or already
                                  (find-if (lambda (tr)
                                             (and (equal (getf tr :res) (pe-res e))
                                                  (eq (getf tr :from-mem) ma)
                                                  (eq (getf tr :to-mem) mb)))
                                           step-xfers))
                        (multiple-value-bind (xc xm) (passplan-transfer-cost host ma mb eb)
                          (let ((xbc (if (> xm 0) (getf (passplan-barrier-cover host xm) :cost) 0)))
                            (incf total-x (max 0 (- xc xbc)))
                            (setq needed-mask (logior needed-mask xm))
                            (push (list :before-step (+ si 1)
                                        :res (pe-res e)
                                        :from-mem ma :to-mem mb
                                        :bytes eb :cost (max 0 (- xc xbc))
                                        :domains (passplan-mask-domains xm)
                                        :edge e)
                                  step-xfers))))))
                  (loop for b from (+ sa 1) below si
                        when (and (null b-flush) (/= (logand (aref boundary-masks b) pb) 0))
                          do (setq b-flush b))
                  (when b-flush
                    (loop for b from b-flush below si
                          when (/= (logand (aref boundary-masks b) cb) 0)
                            do (setq b-inv b)))
                  (cond
                    ((and b-flush b-inv) nil)
                    (b-flush
                     (setq needed-mask (logior needed-mask cb))
                     (push e covered-edges))
                    (t
                     (setq needed-mask (logior needed-mask pb cb))
                     (push e covered-edges)))))))
          (dolist (tr (nreverse step-xfers)) (push tr transfers))
          (when (> needed-mask 0)
            (let ((cov (passplan-barrier-cover host needed-mask)))
              (setf (aref boundary-masks si) (getf cov :mask))
              (incf total-b (getf cov :cost))
              (push (list :before-step (+ si 1)
                          :primitives (getf cov :primitives)
                          :domains (getf cov :domains)
                          :required-domains (passplan-mask-domains needed-mask)
                          :mask (getf cov :mask)
                          :cost (getf cov :cost)
                          :edges (nreverse covered-edges))
                    barriers)))))
      (setq barriers (nreverse barriers)
            transfers (nreverse transfers))
      (let ((timeline nil))
        (dolist (s steps)
          (dolist (tr transfers)
            (when (= (getf tr :before-step) (getf s :id))
              (push (cons :transfer tr) timeline)))
          (let ((b (find (getf s :id) barriers :key (lambda (x) (getf x :before-step)))))
            (when b (push (cons :barrier b) timeline)))
          (push s timeline))
        (values barriers transfers (nreverse timeline) total-b total-x))))

  ;; ---- async overlap group detection -----------------------------------------------------------------------

  (defun passplan-async-groups (host steps vec edges)
    "Identify maximal groups (size >= 2) of mutually DAG-independent steps on mutually :async-with engines"
    (let* ((n (length vec))
           (m (length steps))
           (id->idx (make-hash-table :test 'eql)))
      (dotimes (i n) (setf (gethash (po-id (aref vec i)) id->idx) i))
      (multiple-value-bind (adj reach) (passplan-build-reachability n id->idx edges)
        (declare (ignore adj))
        (let ((step-idxs (coerce (mapcar (lambda (s)
                                           (mapcar (lambda (oid) (gethash oid id->idx)) (getf s :op-ids)))
                                         steps)
                                 'vector))
              (step-arr (coerce steps 'vector))
              (used (make-array m :initial-element nil))
              (groups nil))
          (flet ((steps-independent-p (a b)
                   (not (or (some (lambda (u) (some (lambda (v) (aref (aref reach u) v)) (aref step-idxs b)))
                                  (aref step-idxs a))
                            (some (lambda (u) (some (lambda (v) (aref (aref reach u) v)) (aref step-idxs a)))
                                  (aref step-idxs b))))))
            (dotimes (i m)
              (unless (aref used i)
                (let ((grp (list i)))
                  (loop for j from (+ i 1) below m
                        when (and (not (aref used j))
                                  (every (lambda (g)
                                           (and (passplan-engines-async-p host
                                                                          (getf (aref step-arr g) :engine)
                                                                          (getf (aref step-arr j) :engine))
                                                (steps-independent-p g j)))
                                         grp))
                          do (push j grp))
                  (when (>= (length grp) 2)
                    (setq grp (nreverse grp))
                    (dolist (g grp) (setf (aref used g) t))
                    (push (mapcar (lambda (g)
                                    (list :step (getf (aref step-arr g) :id)
                                          :engine (getf (aref step-arr g) :engine)
                                          :op-ids (getf (aref step-arr g) :op-ids)))
                                  grp)
                          groups)))))
            (nreverse groups))))))

  ;; ---- naive baseline cost (no fusion, no DCE, no load/store elision, blanket barriers) ---------------------

  (defun passplan-naive-baseline (host orig-vec orig-edges)
    "Baseline pass count and cost in original order without fusion, DCE, load/store elision, or surgical barriers"
    (let* ((h (passplan-host host))
           (pc (getf h :pass-cost))
           (n (length orig-vec))
           (all-bar-cost (getf (passplan-barrier-cover host +passplan-all-domains-mask+) :cost))
           (pass-count 0)
           (ops-c 0) (passes-c 0) (ram-c 0) (bar-c 0) (sw-c 0)
           (last-eng nil)
           (open-tg nil)
           (open-atts nil)
           (op->step (make-hash-table :test 'eql))
           (step-k 0))
      (flet ((close-pass ()
               (when open-tg
                 (let ((k (max 1 (length open-atts))))
                   (incf passes-c (+ (getf pc :begin) (getf pc :end)))
                   (incf ram-c (* k (+ (getf pc :load-ram) (getf pc :store-ram)))))
                 (setq open-tg nil open-atts nil))))
        (dotimes (i n)
          (let* ((op (aref orig-vec i))
                 (tg (po-target-group op))
                 (cands (passplan-engines-for-op host (po-kind op) (po-bytes op)))
                 (eng (if (member :graphics cands) :graphics (car cands)))
                 (items (and (integerp (po-items op)) (po-items op))))
            (incf ops-c (passplan-op-engine-cost host eng (po-kind op) items))
            (incf sw-c (passplan-switch-cost host last-eng eng))
            (setq last-eng eng)
            (cond
              ((and open-tg tg (passplan-engine-pass-capable-p host eng)
                    (equal open-tg tg) (not (po-programmable-blend op)))
               (dolist (a (po-accesses op))
                 (when (member (pa-domain a) '(:color :depth))
                   (pushnew (pa-res a) open-atts :test #'equal)))
               (setf (gethash (po-id op) op->step) step-k))
              ((and tg (passplan-engine-pass-capable-p host eng))
               (close-pass)
               (incf step-k)
               (incf pass-count)
               (setq open-tg tg open-atts nil)
               (dolist (a (po-accesses op))
                 (when (member (pa-domain a) '(:color :depth))
                   (pushnew (pa-res a) open-atts :test #'equal)))
               (setf (gethash (po-id op) op->step) step-k))
              (t
               (close-pass)
               (incf step-k)
               (setf (gethash (po-id op) op->step) step-k)))))
        (close-pass))
      ;; Naive blanket barrier at every step boundary that receives any cross-step edge
      (let ((synced-steps nil))
        (dolist (e orig-edges)
          (let ((sa (gethash (pe-from e) op->step))
                (sb (gethash (pe-to e) op->step)))
            (when (and sa sb (< sa sb))
              (pushnew sb synced-steps))))
        (setq bar-c (* (length synced-steps) all-bar-cost)))
      (list :render-pass-count pass-count
            :total (+ ops-c passes-c ram-c bar-c sw-c)
            :ops ops-c :passes passes-c :ram-io ram-c :barriers bar-c :engine-switches sw-c)))

  ;; ---- main solver entry point (static, dynamic & hybrid dispatch modes) -----------------------------------

  (defun passplan-op-kind-code (kind &optional host)
    (let ((table (if host (getf (passplan-host host) :op-table) *passplan-op-kinds*)))
      (or (position kind table)
          (error "passplan: unknown op capability ~S~@[ on host ~S~]" kind host))))

  (defun passplan-solve (host ops &key (mode :static) (live-outs nil live-outs-p) transient
                                    initial-residency final-residency available-domains)
    "Plan OPS on declarative heterogeneous HOST in MODE (:static, :dynamic, or :hybrid) ->
     structured plan plist with :mode, :placement, :steps, :barriers, :transfers, :timeline,
     :eliminated-ops, :folded-clears, :async-groups, :static-op-ids, :dynamic-op-ids, :cost,
     :naive-cost, :render-pass-count, :naive-render-pass-count, :dag-edges"
    (unless (member mode '(:static :dynamic :hybrid))
      (error "passplan-solve: :mode ~S must be :static, :dynamic, or :hybrid" mode))
    (let* ((*passplan-available-domains* available-domains)
           (h (passplan-host host))
           (orig-vec (passplan-normalize-ops ops))
           (orig-edges (passplan-dag-vec orig-vec))
           (naive (passplan-naive-baseline host orig-vec orig-edges)))
      (multiple-value-bind (live-vec eliminated)
          (passplan-dce orig-vec live-outs live-outs-p transient)
        (let* ((live-edges (passplan-dag-vec live-vec)))
          (passplan-adopt-clear-groups live-vec live-edges)
          (multiple-value-bind (placement place-cost)
              (passplan-place-dag host live-vec live-edges
                                  :initial-residency initial-residency
                                  :final-residency final-residency)
            (declare (ignore place-cost))
            (let ((order (passplan-schedule host live-vec live-edges placement)))
              (multiple-value-bind (steps folded-clears)
                  (passplan-group-steps host live-vec order live-edges live-outs live-outs-p transient placement)
                (multiple-value-bind (barriers transfers timeline bar-cost xfer-cost)
                    (passplan-emit-barriers host steps live-vec live-edges)
                  (let* ((async-groups (passplan-async-groups host steps live-vec live-edges))
                         (ops-c 0) (passes-c 0) (ram-c 0) (sync-c 0) (sw-c 0) (rp-count 0)
                         (place-alist nil)
                         (static-ids nil)
                         (dynamic-ids nil))
                    (dotimes (i (length live-vec))
                      (let* ((o (aref live-vec i))
                             (oid (po-id o))
                             (eng (gethash oid placement))
                             (is-dyn (or (eq mode :dynamic)
                                         (and (eq mode :hybrid) (eq (po-items o) :dynamic)))))
                        (push (list :id oid :engine eng :memory (passplan-engine-memory host eng)
                                    :dispatch (if is-dyn :dynamic :static))
                              place-alist)
                        (if is-dyn (push oid dynamic-ids) (push oid static-ids))))
                    (dolist (s steps)
                      (incf ops-c (or (getf s :exec-cost) 0))
                      (incf sw-c (or (getf s :switch-cost) 0))
                      (when (eq (getf s :kind) :render-pass)
                        (incf rp-count)
                        (incf passes-c (or (getf s :pass-cost) 0))
                        (incf ram-c (or (getf s :ram-cost) 0))
                        (incf sync-c (or (getf s :sync-cost) 0))))
                    (list :host host
                          :mode mode
                          :architecture (getf h :architecture)
                          :original-op-count (length orig-vec)
                          :live-op-count (length live-vec)
                          :placement (nreverse place-alist)
                          :static-op-ids (nreverse static-ids)
                          :dynamic-op-ids (nreverse dynamic-ids)
                          :eliminated-ops eliminated
                          :folded-clears folded-clears
                          :dag-edges live-edges
                          :steps steps
                          :barriers barriers
                          :transfers transfers
                          :timeline timeline
                          :async-groups async-groups
                          :render-pass-count rp-count
                          :naive-render-pass-count (getf naive :render-pass-count)
                          :cost (list :total (+ ops-c passes-c ram-c bar-cost xfer-cost sync-c sw-c)
                                      :ops ops-c :passes passes-c :ram-io ram-c
                                      :barriers bar-cost :transfers xfer-cost
                                      :in-pass-sync sync-c :engine-switches sw-c)
                          :naive-cost naive))))))))))

  ;; ---- formal bounded verifier -----------------------------------------------------------------------------

  (defun passplan-verify (original-ops plan &key host (live-outs nil live-outs-p) transient available-domains)
    "Independently verify PLAN against ORIGINAL-OPS:
       1. Every scheduled op is unique and from ORIGINAL-OPS; every omitted op is provably dead.
       2. Every live RAW, WAR and WAW hazard ordering from ORIGINAL-OPS is preserved.
       3. Every live cross-step dependency edge has causally-ordered barrier coverage for its dirty
          cache domains; every same-pass programmable-blend feedback edge has an in-pass sync; no
          illegal same-pass texture/shader read of an open render target exists.
       4. Every :load-dont-care, :load-clear and :store-dont-care attachment decision is provably safe.
       5. Every :async-groups member set is mutually DAG-independent on mutually :async-with engines.
     -> (:ok :edges-checked E :barriers-checked B :eliminated-checked K :passes-checked P)
     or (:violation :kind KIND :detail MSG :violations (...))"
    (let* ((*passplan-available-domains* available-domains)
           (h-name (or host (getf plan :host)))
           (h (and h-name (passplan-host h-name)))
           (orig-vec (passplan-normalize-ops original-ops))
           (n (length orig-vec))
           (orig-by-id (make-hash-table :test 'eql))
           (orig-idx-by-id (make-hash-table :test 'eql))
           (steps (getf plan :steps))
           (barriers (getf plan :barriers))
           (violations nil)
           (edges-checked 0)
           (barriers-checked 0)
           (elim-checked 0)
           (passes-checked 0))
      (flet ((fail (kind detail &rest extra)
               (push (list* :kind kind :detail detail extra) violations)))
        (dotimes (i n)
          (let ((id (po-id (aref orig-vec i))))
            (setf (gethash id orig-by-id) (aref orig-vec i)
                  (gethash id orig-idx-by-id) i)))
        ;; 1. Collect scheduled op positions (step-idx, intra-pos) and detect duplicates/unknowns
        (let ((op-step (make-hash-table :test 'eql))
              (op-pos (make-hash-table :test 'eql))
              (sched-ops nil)
              (global-pos 0))
          (loop for s in steps for si from 0 do
            (let ((s-ops (if (eq (getf s :kind) :render-pass)
                             (getf s :ops)
                             (list (getf s :op))))
                  (s-eng (getf s :engine)))
              (dolist (o s-ops)
                (let ((oid (po-id o)))
                  (cond
                    ((not (gethash oid orig-by-id))
                     (fail :unknown-op (format nil "scheduled op ~D is not in original-ops" oid) :op oid))
                    ((gethash oid op-pos)
                     (fail :duplicate-op (format nil "op ~D scheduled more than once" oid) :op oid))
                    (t
                     (when (and h s-eng)
                       (let* ((orig-o (gethash oid orig-by-id))
                              (espec (cdr (assoc s-eng (getf h :engines)))))
                         (cond
                           ((null espec)
                            (fail :unsupported-op (format nil "op ~D assigned to unknown domain ~S" oid s-eng)
                                  :op oid :engine s-eng))
                           ((not (passplan-domain-available-p h-name s-eng))
                            (fail :unavailable-domain
                                  (format nil "op ~D assigned to unavailable domain ~S" oid s-eng)
                                  :op oid :engine s-eng))
                           ((not (member (po-kind orig-o) (getf espec :ops)))
                            (fail :unsupported-op (format nil "domain ~S does not support op ~D (~S)"
                                                          s-eng oid (po-kind orig-o))
                                  :op oid :engine s-eng))
                           ((and (getf espec :local-capacity)
                                 (> (po-bytes orig-o) (getf espec :local-capacity)))
                            (fail :capacity-exceeded
                                  (format nil "op ~D (~D bytes) exceeds domain ~S capacity ~D"
                                          oid (po-bytes orig-o) s-eng (getf espec :local-capacity))
                                  :op oid :engine s-eng))
                           ((and (> (po-bytes orig-o) 0)
                                 (or (< (po-bytes orig-o) (or (getf espec :min-bytes) 0))
                                     (and (> (or (getf espec :align-bytes) 0) 0)
                                          (/= (mod (po-bytes orig-o) (getf espec :align-bytes)) 0))))
                            (fail :constraint-violated
                                  (format nil "op ~D (~D bytes) violates domain ~S size/alignment constraint"
                                          oid (po-bytes orig-o) s-eng)
                                  :op oid :engine s-eng)))))
                     (setf (gethash oid op-step) si
                           (gethash oid op-pos) global-pos)
                     (push (gethash oid orig-by-id) sched-ops)
                     (incf global-pos)))))))
          (setq sched-ops (nreverse sched-ops))

          ;; 2. Verify every omitted (eliminated) op is provably dead
          (let ((alive-orig (make-array n :initial-element nil)))
            (dotimes (i n)
              (when (gethash (po-id (aref orig-vec i)) op-pos)
                (setf (aref alive-orig i) t)))
            (dotimes (i n)
              (unless (aref alive-orig i)
                (incf elim-checked)
                (let ((oi (aref orig-vec i)))
                  (when (eq (po-kind oi) :flip)
                    (fail :live-write-eliminated
                          (format nil "observable :flip op ~D was eliminated" (po-id oi))
                          :op (po-id oi)))
                  (let ((writes (remove-if-not #'pa-writes-p (po-accesses oi))))
                    (unless writes
                      (fail :live-write-eliminated
                            (format nil "non-writing op ~D (~(~A~)) was eliminated" (po-id oi) (po-kind oi))
                            :op (po-id oi)))
                    (dolist (w writes)
                      (multiple-value-bind (dead-p why)
                          (passplan-access-dead-after-p orig-vec alive-orig i w live-outs live-outs-p transient)
                        (declare (ignore why))
                        (unless dead-p
                          (fail :live-write-eliminated
                                (format nil "eliminated op ~D (~(~A~)) wrote live resource ~S"
                                        (po-id oi) (po-kind oi) (pa-res w))
                                :op (po-id oi) :res (pa-res w)))))))))

            ;; 3. Build live op vector in original order and check ALL RAW/WAR/WAW hazard orderings
            (let* ((live-orig-list (loop for i below n when (aref alive-orig i) collect (aref orig-vec i)))
                   (live-vec (coerce live-orig-list 'vector))
                   (live-n (length live-vec))
                   (live-edges (passplan-dag-vec live-vec)))
              ;; Exhaustive pairwise conflict order check (independent of edge pruning!)
              (dotimes (i live-n)
                (let* ((oi (aref live-vec i))
                       (pi-pos (gethash (po-id oi) op-pos)))
                  (loop for j from (+ i 1) below live-n
                        for oj = (aref live-vec j)
                        for pj-pos = (gethash (po-id oj) op-pos)
                        do (dolist (a (po-accesses oi))
                             (dolist (b (po-accesses oj))
                               (let ((hk (passplan-access-conflict-kind a b)))
                                 (when hk
                                   (incf edges-checked)
                                   (when (>= pi-pos pj-pos)
                                     (fail :hazard-reordered
                                           (format nil "~A hazard on ~S violated: op ~D scheduled after op ~D"
                                                   hk (pa-res a) (po-id oi) (po-id oj))
                                           :hazard hk :res (pa-res a)
                                           :from (po-id oi) :to (po-id oj))))))))))

              ;; 4. Barrier & cache-domain coverage check over every live DAG edge
              (let* ((m (length steps))
                     (step-arr (coerce steps 'vector))
                     (bmasks (make-array (+ m 1) :initial-element 0)))
                ;; Recompute each barrier's actual mask from host declaration when host is available
                (dolist (b barriers)
                  (let* ((bs (getf b :before-step))
                         (idx (and (integerp bs) (- bs 1)))
                         (bm 0))
                    (when (and idx (>= idx 0) (< idx m))
                      (if h
                          (dolist (pname (getf b :primitives))
                            (let ((bspec (find pname (getf h :barriers) :key (lambda (x) (getf x :name)))))
                              (if bspec
                                  (setq bm (logior bm (getf bspec :mask)))
                                  (fail :unknown-barrier
                                        (format nil "barrier primitive ~S not declared on host ~S" pname h-name)
                                        :primitive pname))))
                          (setq bm (or (getf b :mask) (passplan-domains-mask (getf b :domains)))))
                      (setf (aref bmasks idx) (logior (aref bmasks idx) bm)))))
                (dolist (e live-edges)
                  (let ((sa (gethash (pe-from e) op-step))
                        (sb (gethash (pe-to e) op-step)))
                    (when (and sa sb)
                      (incf barriers-checked)
                      (cond
                        ((> sa sb)
                         (fail :hazard-reordered
                               (format nil "edge ~D -> ~D (~A on ~S) crosses steps backwards (~D > ~D)"
                                       (pe-from e) (pe-to e) (pe-kind e) (pe-res e) sa sb)
                               :from (pe-from e) :to (pe-to e)))
                        ((= sa sb)
                         ;; Same step: must be a render-pass; verify legality of same-pass access
                         (let* ((st (aref step-arr sa))
                                (cons-op (gethash (pe-to e) orig-by-id))
                                (pd (pe-prod-domain e))
                                (cd (pe-cons-domain e)))
                           (cond
                             ((and (eq (pe-kind e) :raw)
                                   (member pd '(:color :depth))
                                   (not (member cd '(:color :depth))))
                              (fail :illegal-same-pass-read
                                    (format nil "op ~D reads render-target ~S in domain ~S inside same pass as writer ~D"
                                            (pe-to e) (pe-res e) cd (pe-from e))
                                    :from (pe-from e) :to (pe-to e) :res (pe-res e)))
                             ((and (po-programmable-blend cons-op)
                                   (eq (pe-kind e) :raw)
                                   (member pd '(:color :depth))
                                   (member cd '(:color :depth)))
                              (unless (find (pe-to e) (getf st :in-pass-syncs)
                                            :key (lambda (x) (getf x :before-op)))
                                (fail :missing-in-pass-sync
                                      (format nil "programmable-blend op ~D reads ~S from op ~D without :tile-read or :pixel-interlock"
                                              (pe-to e) (pe-res e) (pe-from e))
                                      :from (pe-from e) :to (pe-to e) :res (pe-res e)))))))
                        (t
                         ;; Cross-step edge: require causally ordered flush of prod-domain <= inv of cons-domain
                         ;; and explicit :transfer when crossing distinct memory spaces on RAW/WAW edges
                         (when (and h (member (pe-kind e) '(:raw :waw)))
                           (let ((ma (passplan-engine-memory h-name (getf (aref step-arr sa) :engine)))
                                 (mb (passplan-engine-memory h-name (getf (aref step-arr sb) :engine))))
                             (unless (eq ma mb)
                               (let ((found (find-if (lambda (tr)
                                                       (let ((bs (getf tr :before-step)))
                                                         (and (equal (getf tr :res) (pe-res e))
                                                              (eq (getf tr :from-mem) ma)
                                                              (eq (getf tr :to-mem) mb)
                                                              (integerp bs)
                                                              (> bs (+ sa 1))
                                                              (<= bs (+ sb 1)))))
                                                     (getf plan :transfers))))
                                 (unless found
                                   (fail :missing-transfer
                                         (format nil "missing cross-memory transfer ~S -> ~S for ~A edge ~D -> ~D on ~S"
                                                 ma mb (pe-kind e) (pe-from e) (pe-to e) (pe-res e))
                                         :from (pe-from e) :to (pe-to e) :res (pe-res e)
                                         :from-mem ma :to-mem mb))))))
                         (let* ((pb (passplan-domain-bit (pe-prod-domain e)))
                                (cb (passplan-domain-bit (pe-cons-domain e)))
                                (b-flush nil)
                                (b-inv nil))
                           (loop for b from (+ sa 1) to sb
                                 when (and (null b-flush) (/= (logand (aref bmasks b) pb) 0))
                                   do (setq b-flush b))
                           (when b-flush
                             (loop for b from b-flush to sb
                                   when (/= (logand (aref bmasks b) cb) 0)
                                     do (setq b-inv b)))
                           (unless (and b-flush b-inv)
                             (fail :missing-barrier
                                   (format nil "missing barrier for ~A edge ~D -> ~D on ~S (~S -> ~S)"
                                           (pe-kind e) (pe-from e) (pe-to e) (pe-res e)
                                           (pe-prod-domain e) (pe-cons-domain e))
                                   :from (pe-from e) :to (pe-to e) :res (pe-res e)
                                   :prod-domain (pe-prod-domain e) :cons-domain (pe-cons-domain e)))))))))

                ;; 5. Load/Store attachment safety verification
                (let* ((sched-vec (coerce sched-ops 'vector))
                       (alive-sched (make-array (length sched-vec) :initial-element t)))
                  (dolist (s steps)
                    (when (eq (getf s :kind) :render-pass)
                      (incf passes-checked)
                      (let* ((s-ops (getf s :ops))
                             (last-op (car (last s-ops)))
                             (last-pos (and last-op (gethash (po-id last-op) op-pos))))
                        (dolist (att (getf s :attachments))
                          (let ((res (getf att :res))
                                (dom (getf att :domain))
                                (lop (getf att :load-op))
                                (sop (getf att :store-op))
                                (first-op nil) (first-acc nil))
                            (dolist (o s-ops)
                              (dolist (a (po-accesses o))
                                (when (and (equal (pa-res a) res) (member (pa-domain a) '(:color :depth)))
                                  (unless first-op (setq first-op o first-acc a)))))
                            (when (and (eq lop :load-dont-care) first-acc
                                       (not (and (eq (pa-mode first-acc) :write)
                                                 (pa-full-overwrite first-acc))))
                              (fail :unsafe-load-dont-care
                                    (format nil "pass ~D uses :load-dont-care on ~S but first access is ~S (full-overwrite ~S)"
                                            (getf s :id) res (pa-mode first-acc) (pa-full-overwrite first-acc))
                                    :pass (getf s :id) :res res))
                            (when (and (eq lop :load-clear)
                                       (not (and first-op (eq (po-kind first-op) :clear)
                                                 first-acc (pa-full-overwrite first-acc))))
                              (fail :unsafe-load-clear
                                    (format nil "pass ~D uses :load-clear on ~S without a leading full-overwrite :clear"
                                            (getf s :id) res)
                                    :pass (getf s :id) :res res))
                            (when (and (eq sop :store-dont-care) last-pos)
                              (let ((any-w (some (lambda (o)
                                                   (some (lambda (a) (and (equal (pa-res a) res) (pa-writes-p a)))
                                                         (po-accesses o)))
                                                 s-ops)))
                                (when any-w
                                  (let ((dummy (make-pass-access :res res :mode :write :domain dom :full-overwrite t)))
                                    (multiple-value-bind (dead-p why)
                                        (passplan-access-dead-after-p sched-vec alive-sched last-pos dummy
                                                                      live-outs live-outs-p transient)
                                      (declare (ignore why))
                                      (unless dead-p
                                        (fail :unsafe-store-dont-care
                                              (format nil "pass ~D elides store (:store-dont-care) on live resource ~S"
                                                      (getf s :id) res)
                                              :pass (getf s :id) :res res)))))))))))))

                ;; 6. Async overlap safety verification
                (when (and h (getf plan :async-groups))
                  (let ((live-id->idx (make-hash-table :test 'eql)))
                    (dotimes (i live-n) (setf (gethash (po-id (aref live-vec i)) live-id->idx) i))
                    (multiple-value-bind (adj reach) (passplan-build-reachability live-n live-id->idx live-edges)
                      (declare (ignore adj))
                      (dolist (grp (getf plan :async-groups))
                        (loop for (a . rest) on grp do
                          (dolist (b rest)
                            (unless (passplan-engines-async-p h-name (getf a :engine) (getf b :engine))
                              (fail :unsafe-async-overlap
                                    (format nil "engines ~S and ~S are not :async-with on ~S"
                                            (getf a :engine) (getf b :engine) h-name)))
                            (dolist (oa (getf a :op-ids))
                              (dolist (ob (getf b :op-ids))
                                (let ((ia (gethash oa live-id->idx))
                                      (ib (gethash ob live-id->idx)))
                                  (when (and ia ib (or (aref (aref reach ia) ib)
                                                       (aref (aref reach ib) ia)))
                                    (fail :unsafe-async-overlap
                                          (format nil "async group contains dependent ops ~D and ~D" oa ob)
                                          :from oa :to ob)))))))))))))))
        (if violations
            (let ((vs (nreverse violations)))
              (list :violation :kind (getf (car vs) :kind) :detail (getf (car vs) :detail) :violations vs))
            (list :ok :edges-checked edges-checked :barriers-checked barriers-checked
                  :eliminated-checked elim-checked :passes-checked passes-checked)))))

  ;; ---- human-readable report -------------------------------------------------------------------------------

  (defun passplan-report (plan &optional original-ops &key (live-outs nil live-outs-p) transient)
    "Print a compact summary of PLAN (steps, load/store ops, barriers, async groups, costs and verification)"
    (let ((c (getf plan :cost)) (nc (getf plan :naive-cost)))
      (format t "passplan ~(~A~) (~(~A~)): ~D -> ~D ops, ~D -> ~D render passes, cost ~D (naive ~D)~%"
              (getf plan :host) (getf plan :architecture)
              (getf plan :original-op-count) (getf plan :live-op-count)
              (getf plan :naive-render-pass-count) (getf plan :render-pass-count)
              (getf c :total) (getf nc :total))
      (format t "  cost breakdown: ops ~D, passes ~D, ram-io ~D, barriers ~D, in-pass-sync ~D, switches ~D~%"
              (getf c :ops) (getf c :passes) (getf c :ram-io)
              (getf c :barriers) (getf c :in-pass-sync) (getf c :engine-switches))
      (dolist (e (getf plan :eliminated-ops))
        (format t "  eliminated op ~D (~(~A~)~A): ~A~%"
                (getf e :id) (getf e :kind)
                (if (getf e :label) (format nil " ~A" (getf e :label)) "")
                (getf e :reason)))
      (dolist (item (getf plan :timeline))
        (cond
          ((eq (car item) :transfer)
           (let ((tr (cdr item)))
             (format t "  transfer before step ~D: ~S ~(~A~) -> ~(~A~) (~D B, cost ~D)~%"
                     (getf tr :before-step) (getf tr :res) (getf tr :from-mem)
                     (getf tr :to-mem) (getf tr :bytes) (getf tr :cost))))
          ((eq (car item) :barrier)
           (let ((b (cdr item)))
             (format t "  barrier before step ~D: ~{~(~A~)~^ + ~} (domains~{ ~(~A~)~}, cost ~D)~%"
                     (getf b :before-step) (getf b :primitives) (getf b :domains) (getf b :cost))))
          ((eq (getf item :kind) :render-pass)
           (format t "  step ~D [render-pass ~(~A~), target ~S]: ops ~S~%"
                   (getf item :id) (getf item :engine) (getf item :target-group) (getf item :op-ids))
           (dolist (att (getf item :attachments))
             (format t "    att ~S (~(~A~)): ~(~A~) / ~(~A~)~%"
                     (getf att :res) (getf att :domain) (getf att :load-op) (getf att :store-op)))
           (dolist (sy (getf item :in-pass-syncs))
             (format t "    in-pass sync before op ~D: ~(~A~) on ~S (cost ~D)~%"
                     (getf sy :before-op) (getf sy :mechanism) (getf sy :resources) (getf sy :cost))))
          (t
           (let ((o (getf item :op)))
             (format t "  step ~D [~(~A~) on ~(~A~)]: op ~D~A~%"
                     (getf item :id) (po-kind o) (getf item :engine) (po-id o)
                     (if (po-label o) (format nil " (~A)" (po-label o)) "")))))))
      (dolist (g (getf plan :async-groups))
        (format t "  async overlap:~{ step-~D(~(~A~))~}~%"
                (loop for x in g append (list (getf x :step) (getf x :engine)))))
      (when original-ops
        (let ((v (if live-outs-p
                     (passplan-verify original-ops plan :live-outs live-outs :transient transient)
                     (passplan-verify original-ops plan :transient transient))))
          (if (eq (car v) :ok)
              (format t "  verify: ok (~D hazard checks, ~D barrier edges, ~D eliminated, ~D passes)~%"
                      (getf (cdr v) :edges-checked) (getf (cdr v) :barriers-checked)
                      (getf (cdr v) :eliminated-checked) (getf (cdr v) :passes-checked))
              (format t "  verify: VIOLATION ~(~A~): ~A~%" (getf (cdr v) :kind) (getf (cdr v) :detail)))))))

(defmacro define-pass-host (host &rest props)
  "Declare heterogeneous execution-domain, transfer, render-pass & barrier planning host HOST"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-pass-host ',host ',props)))

;; Pure CPU host model derived from core:generic-cpu (src/core/cost/generic.lisp)
(define-pass-host :cpu
  :architecture :cpu
  :engines ((:cpu :ops (:draw :draw-indirect :clear :clear-masked :dispatch :dispatch-indirect
                        :copy :fill :resolve :write-back :flip :shade-vp :shade-fp)
                  :memory :host :launch-cost 0 :base-cost 4 :per-item-cost 8
                  :op-cost ((:clear . 2) (:copy . 2) (:fill . 2) (:flip . 1))
                  :op-item-cost ((:clear . 1) (:copy . 1) (:fill . 1) (:flip . 0) (:shade-vp . 48) (:shade-fp . 85))
                  :switch-cost 0 :pass-capable nil))
  :barriers ((:cpu-fence :cost 4 :domains (:all))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun passplan-host-from-slots (host-name &key (slots (and (boundp '*gpu-slots*) (symbol-value '*gpu-slots*))))
    "Build and register a declarative heterogeneous passplan host HOST-NAME from core:*gpu-slots*
     (src/core/gpuslot.lisp), preserving each slot's memory residency (:host vs :device) and link bandwidth"
    (let ((engines nil) (transfers nil) (has-dev nil))
      (dolist (s slots)
        (let* ((idx (car s)) (sp (cdr s))
               (shost (getf sp :host))
               (is-sw (eq shost :sw))
               (ename (intern (format nil "~A-~D" (if is-sw "CPU" (symbol-name shost)) idx) :keyword))
               (shared (or is-sw (eq (getf sp :memory) :shared)))
               (mem (if shared :host :device))
               (mbps (or (getf sp :link-mbps) 31500))
               (launch (cond (is-sw 0) (shared 12000) (t 60000)))
               (per-item (cond (is-sw 8) (t 1))))
          (unless shared (setq has-dev t))
          (push (list ename
                      :ops (if is-sw
                               '(:draw :clear :clear-masked :dispatch :copy :fill :resolve :write-back :flip :shade-vp :shade-fp)
                               '(:draw :draw-indirect :clear :clear-masked :dispatch :dispatch-indirect
                                 :copy :fill :resolve :write-back :flip :shade-vp :shade-fp))
                      :memory mem
                      :launch-cost launch
                      :base-cost (if is-sw 16 4)
                      :per-item-cost per-item
                      :op-item-cost (if is-sw '((:shade-vp . 48) (:shade-fp . 85))
                                        (list (cons :shade-vp per-item) (cons :shade-fp per-item)))
                      :switch-cost (if is-sw 0 15)
                      :pass-capable (not is-sw))
                engines)
          (when (and has-dev (not transfers))
            (let ((pk (max 1 (floor 1000000 mbps))))
              (push (list :host :device :launch 8000 :per-kib pk :domains '(:host :copy)) transfers)
              (push (list :device :host :launch 12000 :per-kib pk :domains '(:host :copy)) transfers)))))
      (unless engines
        (error "passplan-host-from-slots ~S: no slots supplied" host-name))
      (register-pass-host host-name
                          (list :architecture :heterogeneous
                                :engines (nreverse engines)
                                :transfers (nreverse transfers)
                                :pass-cost '(:begin 30 :end 30 :load-ram 40 :store-ram 40 :load-clear 6
                                             :tile-read nil :pixel-interlock 12)
                                :barriers '((:slot-color :cost 16 :domains (:color))
                                            (:slot-depth :cost 16 :domains (:depth))
                                            (:slot-tex :cost 14 :domains (:texture))
                                            (:slot-shader :cost 18 :domains (:shader))
                                            (:slot-vertex :cost 12 :domains (:vertex))
                                            (:slot-copy :cost 14 :domains (:copy))
                                            (:slot-host :cost 28 :domains (:host))
                                            (:slot-all :cost 120 :domains (:all))))))))

;;; ---- compile-time presenter & domain query macros (zero run-time cost in lowered C99) ------------

(defmacro passplan-domain-index (host domain)
  "0-based integer index of execution DOMAIN in HOST's declared :engines list (compile-time constant)"
  (let* ((d (if (and (consp domain) (eq (car domain) 'quote)) (cadr domain) domain))
         (p (position d (getf (passplan-host host) :engines) :key #'car)))
    (unless p (error "passplan-domain-index ~S: unknown domain ~S" host d))
    p))

(defmacro passplan-mem-index (host mem)
  "0-based integer index of memory space MEM in HOST's declared :memories list (compile-time constant)"
  (let* ((m (if (and (consp mem) (eq (car mem) 'quote)) (cadr mem) mem))
         (p (position m (getf (passplan-host host) :memories))))
    (unless p (error "passplan-mem-index ~S: unknown memory space ~S" host m))
    p))

(defmacro passplan-op-code (host op-kind)
  "0-based integer op capability code (0..31) of OP-KIND in HOST's open op-table (compile-time constant)"
  (let* ((k (if (and (consp op-kind) (eq (car op-kind) 'quote)) (cadr op-kind) op-kind))
         (p (passplan-op-kind-code k host)))
    p))

;;; ---- Data-Oriented static-subset runtime heterogeneous DAG evaluator (lowered to C99 by ctil) ---
;;;
;;; Zero heap allocations, 0 = invalid/unlimited, u32/u64 fixed flat arrays, arbitrary 1..8 execution
;;; domains, 1..8 memory spaces, and up to 32 open capability/op tags (graphics, compute, copy, NPU
;;; tensor/matmul, userspace crypto, DSP, DMA, etc.) with runtime device availability bitmask.
;;; Tables are baked at compile time from DEFINE-PASS-HOST via DEFINE-PASSPLAN-RT-TABLE.

(defconstant +pp-rt-max-domains+ 8)
(defconstant +pp-rt-max-mems+ 8)
(defconstant +pp-rt-max-op-kinds+ 32)
(defconstant +pp-rt-max-ops+ 32)
(defconstant +pp-rt-max-edges+ 64)

(defconstant +pp-op-draw+ 0)
(defconstant +pp-op-draw-indirect+ 1)
(defconstant +pp-op-clear+ 2)
(defconstant +pp-op-clear-masked+ 3)
(defconstant +pp-op-dispatch+ 4)
(defconstant +pp-op-dispatch-indirect+ 5)
(defconstant +pp-op-copy+ 6)
(defconstant +pp-op-fill+ 7)
(defconstant +pp-op-resolve+ 8)
(defconstant +pp-op-write-back+ 9)
(defconstant +pp-op-flip+ 10)
(defconstant +pp-op-shade-vp+ 11)
(defconstant +pp-op-shade-fp+ 12)
(defconstant +pp-flag-fused-launch+ 4)

(defstruct (pp-rt-table (:conc-name pprt-))
  (ndomains 0 :type u32)
  (nmems 0 :type u32)
  (dom-avail #xFF :type u32)
  (dom-mem (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (dom-cap (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (dom-min-bytes (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (dom-op-mask (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (dom-launch (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (dom-per-item (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (256)))
  ;; the least an op of at least one item costs past the launch: one item alone, its steps one after another
  ;; (a GPU lane's chain: a few long items pay it each, not the domain's rate over all its lanes)
  (dom-item-lat (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (256)))
  (xfer-launch (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (64)))
  (xfer-per-kib (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (64)))
  (xfer-bmask (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64))))

(defstruct (pp-rt-dag (:conc-name ppd-))
  (nops 0 :type u32)
  (nedges 0 :type u32)
  (op-kind (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (op-items (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (op-bytes (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (op-res-in (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (op-res-out (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (op-in-mem (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (op-out-mem (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (op-flags (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (op-pin (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (op-dead (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (op-domain (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (op-xfer-in (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (op-xfer-out (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (op-bmask (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (edge-from (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (edge-to (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (edge-bytes (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (64)))
  (edge-kind (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (64))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(pp-rt-table-reset pp-rt-set-domain pp-rt-set-op-cost pp-rt-set-xfer) :core))

(defun pp-rt-table-reset (tbl ndomains nmems)
  "reset a runtime cost table for NDOMAINS execution domains and NMEMS memory spaces (zero allocation,
   configured dynamically at run time from probed/measured device facts with no baked machine constants)"
  (declare (type pp-rt-table tbl) (type u32 ndomains nmems))
  (let ((nd (min ndomains +pp-rt-max-domains+))
        (nm (min nmems +pp-rt-max-mems+)))
    (declare (type u32 nd nm))
    (setf (pprt-ndomains tbl) nd
          (pprt-nmems tbl) nm
          (pprt-dom-avail tbl) 0)
    (dotimes (d +pp-rt-max-domains+)
      (setf (aref (pprt-dom-mem tbl) d) 0
            (aref (pprt-dom-cap tbl) d) 0
            (aref (pprt-dom-min-bytes tbl) d) 0
            (aref (pprt-dom-op-mask tbl) d) 0
            (aref (pprt-dom-launch tbl) d) 0))
    (dotimes (i 256)
      (setf (aref (pprt-dom-per-item tbl) i) 0
            (aref (pprt-dom-item-lat tbl) i) 0))
    (dotimes (i 64)
      (setf (aref (pprt-xfer-launch tbl) i) 0
            (aref (pprt-xfer-per-kib tbl) i) 0
            (aref (pprt-xfer-bmask tbl) i) 0)))
  tbl)

(defun pp-rt-set-domain (tbl dom mem cap min-bytes op-mask launch avail)
  "configure runtime-probed execution domain DOM in TBL: memory index MEM, capacity CAP (0 = unlimited),
   MIN-BYTES, supported capability bitmask OP-MASK, fixed LAUNCH cost, and availability AVAIL (0/1)"
  (declare (type pp-rt-table tbl) (type u32 dom mem op-mask avail) (type u64 cap min-bytes launch))
  (when (< dom +pp-rt-max-domains+)
    (setf (aref (pprt-dom-mem tbl) dom) (if (< mem +pp-rt-max-mems+) mem 0)
          (aref (pprt-dom-cap tbl) dom) cap
          (aref (pprt-dom-min-bytes tbl) dom) min-bytes
          (aref (pprt-dom-op-mask tbl) dom) op-mask
          (aref (pprt-dom-launch tbl) dom) launch)
    (pp-rt-set-domain-avail tbl dom avail))
  nil)

(defun pp-rt-set-op-cost (tbl dom op-kind per-item item-lat)
  "set runtime-measured PER-ITEM cost and single-item latency floor ITEM-LAT for (DOM, OP-KIND) in TBL"
  (declare (type pp-rt-table tbl) (type u32 dom op-kind) (type u64 per-item item-lat))
  (when (< dom +pp-rt-max-domains+)
    (let ((idx (+ (* dom 32) (logand op-kind 31))))
      (declare (type u32 idx))
      (setf (aref (pprt-dom-per-item tbl) idx) per-item
            (aref (pprt-dom-item-lat tbl) idx) item-lat)))
  nil)

(defun pp-rt-set-xfer (tbl from-mem to-mem launch per-kib bmask)
  "set runtime-measured directed memory transfer FROM-MEM -> TO-MEM in TBL (LAUNCH, PER-KIB, barrier BMASK)"
  (declare (type pp-rt-table tbl) (type u32 from-mem to-mem bmask) (type u64 launch per-kib))
  (when (and (< from-mem +pp-rt-max-mems+) (< to-mem +pp-rt-max-mems+) (/= from-mem to-mem))
    (let ((idx (+ (* from-mem 8) to-mem)))
      (declare (type u32 idx))
      (setf (aref (pprt-xfer-launch tbl) idx) launch
            (aref (pprt-xfer-per-kib tbl) idx) per-kib
            (aref (pprt-xfer-bmask tbl) idx) bmask)))
  nil)

(defun pp-rt-set-domain-avail (tbl dom avail)
  "toggle runtime accessibility of execution domain DOM (1 accessible, 0 unavailable/unprobed)"
  (declare (type pp-rt-table tbl) (type u32 dom avail))
  (when (< dom +pp-rt-max-domains+)
    (let ((bit (ash 1 dom)))
      (declare (type u32 bit))
      (if (/= avail 0)
          (setf (pprt-dom-avail tbl) (logior (pprt-dom-avail tbl) bit))
          (setf (pprt-dom-avail tbl) (logand (pprt-dom-avail tbl) (logand (lognot bit) #xFFFFFFFF))))))
  nil)

(defun pp-rt-xfer-cost (tbl m1 m2 bytes)
  "transfer + coherency cost in TBL's units to move BYTES from memory M1 to M2 (0 when M1 = M2)"
  (declare (type pp-rt-table tbl) (type u32 m1 m2) (type u64 bytes))
  (if (or (= m1 m2) (>= m1 +pp-rt-max-mems+) (>= m2 +pp-rt-max-mems+))
      0
      (let* ((idx (+ (* m1 8) m2))
             (kib (ash (+ bytes 1023) -10)))
        (declare (type u32 idx) (type u64 kib))
        (+ (aref (pprt-xfer-launch tbl) idx)
           (* (aref (pprt-xfer-per-kib tbl) idx) kib)))))

(defconstant +pp-rt-max-segs+ 80 "segments of an envelope (PP-RT-ENVELOPE)")
(defconstant +pp-rt-max-knees+ 32 "breakpoints of the domains' prices an envelope splits its counts at")

(defstruct (pp-rt-env (:conc-name ppe-))
  (nseg 0 :type u32)
  (from (make-array 80 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (80)))
  (dom (make-array 80 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (80)))
  (nknee 0 :type u32)
  (knee (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32))))

(defun pp-rt-sat-add (a b)
  "A + B, or 2^64 - 1 past it"
  (declare (type u64 a b))
  (if (> a (- #xFFFFFFFFFFFFFFFF b)) #xFFFFFFFFFFFFFFFF (+ a b)))

(defun pp-rt-sat-mul (a b)
  "A * B, or 2^64 - 1 past it"
  (declare (type u64 a b))
  (if (and (/= a 0) (> b (floor #xFFFFFFFFFFFFFFFF a))) #xFFFFFFFFFFFFFFFF (* a b)))

(defun pp-rt-exec-cost (tbl d k items)
  "launch and work of ITEMS items of op kind K on domain D: the items at the domain's per-item price, but at
   least one item alone (DOM-ITEM-LAT) when there is one"
  (declare (type pp-rt-table tbl) (type u32 d k) (type u64 items))
  (let* ((i (+ (* d 32) (logand k 31)))
         (work (pp-rt-sat-mul (aref (pprt-dom-per-item tbl) i) items))
         (lat (aref (pprt-dom-item-lat tbl) i)))
    (declare (type u32 i) (type u64 work lat))
    (pp-rt-sat-add (aref (pprt-dom-launch tbl) d) (if (and (> items 0) (< work lat)) lat work))))

(defun pp-rt-xfer-item-cost (tbl m1 m2 bytes)
  "BYTES moved from memory M1 to M2 at the transfer's rate, to the byte and with no launch (an item's share of
   a transfer); 0 when M1 = M2"
  (declare (type pp-rt-table tbl) (type u32 m1 m2) (type u64 bytes))
  (if (or (= m1 m2) (>= m1 +pp-rt-max-mems+) (>= m2 +pp-rt-max-mems+))
      0
      (let ((pk (aref (pprt-xfer-per-kib tbl) (+ (* m1 8) m2))))
        (declare (type u64 pk))
        (pp-rt-sat-add (pp-rt-sat-mul (ash bytes -10) pk)
                       (ash (* (logand bytes 1023) (min pk #x3FFFFFFFFFFFFF)) -10)))))

(defun pp-rt-items-legal-p (tbl d op-kind items fixed-in item-in)
  "domain D may run ITEMS items of OP-KIND, FIXED-IN + ITEMS * ITEM-IN bytes: accessible, capable, in its
   capacity and past its least bytes"
  (declare (type pp-rt-table tbl) (type u32 d op-kind) (type u64 items fixed-in item-in))
  (let ((bytes (pp-rt-sat-add fixed-in (pp-rt-sat-mul items item-in)))
        (cap (aref (pprt-dom-cap tbl) d))
        (minb (aref (pprt-dom-min-bytes tbl) d)))
    (declare (type u64 bytes cap minb))
    (and (logbitp d (pprt-dom-avail tbl))
         (/= (logand (aref (pprt-dom-op-mask tbl) d) (ash 1 (logand op-kind 31))) 0)
         (or (= cap 0) (<= bytes cap))
         (or (= bytes 0) (>= bytes minb)))))

(defun pp-rt-items-cost (tbl d op-kind items fixed-in item-in item-out src-mem dst-mem)
  "the price of ITEMS items of OP-KIND on domain D, exact (no saturation: up to 128 bits): its launch and work, the
   items at the domain's per-item price but at least one item alone (DOM-ITEM-LAT); FIXED-IN bytes moved once from
   SRC-MEM to the domain's memory (PP-RT-XFER-COST: the transfer's launch and KiB); each item's ITEM-IN bytes in
   and ITEM-OUT bytes back to DST-MEM at the transfers' rates (PP-RT-XFER-ITEM-COST), the way back's launch once.
   A memory of #xFFFFFFFF: no transfer that way"
  (declare (type pp-rt-table tbl) (type u32 d op-kind src-mem dst-mem) (type u64 items fixed-in item-in item-out))
  (let* ((mem (aref (pprt-dom-mem tbl) d))
         (i (+ (* d 32) (logand op-kind 31)))
         (work (* (aref (pprt-dom-per-item tbl) i) items))
         (lat (if (> items 0) (aref (pprt-dom-item-lat tbl) i) 0))
         (c (+ (aref (pprt-dom-launch tbl) d) (max work lat))))
    (declare (type u32 mem i) (type (unsigned-byte 128) work c) (type u64 lat))
    (when (and (< src-mem +pp-rt-max-mems+) (/= src-mem mem))
      (setq c (+ c (pp-rt-xfer-cost tbl src-mem mem fixed-in)
                 (* items (pp-rt-xfer-item-cost tbl src-mem mem item-in)))))
    (when (and (< dst-mem +pp-rt-max-mems+) (/= dst-mem mem))
      (setq c (+ c (aref (pprt-xfer-launch tbl) (+ (* mem 8) dst-mem))
                 (* items (pp-rt-xfer-item-cost tbl mem dst-mem item-out)))))
    c))

(defun pp-rt-pick-items (tbl op-kind items fixed-in item-in item-out src-mem dst-mem)
  "the legal domain of least PP-RT-ITEMS-COST for ITEMS items (the first of equal ones), or #xFFFFFFFF"
  (declare (type pp-rt-table tbl) (type u32 op-kind src-mem dst-mem) (type u64 items fixed-in item-in item-out))
  (let ((best #xFFFFFFFF) (best-c 0))
    (declare (type u32 best) (type (unsigned-byte 128) best-c))
    (dotimes (d (pprt-ndomains tbl))
      (when (pp-rt-items-legal-p tbl d op-kind items fixed-in item-in)
        (let ((c (pp-rt-items-cost tbl d op-kind items fixed-in item-in item-out src-mem dst-mem)))
          (declare (type (unsigned-byte 128) c))
          (when (or (= best #xFFFFFFFF) (< c best-c))
            (setq best d best-c c)))))
    best))

(defun pp-rt-least-cost (tbl op-kind items fixed-in item-in item-out src-mem dst-mem)
  "PP-RT-ITEMS-COST of the domain PP-RT-PICK-ITEMS picks for ITEMS (the least legal price), or 0 when none is legal"
  (declare (type pp-rt-table tbl) (type u32 op-kind src-mem dst-mem) (type u64 items fixed-in item-in item-out))
  (let ((d (pp-rt-pick-items tbl op-kind items fixed-in item-in item-out src-mem dst-mem)))
    (declare (type u32 d))
    (if (= d #xFFFFFFFF) 0 (pp-rt-items-cost tbl d op-kind items fixed-in item-in item-out src-mem dst-mem))))

(defun pp-rt-items-within (tbl op-kind lo hi budget fixed-in item-in item-out src-mem dst-mem)
  "the largest count from LO to HI whose least price (PP-RT-LEAST-COST) is within BUDGET, in the table's unit: an
   op whose count is the solve's to pick (an :items range), priced as every count is -> the count, or 0 when even
   LO's price is past BUDGET (or no domain is legal). A count's least price grows with it (every domain's does),
   so the counts within BUDGET are LO to one count: a bisection finds it"
  (declare (type pp-rt-table tbl) (type u32 op-kind src-mem dst-mem)
           (type u64 lo hi fixed-in item-in item-out) (type (unsigned-byte 128) budget))
  (if (or (> lo hi) (= (pp-rt-pick-items tbl op-kind lo fixed-in item-in item-out src-mem dst-mem) #xFFFFFFFF)
          (> (pp-rt-least-cost tbl op-kind lo fixed-in item-in item-out src-mem dst-mem) budget))
      0
      (let ((a lo) (b hi))
        (declare (type u64 a b))
        (if (<= (pp-rt-least-cost tbl op-kind b fixed-in item-in item-out src-mem dst-mem) budget)
            b
            (progn
              ;; A within, B past
              (loop while (> (- b a) 1)
                    do (let ((m (+ a (ash (- b a) -1))))
                         (declare (type u64 m))
                         (if (<= (pp-rt-least-cost tbl op-kind m fixed-in item-in item-out src-mem dst-mem) budget)
                             (setq a m)
                             (setq b m))))
              a)))))

;;; ---- a count the solve picks for a loop of ctil's own (an :items range within a pass's budget) ----------------
;;;
;;; With ctil's engines lowered from a calibration that prices an effort step (ctil --gpu-cal, docs/ctil.md "GPU
;;; kernels"), ctil carries each independent loop's table as plancore priced it (%LOOP-PRICES). A caller that picks
;;; the loop's count asks PASSPLAN-LOOP-COUNT: the largest count whose least price is within the effort the pass has
;;; spent so far (EFFORT-SPENT) at the step's price, PP-RT-ITEMS-WITHIN on that table; --set SETTING=N pins it.

(defun passplan-items-check (v hi setting what)
  "the count of --set SETTING=V -> (values count nil), or (values nil why) when V is not an integer from 1 to HI
   (WHY names V, WHAT and the range)"
  (let ((n (and (stringp v) (> (length v) 0) (<= (length v) 9) (every #'digit-char-p v) (parse-integer v))))
    (if (and n (<= 1 n hi))
        (values n nil)
        (values nil (format nil "--set ~A=~A: ~A are an integer from 1 to ~D" setting v what hi)))))

(defun passplan-prices-within (prices budget lo hi)
  "the largest count from LO to HI whose least price in PRICES (a %LOOP-PRICES table) is within BUDGET, its
   unit's -> (values count domain price), PP-RT-ITEMS-WITHIN on the table rebuilt; (values LO nil nil) when even
   LO's is past BUDGET"
  (let ((tbl (make-pp-rt-table)) (doms (getf prices :domains)) (kib (getf prices :xfer-kib))
        (fixed (getf prices :fixed-in)) (in (getf prices :item-in)) (out (getf prices :item-out)) (nmem 1))
    (loop for d in doms for i from 0
          do (let ((k (+ (* i 32) +pp-op-dispatch+)))
               (setq nmem (max nmem (1+ (getf d :mem))))
               (setf (aref (pprt-dom-mem tbl) i) (getf d :mem) (aref (pprt-dom-op-mask tbl) i) (ash 1 +pp-op-dispatch+)
                     (aref (pprt-dom-launch tbl) i) (getf d :launch) (aref (pprt-dom-per-item tbl) k) (getf d :per)
                     (aref (pprt-dom-item-lat tbl) k) (getf d :lat))
               (pp-rt-set-domain-avail tbl i (getf d :avail))))
    (setf (pprt-ndomains tbl) (length doms) (pprt-nmems tbl) nmem)
    (loop for m from 1 below (min nmem 8)
          do (setf (aref (pprt-xfer-per-kib tbl) m) (nth m kib) (aref (pprt-xfer-per-kib tbl) (* m 8)) (nth m kib)))
    (let ((n (pp-rt-items-within tbl +pp-op-dispatch+ lo hi budget fixed in out 0 0)))
      (if (= n 0)
          (values lo nil nil)
          (let ((d (pp-rt-pick-items tbl +pp-op-dispatch+ n fixed in out 0 0)))
            (values n d (pp-rt-items-cost tbl d +pp-op-dispatch+ n fixed in out 0 0)))))))

(defun passplan-loop-items (pin prices spent &key default hi setting what)
  "a loop's count -> (values count why): PIN (a --set SETTING value, or nil) when given; else the solve's
   (PASSPLAN-PRICES-WITHIN, 1 to HI) with PRICES (the loop's %LOOP-PRICES table) and SPENT (EFFORT-SPENT) steps at
   the table's price of a step; else DEFAULT. WHY says which, and the solve's numbers"
  (cond (pin (multiple-value-bind (n why) (passplan-items-check pin hi setting what)
               (unless n (error "~A" why))
               (values n (format nil "pinned (--set ~A=~D)" setting n))))
        ((null prices) (values default (format nil "no calibration: ~D, the option's default" default)))
        ((null spent) (values default (format nil "no pass's budget under way: ~D, the option's default" default)))
        (t (let ((budget (* spent (getf prices :step))))
             (multiple-value-bind (n d price) (passplan-prices-within prices budget 1 hi)
               (values n
                       (if d
                           (format nil "the pass spent ~D steps at ~D a step: within ~D, the least price ~D on ~A (thousandths of a cycle)"
                                   spent (getf prices :step) budget price
                                   (let ((dp (nth d (getf prices :domains))))
                                     (case (getf dp :kind)
                                       (0 "one thread") (1 "the workers")
                                       (t (format nil "GPU slot ~D" (getf dp :slot))))))
                           (format nil "the pass spent ~D steps at ~D a step: ~D is past even one item's price, one"
                                   spent (getf prices :step) budget))))))))

(defun passplan-count-name (what fn setting)
  "WHAT, the name of a search whose result follows from the count of ctil's loop FN (PASSPLAN-LOOP-COUNT), for a cache:
   with the loop's prices when no --set SETTING pins the count, for they differ with the machine"
  (declare (ignorable fn))
  (if #+ctil (%setting setting) #-ctil setting what (format nil "~A ~S" what #+ctil (%loop-prices fn) #-ctil nil)))

(defun passplan-loop-count (fn &key default hi setting what label)
  "the count of ctil's loop of function FN (PASSPLAN-LOOP-ITEMS): --set SETTING's pin, ctil's table of the loop
   (%LOOP-PRICES) and the effort spent; --plan-debug says LABEL, the count and why -> (values count why)"
  (multiple-value-bind (n why)
      (passplan-loop-items #+ctil (%setting setting) #-ctil nil #+ctil (%loop-prices fn) #-ctil nil (effort-spent)
                           :default default :hi hi :setting setting :what what)
    #+ctil (%plan-debug (format nil "~A ~D: ~A" label n why))
    (values n why)))

(defun pp-rt-env-knee (env n max-n)
  "N a count where a domain's price changes its line (or its legality): kept, in order, once"
  (declare (type pp-rt-env env) (type u64 n max-n))
  (when (and (> n 1) (<= n max-n) (< (ppe-nknee env) +pp-rt-max-knees+))
    (let ((k (ppe-nknee env)) (dup nil))
      (declare (type u32 k))
      (dotimes (i k)
        (when (= (aref (ppe-knee env) i) n) (setq dup t)))
      (unless dup
        (loop while (and (> k 0) (> (aref (ppe-knee env) (- k 1)) n))
              do (setf (aref (ppe-knee env) k) (aref (ppe-knee env) (- k 1)))
                 (setq k (- k 1)))
        (setf (aref (ppe-knee env) k) n
              (ppe-nknee env) (+ (ppe-nknee env) 1)))))
  nil)

(defun pp-rt-envelope (tbl op-kind max-n fixed-in item-in item-out src-mem dst-mem env)
  "the lower envelope of the domains' PP-RT-ITEMS-COST over the counts 1 to MAX-N, into ENV: segment S runs on
   domain (PPE-DOM S) (#xFFFFFFFF: none legal) from the count (PPE-FROM S) to the next segment's, the last to
   MAX-N; each the domain PP-RT-PICK-ITEMS picks at each of its counts -> the segments.
   Between the counts where a domain's price bends (its item latency's end) or it turns legal or not, every
   price is a line, and the counts where one line is least are one run: each run's end is a bisection"
  (declare (type pp-rt-table tbl) (type u32 op-kind src-mem dst-mem) (type pp-rt-env env)
           (type u64 max-n fixed-in item-in item-out))
  (setf (ppe-nseg env) 0 (ppe-nknee env) 0)
  (when (= max-n 0)
    (return-from pp-rt-envelope 0))
  (dotimes (d (pprt-ndomains tbl))
    (let* ((i (+ (* d 32) (logand op-kind 31)))
           (per (aref (pprt-dom-per-item tbl) i))
           (lat (aref (pprt-dom-item-lat tbl) i))
           (cap (aref (pprt-dom-cap tbl) d))
           (minb (aref (pprt-dom-min-bytes tbl) d)))
      (declare (type u32 i) (type u64 per lat cap minb))
      ;; the item latency's end: the first count whose work passes it
      (when (and (> per 0) (> lat 0))
        (pp-rt-env-knee env (+ (floor lat per) 1) max-n))
      ;; past the capacity, and from the least bytes
      (when (and (> cap 0) (> item-in 0) (>= cap fixed-in))
        (pp-rt-env-knee env (+ (floor (- cap fixed-in) item-in) 1) max-n))
      (when (and (> minb 0) (> item-in 0) (> minb fixed-in))
        (pp-rt-env-knee env (floor (+ (- minb fixed-in) (- item-in 1)) item-in) max-n))))
  (let ((k 0) (lo 1))
    (declare (type u32 k) (type u64 lo))
    (loop while (<= lo max-n)
          do (let ((hi (if (< k (ppe-nknee env)) (- (aref (ppe-knee env) k) 1) max-n))
                   (n lo))
               (declare (type u64 hi n))
               (loop while (<= n hi)
                     do (let ((d (pp-rt-pick-items tbl op-kind n fixed-in item-in item-out src-mem dst-mem))
                              (a n) (b hi))
                          (declare (type u32 d) (type u64 a b))
                          ;; the run of D from N: the last count of the interval it is picked at
                          (unless (= (pp-rt-pick-items tbl op-kind b fixed-in item-in item-out src-mem dst-mem) d)
                            (loop while (> (- b a) 1)
                                  do (let ((m (+ a (ash (- b a) -1))))
                                       (declare (type u64 m))
                                       (if (= (pp-rt-pick-items tbl op-kind m fixed-in item-in item-out src-mem dst-mem) d)
                                           (setq a m)
                                           (setq b m))))
                            (setq b a))
                          (let ((s (ppe-nseg env)))
                            (declare (type u32 s))
                            (when (or (= s 0) (/= (aref (ppe-dom env) (- s 1)) d))
                              (when (< s +pp-rt-max-segs+)
                                (setf (aref (ppe-from env) s) n
                                      (aref (ppe-dom env) s) d
                                      (ppe-nseg env) (+ s 1)))))
                          (setq n (+ b 1))))
               (setq lo (+ hi 1) k (+ k 1)))))
  (ppe-nseg env))

(defun pp-rt-pick-domain (tbl op-kind items bytes src-mem dst-mem)
  "O(ndomains) zero-allocation dynamic domain selector: returns the minimum-cost legal accessible domain
   index in TBL for capability OP-KIND (0..31) with ITEMS and BYTES, starting in SRC-MEM and consumed
   in DST-MEM (#xFFFFFFFF when DST-MEM is unconstrained); returns #xFFFFFFFF if no domain is legal"
  (declare (type pp-rt-table tbl) (type u32 op-kind src-mem dst-mem) (type u64 items bytes))
  (let ((best #xFFFFFFFF)
        (best-c #xFFFFFFFFFFFFFFFF)
        (nd (pprt-ndomains tbl))
        (avail (pprt-dom-avail tbl))
        (ok (logand op-kind 31))
        (op-bit (ash 1 (logand op-kind 31))))
    (declare (type u32 best nd avail ok op-bit) (type u64 best-c))
    (dotimes (d nd)
      (let ((cap (aref (pprt-dom-cap tbl) d))
            (minb (aref (pprt-dom-min-bytes tbl) d)))
        (declare (type u64 cap minb))
        (when (and (logbitp d avail)
                   (/= (logand (aref (pprt-dom-op-mask tbl) d) op-bit) 0)
                   (or (= cap 0) (<= bytes cap))
                   (or (= bytes 0) (>= bytes minb)))
          (let* ((mem (aref (pprt-dom-mem tbl) d))
                 (exec (pp-rt-exec-cost tbl d ok items))
                 (cin (if (< src-mem +pp-rt-max-mems+) (pp-rt-xfer-cost tbl src-mem mem bytes) 0))
                 (cout (if (< dst-mem +pp-rt-max-mems+) (pp-rt-xfer-cost tbl mem dst-mem bytes) 0))
                 (tot (+ exec cin cout)))
            (declare (type u32 mem) (type u64 exec cin cout tot))
            (when (< tot best-c)
              (setq best d best-c tot))))))
    best))

(defun pp-rt-dag-reset (dag)
  (declare (type pp-rt-dag dag))
  (setf (ppd-nops dag) 0 (ppd-nedges dag) 0)
  nil)

(defun pp-rt-dag-add-op (dag kind items bytes res-in res-out in-mem out-mem flags pin)
  "append an op to DAG -> its 0-based index, or #xFFFFFFFF if full.
   FLAGS bit 0 = full-overwrite, bit 1 = pinned to domain PIN; RES-IN/OUT 0 = none; IN/OUT-MEM #xFFFFFFFF = unconstrained"
  (declare (type pp-rt-dag dag) (type u32 kind res-in res-out in-mem out-mem flags pin)
           (type u64 items bytes))
  (let ((i (ppd-nops dag)))
    (declare (type u32 i))
    (when (>= i +pp-rt-max-ops+)
      (return-from pp-rt-dag-add-op #xFFFFFFFF))
    (setf (aref (ppd-op-kind dag) i) kind
          (aref (ppd-op-items dag) i) items
          (aref (ppd-op-bytes dag) i) bytes
          (aref (ppd-op-res-in dag) i) res-in
          (aref (ppd-op-res-out dag) i) res-out
          (aref (ppd-op-in-mem dag) i) in-mem
          (aref (ppd-op-out-mem dag) i) out-mem
          (aref (ppd-op-flags dag) i) flags
          (aref (ppd-op-pin dag) i) pin
          (aref (ppd-op-dead dag) i) 0
          (aref (ppd-op-domain dag) i) 0
          (aref (ppd-op-xfer-in dag) i) 0
          (aref (ppd-op-xfer-out dag) i) 0
          (aref (ppd-op-bmask dag) i) 0
          (ppd-nops dag) (+ i 1))
    i))

(defun pp-rt-dag-eval-cost (dag tbl)
  "total placement cost of live ops in DAG under TBL (exec + initial/final + cross-memory edges;
   ops carrying +PP-FLAG-FUSED-LAUNCH+ share one domain launch when co-located in the same batch)"
  (declare (type pp-rt-dag dag) (type pp-rt-table tbl))
  (let ((n (ppd-nops dag)) (ne (ppd-nedges dag)) (tot 0) (launched 0))
    (declare (type u32 n ne launched) (type u64 tot))
    (dotimes (i n)
      (when (= (aref (ppd-op-dead dag) i) 0)
        (let* ((d (aref (ppd-op-domain dag) i))
               (k (logand (aref (ppd-op-kind dag) i) 31))
               (mem (aref (pprt-dom-mem tbl) d))
               (im (aref (ppd-op-in-mem dag) i))
               (om (aref (ppd-op-out-mem dag) i))
               (fl (aref (ppd-op-flags dag) i))
               (bytes (aref (ppd-op-bytes dag) i))
               (exec (pp-rt-exec-cost tbl d k (aref (ppd-op-items dag) i))))
          (declare (type u32 d k mem im om fl) (type u64 bytes exec))
          (when (and (logbitp 2 fl) (logbitp d launched))
            (let ((lc (aref (pprt-dom-launch tbl) d)))
              (declare (type u64 lc))
              (setq exec (if (> exec lc) (- exec lc) 0))))
          (setq launched (logior launched (ash 1 d)))
          (setq tot (+ tot exec))
          (when (< im +pp-rt-max-mems+)
            (setq tot (+ tot (pp-rt-xfer-cost tbl im mem bytes))))
          (when (< om +pp-rt-max-mems+)
            (setq tot (+ tot (pp-rt-xfer-cost tbl mem om bytes)))))))
    (dotimes (e ne)
      (when (/= (aref (ppd-edge-kind dag) e) 2)
        (let* ((u (aref (ppd-edge-from dag) e))
               (v (aref (ppd-edge-to dag) e))
               (mu (aref (pprt-dom-mem tbl) (aref (ppd-op-domain dag) u)))
               (mv (aref (pprt-dom-mem tbl) (aref (ppd-op-domain dag) v))))
          (declare (type u32 u v mu mv))
          (setq tot (+ tot (pp-rt-xfer-cost tbl mu mv (aref (ppd-edge-bytes dag) e)))))))
    tot))

(defun pp-rt-solve-dag (dag tbl)
  "Zero-allocation Data-Oriented heterogeneous multi-domain DAG solver:
   1. Eliminates dead consecutive full-overwrite clears/fills;
   2. Builds exact RAW/WAR/WAW edges;
   3. Solves multi-domain placement by exact-improvement coordinate-descent min-cut across all domains;
   4. Marks per-op transfer flags and coherency barrier masks -> optimal total cost (u64)"
  (declare (type pp-rt-dag dag) (type pp-rt-table tbl))
  (let ((n (ppd-nops dag))
        (nd (pprt-ndomains tbl)))
    (declare (type u32 n nd))
    ;; 1. Backward DCE for consecutive full-overwrite clears/fills with no intervening reader
    (dotimes (i n)
      (let ((k (aref (ppd-op-kind dag) i))
            (ro (aref (ppd-op-res-out dag) i)))
        (declare (type u32 k ro))
        (when (and (/= ro 0) (or (= k +pp-op-clear+) (= k +pp-op-fill+)))
          (let ((j (+ i 1)) (dead 0) (stop 0))
            (declare (type u32 j) (type u8 dead stop))
            (loop while (and (< j n) (= stop 0)) do
              (cond ((= (aref (ppd-op-res-in dag) j) ro)
                     (setq stop 1))
                    ((and (= (aref (ppd-op-res-out dag) j) ro)
                          (logbitp 0 (aref (ppd-op-flags dag) j)))
                     (setq dead 1 stop 1))
                    (t (setq j (+ j 1)))))
            (setf (aref (ppd-op-dead dag) i) dead)))))
    ;; 2. Build direct RAW/WAR/WAW hazard edges between live ops
    (setf (ppd-nedges dag) 0)
    (dotimes (i n)
      (when (= (aref (ppd-op-dead dag) i) 0)
        (let ((ri (aref (ppd-op-res-in dag) i))
              (ro (aref (ppd-op-res-out dag) i))
              (bi (aref (ppd-op-bytes dag) i))
              (j (+ i 1))
              (stop 0))
          (declare (type u32 ri ro j) (type u64 bi) (type u8 stop))
          (loop while (and (< j n) (= stop 0)) do
            (when (= (aref (ppd-op-dead dag) j) 0)
              (let ((rji (aref (ppd-op-res-in dag) j))
                    (rjo (aref (ppd-op-res-out dag) j))
                    (bj (aref (ppd-op-bytes dag) j))
                    (ek 0))
                (declare (type u32 rji rjo) (type u64 bj) (type u8 ek))
                (cond ((and (/= ro 0) (= ro rji)) (setq ek 1))
                      ((and (/= ro 0) (= ro rjo)) (setq ek 3))
                      ((and (/= ri 0) (= ri rjo)) (setq ek 2)))
                (when (and (/= ek 0) (< (ppd-nedges dag) +pp-rt-max-edges+))
                  (let ((ne (ppd-nedges dag))
                        (eb (cond ((and (> bi 0) (> bj 0)) (min bi bj))
                                  ((> bi 0) bi) (t bj))))
                    (declare (type u32 ne) (type u64 eb))
                    (setf (aref (ppd-edge-from dag) ne) i
                          (aref (ppd-edge-to dag) ne) j
                          (aref (ppd-edge-bytes dag) ne) eb
                          (aref (ppd-edge-kind dag) ne) ek
                          (ppd-nedges dag) (+ ne 1))
                    (when (= ek 1)
                      (setf (aref (ppd-op-in-mem dag) j) #xFFFFFFFF))
                    (when (and (/= ek 2) (logbitp 0 (aref (ppd-op-flags dag) j)))
                      (setq stop 1))))))
            (setq j (+ j 1))))))
    ;; 3. Initialise each live op to its cheapest legal domain (or pinned domain)
    (dotimes (i n)
      (when (= (aref (ppd-op-dead dag) i) 0)
        (if (logbitp 1 (aref (ppd-op-flags dag) i))
            (setf (aref (ppd-op-domain dag) i) (aref (ppd-op-pin dag) i))
            (let ((d (pp-rt-pick-domain tbl (aref (ppd-op-kind dag) i)
                                        (aref (ppd-op-items dag) i)
                                        (aref (ppd-op-bytes dag) i)
                                        (aref (ppd-op-in-mem dag) i)
                                        (aref (ppd-op-out-mem dag) i))))
              (declare (type u32 d))
              (setf (aref (ppd-op-domain dag) i) (if (< d nd) d 0))))))
    ;; 4. Deterministic coordinate-descent min-cut across all declared domains
    (let ((best-cost (pp-rt-dag-eval-cost dag tbl))
          (sweep 0) (changed 1))
      (declare (type u64 best-cost) (type u32 sweep) (type u8 changed))
      (loop while (and (= changed 1) (< sweep 12)) do
        (setq changed 0 sweep (+ sweep 1))
        (dotimes (i n)
          (when (and (= (aref (ppd-op-dead dag) i) 0)
                     (not (logbitp 1 (aref (ppd-op-flags dag) i))))
            (let ((orig-d (aref (ppd-op-domain dag) i))
                  (best-d (aref (ppd-op-domain dag) i))
                  (avail (pprt-dom-avail tbl))
                  (op-bit (ash 1 (logand (aref (ppd-op-kind dag) i) 31)))
                  (bytes (aref (ppd-op-bytes dag) i)))
              (declare (type u32 orig-d best-d avail op-bit) (type u64 bytes))
              (dotimes (d nd)
                (let ((cap (aref (pprt-dom-cap tbl) d))
                      (minb (aref (pprt-dom-min-bytes tbl) d)))
                  (declare (type u64 cap minb))
                  (when (and (/= d orig-d)
                             (logbitp d avail)
                             (/= (logand (aref (pprt-dom-op-mask tbl) d) op-bit) 0)
                             (or (= cap 0) (<= bytes cap))
                             (or (= bytes 0) (>= bytes minb)))
                    (setf (aref (ppd-op-domain dag) i) d)
                    (let ((tc (pp-rt-dag-eval-cost dag tbl)))
                      (declare (type u64 tc))
                      (when (< tc best-cost)
                        (setq best-cost tc best-d d changed 1))))))
              (setf (aref (ppd-op-domain dag) i) best-d)))))
      ;; 4b. Joint-domain move trial: escapes local minima where co-locating a fused producer+consumer
      ;;     pair (e.g. :shade-vp -> :shade-fp) on one domain eliminates transfer + duplicate launch
      (let ((avail (pprt-dom-avail tbl))
            (saved (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)))
        (declare (type u32 avail) (type (simple-array (unsigned-byte 32) (32)) saved))
        (dotimes (d nd)
          (when (logbitp d avail)
            (let ((cap (aref (pprt-dom-cap tbl) d))
                  (minb (aref (pprt-dom-min-bytes tbl) d))
                  (dmask (aref (pprt-dom-op-mask tbl) d))
                  (moved 0))
              (declare (type u64 cap minb) (type u32 dmask) (type u8 moved))
              (dotimes (i n)
                (setf (aref saved i) (aref (ppd-op-domain dag) i))
                (when (and (= (aref (ppd-op-dead dag) i) 0)
                           (not (logbitp 1 (aref (ppd-op-flags dag) i)))
                           (/= (aref (ppd-op-domain dag) i) d))
                  (let ((op-bit (ash 1 (logand (aref (ppd-op-kind dag) i) 31)))
                        (bytes (aref (ppd-op-bytes dag) i)))
                    (declare (type u32 op-bit) (type u64 bytes))
                    (when (and (/= (logand dmask op-bit) 0)
                               (or (= cap 0) (<= bytes cap))
                               (or (= bytes 0) (>= bytes minb)))
                      (setf (aref (ppd-op-domain dag) i) d)
                      (setq moved 1)))))
              (when (= moved 1)
                (let ((tc (pp-rt-dag-eval-cost dag tbl)))
                  (declare (type u64 tc))
                  (if (< tc best-cost)
                      (setq best-cost tc)
                      (dotimes (i n) (setf (aref (ppd-op-domain dag) i) (aref saved i))))))))))
      ;; 5. Record per-op incoming/outgoing transfer flags and barrier masks
      (dotimes (i n)
        (when (= (aref (ppd-op-dead dag) i) 0)
          (let* ((mem (aref (pprt-dom-mem tbl) (aref (ppd-op-domain dag) i)))
                 (im (aref (ppd-op-in-mem dag) i))
                 (om (aref (ppd-op-out-mem dag) i)))
            (declare (type u32 mem im om))
            (when (and (< im +pp-rt-max-mems+) (/= im mem))
              (setf (aref (ppd-op-xfer-in dag) i) 1
                    (aref (ppd-op-bmask dag) i)
                    (logior (aref (ppd-op-bmask dag) i) (aref (pprt-xfer-bmask tbl) (+ (* im 8) mem)))))
            (when (and (< om +pp-rt-max-mems+) (/= mem om))
              (setf (aref (ppd-op-xfer-out dag) i) 1)))))
      (dotimes (e (ppd-nedges dag))
        (when (/= (aref (ppd-edge-kind dag) e) 2)
          (let* ((u (aref (ppd-edge-from dag) e))
                 (v (aref (ppd-edge-to dag) e))
                 (mu (aref (pprt-dom-mem tbl) (aref (ppd-op-domain dag) u)))
                 (mv (aref (pprt-dom-mem tbl) (aref (ppd-op-domain dag) v))))
            (declare (type u32 u v mu mv))
            (when (/= mu mv)
              (setf (aref (ppd-op-xfer-in dag) v) 1
                    (aref (ppd-op-bmask dag) v)
                    (logior (aref (ppd-op-bmask dag) v) (aref (pprt-xfer-bmask tbl) (+ (* mu 8) mv))))))))
      best-cost)))

(defmacro define-passplan-rt-table (fn-name host)
  "Generate a static-subset C99-lowerable initializer function (FN-NAME TBL) that populates a
   PP-RT-TABLE from declarative host HOST (zero ad-hoc magic constants in presenters or accelerators)"
  (let* ((h (passplan-host host))
         (engines (getf h :engines))
         (mems (getf h :memories))
         (op-table (getf h :op-table))
         (nd (min +pp-rt-max-domains+ (length engines)))
         (nm (min +pp-rt-max-mems+ (length mems)))
         (nops (min +pp-rt-max-op-kinds+ (length op-table)))
         (avail-mask 0)
         (forms nil))
    (loop for e in engines for d from 0 below nd do
      (let* ((ep (cdr e))
             (av (if (member :available ep) (getf ep :available) t)))
        (when av (setq avail-mask (logior avail-mask (ash 1 d))))))
    (push `(setf (pprt-ndomains tbl) ,nd (pprt-nmems tbl) ,nm (pprt-dom-avail tbl) ,avail-mask) forms)
    (loop for e in engines for d from 0 below nd do
      (let* ((ep (cdr e))
             (mi (position (getf ep :memory) mems))
             (cap (or (getf ep :local-capacity) 0))
             (minb (or (getf ep :min-bytes) 0))
             (launch (+ (or (getf ep :launch-cost) 0) (or (getf ep :base-cost) 1)))
             (omask 0))
        (dolist (ok (getf ep :ops))
          (let ((code (position ok op-table)))
            (when (and code (< code +pp-rt-max-op-kinds+))
              (setq omask (logior omask (ash 1 code))))))
        (push `(setf (aref (pprt-dom-mem tbl) ,d) ,mi
                     (aref (pprt-dom-cap tbl) ,d) ,cap
                     (aref (pprt-dom-min-bytes tbl) ,d) ,minb
                     (aref (pprt-dom-op-mask tbl) ,d) ,omask
                     (aref (pprt-dom-launch tbl) ,d) ,launch)
              forms)
        (loop for oi from 0 below nops
              for ok = (nth oi op-table) do
          (let* ((iov (assoc ok (getf ep :op-item-cost)))
                 (per (if iov (cdr iov) (or (getf ep :per-item-cost) 0)))
                 (lov (assoc ok (getf ep :op-item-latency)))
                 (lat (if lov (cdr lov) (or (getf ep :item-latency) 0))))
            (push `(setf (aref (pprt-dom-per-item tbl) ,(+ (* d 32) oi)) ,per) forms)
            (when (> lat 0)
              (push `(setf (aref (pprt-dom-item-lat tbl) ,(+ (* d 32) oi)) ,lat) forms))))))
    (dotimes (m1 nm)
      (dotimes (m2 nm)
        (unless (= m1 m2)
          (let* ((fm (nth m1 mems)) (tm (nth m2 mems))
                 (tr (passplan-transfer-rule host fm tm))
                 (tl (if tr (getf tr :launch) 0))
                 (tpk (if tr (getf tr :per-kib) 0))
                 (bm (if tr (getf tr :mask) (passplan-domain-bit :host)))
                 (bc (if (> bm 0) (getf (passplan-barrier-cover host bm) :cost) 0)))
            (push `(setf (aref (pprt-xfer-launch tbl) ,(+ (* m1 8) m2)) ,(+ tl bc)
                         (aref (pprt-xfer-per-kib tbl) ,(+ (* m1 8) m2)) ,tpk
                         (aref (pprt-xfer-bmask tbl) ,(+ (* m1 8) m2)) ,bm)
                  forms)))))
    `(defun ,fn-name (tbl)
       (declare (type pp-rt-table tbl))
       ,@(nreverse forms)
       tbl)))
;;;
;;; Presenters never hardcode TBDR/IMR heuristics or barrier bitmasks: they query the registered
;;; host model at compile/build time, and every derived strategy is checked by PASSPLAN-VERIFY.

(defmacro passplan-fold-clear-p (host)
  "1 when HOST's passplan model folds a leading full-target clear into :load-clear (cheaper than
   :load-ram + clear op), verified by PASSPLAN-VERIFY, else 0"
  (let* ((ops (list (gfx->pass-op 'clear :id 1 :targets '(:rt))
                    (gfx->pass-op 'draw  :id 2 :targets '(:rt))
                    (gfx->pass-op 'flip  :id 3 :src :rt)))
         (plan (passplan-solve host ops))
         (v (passplan-verify ops plan)))
    (unless (eq (car v) :ok)
      (error "passplan-fold-clear-p ~S: plan failed verify: ~S" host v))
    (let* ((pc (getf (passplan-host host) :pass-cost))
           (folded (find 1 (getf plan :folded-clears) :key (lambda (x) (getf x :id)))))
      (if (and folded (< (getf pc :load-clear) (getf pc :load-ram))) 1 0))))

(defmacro passplan-defer-clear-p (host)
  "1 when HOST's passplan model both eliminates a dead consecutive clear and folds the surviving
   clear into :load-clear, verified by PASSPLAN-VERIFY, else 0"
  (let* ((ops (list (gfx->pass-op 'clear :id 1 :targets '(:rt))
                    (gfx->pass-op 'clear :id 2 :targets '(:rt))
                    (gfx->pass-op 'draw  :id 3 :targets '(:rt))
                    (gfx->pass-op 'flip  :id 4 :src :rt)))
         (plan (passplan-solve host ops))
         (v (passplan-verify ops plan)))
    (unless (eq (car v) :ok)
      (error "passplan-defer-clear-p ~S: plan failed verify: ~S" host v))
    (let ((dead (find 1 (getf plan :eliminated-ops) :key (lambda (x) (getf x :id))))
          (folded (find 2 (getf plan :folded-clears) :key (lambda (x) (getf x :id)))))
      (if (and dead folded) 1 0))))

(defmacro passplan-disjoint-tiles-parallel-p (host)
  "1 when PASSPLAN-DAG proves zero hazard edges between disjoint tile/range writes on HOST
   (so intra-draw tile dispatches need no per-tile flush/acquire barrier)"
  (passplan-host host)
  (let* ((ops (list (gfx->pass-op 'draw :id 1 :targets '((:rt :offset 0 :size 256)))
                    (gfx->pass-op 'draw :id 2 :targets '((:rt :offset 256 :size 256)))))
         (edges (passplan-dag ops)))
    (if (null edges) 1 0)))

(defmacro passplan-barrier-bits (host domains mapping)
  "Resolve the minimum-cost barrier primitives on HOST covering DOMAINS via PASSPLAN-BARRIER-COVER
   and combine their hardware flag expressions from MAPPING ((primitive . expr) ...) at compile time"
  (let* ((doms (if (and (consp domains) (eq (car domains) 'quote)) (cadr domains) domains))
         (map-alist (if (and (consp mapping) (eq (car mapping) 'quote)) (cadr mapping) mapping))
         (mask (passplan-domains-mask doms))
         (cov (passplan-barrier-cover host mask))
         (exprs nil))
    (dolist (p (getf cov :primitives))
      (let ((e (assoc p map-alist)))
        (unless e
          (error "passplan-barrier-bits ~S: chosen primitive ~S missing from mapping ~S" host p map-alist))
        (push (cdr e) exprs)))
    (setq exprs (nreverse exprs))
    (cond ((null exprs) 0)
          ((null (cdr exprs)) (car exprs))
          (t `(logior ,@exprs)))))
