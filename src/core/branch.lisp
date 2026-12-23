;;;; branch.lisp - branch odds, core :branch model facts, hint facts and branch form cost (#3674).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; Two facts and one cost:
;;;;
;;;; 1. Branch odds (BRANCH-ODDS): taken probability P in [0.0, 1.0] with explicit
;;;;    provenance (:measured, :counted, :guessed) and reason, picked in priority
;;;;    order:
;;;;      (1) measured taken/total counts, or a counted loop of N turns: (N - 1) / N
;;;;      (2) a known rare guard (stop, trap, unaligned access, overflow): 1 / 256
;;;;      (3) the guest instruction's own hint bit or hint opcode: 7 / 8 or 1 / 8
;;;;          (the bit's meaning is documented, the probability 7/8 is :guessed)
;;;;      (4) branch direction alone: backward 7 / 8, forward 1 / 2
;;;;      (5) unknown: 1 / 2
;;;;
;;;; 2. Core model :branch fact (MODEL-BRANCH-INFO):
;;;;      (:miss D :taken (D | nil) :expects (:falls | :back | :learns)
;;;;       :hint (nil | :in-word | (:ahead :insns I :cycles C :reach-fwd RF :reach-bwd RB))
;;;;       :miss-source (:measured | :documented | :guessed)
;;;;       :taken-source (:measured | :documented | :guessed | :unknown)
;;;;       :ref (STRING | nil))
;;;;    Reads :branch directly from the model, or synthesises it from legacy
;;;;    :mispredict, :branch-mispredict-cycles, :branch-mispredict-ps and
;;;;    :taken-branch-penalty properties. Signals an error when a model declares
;;;;    no branch penalty (unless :errorp nil).
;;;;
;;;; 3. One cost (BRANCH-COST, CHOOSE-BRANCH-FORM):
;;;;      issue + surprise(p) * miss + p * taken + amortised hint issue
;;;;    where surprise(p) is exact on static cores (:falls, :back) and an explicit
;;;;    :upper bound min(p, 1 - p) on cores that learn (:learns).
;;;;    CHOOSE-BRANCH-FORM picks the cheapest of :as-is, :inverted (forward or
;;;;    undirected branches only; backward loops would need a jump back every
;;;;    turn), :hinted (when the hint fits :ahead distance/reach constraints),
;;;;    and :select (not weighed against a branch on :learns cores yet).

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +branch-guard-p+ (/ 1.0d0 256.0d0))
  (defconstant +branch-likely-p+ (/ 7.0d0 8.0d0))
  (defconstant +branch-unlikely-p+ (/ 1.0d0 8.0d0))
  (defconstant +branch-even-p+ 0.5d0)

  (defun branch-check-p (p who)
    (let ((v (float p 1.0d0)))
      (unless (and (>= v 0.0d0) (<= v 1.0d0))
        (error "~A: branch probability ~S is outside [0, 1]" who p))
      v))

  (defun branch-check-nonneg (x name who)
    (unless (and (numberp x) (>= x 0))
      (error "~A: ~A must be a non-negative number, got ~S" who name x))
    (float x 1.0d0))

  (defun branch-check-direction (direction who)
    (unless (member direction '(nil :forward :backward))
      (error "~A: unknown :direction ~S (expected nil, :forward, or :backward)" who direction))
    direction)

  (defun branch-check-hint-arg (hint who)
    (unless (member hint '(nil :taken :not-taken))
      (error "~A: unknown branch hint ~S (expected nil, :taken, or :not-taken)" who hint))
    hint)

  (defun branch-odds (&key (taken nil taken-p) (total nil total-p) (turns nil turns-p)
                           guard (guest-hint nil guest-hint-p) (direction nil direction-p))
    "taken probability and provenance for one branch, chosen by priority:
     measured count > counted turns > known guard > guest hint > direction > unknown.
     Validates arguments rather than clamping or defaulting unknown keywords.
     -> (:p DOUBLE-FLOAT :source KEYWORD :reason KEYWORD)"
    (when (or taken-p total-p)
      (unless (and taken-p total-p (integerp taken) (integerp total)
                   (> total 0) (<= 0 taken) (<= taken total))
        (error "BRANCH-ODDS: invalid measured counts :taken ~S :total ~S (need 0 <= taken <= total, total > 0)"
               taken total)))
    (when turns-p
      (unless (and (integerp turns) (>= turns 1))
        (error "BRANCH-ODDS: invalid :turns ~S (need integer >= 1)" turns)))
    (when guest-hint-p
      (branch-check-hint-arg guest-hint "BRANCH-ODDS"))
    (when direction-p
      (branch-check-direction direction "BRANCH-ODDS"))
    (cond
      ((and taken-p total-p)
       (list :p (/ (float taken 1.0d0) (float total 1.0d0))
             :source :measured :reason :count))
      (turns-p
       (list :p (/ (float (- turns 1) 1.0d0) (float turns 1.0d0))
             :source :counted :reason :turns))
      (guard
       (list :p +branch-guard-p+ :source :guessed :reason :guard))
      ((eq guest-hint :taken)
       (list :p +branch-likely-p+ :source :guessed :reason :guest-hint))
      ((eq guest-hint :not-taken)
       (list :p +branch-unlikely-p+ :source :guessed :reason :guest-hint))
      ((eq direction :backward)
       (list :p +branch-likely-p+ :source :guessed :reason :direction))
      ((eq direction :forward)
       (list :p +branch-even-p+ :source :guessed :reason :direction))
      (t
       (list :p +branch-even-p+ :source :guessed :reason :unknown))))

  (defun branch-invert-odds (odds)
    "odds for the complementary branch orientation (taken <-> fallthrough)"
    (let ((p (branch-check-p (getf odds :p +branch-even-p+) "BRANCH-INVERT-ODDS")))
      (list :p (- 1.0d0 p)
            :source (getf odds :source :guessed)
            :reason (getf odds :reason :unknown))))

  (defun insn-branch-hint (insn)
    "the :branch-hint fact plist declared on DEFINSN INSN, or nil"
    (getf (insn-props insn) :branch-hint))

  (defun isa-branch-hint-insns (isa)
    "all instructions of ISA declaring a :branch-hint fact, as ((insn . hint-plist) ...)"
    (loop for insn in (isa-insn-list isa)
          for h = (insn-branch-hint insn)
          when h collect (cons insn h)))

  (defun normalize-branch-decl (decl owner)
    "Validate and normalise an explicit :branch plist DECL belonging to OWNER."
    (let* ((miss-raw (getf decl :miss :missing))
           (expects (getf decl :expects :missing))
           (taken-raw (getf decl :taken :missing))
           (miss-src (or (getf decl :miss-source) (getf decl :source)))
           (taken-src (getf decl :taken-source))
           (hint (getf decl :hint nil))
           (ref (getf decl :ref nil)))
      (when (eq miss-raw :missing)
        (error "MODEL-BRANCH-INFO ~S: :branch declaration is missing :miss" owner))
      (when (eq expects :missing)
        (error "MODEL-BRANCH-INFO ~S: :branch declaration is missing :expects" owner))
      (unless (member expects '(:falls :back :learns))
        (error "MODEL-BRANCH-INFO ~S: unknown :expects ~S (expected :falls, :back, or :learns)" owner expects))
      (unless miss-src
        (error "MODEL-BRANCH-INFO ~S: :branch declaration is missing :miss-source (or :source)" owner))
      (unless (member miss-src '(:measured :documented :guessed))
        (error "MODEL-BRANCH-INFO ~S: unknown :miss-source ~S" owner miss-src))
      (let* ((miss (branch-check-nonneg miss-raw :miss "MODEL-BRANCH-INFO"))
             (taken (if (or (eq taken-raw :missing) (null taken-raw))
                        nil
                        (branch-check-nonneg taken-raw :taken "MODEL-BRANCH-INFO")))
             (eff-taken-src (cond (taken-src taken-src)
                                  (taken (or (getf decl :source) :unknown))
                                  (t :unknown))))
        (unless (member eff-taken-src '(:measured :documented :guessed :unknown))
          (error "MODEL-BRANCH-INFO ~S: unknown :taken-source ~S" owner eff-taken-src))
        (list :miss miss
              :taken taken
              :expects expects
              :hint hint
              :miss-source miss-src
              :taken-source eff-taken-src
              :ref ref))))

  (defun model-branch-info (model &key (errorp t))
    "normalised :branch plist for MODEL (a model name, cost-model, or explicit :branch plist):
     (:miss D :taken (D | nil) :expects KEY :hint H :miss-source KEY :taken-source KEY :ref REF).
     Signals an error when MODEL declares no branch penalty unless ERRORP is nil."
    (when (and (consp model) (keywordp (car model)))
      (return-from model-branch-info (normalize-branch-decl model :inline)))
    (let* ((props (find-model model))
           (decl (getf props :branch)))
      (if decl
          (normalize-branch-decl decl model)
          (let* ((m-cyc (or (getf props :mispredict) (getf props :branch-mispredict-cycles)))
                 (m-ps (getf props :branch-mispredict-ps))
                 (mhz (getf props :clock-mhz))
                 (t-pen (getf props :taken-branch-penalty))
                 (miss (cond (m-cyc (branch-check-nonneg m-cyc :mispredict "MODEL-BRANCH-INFO"))
                             ((and m-ps mhz (> mhz 0))
                              (branch-check-nonneg
                               (/ (* (float m-ps 1.0d0) (float mhz 1.0d0)) 1000000.0d0)
                               :branch-mispredict-ps "MODEL-BRANCH-INFO"))
                             (t nil)))
                 (miss-src (cond ((and m-ps mhz (not m-cyc)) :measured)
                                 (m-cyc :documented)
                                 (t :unknown)))
                 (taken (when t-pen (branch-check-nonneg t-pen :taken-branch-penalty "MODEL-BRANCH-INFO")))
                 (taken-src (if t-pen :documented :unknown)))
            (if miss
                (list :miss miss :taken taken :expects :learns :hint nil
                      :miss-source miss-src :taken-source taken-src :ref nil)
                (if errorp
                    (error "MODEL-BRANCH-INFO: model ~S declares no :branch or mispredict penalty" model)
                    (list :miss nil :taken taken :expects :unknown :hint nil
                          :miss-source :unknown :taken-source taken-src :ref nil)))))))

  (defun branch-hint-usable-p (hint &key hint-insns hint-cycles hint-dist)
    "T when HINT is present and satisfies any supplied :ahead scheduling/reach measurements."
    (cond ((null hint) nil)
          ((eq hint :in-word) t)
          ((and (consp hint) (eq (car hint) :ahead))
           (let* ((spec (cdr hint))
                  (req-insns (getf spec :insns))
                  (req-cycles (getf spec :cycles))
                  (reach-fwd (or (getf spec :reach-fwd) (getf spec :reach)))
                  (reach-bwd (or (getf spec :reach-bwd) (getf spec :reach))))
             (and (or (null hint-insns) (null req-insns) (>= hint-insns req-insns))
                  (or (null hint-cycles) (null req-cycles) (>= hint-cycles req-cycles))
                  (or (null hint-dist)
                      (and (or (null reach-fwd) (<= hint-dist reach-fwd))
                           (or (null reach-bwd) (>= hint-dist (- reach-bwd))))))))
          (t nil)))

  (defun branch-surprise-chance (p expects &key direction hinted)
    "-> (values chance bound-kind) where BOUND-KIND is :exact or :upper.
     HINTED may be nil, :taken, or :not-taken."
    (let ((p (branch-check-p p "BRANCH-SURPRISE-CHANCE")))
      (branch-check-direction direction "BRANCH-SURPRISE-CHANCE")
      (branch-check-hint-arg hinted "BRANCH-SURPRISE-CHANCE")
      (ecase expects
        (:falls
         (values (cond ((eq hinted :taken) (- 1.0d0 p))
                       (t p))
                 :exact))
        (:back
         (values (cond ((eq hinted :taken) (- 1.0d0 p))
                       ((eq hinted :not-taken) p)
                       ((eq direction :backward) (- 1.0d0 p))
                       (t p))
                 :exact))
        (:learns
         ;; On a dynamic predictor, min(p, 1 - p) is only an upper bound (patterns beat it).
         (values (min p (- 1.0d0 p)) :upper)))))

  (defun branch-hint-extra-cost (hint hinted hint-issue turns)
    "amortised extra issue cost of a branch hint (0 for :in-word or unhinted; hint-issue/turns for :ahead)"
    (cond ((or (null hinted) (null hint)) 0.0d0)
          ((eq hint :in-word) 0.0d0)
          ((and (consp hint) (eq (car hint) :ahead))
           (/ (float hint-issue 1.0d0) (float turns 1.0d0)))
          (t 0.0d0)))

  (defun branch-cost (model odds &key (issue 1.0d0) direction hinted (hint-issue 1.0d0) (turns 1)
                                   hint-insns hint-cycles hint-dist)
    "expected cycle cost of a branch on MODEL with ODDS:
       issue + surprise(p) * miss + p * taken + amortised hint issue
     Unknown :taken contributes 0 to the sum and is marked :taken-known nil.
     -> (:cost D :surprise D :bound (:exact | :upper) :p D :hinted H :hint-usable BOOL :taken-known BOOL)"
    (let* ((iss (branch-check-nonneg issue :issue "BRANCH-COST"))
           (hiss (branch-check-nonneg hint-issue :hint-issue "BRANCH-COST"))
           (dir (branch-check-direction direction "BRANCH-COST"))
           (harg (branch-check-hint-arg hinted "BRANCH-COST"))
           (bi (model-branch-info model :errorp t))
           (p (branch-check-p (getf odds :p +branch-even-p+) "BRANCH-COST"))
           (miss (getf bi :miss))
           (taken-raw (getf bi :taken))
           (taken (or taken-raw 0.0d0))
           (expects (getf bi :expects))
           (hint (getf bi :hint))
           (usable (and harg (branch-hint-usable-p hint :hint-insns hint-insns
                                                   :hint-cycles hint-cycles :hint-dist hint-dist)))
           (eff-hint (if usable harg nil)))
      (unless (and (integerp turns) (>= turns 1))
        (error "BRANCH-COST: :turns must be an integer >= 1, got ~S" turns))
      (multiple-value-bind (surp bound)
          (branch-surprise-chance p expects :direction dir :hinted eff-hint)
        (let* ((extra (branch-hint-extra-cost hint eff-hint hiss turns))
               (cost (+ iss (* surp miss) (* p taken) extra)))
          (list :cost cost :surprise surp :bound bound :p p
                :hinted eff-hint :hint-usable (not (null usable))
                :taken-known (not (null taken-raw)))))))

  (defun choose-branch-form (model odds &key (issue 1.0d0) direction (hint-issue 1.0d0) (turns 1)
                                          hint-insns hint-cycles hint-dist
                                          select-cost allow-invert)
    "pick the cheapest of four forms on MODEL: :as-is, :inverted (when ALLOW-INVERT and DIRECTION
     is not :backward), :hinted (when MODEL's :branch declares :hint and any :ahead constraints
     are met), or :select (when SELECT-COST is supplied and MODEL's :expects is not :learns).
     Keeps :as-is on ties.
     -> (:form KEY :cost D :bound (:exact | :upper) :hinted H :detail PLIST)"
    (let* ((dir (branch-check-direction direction "CHOOSE-BRANCH-FORM"))
           (bi (model-branch-info model :errorp t))
           (expects (getf bi :expects))
           (hint (getf bi :hint))
           (can-invert (and allow-invert (not (eq dir :backward))))
           (can-hint (branch-hint-usable-p hint :hint-insns hint-insns
                                           :hint-cycles hint-cycles :hint-dist hint-dist))
           (base (branch-cost model odds :issue issue :direction dir :hinted nil))
           (best-form :as-is)
           (best-cost (getf base :cost))
           (best-bound (getf base :bound))
           (best-hinted nil)
           (best-detail base))
      (when select-cost
        (branch-check-nonneg select-cost :select-cost "CHOOSE-BRANCH-FORM"))
      (labels ((consider (form detail)
                 (let ((c (getf detail :cost)))
                   (when (< (+ c 1.0d-9) best-cost)
                     (setq best-form form
                           best-cost c
                           best-bound (getf detail :bound)
                           best-hinted (getf detail :hinted)
                           best-detail detail)))))
        ;; Inverting a backward loop branch would require an unconditional jump back every
        ;; iteration; only forward or undirected branches can invert without adding a jump.
        (when can-invert
          (let ((inv-odds (branch-invert-odds odds)))
            (consider :inverted
                      (branch-cost model inv-odds :issue issue :direction dir :hinted nil))))
        (when can-hint
          (dolist (h '(:taken :not-taken))
            (consider :hinted
                      (branch-cost model odds :issue issue :direction dir
                                   :hinted h :hint-issue hint-issue :turns turns
                                   :hint-insns hint-insns :hint-cycles hint-cycles
                                   :hint-dist hint-dist)))
          (when can-invert
            (let ((inv-odds (branch-invert-odds odds)))
              (dolist (h '(:taken :not-taken))
                (consider :hinted-inverted
                          (branch-cost model inv-odds :issue issue :direction dir
                                       :hinted h :hint-issue hint-issue :turns turns
                                       :hint-insns hint-insns :hint-cycles hint-cycles
                                       :hint-dist hint-dist))))))
        ;; On a core that learns, a select is not weighed against a branch yet (#3674).
        (when (and select-cost (not (eq expects :learns)))
          (let ((sc (float select-cost 1.0d0)))
            (consider :select (list :cost sc :surprise 0.0d0 :bound :exact
                                    :p (getf odds :p +branch-even-p+) :hinted nil
                                    :hint-usable nil :taken-known t)))))
      (list :form best-form :cost best-cost :bound best-bound
            :hinted best-hinted :detail best-detail))))
