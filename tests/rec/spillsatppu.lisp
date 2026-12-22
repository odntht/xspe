;; SPILL-SELECT and the exact 0-1 placement (tests/rec/spillsat.lisp) on every variant of the PPU's plans
;; (rec_bytes_ppu's)
(in-package :rec)
(format t "the map's scratch registers: ~D general, ~D XMM~%" +rec-nscratch+ +rec-nvscratch+)
(spill-check-say "PPU" (spill-check-plans (isel:auto-pair-plans-for 'isa.ppc::ppu :x86) 'isa.ppc::ppu))
