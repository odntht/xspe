;;;; package.lisp - the ISA.S390 package (S/360, S/370, S/370-XA, ESA/390, z/Architecture).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.s390
  (:use :cl :core)
  (:export
   #:s390 #:make-s390 #:s390-p
   #:s390-g #:s390-f #:s390-v #:s390-ar #:s390-cr
   #:s390-psw-hi #:s390-cc #:s390-pm #:s390-fpc #:s390-amode
   #:s390-pc #:s390-npc #:s390-ilc #:s390-exc #:s390-svc-code
   #:s390-stop #:s390-refused
   ;; the S/370's system state, its interruptions and its storage, for the machine (src/sys/s390)
   #:s390-tod #:s390-ckc #:s390-cpt #:s390-px #:s390-tea #:s390-keys #:s390-msize #:s390-cpuid #:s390-cpuad
   #:s390-iopend #:s390-extpend #:s390-chanset #:s370-real-of #:+extpend-key+ #:+extpend-itimer+
   #:s370-absolute #:s370-real-read #:s370-real-write #:s370-ec-p #:s370-psw-key #:s370-set-psw
   #:s370-psw-valid-p #:s370-psw-image #:s370-program-interrupt #:s370-interrupts #:s370-io-mask
   #:s370-ext-code #:s370-wait-p
   #:+key-f+ #:+key-r+ #:+key-c+
   #:+exc-none+ #:+exc-operation+ #:+exc-privileged+ #:+exc-execute+
   #:+exc-protection+ #:+exc-addressing+ #:+exc-specification+ #:+exc-data+
   #:+exc-fixed-overflow+ #:+exc-fixed-divide+ #:+exc-svc+ #:+exc-refused+
   #:+refused-undescribed+
   #:s390-models #:s390-model-isa #:s390-encodings #:s390-encoding
   #:s390-load #:s390-store #:s390-encode #:s390-assemble #:s390-write-code
   #:s360-step #:s360-run #:s360-start #:s360-decode16 #:s360-decode32 #:s360-decode48
   #:s370-step #:s370-run #:s370-start #:s370-decode16 #:s370-decode32 #:s370-decode48
   #:s370xa-step #:s370xa-run #:s370xa-start #:s370xa-decode16 #:s370xa-decode32 #:s370xa-decode48
   #:esa390-step #:esa390-run #:esa390-start #:esa390-decode16 #:esa390-decode32 #:esa390-decode48
   #:zarch-step #:zarch-run #:zarch-start #:zarch-decode16 #:zarch-decode32 #:zarch-decode48))
