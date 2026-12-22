;;;; gpusync.lisp - what a GPU's accesses need of each other: a write, the places that see it, the reads since.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Barriers, events, semaphores, fences and a queue's own order all say one thing: what happened at these
;;;; PLACES comes before, and is seen at, those. Here is the state that sentence changes, and the operations a
;;;; command's DEFINSN body is written in. A synchronisation is needed when a later access tests a bit it
;;;; raised, redundant when it changes nothing.
;;;;
;;;; A place is one bit of a u128:
;;;;
;;;;   (sync-place queue point)   where a queue (0 to 3) touches memory: a point of ACCESS-POINT, reads and
;;;;                              writes apart, and each kind of read with a cache of its own on some GPU. The
;;;;                              point QUEUE is the queue's own work (a layout change). HOST is what the queue
;;;;                              has made available to the CPU: a wait for the queue shows the CPU that alone
;;;;   (sync-host-read) (sync-host-write) (sync-display)   the CPU's reads and writes, the display's reads
;;;;   (sync-carrier k)           a semaphore, a fence or an event (0 to 28): a signal joins places to it, a
;;;;                              wait joins it to places
;;;;
;;;; Where an API's name is wider than a place, an access is at each place it may be at, and is safe when it is at
;;;; every one of them (SYNC-WITHIN); where it is narrower, a synchronisation names the place only if it names
;;;; everything the place stands for. A synchronisation carries on from an earlier one where any place is of both.
;;;;
;;;; A queue, a carrier or a resource known only at run time is the body's to check (SYNC-QUEUE-P, SYNC-CARRIER-P,
;;;; SYNC-RESOURCE-P): one the state has no room for is refused there, by the command's name. Unchecked, such a
;;;; queue or carrier names no place, so what it should have ordered shows as a race, never as safe.
;;;;
;;;; The registers, for each resource R:
;;;;
;;;;   writers  the places whose writes are to be made available: the last one's, and an older one's that no
;;;;            synchronisation has carried to it
;;;;   ordered  the places a synchronisation ordered after every one of WRITERS
;;;;   reached  those of ORDERED that come after the writes were made available: a later synchronisation that starts
;;;;            there carries them on
;;;;   seen     the places that see the last write, by a synchronisation or by the API's own order
;;;;   readers  the places that read it since the last write
;;;;   passed   the places a synchronisation ordered after every one of READERS; a later one carries on from there
;;;;   follow   the places the API itself orders after every one of READERS. Nothing carries on from there: that
;;;;            order is between one access and the next, not up to a point of the queue
;;;;   layout   its layout, a code of the API's
;;;;   raced    what an access found missing or wrong (SYNC-RACED's bits). Its contents are undefined from then on
;;;;
;;;; A set nothing limits is all ones: ORDERED, REACHED and SEEN with no write yet, PASSED with no read since. SEEN and
;;;; REACHED part because the API's own order (a target's draws in turn) shows a write to the next draw while its
;;;; bytes are still in the target's cache: a barrier that does not name that cache does not make them available.
;;;;
;;;; The operations are macros over REG and SET-REG, so a body that uses them is read by isel as any other. The
;;;; ISA in scope declares these registers (SYNC-REG-SPECS). A synchronisation has four sets, two for what is
;;;; ordered (FROM, TO) and two for what is seen (WRITTEN, SHOWN). An API that parts stages from accesses gives all
;;;; four, one that does not gives FROM and TO again. WRITTEN need not be in FROM: a wait for an event starts at the
;;;; event, and names the writes before the event that it makes available.
;;;;
;;;; The state may call an access a race where it is none. It never calls one safe that is not, by the rules below
;;;; (tests/core/gpusync.lisp, against the whole history). It errs in five ways:
;;;;
;;;;   * a synchronisation that covers part of READERS, or part of several WRITERS, does not count for them;
;;;;   * a write made available is carried on from where that synchronisation ended, not from its own place again;
;;;;   * a write does not end the need to see the one before it, though it may have replaced all its bytes;
;;;;   * a resource is one piece: no byte ranges, no levels or layers;
;;;;   * what a body cannot know (a shader's use of a bindless set) it must state as an access.
;;;;
;;;; The rules are [VKSPEC]'s, "Synchronization and Cache Control", which words them for every kind of GPU:
;;;; "Execution and Memory Dependencies" (a write after a read needs an order alone, a read or a write after a write
;;;; needs the write made available and visible; what is available stays so until the next write; a dependency
;;;; that begins where another ended carries it on), "Image Layout Transitions" (a layout change is a write, after
;;;; what its dependency makes available and before what it shows, and is itself available), "Implicit
;;;; Synchronization Guarantees" (submission order alone orders nothing).
;;;;
;;;; One reading is this file's: the specification says that two dependencies chain where an operation is in the
;;;; second set of the first and in the first set of the second. Here they chain where a place is, though nothing
;;;; may have run there between them.
;;;;
;;;; Not in XSPE_CORE: the ISAs whose bodies use it list it in their files.cmake.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(+sync-resources+ +sync-queues+ +sync-carriers+ +sync-all+ sync-queue-p sync-carrier-p sync-resource-p
            sync-place sync-queue sync-host-read sync-host-write sync-display sync-carrier
            sync-reg-specs sync-slot-specs define-sync-state
            sync-read sync-write sync-join sync-transition sync-forget sync-raced
            sync-layout sync-expect-layout sync-seen-p sync-order-ends)))

