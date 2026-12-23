;; the calling conventions as data (src/core/abi.lisp): each ABI's stack pointer (its encoding and DWARF numbers),
;; frame pointer, link, arguments, results, callee-saved and fixed registers, as the HLEs, the CFI reader and the
;; recompiler's register map read them; a host's ABI by its key

(in-package :core)

(dolist (name '(sysv-x86-64 sysv-i386 aapcs64 mips-o32 mips-eabi32 mips-eabi64 ppc64-elf ppc64-elfv2 aapcs32 ppc32-eabi sh-elf))
  (format t "~(~A~) (~A): sp ~A = ~D, dwarf ~D, align ~D, red zone ~D; fp ~A~:[~; optional~]; link ~A~%"
          name (abi name :isa) (abi name :sp) (abi-reg-number name (abi name :sp)) (abi-reg-dwarf name (abi name :sp))
          (abi name :align) (abi name :red-zone) (abi name :fp) (abi name :fp-optional) (abi name :link))
  (format t "  args ~{~A~^ ~} / ~{~A~^ ~}; results ~{~A~^ ~}~%"
          (abi-args name :int) (abi-args name :float) (abi-results name :int))
  (format t "  callee-saved ~{~A~^ ~}; fixed ~{~A~^ ~}~%" (abi name :callee-saved) (abi-fixed-regs name)))
(format t "the integer arguments by number (sysv-x86-64): ~{~D~^ ~}~%"
        (mapcar (lambda (r) (abi-reg-number 'sysv-x86-64 r)) (abi-args 'sysv-x86-64 :int)))
(format t "hosts: ~(~{~A~^ ~}~)~%" (mapcar #'abi-of-host '(:x86-64 :i386 :a64)))
(format t "abi-dwarf sysv-x86-64 :sp ~D, abi-number aapcs64 :link ~D~%"
        (abi-dwarf sysv-x86-64 :sp) (abi-number aapcs64 :link))
;; none: no facts, so nothing a register map, a hook or the stack would take
(format t "none: sp ~A, fp ~A, link ~A, args ~A, results ~A, callee-saved ~A, fixed ~A, align ~A~%"
        (abi 'none :sp) (abi 'none :fp) (abi 'none :link) (abi-args 'none :int) (abi-results 'none :int)
        (abi 'none :callee-saved) (abi-fixed-regs 'none) (abi 'none :align))
(format t "a build model that names no ABI: ~(~A~)~%" (abi-of-build))
(format t "float results: sysv-i386 ~{~A~^ ~}; ppc32-eabi ~{~A~^ ~}; sh-elf ~{~A~^ ~}~%"
        (abi-results 'sysv-i386 :float) (abi-results 'ppc32-eabi :float) (abi-results 'sh-elf :float))
;; a thread's TLS slots (DEFTLS, #2413): one declared here, as an OS layer declares its own (src/os/android's
;; bionic slots); its facts and the constants made from them
(deftls tls-test :isa none :ref "tests/core/abi.lisp" :pointer "TP" :slot-bytes 8
  :slots ((:self 0) (:errno 2) (:canary 5)))
(format t "a TLS (deftls): pointer ~A, ~D slots of ~D bytes; self ~D, errno at ~D, canary at ~D~%"
        (tls-fact 'tls-test :pointer) (tls-slot-count tls-test) (tls-slot-bytes tls-test)
        (tls-slot-index tls-test :self) (tls-slot-offset tls-test :errno) (tls-slot-offset tls-test :canary))
;; frame geometry derived from DEFABI :frame facts (ABI-FRAME-LAYOUT, ABI-CALL-FRAME-LAYOUT)
(dolist (name '(lp64d ppc64-elf ppc64-elfv2 aapcs64 sysv-x86-64 win64 sysv-i386))
  (let ((fl (abi-frame-layout name :extra-slots 1))
        (cl (abi-call-frame-layout name 5)))
    (format t "frame ~(~A~): size ~D, call-area ~D, lr ~A, save-base ~D (~D regs), extra ~D, toc ~A; call5 size ~D base ~D~%"
            name (getf fl :size) (getf fl :call-area) (getf fl :lr-off)
            (getf fl :save-base) (length (getf fl :save-regs)) (getf fl :extra-base)
            (getf fl :toc-save) (getf cl :size) (getf cl :save-base))))
