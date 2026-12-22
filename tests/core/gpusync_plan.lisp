;; passplan's barriers (src/core/passplan.lisp, PASSPLAN-EMIT-BARRIERS) read by what they mean for each access
;; (src/core/gfx/gpusync.lisp). passplan decides where a barrier goes and which is cheapest; gpusync knows nothing
;; of plans, and says whether what is there is enough. A plan's steps run in order on one queue:
;;
;; * with its barriers no access races, where a barrier orders the whole queue and its domains say what it flushes
;;   and shows (a command processor's wait and cache flush);
;; * without one of them an access races, but for the barriers counted below as ones that can go: those are there
;;   for a write after a read alone, which an earlier barrier for another resource has ordered already;
;; * where a barrier orders its own domains alone (an API's stage masks made of them) plans do race: the planner
;;   leaves out a flush it did before, and the later barrier does not start where that one ended

(in-package :core)

(define-pass-host :sync-test
  :architecture :imr
  :engines ((:graphics :memory :device :pass-capable t :ops (:draw :clear :clear-masked :dispatch :copy :fill :resolve)
                       :base-cost 4 :launch-cost 10 :per-item-cost 1 :switch-cost 0))
  :pass-cost (:begin 30 :end 30 :load-ram 40 :store-ram 40 :load-clear 6 :tile-read nil :pixel-interlock nil)
  :barriers ((:color :cost 10 :domains (:color)) (:depth :cost 10 :domains (:depth))
             (:texture :cost 10 :domains (:texture)) (:shader :cost 10 :domains (:shader))
             (:vertex :cost 10 :domains (:vertex)) (:copy :cost 10 :domains (:copy))
             (:host :cost 20 :domains (:host))))

(defvar *s* nil)
(defun op-read (cpu r place own) (with-isa (gpusync) (sync-read r place own)))
(defun op-write (cpu r place own) (with-isa (gpusync) (sync-write r place own)))
(defun op-join (cpu r from to written shown) (with-isa (gpusync) (sync-join r from to written shown)))
(defmacro at (&rest points) `(logior ,@(mapcar (lambda (p) `(sync-place 0 ,p)) points)))

(defun domain-places (domain)
  "every place a barrier of DOMAIN flushes or shows"
  (ecase domain
    (:color (at color-read color-write)) (:depth (at depth-read depth-write))
    (:texture (at geometry-sample fragment-sample compute-sample))
    (:shader (at geometry-read geometry-write fragment-read fragment-write compute-read compute-write))
    (:vertex (at command-read index-read vertex-read)) (:copy (at copy-read copy-write))
    (:host (logior (sync-host-read) (sync-host-write)))))

(defun access-place (kind domain write-p)
  "the place of an access of DOMAIN by an operation of KIND"
  (let ((compute (eq kind :dispatch)))
    (ecase domain
      (:color (if write-p (at color-write) (at color-read)))
      (:depth (if write-p (at depth-write) (at depth-read)))
      (:texture (if compute (at compute-sample) (at fragment-sample)))
      (:shader (cond (compute (if write-p (at compute-write) (at compute-read)))
                     (write-p (at fragment-write)) (t (at fragment-read))))
      (:vertex (at vertex-read))
      (:copy (if write-p (at copy-write) (at copy-read)))
      (:host (if write-p (sync-host-write) (sync-host-read))))))

