;; src/core/gfx/gpusync.lisp: a synchronisation that is needed, ones that are not, a layout change, a read on
;; another queue, orders with no memory in them; then random streams against a model that keeps the whole
;; history of accesses and synchronisations, and looks back through it for every access
;;
;; What each part is worth. The cases by hand are the source: each answer is worked out from [VKSPEC],
;; "Synchronization and Cache Control", the section named beside it. The random streams are not a second source of
;; the rules. H-COVERS-P and H-BEFORE-P state the same rules as the file under test, by the same author, and once
;; shared a mistake with it (a draw's own order taken for a flush; tests/core/gpusync_plan.lisp found it). They
;; show only that the few registers of a resource never call safe what its whole history would not

(in-package :core)

(defvar *s* nil)
(defmacro at (queue &rest points) `(logior ,@(mapcar (lambda (p) `(sync-place ,queue ,p)) points)))

(defun op-read (cpu r place own) (with-isa (gpusync) (sync-read r place own)))
(defun op-write (cpu r place own) (with-isa (gpusync) (sync-write r place own)))
(defun op-join (cpu r from to written shown) (with-isa (gpusync) (sync-join r from to written shown)))
(defun op-transition (cpu r queue new from to written shown)
  (with-isa (gpusync) (sync-transition r queue new from to written shown)))
(defun op-forget (cpu r places) (with-isa (gpusync) (sync-forget r places)))

(defun state-of (r)
  (list (aref (gsy-writers *s*) r) (aref (gsy-ordered *s*) r) (aref (gsy-reached *s*) r) (aref (gsy-seen *s*) r)
        (aref (gsy-readers *s*) r) (aref (gsy-passed *s*) r) (aref (gsy-follow *s*) r) (aref (gsy-layout *s*) r)))

;; an event: (:read r place [own]) (:write r place own) (:join r from to written shown), R :all for every resource,
;; (:transition r queue new from to written shown) (:forget r places)
(defun event-on-p (e r) (or (eq (second e) :all) (= (second e) r)))

