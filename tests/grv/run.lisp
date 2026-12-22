;; runs the entry of a judge's file under ctil --eval (the lowered program calls it as main; ECL runs the file's own
;; #-ctil (main))
(in-package :isel)
#+ctil (main)
