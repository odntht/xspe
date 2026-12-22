;; runs the entry of a judge's file under ctil --eval (the lowered program calls it as main; ECL runs the file's own
;; #-ctil (main)); a judge that found something ends the run, since a test that goes on to a device prints no golden
(in-package :isel)
#+ctil (unless (= (main) 0) (error "the judge's entry gives faults"))
