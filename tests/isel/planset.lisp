;;;; planset.lisp - a plan set (src/core/bits.lisp, PLAN-SET-PLANS; cmake/planset.cmake): each plan proved before its use
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The plans of five R5900 instructions as a set: all hold, and are what the search found. Then three spoiled: one that
;;;; computes something else, one with a tile that no host has, one that is no plan at all. Those are not used, the others are.
(in-package :isel)

(defun set-check (what got want)
  (format t "~A ~A~@[: ~S~]~%" (if (equal got want) "ok" "FAIL") what (and (not (equal got want)) got)))

(defun spoil (x name change)
  "the set X with CHANGE made to NAME's entry"
  (cons (loop for e in (car x) collect (if (eq (first e) name) (funcall change e) e)) (cdr x)))

(let* ((what "r5900 -> x86, every instruction") (isa 'isa.mips::r5900) (host (isel-host :x86))
       (names '(isa.mips::addu isa.mips::and isa.mips::lui isa.mips::sll isa.mips::psubuw))
       (dir (%setting "plan-set"))
       (check (lambda (e) (let ((*trap-guests* (list isa))) (with-isel-host (host) (catch 'unprovable (auto-pair-check isa host e))))))
       ;; no set yet: the file is what an earlier run of this test left
       (found (progn (%cache-write (plan-set-file dir what) "()") (auto-pair-plans what isa host :names names))))
  (set-check "a search's file has its name in small letters, digits and single hyphens"
             (subseq (plan-set-file "d" "VU-upper -> x86,  every (:best)") 2) "vu-upper-x86-every-best.lisp")
  (%cache-write (plan-set-file dir what) (search-cache-text found))
  (set-check "a set reads back as what was written" (same-plans-p (plan-set-read what) found) t)
  (let* ((x (list 1 "s")) (y (list 1 "s")) (one (list x x '(z (1 "s")))) (two (list x y (list 'z y))))
    (set-check "equal plans have one text, whatever lists they share"
               (list (string= (search-cache-text one) (search-cache-text two)) (equal (equal-lists-once one) one)
                     (string= (search-cache-text (equal-lists-once one)) (search-cache-text (equal-lists-once two))))
               '(nil t t)))
  (set-check "a search that the set has no file of" (plan-set-read "another") nil)
  (let ((held (plan-set-held (plan-set-read what) names check 60)))
    (set-check "every plan holds" (mapcar #'first held) (mapcar #'first (car found)))
    (set-check "and is the plan found" (same-plans-p (loop for h in held append (second h)) (car found)) t))
  (flet ((held (set) (mapcar #'first (plan-set-held set names check 60)))
         (tile (from to) (lambda (e) (subst (intern to :isa.x86) (intern from :isa.x86) e))))
    (set-check "a plan that adds where the instruction subtracts is not used"
               (held (spoil found 'isa.mips::psubuw (tile "VPSUBD.XMM.XMM.XMM/M128~2" "VPADDD.XMM.XMM.XMM/M128~2")))
               '(isa.mips::addu isa.mips::and isa.mips::lui isa.mips::sll))
    (set-check "nor one with a tile that the host has not"
               (held (spoil found 'isa.mips::addu (tile "ADD.R/M32.R32" "NO-SUCH-TILE")))
               '(isa.mips::and isa.mips::lui isa.mips::sll isa.mips::psubuw))
    (set-check "nor what is no plan: its error is not the build's"
               (held (spoil found 'isa.mips::and (lambda (e) (list (first e) '(1 :no-plan)))))
               '(isa.mips::addu isa.mips::lui isa.mips::sll isa.mips::psubuw)))
  ;; the whole way, with a search cache: a kept proof has the set's own words for the instruction in its name. The clock is in
  ;; the prices, which no proof reads, so that an earlier run of this test has kept none of them
  (let* ((now (get-internal-real-time))
         (priced (lambda (set names n)
                   (dolist (name names set)
                     (setq set (spoil set name (lambda (e) (list* (first e) (cons (+ n (first (second e))) (rest (second e))) (cddr e))))))))
         (taken (lambda (set) (%cache-write (plan-set-file dir what) (search-cache-text set)) (auto-pair-plans what isa host :names names)))
         (one (funcall priced found names now)) (two (funcall priced one '(isa.mips::lui) 1))
         (without (lambda (set name) (cons (remove-if (lambda (e) (eq (first e) name)) (car set)) (cdr set))))
         (three (spoil (funcall without two 'isa.mips::sll) 'isa.mips::and (lambda (e) (list (first e) (list now :no-plan)))))
         (none (list 'isa.mips::lui (format nil "no covering ~D" now)))
         (plan-of (lambda (r name) (assoc name (car r)))))
    (set-check "a set's plans, each proved" (same-plans-p (funcall taken one) one) t)
    (set-check "the next set has one other plan: that one is proved, four are kept" (same-plans-p (funcall taken two) two) t)
    (let ((r (funcall taken three)))
      (set-check "one that does not hold and one that the set does not name have the plans of a search, kept by it"
                 (loop for n in '(isa.mips::and isa.mips::sll) collect (same-plans-p (funcall plan-of r n) (funcall plan-of found n))) '(t t))
      (set-check "and the others the set's" (loop for n in '(isa.mips::addu isa.mips::lui isa.mips::psubuw)
                                                  collect (same-plans-p (funcall plan-of r n) (funcall plan-of two n))) '(t t t)))
    (let ((r (funcall taken (cons (car (funcall without two 'isa.mips::lui)) (list none)))))
      (set-check "one that the set says has no plan has none, with the set's reason" (list (funcall plan-of r 'isa.mips::lui) (equal (cdr r) (list none)))
                 '(nil t)))))
