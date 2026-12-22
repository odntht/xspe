;;;; bus_mmio.lisp - sub-word MMIO write RMW symmetry (io32, io16) and CP_CLEAR edge cases.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.gc)

(gc-reset)

;; 32-bit IO register (SI communication buffer at 0C006480h): 16-bit and 8-bit big-endian RMW
(gc-write32 #x0C006480 #x11223344)
(gc-write16 #x0C006480 #xAABB)
(gc-write16 #x0C006482 #xCCDD)
(format t "io32-w16: ~8,'0X r16 ~4,'0X ~4,'0X~%"
        (gc-read32 #x0C006480) (gc-read16 #x0C006480) (gc-read16 #x0C006482))
(gc-write8 #x0C006480 #x12)
(gc-write8 #x0C006481 #x34)
(gc-write8 #x0C006482 #x56)
(gc-write8 #x0C006483 #x78)
(format t "io32-w8: ~8,'0X r8 ~2,'0X ~2,'0X ~2,'0X ~2,'0X~%"
        (gc-read32 #x0C006480) (gc-read8 #x0C006480) (gc-read8 #x0C006481)
        (gc-read8 #x0C006482) (gc-read8 #x0C006483))

;; 16-bit IO register (CP_CR at 0C000002h): 8-bit big-endian RMW
(gc-write16 #x0C000002 #x0000)
(gc-write8 #x0C000002 #xAB)
(gc-write8 #x0C000003 #xCD)
(format t "io16-w8: ~4,'0X r8 ~2,'0X ~2,'0X~%"
        (gc-read16 #x0C000002) (gc-read8 #x0C000002) (gc-read8 #x0C000003))

;; CP_CLEAR (0C000004h): bit 0 clears overflow (bit 0), bit 1 clears underflow (bit 1) in CP_SR
;; CP_SR is read-only to the guest (cp_fifo.lisp): the status is raised as the command processor would
(cp-set-status #x0013)
(format t "cp-sr-set: ~4,'0X" (gc-read16 #x0C000000))
(gc-write16 #x0C000004 #x0001)
(format t " clr0 ~4,'0X" (gc-read16 #x0C000000))
(gc-write16 #x0C000004 #x0002)
(format t " clr1 ~4,'0X~%" (gc-read16 #x0C000000))

(format t "unmapped: ~D~%" *gc-unmapped*)
