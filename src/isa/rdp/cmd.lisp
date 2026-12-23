;;;; cmd.lisp - the RDP's commands as an ISA: DEFRDP, every command's encoding and semantics.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A command is one 64-bit word, or several for the triangles (4 words,
;;;; 8 more with shade, 8 with texture, 2 with Z) and the texture
;;;; rectangles (2); the first word's bits 61-56 are the opcode, 63-62 are
;;;; not decoded ([AETHER64] src/rdp/rdp.c command_words, execute;
;;;; [N64BREW] "Reality Display Processor/Commands"). DEFRDP is DEFINSN on
;;;; the first word plus the number of words the command takes, a form
;;;; over the encoding's fields (the precedent of src/isa/psxgpu's DEFGP0):
;;;;
;;;;   (defrdp triangle "..001 shade:1 tex:1 zbuf:1 ..." (:words (+ 4 (* 8 shade) ...)) ...)
;;;;
;;;; In a body CPU is the RDP, INSN the first word, (word i) word I of the
;;;; command. RDP-WORDS (the words a first word needs) and RDP-EXECUTE are
;;;; decision trees generated from the table (exec.lisp). An opcode no
;;;; encoding covers is refused: the gap +GAP-OPCODE+ (state.lisp), counted
;;;; and said one time.
;;;;
;;;; The drawing commands draw at once (raster.lisp); [AETHER64] queues
;;;; them and draws in batches, which changes no pixel. The Sync commands
;;;; do nothing but Sync Full, which calls RDP-SYNC-FULL (exec.lisp).
;;;;
;;;; LLE (grep ';; LLE:'): Fill Rectangle in 1- or 2-cycle mode waits and
;;;; Set Env Color may reach its last pixels (the tail, exec.lisp).

(in-package :isa.rdp)

(defisa rdp :width 64 :endian :big :state rdp
  :doc "the N64 RDP's commands (first word), [AETHER64] rdp.c, [N64BREW] \"Reality Display Processor\"")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *rdp-words* nil "((name . words-form) ...): the words each command takes"))

(defmacro defrdp (name encoding (&key (words 1)) &body body)
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *rdp-words* (cons (cons ',name ',words) (remove ',name *rdp-words* :key #'car))))
     (definsn rdp ,name ,encoding ,@body)))

