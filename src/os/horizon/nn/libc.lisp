;;;; libc.lisp - libc: memcpy, memmove and memset on guest memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; After ScarletNX's src/nx/nn/libc.c ([SCARLETNX]).
;;;;
;;;; The C library's memory functions that a module exports, as the C
;;;; standard gives them ([C23] 7.26.2 *(unverified)*). memcpy and memmove
;;;; have one body, memmove's: the bytes of the source as they were before
;;;; the copy, also when the two ranges overlap. An overlap is undefined for
;;;; memcpy, and memmove's result is what a program that overlaps them by
;;;; mistake most plausibly meant (ScarletNX does the same). memset writes
;;;; its value converted to an unsigned char, its low 8 bits. A size of 0
;;;; reads and writes nothing, so its addresses can be any value.

(in-package :os.horizon.nn)

(defun mem-move (dst src n)
  "the N bytes at SRC to DST, as they were before the copy"
  (declare (type (unsigned-byte 64) dst src n))
  (when (or (= n 0) (= dst src))
    (return-from mem-move nil))
  (if (and (> dst src) (< (- dst src) n))
      ;; DST is in the source after SRC: copy from the last byte down
      (let ((i n))
        (declare (type (unsigned-byte 64) i))
        (when (>= (- dst src) 8)
          (loop while (>= i 8) do
            (setq i (- i 8))
            (ww64 (+ dst i) (wr64 (+ src i)))))
        (loop while (> i 0) do
          (setq i (- i 1))
          (ww8 (+ dst i) (wr8 (+ src i)))))
      (let ((i 0))
        (declare (type (unsigned-byte 64) i))
        (loop while (>= (- n i) 8) do
          (ww64 (+ dst i) (wr64 (+ src i)))
          (setq i (+ i 8)))
        (loop while (< i n) do
          (ww8 (+ dst i) (wr8 (+ src i)))
          (setq i (+ i 1)))))
  nil)

(defhook hook-memmove "memcpy"
  :family libc :ret :addr :args ((dst :addr) (src :addr) (size :u64))
  :effects ((:writes dst size) (:reads src size)) :weak t
  (mem-move dst src size)
  dst)

(defhook hook-memmove "memmove"
  :family libc :ret :addr :args ((dst :addr) (src :addr) (size :u64))
  :effects ((:writes dst size) (:reads src size)) :weak t)

(defhook hook-memset "memset"
  :family libc :ret :addr :args ((dst :addr) (value :i32) (size :u64))
  :effects ((:writes dst size)) :weak t
  (let* ((b (logand value #xFF))
         (w (* (the (unsigned-byte 64) b) #x0101010101010101))
         (i 0))
    (declare (type (unsigned-byte 8) b) (type (unsigned-byte 64) w i))
    (loop while (>= (- size i) 8) do
      (ww64 (+ dst i) w)
      (setq i (+ i 8)))
    (loop while (< i size) do
      (ww8 (+ dst i) b)
      (setq i (+ i 1))))
  dst)
