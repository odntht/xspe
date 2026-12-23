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
             (x (:lock machine) :uncontended :sched "p")))
  (format t "~(~S~): ~A~%" x (or (apply #'weakening-problem x) "a declaration")))
;; and a name that nobody declared stops the build
(weakened-p third-flag)
