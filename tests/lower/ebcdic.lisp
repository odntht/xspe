;;;; ebcdic.lisp - EBCDIC kit strings vs ASCII guest bytes, text formatting, CLI args and settings.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :test.ebcdic
  (:use :cl :core :lib :run))

(in-package :test.ebcdic)

(defhost host-ebcdic-lit-byte ((idx u32)) u32 0)

;; Global byte array initialised from a string literal: must hold ASCII bytes, never EBCDIC.
(declaim (type (simple-array u8 (8)) *guest-magic*))
(defparameter *guest-magic* "PS-X EXE")

(define-entry main "main" ()
  ;; 1. Verify kit C literals really are IBM-1047 EBCDIC (A=C1, J=D1, S=E2, 0=F0, \t=05, flag=1).
  (format t "exec-ebcdic: ~D bytes ~2,'0X ~2,'0X ~2,'0X ~2,'0X ~2,'0X~%"
          (host-ebcdic-lit-byte 99)
          (host-ebcdic-lit-byte 0) (host-ebcdic-lit-byte 1)
          (host-ebcdic-lit-byte 2) (host-ebcdic-lit-byte 3)
          (host-ebcdic-lit-byte 4))
  ;; 2. Verify global string-initialised byte array stayed pure ASCII.
  (host-write-string "global-magic:")
  (dotimes (i 8)
    (format t " ~2,'0X" (aref *guest-magic* i)))
  (host-newline)
  ;; 3. Verify guest memory strings stay pure ASCII (put-literal, bytes=, bytes-ci=, cstr-len, upcase8, keyfile-hex).
  (let ((ea (stage-alloc 64)))
    (declare (type u32 ea))
    (put-literal ea "Boot=A9z")
    (mem-write 8 (+ ea 8) 0)
    (host-write-string "guest-text: ")
    (host-write-bytes ea 8)
    (host-newline)
    (format t "guest-ascii: ~2,'0X ~2,'0X len=~D eq=~D ci=~D up=~2,'0X hex=~D~%"
            (mem-read 8 ea) (mem-read 8 (+ ea 7)) (cstr-len ea 64)
            (if (bytes= ea "Boot=A9z") 1 0)
            (if (bytes-ci= ea "BOOT=a9Z") 1 0)
            (upcase8 (mem-read 8 (+ ea 7)))
            (keyfile-hex (mem-read 8 (+ ea 5))))
    ;; 4. Verify host-strtod parses ASCII float text from guest memory.
    (put-literal ea "3.25")
    (format t "strtod: ~16,'0X~%" (host-strtod ea 4 0))
    ;; 5. Verify CLI args (host-arg-byte / arg-is / host-arg) and settings (EBCDIC name + ASCII guest value).
    (format t "arg0-is: ~D~%" (if (arg-is 0 "--probe") 1 0))
    (let ((n (host-arg 1 ea 64)))
      (declare (type s32 n))
      (host-write-string "arg1: ")
      (when (> n 0) (host-write-bytes ea (wrap 32 n)))
      (host-newline))
    (put-literal ea "Value99")
    (host-setting-set "TEST_KEY" ea 7)
    (format t "setting: given=~D match=~D b0=~2,'0X~%"
            (host-setting-given "TEST_KEY")
            (if (run::setting-is "TEST_KEY" "Value99") 1 0)
            (wrap 32 (host-setting-byte "TEST_KEY" 0)))
    ;; A name longer than the host layer has room for is none (said on stderr), and not the one it begins with.
    (host-setting-set "TEST_NAME_AS_LONG_AS_THERE_IS_ROOM_FOR0" ea 7)
    (format t "long name: given=~D, the one it begins with ~D~%"
            (host-setting-given "TEST_NAME_AS_LONG_AS_THERE_IS_ROOM_FOR0_AND_MORE") (host-setting-given "TEST_NAME_AS_LONG_AS_THERE_IS_ROOM_FOR0")))
  ;; 6. Verify mixed format runs: base-36 (crosses EBCDIC letter gaps), negative, pad, code-char, tab, fresh-line.
  (format t "fmt: ~D ~36R [~6,'0D] ~C~C" -42 123456789 7 (code-char 65) (code-char 9))
  (write-string "tab-ok")
  (fresh-line)
  (fresh-line)
  (host-write-char 79) (host-write-char 75) (host-newline)
  nil)
