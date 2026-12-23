;;;; present_words.lisp - the words that the Windows NVIDIA presenter hands to the card (tests/hostisa/gpu/nvwords.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(hostisa.d3dkmt.nv:d3dkmt-nv-ref-enable)
(format t "sm89 open: ~D~%" (present-open 64 64 2))
(nvw-run "sm89" #'hostisa.d3dkmt::d3dkmt-ref-gpu-read-u32 (hostisa.d3dkmt.nv::d3dnvx-ring-gpu-va (hostisa.d3dkmt.nv::cd-chan gpucard::*card-0*))
         hostisa.d3dkmt.nv::+d3dkmt-nv-ring-entries+
         (lambda () (hostisa.d3dkmt.nv::d3dnvx-ring-put (hostisa.d3dkmt.nv::cd-chan gpucard::*card-0*))) #'present-clear #'present-draw
         *nv-fill-gpu*)
(present-close)