(defun run-op (op pass-p)
  "OP's accesses, its reads first. What a command writes comes after what it reads of the same resource; in a render
   pass (PASS-P) the rasterizer keeps the order of what the draws do to a target"
  (dolist (write-p '(nil t))
    (dolist (a (po-accesses op))
      (when (if write-p (pa-writes-p a) (pa-reads-p a))
        (let* ((d (pa-domain a)) (place (access-place (po-kind op) d write-p))
               (own (if (and pass-p (member d '(:color :depth))) (domain-places d) 0)))
          (if write-p
              (op-write *s* (pa-res a) place own)
              (op-read *s* (pa-res a) place
                       (if (pa-writes-p a) (logior own (access-place (po-kind op) d t)) own))))))))

(defun races (plan ops nres all-stages &optional without)
  "how many resources race when PLAN of OPS runs without its barrier number WITHOUT. ALL-STAGES: a barrier orders
   the whole queue, and its domains say only what it flushes and shows; else it orders its domains alone"
  (setq *s* (make-gpusync))
  (let ((nth -1))
    (dolist (item (getf plan :timeline))
      (cond ((eq (car item) :transfer) (error "one memory, and a transfer: ~S" item))
            ((eq (car item) :barrier)
             (unless (eql (incf nth) without)
               (let* ((d (reduce #'logior (mapcar #'domain-places (getf (cdr item) :domains))))
                      (order (if all-stages (logior (sync-queue 0) (sync-host-read) (sync-host-write)) d)))
                 (dotimes (r nres) (op-join *s* r order order d d)))))
            (t (dolist (id (getf item :op-ids))
                 (run-op (find id ops :key #'po-id) (eq (getf item :kind) :render-pass)))))))
  (count-if-not #'zerop (subseq (gsy-raced *s*) 0 nres)))

(defun plan-of (ops nres)
  (let ((live (loop for r below nres collect r)))
    (passplan-solve :sync-test ops :live-outs live)))

(defun show (what ops nres)
  (let* ((plan (plan-of ops nres)) (n (length (getf plan :barriers))))
    (format t "~A: ~D barriers~{ ~S~}~%  races ~D; without each: ~{~D~^ ~}; ordering its domains alone: ~D~%" what n
            (mapcar (lambda (b) (getf b :domains)) (getf plan :barriers)) (races plan ops nres t)
            (loop for i below n collect (races plan ops nres t i)) (races plan ops nres nil))))

;; 0 the target, 1 a texture, 2 a vertex buffer, 3 a storage buffer
(show "upload, draw, sample it"
      (list (gfx->pass-op 'copy :id 1 :src 4 :dst 1) (gfx->pass-op 'draw :id 2 :targets '(0) :textures '(1))
            (gfx->pass-op 'dispatch :id 3 :textures '(0) :dst 3))
      5)
(show "read by two, then written"
      (list (gfx->pass-op 'draw :id 1 :targets '(0) :vertex-buffers '(2) :textures '(1))
            (gfx->pass-op 'dispatch :id 2 :textures '(2) :dst 3)
            (gfx->pass-op 'copy :id 3 :src 1 :dst 2))
      5)
(show "one write, two readers at different times"
      (list (gfx->pass-op 'copy :id 1 :src 4 :dst 1) (gfx->pass-op 'draw :id 2 :targets '(0) :vertex-buffers '(1))
            (gfx->pass-op 'dispatch :id 3 :textures '(1) :buffers '(0)))
      5)

;; random streams of five to eight operations on five resources
(defvar *x* 88172645463325252)
(defun rnd (n)
  (setq *x* (logxor *x* (ldb (byte 64 0) (ash *x* 13)))
        *x* (logxor *x* (ash *x* -7))
        *x* (logxor *x* (ldb (byte 64 0) (ash *x* 17))))
  (mod (ash *x* -11) n))
(defun two (n) (let ((a (rnd n))) (values a (mod (+ a 1 (rnd (1- n))) n))))   ; two different ones
(defun rnd-op (id)
  (multiple-value-bind (a b) (two 5)
    (case (rnd 5)
      (0 (gfx->pass-op 'copy :id id :src a :dst b))
      (1 (gfx->pass-op 'dispatch :id id :textures (list a) :dst b))
      (2 (gfx->pass-op 'dispatch :id id :src a :dst b :full-overwrite t))
      (3 (gfx->pass-op 'draw :id id :targets (list a) :vertex-buffers (list b)))
      (t (gfx->pass-op 'draw :id id :targets (list a) :textures (list b))))))

(defun show-plan (what ops plan)
  (format t "~A: ~S~%  ~S~%" what
          (loop for o in ops
                collect (cons (po-kind o) (loop for a in (po-accesses o)
                                                collect (list (pa-res a) (pa-mode a) (pa-domain a)))))
          (mapcar (lambda (x) (if (eq (car x) :barrier) (cons :barrier (getf (cdr x) :domains)) (getf x :op-ids)))
                  (getf plan :timeline))))

(let ((plans 0) (barriers 0) (raced 0) (spare 0) (war 0) (alone 0))
  (dotimes (i 400)
    (let* ((ops (loop for id from 1 to (+ 5 (rnd 4)) collect (rnd-op id))) (plan (plan-of ops 5))
           (n (length (getf plan :barriers))))
      (setq plans (1+ plans) barriers (+ barriers n))
      (when (> (races plan ops 5 t) 0)
        (when (= raced 0) (show-plan "races" ops plan))
        (setq raced (1+ raced)))
      (when (> (races plan ops 5 nil) 0) (setq alone (1+ alone)))
      (dotimes (b n)
        (when (= (races plan ops 5 t b) 0)
          (when (= spare 0) (show-plan (format nil "barrier ~D can go" b) ops plan))
          (setq spare (1+ spare))
          (when (every (lambda (e) (eq (pe-kind e) :war)) (getf (nth b (getf plan :barriers)) :edges))
            (setq war (1+ war)))))))
  (format t "random: ~D plans, ~D barriers; ~D plans race~%" plans barriers raced)
  (format t "        ~D barriers can go, ~D of them for a write after a read alone~%" spare war)
  (format t "        ~D plans race where a barrier orders its domains alone~%" alone))