;; geometry: every shader stage before the rasterizer. constant: a constant buffer; sample: a texture through a
;; sampler; read, write: storage; input: a target read by the fragment that covers it. At most 24
(defgfxenum access-point
  command-read index-read vertex-read
  geometry-constant geometry-sample geometry-read geometry-write
  fragment-constant fragment-sample fragment-read fragment-write fragment-input
  compute-constant compute-sample compute-read compute-write
  color-read color-write depth-read depth-write copy-read copy-write queue host)

(defconstant +sync-resources+ 256 "the resources a state holds")
(defconstant +sync-queues+ 4 "the queues a state holds")
(defconstant +sync-carriers+ 29 "the semaphores, fences and events a state holds")
(defconstant +sync-all+ (1- (ash 1 128)) "every place: a set nothing limits")

(defmacro sync-queue-p (queue) `(< ,queue +sync-queues+))
(defmacro sync-carrier-p (k) `(< ,k +sync-carriers+))
(defmacro sync-resource-p (r) `(< ,r +sync-resources+))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun sync-places-of (form who n limit places)
    "WHO's places for its operand N (below LIMIT): PLACES of it, a function, when N is an integer, else FORM's
     value, none where N is not below LIMIT"
    (cond ((not (integerp n)) `(if (< ,n ,limit) ,form 0))
          ((< -1 n limit) (funcall places n))
          (t (error "~(~A~): ~D is not 0 to ~D" who n (1- limit))))))

