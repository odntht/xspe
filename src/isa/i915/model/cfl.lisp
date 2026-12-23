;;;; cfl.lisp - the Intel GPU model cfl: Coffee Lake GT2, the UHD Graphics 630 (gen 9.5; the i5-9400's GPU).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; :gen is the genxml generation, Mesa's verx10 ([MESAINTEL] intel_device_info.c: CFL_CONFIG takes
;;;; GFX9_FEATURES, .ver 9, and verx10 is ver * 10 where a device sets none). Intel calls Kaby Lake and
;;;; Coffee Lake gen 9.5; Mesa has no table of its own for them: gen90.xml is theirs (genX_pack.h's GFX9).
;;;; :eu-encoding is the EU instruction encoding Mesa writes for it (gen_compact.cpp: ver < 12 is
;;;; Pre_Xe). :device-id is the PCI id of the i5-9400's GPU, 8086:3E98, which iris_pci_ids.h names
;;;; cfl_gt2, "Intel(R) UHD Graphics 630" ([MESAPCI]; the id read on fbsd-srv, pciconf, 0:2:0), and 3E9B the i5-8300H's,
;;;; the same there (read from its sysfs; Mesa's driver calls it "Intel(R) UHD Graphics 630 (CFL GT2)"). The rest
;;;; are intel_device_info_cfl_gt2's: GT 2, one slice of 3 subslices of 8 EUs (24), 4 L3 banks; the threads
;;;; per EU, the GRF's size, the timestamp's clock and the thread limits are gen 9's (devinfo.lisp).

(in-package :isa.i915)

(defi915-model cfl
  :doc "Coffee Lake GT2 (gen 9.5): Intel UHD Graphics 630"
  :gen 90 :eu-encoding "Pre_Xe" :device-id #x3E98 :more-device-ids (#x3E9B)
  :platform "CFL" :gt 2
  :num-slices 1 :num-subslices 3 :max-eus-per-subslice 8 :l3-banks 4)
