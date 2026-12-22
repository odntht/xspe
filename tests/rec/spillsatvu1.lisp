;; SPILL-SELECT and the exact 0-1 placement (tests/rec/spillsat.lisp) on every variant of the VU1's plans
;; (rec_bytes_vu1's)
(in-package :rec)
(format t "the map's scratch registers: ~D general, ~D XMM~%" +rec-nscratch+ +rec-nvscratch+)
(spill-check-say "VU1" (spill-check-plans (isel::auto-pair-plans-for 'isa.vu::vu-upper :x86) 'isa.vu::vu-upper))