(defmacro sync-place (queue point)
  "the place where QUEUE (0 to 3) touches memory at POINT, a name of ACCESS-POINT"
  (let ((bit (ash 1 (gfx-enum-code 'access-point point))))
    (sync-places-of `(ash ,bit (* 24 ,queue)) 'sync-place queue +sync-queues+ (lambda (q) (ash bit (* 24 q))))))

(defmacro sync-queue (queue)
  "every place of QUEUE, its own work among them: what a signal at its end comes after"
  (sync-places-of `(ash #xFFFFFF (* 24 ,queue)) 'sync-queue queue +sync-queues+ (lambda (q) (ash #xFFFFFF (* 24 q)))))

(defmacro sync-host-read () (ash 1 96))
(defmacro sync-host-write () (ash 1 97))
(defmacro sync-display () (ash 1 98))

(defmacro sync-carrier (k)
  "the place of semaphore, fence or event K (0 to 28)"
  (sync-places-of `(ash ,(ash 1 99) ,k) 'sync-carrier k +sync-carriers+ (lambda (k) (ash 1 (+ 99 k)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *sync-files*
    `((writers 128 0) (ordered 128 ,+sync-all+) (reached 128 ,+sync-all+) (seen 128 ,+sync-all+)
      (readers 128 0) (passed 128 ,+sync-all+) (follow 128 0) (layout 32 0) (raced 8 0))
    "((register-file bits initial-value) ...)")

  (defun sync-reg-specs (conc)
    "the state's DEFREGS files, their slots' accessors named CONC (a string) and the file"
    (loop for (name bits) in *sync-files*
          collect `(,name :count ,+sync-resources+ :width ,bits
                          :slot ,(intern (concatenate 'string conc (symbol-name name))))))

  (defun sync-slot-specs ()
    "the state's DEFSTRUCT slots"
    (loop for (name bits init) in *sync-files*
          collect `(,name (make-array ,+sync-resources+ :element-type '(unsigned-byte ,bits) :initial-element ,init)
                          :type (simple-array (unsigned-byte ,bits) (,+sync-resources+))))))

(defmacro define-sync-state (name conc)
  "the state NAME of this file's registers alone, with its DEFREGS"
  `(progn
     (defstruct (,name (:conc-name ,(intern conc))) ,@(sync-slot-specs))
     (defregs ,name ,@(sync-reg-specs conc))))

(define-sync-state gpusync "GSY-")

;;; ---- the operations --------------------------------------------------------------------------------

(defmacro sync-raced (kind)
  "the bit of RACED: a read or a write that does not see the last write, a write not ordered after the reads, a
   layout that is not the one a command names"
  (ecase kind (:read-unseen 1) (:write-unseen 2) (:write-unordered 4) (:layout 8)))

(defmacro sync-layout (r) `(reg layout ,r))

(defmacro sync-expect-layout (r code)
  "a command names CODE as R's layout"
  `(let ((r ,r) (code ,code))
     (declare (type u32 r code))
     (set-reg raced r (if (= (reg layout r) code) (reg raced r) (logior (reg raced r) (sync-raced :layout))))))

(defmacro sync-seen-p (r places)
  "do PLACES, every one of them, see R's last write?"
  `(let ((at ,places)) (declare (type u128 at)) (= (sync-within at (reg seen ,r)) 1)))

(defmacro sync-within (at places)
  "1 when every place of AT, an access's, is of PLACES. An access of no place (a queue the state has no room for)
   is within none: 0"
  `(if (or (= ,at 0) (/= (logandc2 ,at ,places) 0)) 0 1))

(defmacro sync-read (r place &optional (own 0))
  "a read of resource R at PLACE, one or several. OWN: the places the API itself orders after it (the write of the
   same command, a colour target's next draws, where the rasterizer keeps their order)"
  `(let ((r ,r) (at ,place) (own ,own))
     (declare (type u32 r) (type u128 at own))
     (set-reg raced r (if (= (sync-within at (reg seen r)) 0)
                          (logior (reg raced r) (sync-raced :read-unseen))
                          (reg raced r)))
     (set-reg readers r (logior (reg readers r) at))
     (set-reg follow r (logand own (logior (reg follow r) (reg passed r))))
     (set-reg passed r 0)))

(defmacro sync-written (r origin saw after carried reached seen)
  "R after a write whose origin is ORIGIN, its places: SAW, it sees the write before it; AFTER, it comes after the
   reads since; CARRIED, a synchronisation has carried the older writes to it (if not, they are still to be made
   available); REACHED, what is ordered after it and has it available, and SEEN, the places it starts with. What
   sees it must see the older writes too, for it may leave some of their bytes"
  `(progn
     (set-reg raced r (logior (reg raced r)
                              (if (= ,saw 1) 0 (sync-raced :write-unseen))
                              (if (= ,after 1) 0 (sync-raced :write-unordered))))
     (set-reg writers r (if (= ,carried 1) ,origin (logior (reg writers r) ,origin)))
     (set-reg ordered r ,reached)
     (set-reg reached r ,reached)
     (set-reg seen r ,seen)
     (set-reg readers r (if (= ,after 1) 0 (reg readers r)))
     (set-reg passed r (if (= ,after 1) +sync-all+ (reg passed r)))
     (set-reg follow r (if (= ,after 1) 0 (reg follow r)))))

(defmacro sync-write (r place &optional (own 0))
  "a write of resource R at PLACE, one or several. OWN: the places the API itself orders after it, which see it
   (SYNC-READ's)"
  `(let ((r ,r) (at ,place) (own ,own))
     (declare (type u32 r) (type u128 at own))
     (let* ((order (logior (reg passed r) (reg follow r)))      ; what comes after the reads since
            (saw (sync-within at (reg seen r)))
            (carried (sync-within at (logand (reg seen r) (reg reached r))))
            (after (sync-within at order))
            (keep (if (= after 1) (logand own order) own)))
       (declare (type u128 order keep) (type u1 saw carried after))
       (sync-written r at saw after carried 0 (logand (reg seen r) keep)))))

(defmacro sync-covered (origins later from)
  "1 when a synchronisation from the places FROM starts after every access at ORIGINS, LATER the places a
   synchronisation has ordered after all of them; else 0"
  `(if (or (= (logandc2 ,origins ,from) 0) (/= (logand ,later ,from) 0)) 1 0))

(defmacro sync-available (r from written before)
  "1 when after a synchronisation from FROM of the writes at WRITTEN, R's writes are available: it makes them so
   (BEFORE, 1 when it starts after them), or starts where they are; else 0"
  `(if (or (and (= ,before 1) (= (logandc2 (reg writers ,r) ,written) 0)) (/= (logand (reg reached ,r) ,from) 0)) 1 0))

(defmacro sync-join (r from to written shown)
  "what R's accesses at FROM did is ordered before TO; its write at WRITTEN is seen at SHOWN"
  `(let ((r ,r) (from ,from) (to ,to) (written ,written) (shown ,shown))
     (declare (type u32 r) (type u128 from to written shown))
     (let* ((before (sync-covered (reg writers r) (reg ordered r) from))
            (saw (sync-available r from written before))
            (after (sync-covered (reg readers r) (reg passed r) from)))
       (declare (type u1 before saw after))
       (set-reg ordered r (if (= before 1) (logior (reg ordered r) to) (reg ordered r)))
       (set-reg reached r (if (= saw 1) (logior (reg reached r) to) (reg reached r)))
       (set-reg seen r (if (= saw 1) (logior (reg seen r) (logand shown to)) (reg seen r)))
       (set-reg passed r (if (= after 1) (logior (reg passed r) to) (reg passed r))))))

(defmacro sync-transition (r queue new from to written shown)
  "R's layout becomes NEW, a write of QUEUE's own (a race where the state has no such queue): after FROM and
   WRITTEN, before TO, seen at SHOWN (SYNC-JOIN's). A set FROM or WRITTEN that names the place QUEUE of a queue
   names all of that queue (SYNC-QUEUE)"
  `(let ((r ,r) (own (sync-place ,queue queue)) (new ,new) (from ,from) (to ,to) (written ,written) (shown ,shown))
     (declare (type u32 r new) (type u128 own from to written shown))
     (let* ((before (sync-covered (reg writers r) (reg ordered r) from))
            (saw (if (= own 0) 0 (sync-available r from written before)))
            (after (sync-covered (reg readers r) (reg passed r) from))
            (see (logand shown to)))
       (declare (type u128 see) (type u1 before saw after))
       (set-reg layout r new)
       (sync-written r own saw after saw (if (= saw 1) to (logand (reg reached r) to))
                     (if (= saw 1) see (logand (reg seen r) see))))))

(defmacro sync-order-ends (r)
  "the API's own order of R's accesses ends here (a target's, with its pass): what comes next is ordered after its
   reads by a synchronisation alone. A write ends it with an OWN of 0"
  `(set-reg follow ,r 0))

(defmacro sync-forget (r places)
  "R's accesses are no longer known to be before PLACES (an event reset, a semaphore used again)"
  `(let ((r ,r) (left (logxor ,places +sync-all+)))
     (declare (type u32 r) (type u128 left))
     (set-reg ordered r (logand (reg ordered r) left))
     (set-reg reached r (logand (reg reached r) left))
     (set-reg seen r (logand (reg seen r) left))
     (set-reg passed r (logand (reg passed r) left))))