;; word I of the command in the buffer
(defmacro word (i) `(aref (rdp-cmd cpu) ,i))

(defun rdp-seq (rdp)
  "the number of the command being executed, a primitive's noise seed"
  (declare (type rdp rdp))
  (wrap 32 (rdp-commands rdp)))

;;; ---- primitives -----------------------------------------------------------------------------

(defrdp triangle "..001 shade:1 tex:1 zbuf:1 lft:1 . level:3 tile:3 .. yl:14 .. ym:14 .. yh:14"
    (:words (+ 4 (* 8 shade) (* 8 tex) (* 2 zbuf)))
  (:doc "Triangle (08h-0Fh): edges, then shade, texture and Z coefficients as the bits say")
  (px-init cpu tile (rdp-seq cpu))
  (with-pair cpu (pair-triangle cpu (logior (ash shade 2) (ash tex 1) zbuf))
    (draw-triangle cpu (logior (ash shade 2) (ash tex 1) zbuf))))

(defrdp texture-rectangle "..10010 flip:1 xl:12 yl:12 ..... tile:3 xh:12 yh:12" (:words 2)
  (:doc "Texture Rectangle (24h), Texture Rectangle Flip (25h): word 1 S, T, DsDx, DtDy")
  (px-init cpu tile (rdp-seq cpu))
  (with-pair cpu (pair-tex-rect cpu flip) (draw-tex-rect cpu flip)))

(defrdp fill-rectangle "..110110 xl:12 yl:12 ........ xh:12 yh:12" ()
  (:doc "Fill Rectangle (36h)")
  ;; LLE: in 1- or 2-cycle mode a Set Env Color right after it may reach its last pixels
  ;; (exec.lisp, the tail); no game relies on that
  (build-case (:hle (rdp-fill-now cpu insn))
              (t (if (<= (other-bits cpu 53 52) +cycle-2+)
                     (rdp-tail-begin cpu insn)
                     (rdp-fill-now cpu insn)))))

;;; ---- syncs and loads ------------------------------------------------------------------------

(defrdp nop "..000000 ........................................................" ()
  (:doc "No Op (00h)"))

(defrdp sync-load "..100110 ........................................................" ()
  (:doc "Sync Load (26h): loads complete at once"))

(defrdp sync-pipe "..100111 ........................................................" ()
  (:doc "Sync Pipe (27h): the pipeline never runs behind (but for the LLE tail)"))

(defrdp sync-tile "..101000 ........................................................" ()
  (:doc "Sync Tile (28h)"))

(defrdp sync-full "..101001 ........................................................" ()
  (:doc "Sync Full (29h): everything drawn; the machine raises the DP interrupt")
  (with-pair cpu (pair-sync-full cpu))
  (rdp-sync-full))

(defrdp load-tlut "..110000 sl:12 tl:12 ..... tile:3 sh:12 th:12" ()
  (:doc "Load TLUT (30h): palette entries SL..SH (10.2) of the texture image into the tile")
  (with-pair cpu (pair-tmem-load cpu insn 0))
  (tmem-load-tlut cpu insn))

(defrdp load-block "..110011 sl:12 tl:12 ..... tile:3 sh:12 dxt:12" ()
  (:doc "Load Block (33h): texels SL..SH of row TL, T stepped by DxT a 64-bit word")
  (with-pair cpu (pair-tmem-load cpu insn 1))
  (tmem-load-block cpu insn))

(defrdp load-tile "..110100 sl:12 tl:12 ..... tile:3 sh:12 th:12" ()
  (:doc "Load Tile (34h): the rectangle SL,TL..SH,TH (10.2) of the texture image")
  (with-pair cpu (pair-tmem-load cpu insn 2))
  (tmem-load-tile cpu insn))

;;; ---- the render state -----------------------------------------------------------------------

(defrdp set-key-gb "..101010 wg:12 wb:12 cg:8 sg:8 cb:8 sb:8" ()
  (:doc "Set Key GB (2Ah): chroma key width, centre and scale of green and blue")
  (setf (aref (rdp-key-width cpu) 1) wg (aref (rdp-key-width cpu) 2) wb
        (aref (rdp-key-center cpu) 1) cg (aref (rdp-key-scale cpu) 1) sg
        (aref (rdp-key-center cpu) 2) cb (aref (rdp-key-scale cpu) 2) sb))

(defrdp set-key-r "..101011 ............................ wr:12 cr:8 sr:8" ()
  (:doc "Set Key R (2Bh)")
  (setf (aref (rdp-key-width cpu) 0) wr (aref (rdp-key-center cpu) 0) cr (aref (rdp-key-scale cpu) 0) sr))

(defrdp set-convert "..101100 .. k0:9 k1:9 k2:9 k3:9 k4:9 k5:9" ()
  (:doc "Set Convert (2Ch): the YUV to RGB factors K0-K5, 9-bit signed")
  (let ((kv (rdp-convert cpu)))
    (setf (aref kv 0) (sext 9 k0) (aref kv 1) (sext 9 k1) (aref kv 2) (sext 9 k2)
          (aref kv 3) (sext 9 k3) (aref kv 4) (sext 9 k4) (aref kv 5) (sext 9 k5))))

(defrdp set-scissor "..101101 xh:12 yh:12 ...... field:1 odd:1 xl:12 yl:12" ()
  (:doc "Set Scissor (2Dh): the box, 10.2; the interlace field (FIELD 1) is the gap +GAP-FIELD+")
  (when (on field) (rdp-gap cpu +gap-field+))
  (setf (rdp-scissor-xh cpu) xh (rdp-scissor-yh cpu) yh (rdp-scissor-xl cpu) xl (rdp-scissor-yl cpu) yl))

(defrdp set-prim-depth "..101110 ........................ z:16 dz:16" ()
  (:doc "Set Prim Depth (2Eh): Z and its range for Z source primitive")
  (setf (rdp-prim-z cpu) z (rdp-prim-dz cpu) dz))

(defrdp set-other-modes
    "..101111 atomic:1 . cycle:2 persp:1 lod:3 tlut:2 quad:1 mid:1 bilerp0:1 bilerp1:1 convert1:1 key:1 rgbdither:2
     alphadither:2 .... p0:2 p1:2 a0:2 a1:2 m0:2 m1:2 b0:2 b1:2 . force:1 alphacvg:1 cvgalpha:1 zmode:2 cvgdest:2
     oncvg:1 imread:1 zupd:1 zcmp:1 aa:1 zprim:1 noisecmp:1 acmp:1" ()
  (:doc "Set Other Modes (2Fh): state.lisp lists the bits; the fields are for the pixel's rules (rules.lisp)")
  (setf (rdp-other-modes cpu) (ldb (byte 56 0) insn)))

(defrdp set-tile-size "..110010 sl:12 tl:12 ..... tile:3 sh:12 th:12" ()
  (:doc "Set Tile Size (32h): the tile's corners, 10.2")
  (setf (aref (rdp-t-sl cpu) tile) sl (aref (rdp-t-tl cpu) tile) tl
        (aref (rdp-t-sh cpu) tile) sh (aref (rdp-t-th cpu) tile) th))

(defrdp set-tile
    "..110101 format:3 size:2 . line:9 tmem:9 ..... tile:3 palette:4 ct:1 mt:1 maskt:4 shiftt:4 cs:1 ms:1 masks:4 shifts:4" ()
  (:doc "Set Tile (35h): format, size, line and base in TMEM (64-bit words), palette, and in T and
         S clamp, mirror, mask and shift")
  (setf (aref (rdp-t-format cpu) tile) format (aref (rdp-t-size cpu) tile) size
        (aref (rdp-t-line cpu) tile) line (aref (rdp-t-tmem cpu) tile) tmem
        (aref (rdp-t-palette cpu) tile) palette
        (aref (rdp-t-clamp-t cpu) tile) ct (aref (rdp-t-mirror-t cpu) tile) mt
        (aref (rdp-t-mask-t cpu) tile) maskt (aref (rdp-t-shift-t cpu) tile) shiftt
        (aref (rdp-t-clamp-s cpu) tile) cs (aref (rdp-t-mirror-s cpu) tile) ms
        (aref (rdp-t-mask-s cpu) tile) masks (aref (rdp-t-shift-s cpu) tile) shifts))

(defrdp set-fill-color "..110111 ........................ color:32" ()
  (:doc "Set Fill Color (37h): what fill mode writes, as it is")
  (setf (rdp-fill-color cpu) color))

(defrdp set-fog-color "..111000 ........................ color:32" ()
  (:doc "Set Fog Color (38h)")
  (setf (rdp-fog cpu) color))

(defrdp set-blend-color "..111001 ........................ color:32" ()
  (:doc "Set Blend Color (39h): its alpha is the alpha compare's threshold")
  (setf (rdp-blend cpu) color))

(defrdp set-prim-color "..111010 ........... lodmin:5 lodfrac:8 color:32" ()
  (:doc "Set Prim Color (3Ah): the colour, the minimum LOD level and the LOD fraction")
  (setf (rdp-prim cpu) color (rdp-prim-lod-min cpu) lodmin (rdp-prim-lod-frac cpu) lodfrac))

(defrdp set-env-color "..111011 ........................ color:32" ()
  (:doc "Set Env Color (3Bh)")
  (setf (rdp-env cpu) color)
  ;; LLE: a fill rectangle just before it, without a Sync Pipe, takes it in its last pixels
  (build-case (:hle nil) (t (rdp-tail-take cpu))))

(defrdp set-combine
    "..111100 a0:4 c0:5 aa0:3 ac0:3 a1:4 c1:5 b0:4 b1:4 aa1:3 ac1:3 d0:3 ab0:3 ad0:3 d1:3 ab1:3 ad1:3" ()
  (:doc "Set Combine Mode (3Ch): the combiner's selectors A B C D of both cycles, the alpha's with an A before them
         (raster.lisp, PX-INIT)")
  (setf (rdp-combine cpu) (ldb (byte 56 0) insn)))

(defrdp set-texture-image "..111101 format:3 size:2 ......... width:10 ........ addr:24" ()
  (:doc "Set Texture Image (3Dh): the image the loads read; width - 1")
  (setf (rdp-ti-format cpu) format (rdp-ti-size cpu) size (rdp-ti-width cpu) (+ width 1) (rdp-ti-addr cpu) addr))

(defrdp set-z-image "..111110 ................................ addr:24" ()
  (:doc "Set Z Image (3Eh)")
  (setf (rdp-z-image cpu) addr))

(defrdp set-color-image "..111111 format:3 size:2 ......... width:10 ........ addr:24" ()
  (:doc "Set Color Image (3Fh): the image drawn into; width - 1")
  (setf (rdp-ci-format cpu) format (rdp-ci-size cpu) size (rdp-ci-width cpu) (+ width 1) (rdp-ci-addr cpu) addr))
