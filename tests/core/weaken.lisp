;; what an hle build may weaken (src/core/weaken.lisp): a name counts in :hle alone, and a declaration that lacks something
;; is refused with what it lacks
(in-package :core)

(defweakening first-flag :what (:field cpu flag) :when :unless-read-by-program :checked-by :rec-cpu :page "The first flag")
(defweakening a-nan :what (:value :nan-payload) :when :always :page "A NaN")

(format t "~{~(~S~)~%~}" (weakenings))
(format t "no build model: ~S~%" (eval '(weakened-p first-flag)))
(dolist (mode '(:hle :mle :lle))
  (eval `(defmodel build :family build :role :build :machine :test :mode ,mode))
  ;; the forms made anew each time: one form is expanded once
  (format t "~(~A~): ~S ~S~%" mode (eval (list 'weakened-p 'first-flag)) (eval (list 'weakened-p :a-nan))))
(dolist (x '((first-flag (:field cpu flag) :uncontended :x "p") (x flag :always nil "p") (x (:field f) :sometimes :y "p")
             (x (:field f) :uncontended nil "p") (x (:field f) :always :y "p") (x (:lock machine) :always nil nil)
             (x (:lock machine) :uncontended :sched "p" 3) (x (:lock machine) :uncontended :sched "p" :weak-locks)))
  (format t "~(~S~): ~A~%" x (or (apply #'weakening-problem x) "a declaration")))
;; one that hangs on a switch too, and which names a build takes: a lock's where it counts, another's once it is noted
(defweakening a-lock :what (:lock machine) :when :uncontended :checked-by :sched :switch :weak-locks :page "p")
(dolist (b '((:hle nil) (:hle (:weak-locks)) (:mle (:weak-locks))))
  (eval `(defmodel build :family build :role :build :machine :test :mode ,(first b) :features ,(second b)))
  (format t "~(~S~): a-lock ~S, taken ~(~S~)~%" b (weakening-counts-p 'a-lock) (weakenings-taken)))
(eval '(defmodel build :family build :role :build :machine :test :mode :hle))
(note-weakening 'a-nan)
(format t "noted: ~(~S~)~%" (weakenings-taken))
;; as a run says them: one without a condition is marked
(format t "said: ~{~A~^, ~}~%" (mapcar #'weakening-label '(a-nan first-flag a-lock)))
;; and a name that nobody declared stops the build
(weakened-p third-flag)