(defun run-event (e nres)
  "E on *S* -> the kinds of race it found (RACED's bits), and whether it changed the state"
  (let ((bits 0) (changed nil))
    (dotimes (r nres (values bits changed))
      (when (event-on-p e r)
        (let ((before (state-of r)))
          (setf (aref (gsy-raced *s*) r) 0)
          (ecase (first e)
            (:read (op-read *s* r (third e) (or (fourth e) 0)))
            (:write (op-write *s* r (third e) (fourth e)))
            (:join (apply #'op-join *s* r (cddr e)))
            (:transition (apply #'op-transition *s* r (cddr e)))
            (:forget (op-forget *s* r (third e))))
          (setq bits (logior bits (aref (gsy-raced *s*) r)))
          (unless (equal before (state-of r)) (setq changed t)))))))

(defun races (events)
  "the race of each access and layout change of EVENTS, a stream from an empty state"
  (setq *s* (make-gpusync))
  (loop for e in events for bits = (run-event e 2)
        unless (member (first e) '(:join :forget)) collect bits))

(defun needed-p (events n)
  "does EVENTS race without its event N, and not with it?"
  (and (every #'zerop (races events))
       (notevery #'zerop (races (append (subseq events 0 n) (nthcdr (1+ n) events))))))

;;; ---- by hand ---------------------------------------------------------------------------------------

(defun show (what events &optional n)
  (format t "~A: races ~S~@[, event ~D ~A~]~%" what (races events) n
          (and n (if (needed-p events n) "needed" "not needed"))))

;; "Execution and Memory Dependencies" unless another section is named
(defconstant +color+ (at 0 color-read color-write))
(let* ((draw (list :write 0 (at 0 color-write) +color+))
       (sample (list :read 0 (at 0 fragment-sample)))
       (barrier (list :join 0 (at 0 color-write) (at 0 fragment-sample) (at 0 color-write) (at 0 fragment-sample))))
  (show "write, read" (list draw sample))
  (show "write, barrier, read" (list draw barrier sample) 1)
  (show "write, barrier, barrier, read" (list draw barrier barrier sample) 2)
  (show "write, barrier, no read" (list draw barrier) 1)
  (show "write, barrier for another place, read"
        (list draw (list :join 0 (at 0 color-write) (at 0 vertex-read) (at 0 color-write) (at 0 vertex-read)) sample))
  (show "read, barrier, read" (list sample barrier sample) 1)
  ;; an access that may be at two places is safe when it is at both
  (let ((either (list :read 0 (at 0 fragment-sample fragment-read)))
        (both (list :join 0 (at 0 color-write) (at 0 fragment-sample fragment-read) (at 0 color-write)
                    (at 0 fragment-sample fragment-read))))
    (show "write, barrier for one place, read at that or another" (list draw barrier either))
    (show "write, barrier for both, read at one or the other" (list draw both either) 1)
    (show "write at two places, barrier from one, read"
          (list (list :write 0 (at 0 color-write copy-write) 0)
                (list :join 0 (at 0 color-write) (at 0 fragment-sample) (at 0 color-write copy-write)
                      (at 0 fragment-sample))
                sample))
    (show "read, order to one place, write at that or another"
          (list sample (list :join 0 (at 0 fragment-sample) (at 0 color-write) 0 0)
                (list :write 0 (at 0 color-write copy-write) 0))))
  ;; "Implicit Synchronization Guarantees": primitives keep their order; two dispatches have none
  (show "two draws the rasterizer orders" (list draw draw))
  (show "a draw that blends, twice"
        (list (list :read 0 (at 0 color-read) +color+) draw (list :read 0 (at 0 color-read) +color+) draw))
  (show "a read, one that blends, a draw" (list sample (list :read 0 (at 0 color-read) +color+) draw))
  ;; the second draw sees the first one's bytes in the target's cache; a barrier that flushes another cache does
  ;; not make them available, though it starts after every stage
  (show "draw, draw, barrier that flushes no target, sample"
        (list draw draw (list :join 0 (sync-queue 0) (sync-queue 0) (at 0 compute-write) (sync-queue 0)) sample))
  ;; the API orders two writes where they touch the same bytes: the second may touch others, which the read before
  ;; the first is then not ordered with
  (show "read, order to the first write, write, write elsewhere the API orders after it"
        (list sample (list :join 0 (at 0 fragment-sample) (at 0 copy-write) 0 0)
              (list :write 0 (at 0 copy-write) (at 0 color-write)) draw))
  ;; the same with two caches: the API shows the first write to the second, and only the second is flushed
  (show "write, write elsewhere that sees it, barrier that flushes the second, sample"
        (list (list :write 0 (at 0 color-write) (at 0 copy-write)) (list :write 0 (at 0 copy-write) 0)
              (list :join 0 (sync-queue 0) (sync-queue 0) (at 0 copy-write) (sync-queue 0)) sample))
  (show "two dispatches" (list (list :write 0 (at 1 compute-write) 0) (list :write 0 (at 1 compute-write) 0)))
  ;; a barrier with no memory in it orders a write after a read, and shows nothing
  (let ((order (list :join 0 (at 0 fragment-sample) (at 0 color-write) 0 0)))
    (show "read, write" (list sample draw))
    (show "read, order, write" (list sample order draw) 1)
    (show "write, order, read"
          (list draw (list :join 0 (at 0 color-write) (at 0 fragment-sample) 0 0) sample)))
  ;; the rasterizer's order carries only what the draw itself came after: here nothing takes the first read to
  ;; the target's reads, where the last barrier starts
  (show "read, order, draw, target's reads to copy, copy"
        (list sample (list :join 0 (at 0 fragment-sample) (at 0 color-write) 0 0) draw
              (list :join 0 (at 0 color-read) (at 0 copy-write) (at 0 color-read) (at 0 copy-write))
              (list :write 0 (at 0 copy-write) 0)))
  (show "write, barrier, forgotten, read" (list draw barrier (list :forget 0 (at 0 fragment-sample)) sample))
  ;; a chain: the second barrier starts where the first one ended (gpusync.lisp's reading: no operation between)
  (show "copy, to vertex, vertex to compute, read"
        (list (list :write 0 (at 0 copy-write) 0)
              (list :join 0 (at 0 copy-write) (at 0 vertex-read) (at 0 copy-write) (at 0 vertex-read))
              (list :join 0 (at 0 vertex-read) (at 0 compute-read) 0 (at 0 compute-read))
              (list :read 0 (at 0 compute-read)))
        2)
  ;; "Semaphore Signaling", "Semaphore Waiting": for another queue the signal alone is not enough, nor is a wait
  ;; for what was not signalled
  (let ((signal (list :join :all (sync-queue 0) (sync-carrier 0) (sync-queue 0) (sync-carrier 0)))
        (wait (list :join :all (sync-carrier 0) (sync-queue 1) (sync-carrier 0) (sync-queue 1)))
        (other (list :read 0 (at 1 compute-read))))
    (show "write, compute queue reads" (list draw other))
    (show "write, signal, compute queue reads" (list draw signal other))
    (show "write, wait, signal, compute queue reads" (list draw wait signal other))
    (show "write, signal, wait, compute queue reads" (list draw signal wait other) 2)
    (show "write, signal, reset, wait, compute queue reads"
          (list draw signal (list :forget :all (sync-carrier 0)) wait other))
    (show "signal, write, wait, compute queue reads" (list signal draw wait other)))
  ;; "Events": the signal orders, and shows nothing; the wait names the writes before the signal it makes available.
  ;; A write after the signal is not among them, though the wait names its place
  (let ((set (list :join 0 (at 0 color-write) (sync-carrier 1) 0 0))
        (wait (list :join 0 (sync-carrier 1) (at 0 fragment-sample) (at 0 color-write) (at 0 fragment-sample))))
    (show "write, event set, waited for, read" (list draw set wait sample) 2)
    (show "event set, write, waited for, read" (list set draw wait sample))
    ;; reset, it orders nothing any more, neither the write before it nor a read
    (show "write, event set, reset, waited for, read" (list draw set (list :forget 0 (sync-carrier 1)) wait sample))
    (let ((after (list (list :join 0 (at 0 fragment-sample) (sync-carrier 1) 0 0)
                       (list :forget 0 (sync-carrier 1))
                       (list :join 0 (sync-carrier 1) (at 0 color-write) 0 0))))
      (show "read, event set, waited for, write" (list sample (first after) (third after) draw) 2)
      (show "read, event set, reset, waited for, write" (list* sample (append after (list draw))))))
  ;; "Image Layout Transitions": a layout change writes, after the writes and the reads before it, and only its
  ;; own SHOWN sees it
  (flet ((change (from written to) (list :transition 0 0 5 from to written to)))
    (show "draw, layout change, read"
          (list draw (change (at 0 color-write) (at 0 color-write) (at 0 fragment-sample)) sample))
    (format t "  layout ~D~%" (aref (gsy-layout *s*) 0))
    (show "draw, layout change that names no write, read" (list draw (change 0 0 (at 0 fragment-sample)) sample))
    (show "read, layout change after it, compute read"
          (list sample (change (at 0 fragment-sample) 0 (at 0 fragment-sample)) (list :read 0 (at 0 compute-read))))
    ;; what the display reads: the change is the queue's own work, which the signal at its end comes after
    (show "draw, layout change that shows nothing, signal, display waits and reads"
          (list draw (change (at 0 color-write) (at 0 color-write) 0)
                (list :join 0 (sync-queue 0) (sync-carrier 3) (sync-queue 0) (sync-carrier 3))
                (list :join 0 (sync-carrier 3) (sync-display) (sync-carrier 3) (sync-display))
                (list :read 0 (sync-display)))
          2)))

;; a queue or a carrier the state has no room for, known only at run time: no place, so a race and not another's bits
(defun places-at (q k) (list (sync-place q color-write) (sync-queue q) (sync-carrier k)))
(format t "queue 3, carrier 28: ~{~X~^ ~}; queue 4, carrier 29: ~{~X~^ ~}; ~{~A~^ ~}~%"
        (places-at 3 28) (places-at 4 29)
        (list (sync-queue-p 3) (sync-queue-p 4) (sync-carrier-p 28) (sync-carrier-p 29) (sync-resource-p 256)))
(let ((k 29))
  (show "write, signal of carrier 29, its wait, compute queue reads"
        (list (list :write 0 (at 0 color-write) 0)
              (list :join 0 (sync-queue 0) (sync-carrier k) (sync-queue 0) (sync-carrier k))
              (list :join 0 (sync-carrier k) (sync-queue 1) (sync-carrier k) (sync-queue 1))
              (list :read 0 (at 1 compute-read)))))
(let ((q 4))
  (show "queue 4 reads and writes what nothing has touched"
        (list (list :read 0 (sync-place q compute-read)) (list :write 1 (sync-place q compute-write) 0)))
  (show "queue 4 changes a layout, all is joined, read"
        (list (list :transition 0 q 5 (sync-queue 0) (sync-queue 0) (sync-queue 0) (sync-queue 0))
              (list :join 0 (sync-queue 0) (sync-queue 0) (sync-queue 0) (sync-queue 0))
              (list :read 0 (at 0 compute-read)))))

;;; ---- the whole history -----------------------------------------------------------------------------
;;;
;;; H is a vector of events. Nothing is kept from one question to the next: whether access A of R (event I) is
;;; before a place at event N is searched for backward from N, through the synchronisations between them. A
;;; layout change is one of those too: what its barrier covers is before what comes after it.

(defun h-origin (e) (if (eq (first e) :transition) (ash (at 0 queue) (* 24 (third e))) (third e)))
(defun h-sync (e)
  "-> FROM, TO, WRITTEN and SHOWN of E, a join or a layout change: only what is ordered is shown, and a layout
   change is after what it covers, and sees it"
  (destructuring-bind (from to written shown) (if (eq (first e) :join) (cddr e) (cddddr e))
    (let ((own (if (eq (first e) :transition) (h-origin e) 0)))
      (values from (logior to own) written (logior (logand shown to) own)))))

(defun h-places (e)
  "the places of access or layout change E, one by one: an access at several is one at each"
  (let ((x (h-origin e))) (loop for b below 128 when (logbitp b x) collect (ash 1 b))))

(defun h-covers-p (h i o n r how)
  "does the synchronisation at event N start after access I of R at its place O (HOW :ordered), or after that with
   I's write available (:reached)? It starts after I where it names O, where an earlier one has carried I, or, for
   a read, at a place of a write of R that comes after it there"
  (multiple-value-bind (from to written) (h-sync (aref h n))
    (declare (ignore to))
    (if (eq how :ordered)
        (or (logtest o from)
            (h-before-p h i o n r from :ordered nil)
            (and (eq (first (aref h i)) :read)
                 (loop for k from (1+ i) below n
                       for e = (aref h k)
                       thereis (and (member (first e) '(:write :transition)) (event-on-p e r)
                                    (loop for p in (h-places e)
                                          thereis (and (logtest p from)
                                                       (if (eq (first e) :transition) (h-covers-p h i o k r :ordered)
                                                           (h-before-p h i o k r p :ordered t))))))))
        (or (and (logtest o written) (h-covers-p h i o n r :ordered))
            (h-before-p h i o n r from :reached nil)))))

(defun h-before-p (h i o n r places how own)
  "is access I of R, at its place O, before one of PLACES at event N, by the synchronisations between them or, where
   OWN, by the order the API gives it? HOW: :ordered, no more; :reached, its write available there; :seen, and visible"
  (loop for k from (1- n) above i
        for e = (aref h k)
        do (when (event-on-p e r)
             (case (first e)
               (:forget (setq places (logandc2 places (third e))))
               ((:join :transition)
                (multiple-value-bind (from to written shown) (h-sync e)
                  (declare (ignore from written))
                  (when (and (logtest places (if (eq how :seen) shown to))
                             (h-covers-p h i o k r (if (eq how :ordered) :ordered :reached)))
                    (return-from h-before-p t)))))))
  (let ((e (aref h i)))
    (ecase (first e)
      ((:read :write) (and own (logtest places (or (fourth e) 0))))
      (:transition (multiple-value-bind (from to written shown) (h-sync e)
                     (declare (ignore from written))
                     (logtest places (if (eq how :seen) shown to)))))))

(defun h-races (h n r)
  "what event N of H, an access of R or its layout change, lacks of every access before it: RACED's bits. Each of
   its places must come after each place of theirs"
  (let* ((e (aref h n)) (kind (first e)) (places (h-places e))
         (unseen (if (eq kind :read) (sync-raced :read-unseen) (sync-raced :write-unseen)))
         (bits (if places 0 unseen)))
    (dotimes (i n bits)
      (let ((a (aref h i)))
        (when (and (member (first a) '(:read :write :transition)) (event-on-p a r))
          (let ((read-p (eq (first a) :read)))
            (unless (and read-p (eq kind :read))
              (unless (loop for o in (h-places a)
                            always (if (eq kind :transition) (h-covers-p h i o n r (if read-p :ordered :reached))
                                       (loop for p in places
                                             always (h-before-p h i o n r p (if read-p :ordered :seen) t))))
                (setq bits (logior bits (if read-p (sync-raced :write-unordered) unseen)))))))))))

;;; ---- random streams --------------------------------------------------------------------------------

(defvar *x* 88172645463325252)
(defun rnd (n)
  (setq *x* (logxor *x* (ldb (byte 64 0) (ash *x* 13)))
        *x* (logxor *x* (ash *x* -7))
        *x* (logxor *x* (ldb (byte 64 0) (ash *x* 17))))
  (mod (ash *x* -11) n))
(defun pick (list) (nth (rnd (length list)) list))

(defvar *reads* (list (at 0 fragment-sample) (at 0 color-read) (at 1 compute-read) (sync-host-read)))
(defvar *writes* (list (at 0 color-write) (at 1 compute-write) (at 0 copy-write)))
(defvar *carriers* (list (sync-carrier 0) (sync-carrier 28)))

(defun rnd-set ()
  "a set of places: a whole queue, a carrier, none, or up to three points"
  (case (rnd 12)
    (0 (sync-queue 0)) (1 (sync-queue 1)) ((2 3 4) (pick *carriers*)) (5 0)
    (t (let ((m 0)) (dotimes (i (1+ (rnd 3)) m) (setq m (logior m (pick (append *reads* *writes*)))))))))

(defun rnd-places (list)
  "one place of LIST, or in three of eight, two or three (the same one may come twice)"
  (let ((m (pick list))) (dotimes (i (max 0 (- (rnd 8) 5)) m) (setq m (logior m (pick list))))))

(defun rnd-event (nres)
  "an access, a layout change or, twice as often, a synchronisation"
  (let ((r (rnd nres)) (some (if (= (rnd 3) 0) :all (rnd nres))))
    (flet ((sync () (let ((from (rnd-set)) (to (rnd-set)))
                      (flet ((near (set) (case (rnd 6) (0 0) (1 (rnd-set)) (t set))))
                        (list from to (near from) (near to))))))
      (case (rnd 16)
        ((0 1) (let ((p (rnd-places *reads*)))
                 (list :read r p (cond ((= p (at 0 color-read)) +color+) ((= (rnd 4) 0) (pick *writes*)) (t 0)))))
        ((2 3) (let ((w (rnd-places *writes*)))
                 (list :write r w (cond ((= w (at 0 color-write)) +color+) ((= (rnd 4) 0) (pick *writes*)) (t 0)))))
        (4 (list* :transition r (rnd 2) (rnd 9) (sync)))
        (5 (list :forget some (pick *carriers*)))
        (t (list* :join some (sync)))))))

(let ((safe 0) (race 0) (strict 0) (wrong 0))
  (dotimes (stream 6000)
    (let ((h (make-array 24)) (nres (1+ (rnd 2))))
      (setq *s* (make-gpusync))
      (dotimes (n 24)
        ;; three times in four, an access that would race gives way to another event: streams go on without one
        (let* ((e nil) (want 0))
          (loop (setq e (rnd-event nres))
                (setf (aref h n) e)
                (setq want (if (member (first e) '(:join :forget)) 0 (h-races h n (second e))))
                (when (or (= want 0) (= (rnd 4) 0)) (return)))
          (let ((got (run-event e 2)))
            (unless (member (first e) '(:join :forget))
              ;; the kinds may differ (the state compares with the last write and the reads since), not whether
              (cond ((and (/= want 0) (= got 0))
                     (when (= wrong 0) (format t "called safe: ~S of ~S~%" e (subseq h 0 n)))
                     (incf wrong))
                    ((/= want 0) (incf race))
                    ((= got 0) (incf safe))
                    (t (incf strict)))))))))
  (format t "random: ~D safe and ~D races in both, ~D races only the state sees, ~D the state calls safe that are not~%"
          safe race strict wrong))
