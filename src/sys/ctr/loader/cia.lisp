;;;; cia.lisp - a 3DS program's containers: a CIA's content 0, an NCSD's partition 0, an NCCH, a 3DSX.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (ctr-load-image path len update update-len): the image the LEN bytes at
;;;; PATH name (a host path), told by its bytes, and the update at UPDATE
;;;; (ncch.lisp) laid over it:
;;;;
;;;;   * a CIA (.cia) [3DBREW "CIA", "Title metadata"; SCARLETNX
;;;;     src/3ds/loader/cia.c]: a header of #x2020 bytes (its size, the type
;;;;     and version 0, then the sizes of the certificate chain, the ticket,
;;;;     the TMD and the meta at 8, #xC, #x10, #x14, the contents' at #x18,
;;;;     the bitmap of the contents it holds at #x20); the sections follow
;;;;     from #x2040, each at a multiple of 64. The certificates and the
;;;;     ticket are skipped (no signature is checked). The TMD gives the
;;;;     contents (big-endian): after its signature, the title ID at #x4C,
;;;;     the content count at #x9E, the chunk records (#x30 bytes: ID, index,
;;;;     type, size) at #x9C4. The contents lie in record order; content 0
;;;;     is the program's NCCH. A content whose type has bit 0 is encrypted
;;;;     under the ticket's title key (crypt.lisp).
;;;;   * an NCSD (.3ds, .cci) [3DBREW "NCSD"]: "NCSD" at #x100, the partition
;;;;     table (offset and size in media units, 8 entries) at #x120; partition
;;;;     0 is the program's NCCH, and the partition (6 or 7) whose NCCH is the
;;;;     game's update title is laid over it.
;;;;   * an NCCH (.cxi): ncch.lisp.
;;;;   * a 3DSX, homebrew's executable [3DBREW "3DSX Format"]: "3DSX", the
;;;;     header's and the relocation headers' sizes, the code, rodata and data
;;;;     (BSS included) and BSS sizes from #x10; an extended header (from #x20)
;;;;     gives the SMDH's and the RomFS's offsets. Then a relocation header
;;;;     for each segment (absolute, relative counts), the segments' bytes, and
;;;;     the relocations. The segments go from #x00100000, each at a page
;;;;     after the one before; a relocation's word is an offset in that
;;;;     layout: an absolute one becomes its address, a relative one its
;;;;     address less the patched word's. A 3DSX runs as the homebrew
;;;;     launcher would start it with no argument list (its service list
;;;;     pointer 0: it asks srv: for each service) (unverified).
;;;;
;;;; The file stays open: fs:USER reads the RomFS where it lies.

(in-package :sys.ctr)

(defun align64 (x) (declare (type u64 x)) (* 64 (ceiling x 64)))

(defun tmd-body (sig)
  "the offset of a signed record's body after its signature of type SIG: the signature, then padding to 64
   [3DBREW \"Certificates\"]"
  (declare (type u32 sig))
  (case sig
    ((#x10000 #x10003) (+ 4 #x200 #x3C))
    ((#x10001 #x10004) (+ 4 #x100 #x3C))
    ((#x10002 #x10005) (+ 4 #x3C #x40))
    (t 0)))

;;; ---- a CIA ------------------------------------------------------------------------------------------

;; the CIA CIA-PARSE read: its header, ticket and TMD staged, where its contents start
(declaim (type u32 *cia-h* *cia-tik* *cia-tbody* *cia-tmd* *cia-body* *cia-count* *cia-tmd-size*)
         (type u64 *cia-contents*))
(defparameter *cia-h* 0)
(defparameter *cia-tik* 0)
(defparameter *cia-tbody* 0)
(defparameter *cia-tmd* 0)
(defparameter *cia-body* 0)
(defparameter *cia-tmd-size* 0)
(defparameter *cia-count* 0)
(defparameter *cia-contents* 0)
;; the content CIA-CONTENT found
(declaim (type u64 *cc-at* *cc-size*) (type u32 *cc-index* *cc-type* *cc-id*))
(defparameter *cc-at* 0)
(defparameter *cc-size* 0)
(defparameter *cc-index* 0)
(defparameter *cc-type* 0)
(defparameter *cc-id* 0)

(defun file-stage (fh off n)
  "N bytes of the game in the host file FH (from *LD-BASE*: tar.lisp) from OFF, into the staging area -> their
   address, 0 when the file is short"
  (declare (type u32 fh n) (type u64 off))
  (let ((ea (stage-alloc (max n 64))))
    (if (or (= ea 0) (/= (src-read fh (+ *ld-base* off) ea n) n)) 0 ea)))

(defun cia-parse (fh)
  "the CIA in the host file FH: its header, ticket and TMD read -> FMT-OK or an error (said)"
  (declare (type u32 fh))
  (let ((h (file-stage fh 0 #x2040)))
    (if (or (= h 0) (/= (rd32 h) #x2020) (/= (rd16 (+ h 4)) 0) (/= (rd16 (+ h 6)) 0))
        (progn (say 0 "ctr: not a CIA of type and version 0") fmt-e-format)
        (let* ((cert (rd32 (+ h 8))) (ticket (rd32 (+ h 12))) (tmd-size (rd32 (+ h 16)))
               (ticket-at (align64 (+ #x2040 cert))) (tmd-at (align64 (+ ticket-at ticket)))
               (tik (if (or (> ticket #x100000) (< ticket 4)) 0 (file-stage fh ticket-at ticket)))
               (tmd (if (or (> tmd-size #x100000) (< tmd-size 4)) 0 (file-stage fh tmd-at tmd-size)))
               (body (if (= tmd 0) 0 (tmd-body (be32 tmd)))) (tbody (if (= tik 0) 0 (tmd-body (be32 tik)))))
          (declare (type u64 ticket-at tmd-at) (type u32 cert ticket tmd-size tik tmd body tbody))
          (setq *cia-h* h *cia-tik* tik *cia-tbody* tbody *cia-tmd* tmd *cia-body* body *cia-tmd-size* tmd-size
                *cia-contents* (align64 (+ tmd-at tmd-size)))
          (cond ((or (= body 0) (> (+ body #x9C4) tmd-size))
                 (say 0 "ctr: the CIA's TMD is not one this loader reads") fmt-e-format)
                (t (setq *cia-count* (min (be16 (+ tmd body #x9E)) (floor (- tmd-size body #x9C4) #x30)))
                   fmt-ok))))))

(defun cia-title () (be64 (+ *cia-tmd* *cia-body* #x4C)))

(defun cia-content (k)
  "the CIA's content record K (in the TMD's order): its place in the file when the CIA holds it -> 1 with
   *CC-...* set, else 0 (the CIA leaves it out: *CC-AT* is where it would be)"
  (declare (type u32 k))
  (let ((at *cia-contents*) (r 0))
    (declare (type u64 at) (type u32 r))
    (dotimes (i (+ k 1))
      (let* ((c (+ *cia-tmd* *cia-body* #x9C4 (* i #x30))) (index (be16 (+ c 4)))
             (present (logbitp (- 7 (logand index 7)) (rd8 (+ *cia-h* #x20 (ash index -3))))))
        (declare (type u32 c index))
        (when (= i k)
          (setq *cc-at* at *cc-size* (be64 (+ c 8)) *cc-index* index *cc-type* (be16 (+ c 6)) *cc-id* (be32 c)
                r (if present 1 0)))
        (when present (setq at (+ at (be64 (+ c 8)))))))
    r))

(defun cia-view (fh v k)
  "the CIA (parsed) in host file FH: its content record K as view V, its CBC layer set when the TMD marks it
   encrypted -> FMT-OK or an error (said)"
  (declare (type u32 fh v k))
  (cond ((or (>= k *cia-count*) (= (cia-content k) 0))
         (say 0 "ctr: the CIA has no content " (udec k)) fmt-e-format)
        ((> (+ *cc-at* *cc-size*) *ld-size*)
         (say 0 "ctr: the CIA's content " (udec *cc-index*) " passes the file's end") fmt-e-format)
        ((and (logbitp 0 *cc-type*) (/= (logand *cc-size* 15) 0))
         (say 0 "ctr: the CIA's encrypted content " (udec *cc-index*) " is " (udec *cc-size*)
              " bytes, not whole AES blocks") fmt-e-format)
        ((and (logbitp 0 *cc-type*) (or (= *cia-tik* 0) (= *cia-tbody* 0)))
         (say 0 "ctr: the CIA's content " (udec *cc-index*) " is encrypted, and its ticket is not one this loader"
              " reads") fmt-e-format)
        (t
         (view-reset v fh (+ *ld-base* *cc-at*))
         (setf (aref *v-size* v) *cc-size*)
         (if (logbitp 0 *cc-type*)
             (let ((tk (stage-alloc 16)))
               (if (= (title-key *cia-tik* *cia-tbody* tk) 0)
                   fmt-e-nokey
                   (progn (view-cbc v *cc-index* tk) (guest-zero tk 16) fmt-ok)))
             fmt-ok))))

(defun cia-load (fh v)
  "the CIA in host file FH: its content 0 as view V, opened -> FMT-OK or an error"
  (declare (type u32 fh v))
  (let ((r (cia-parse fh)))
    (declare (type s32 r))
    (when (= r fmt-ok)
      (let ((k *cia-count*))
        (declare (type u32 k))
        ;; content 0 is the program's NCCH: its record's place is the one whose index is 0
        (dotimes (i *cia-count*) (when (and (= k *cia-count*) (= (be16 (+ *cia-tmd* *cia-body* #x9C8 (* i #x30))) 0))
                                   (setq k i)))
        (setq r (cia-view fh v k))
        (when (= r fmt-ok)
          (say-on 1 "ctr: CIA title " (hex (cia-title) 16) ", " (udec *cia-count*) " contents, content 0 at "
                  (hex *cc-at* 1) " (" (udec *cc-size*) " bytes")
          (if (logbitp 0 *cc-type*) (say 1 ", encrypted)") (say 1 ")"))
          (setq r (ncch-open v)))))
    r))

;;; ---- an NCSD ----------------------------------------------------------------------------------------

(defun ncsd-load (fh)
  "the NCSD in host file FH: partition 0 as view 0, opened; a partition that holds the game's update as view 1
   [SCARLETNX src/3ds/loader/ncsd.c] -> FMT-OK or an error"
  (declare (type u32 fh))
  (let ((h (file-stage fh 0 #x200)))
    (if (= h 0)
        fmt-e-format
        (let ((unit (ash #x200 (logand (rd8 (+ h #x18E)) 15))) (r fmt-ok))
          (declare (type u64 unit) (type s32 r))
          (say 1 "ctr: NCSD, partition 0 at " (hex (* unit (rd32 (+ h #x120))) 1))
          (view-reset 0 fh (+ *ld-base* (* unit (rd32 (+ h #x120)))))
          (setq r (ncch-open 0))
          (when (= r fmt-ok)
            ;; the update by its title ID: partition 7 for a game's, 6 for a New 3DS one
            (let ((want (update-title (rd64 (+ (aref *v-hdr* 0) #x118)))))
              (declare (type u64 want))
              (loop for p from 1 below 8 do
                (let ((at (* unit (rd32 (+ h #x120 (* 8 p))))) (size (* unit (rd32 (+ h #x124 (* 8 p))))))
                  (declare (type u64 at size))
                  (when (and (= *has-update* 0) (> size #x200) (> at 0))
                    (let ((u (file-stage fh at #x200)))
                      (when (and (/= u 0) (bytes= (+ u #x100) "NCCH") (= (rd64 (+ u #x118)) want))
                        (say 1 "ctr: NCSD, the game's update in partition " (udec p) " at " (hex at 1))
                        (view-reset 1 fh (+ *ld-base* at))
                        (setq r (ncch-open 1))
                        (setq *has-update* (if (= r fmt-ok) 1 0)))))))))
          r))))

(defun update-title (game)
  "the title ID of GAME's update: its low half under #x0004000E [SCARLETNX] [AZAHAR]"
  (declare (type u64 game))
  (logior #x0004000E00000000 (logand game #xFFFFFFFF)))

;;; ---- 3DSX -------------------------------------------------------------------------------------------

(defun tdsx-relocate (seg base table abs-count rel-count)
  "the relocations of segment SEG (at BASE) from TABLE: ABS-COUNT absolute ones, then REL-COUNT relative
   ones -> the address after them"
  (declare (type u32 seg base table abs-count rel-count) (ignorable seg))
  (let ((t2 table))
    (declare (type u32 t2))
    (dotimes (pass 2)
      (let ((pos base) (n (if (= pass 0) abs-count rel-count)))
        (declare (type u32 pos n))
        (dotimes (k n)
          (let ((skip (rd16 t2)) (patches (rd16 (+ t2 2))))
            (setq pos (+ pos (* 4 skip)) t2 (+ t2 4))
            (dotimes (j patches)
              (let ((v (+ +code-base+ (rd32 pos))))
                (wr32 pos (if (= pass 0) v (wrap 32 (- v pos))))
                (setq pos (+ pos 4))))))))
    t2))

(defun tdsx-load ()
  "a 3DSX: its segments placed and relocated -> FMT-OK or an error"
  (let* ((size (src-size *img-handle*)) (f (if (or (< size #x40) (> size #x10000000)) 0 (stage-read 0 size))))
    (declare (type s64 size) (type u32 f))
    (if (= f 0)
        fmt-e-format
        (let* ((hsize (rd16 (+ f 4))) (rsize (rd16 (+ f 6))) (code (rd32 (+ f #x10))) (ro (rd32 (+ f #x14)))
               (data (rd32 (+ f #x18))) (bss (rd32 (+ f #x1C)))
               (code-pages (ceiling code +page+)) (ro-pages (ceiling ro +page+)) (data-pages (ceiling data +page+))
               (rel (+ f hsize)) (src (+ rel (* 3 rsize)))
               (ro-at (+ +code-base+ (* code-pages +page+))) (data-at (+ ro-at (* ro-pages +page+))))
          (declare (type u32 hsize rsize code ro data bss code-pages ro-pages data-pages rel src ro-at data-at))
          (if (or (< data bss) (< rsize 8))
              fmt-e-format
              (progn
                (guest-move +code-base+ src code)
                (guest-move ro-at (+ src code) ro)
                (guest-move data-at (+ src code ro) (- data bss))
                (guest-zero (+ data-at (- data bss)) (- (* data-pages +page+) (- data bss)))
                (let ((tab (+ src code ro (- data bss))))
                  (declare (type u32 tab))
                  (setq tab (tdsx-relocate 0 +code-base+ tab (rd32 rel) (rd32 (+ rel 4))))
                  (setq tab (tdsx-relocate 1 ro-at tab (rd32 (+ rel rsize)) (rd32 (+ rel rsize 4))))
                  (tdsx-relocate 2 data-at tab (rd32 (+ rel (* 2 rsize))) (rd32 (+ rel (* 2 rsize) 4))))
                (setf (aref *seg-addr* 0) +code-base+ (aref *seg-pages* 0) code-pages (aref *seg-size* 0) code
                      (aref *seg-addr* 1) ro-at (aref *seg-pages* 1) ro-pages (aref *seg-size* 1) ro
                      (aref *seg-addr* 2) data-at (aref *seg-pages* 2) data-pages (aref *seg-size* 2) data)
                (setq *bss-size* 0 *stack-size* #x40000 *main-prio* #x30 *kernel-version* #x22C *system-mode* 0)
                (mem-set-linear *kernel-version*)
                (dotimes (i 3)
                  (let ((n (* (aref *seg-pages* i) +page+)))
                    (fc-alloc (aref *seg-addr* i) n 1)
                    (ctr-map (aref *seg-addr* i) n (if (= i 2) +ms-private+ +ms-code+)
                             (case i (0 (logior +perm-r+ +perm-x+)) (1 +perm-r+) (t (logior +perm-r+ +perm-w+))))))
                (when (> hsize #x20)
                  (let ((smdh (rd32 (+ f #x20))) (smdh-size (rd32 (+ f #x24))) (romfs (rd32 (+ f #x28))))
                    (when (and (> smdh-size 0) (<= (+ smdh smdh-size) size)) (smdh-read (+ f smdh) smdh-size))
                    ;; a 3DSX's RomFS is level 3 itself
                    (when (and (> romfs 0) (< romfs size))
                      (view-reset 0 *img-handle* 0)
                      (setf (aref *v-lv3* 0) romfs (aref *v-lv3-size* 0) (- size romfs)))))
                (say 1 "ctr: 3DSX, text " (udec code) " bytes, rodata " (udec ro) ", data " (udec data)
                     " (bss " (udec bss) ")")
                fmt-ok))))))

;;; ---- the image ----------------------------------------------------------------------------------------

(defun update-load (path len)
  "the update at the host path PATH (LEN bytes; --update) as view 1, opened: a CIA's content 0, a bare NCCH or
   an NCSD's partition 0 (each may be a bundle's game: tar.lisp), of this game's update title -> FMT-OK or an
   error (said)"
  (declare (type u32 path len))
  (let ((fh (host-file-open path len)) (want (update-title (rd64 (+ (aref *v-hdr* 0) #x118)))))
    (declare (type s32 fh) (type u64 want))
    (if (< fh 0)
        (progn (say 0 "ctr: the update " (text path len) " (--update) cannot be opened") fmt-e-io)
        (let* ((z (z3-open (wrap 32 fh)))
               (r (if (= z fmt-ok) (bundle-find (wrap 32 fh) (wrap 64 (src-size (wrap 32 fh)))) z))
               (h (if (= r fmt-ok) (file-stage (wrap 32 fh) 0 #x200) 0)))
          (declare (type u32 h) (type s32 r))
          (cond ((/= r fmt-ok) nil)
                ((= h 0) (say 0 "ctr: the update " (text path len) " (--update) is too short to be one")
                 (setq r fmt-e-format))
                ((= *has-update* 1)
                 (say 0 "ctr: the update " (text path len) " (--update) is a second one: the cartridge image"
                      " carries the game's update, and the game plays with one")
                 (setq r fmt-e-format))
                ((bytes= (+ h #x100) "NCCH") (view-reset 1 (wrap 32 fh) *ld-base*) (setq r (ncch-open 1)))
                ((bytes= (+ h #x100) "NCSD")
                 (view-reset 1 (wrap 32 fh)
                             (+ *ld-base* (* (ash #x200 (logand (rd8 (+ h #x18E)) 15)) (rd32 (+ h #x120)))))
                 (setq r (ncch-open 1)))
                ((= (rd32 h) #x2020) (setq r (cia-load (wrap 32 fh) 1)))
                (t (say 0 "ctr: the update " (text path len) " (--update) is no CIA, NCSD or NCCH")
                   (setq r fmt-e-format)))
          (when (= r fmt-ok)
            (let ((title (rd64 (+ (aref *v-hdr* 1) #x118))))
              (declare (type u64 title))
              (if (= title want)
                  (progn (setq *has-update* 1)
                         (say 1 "ctr: the update " (hex title 16) " laid over the game"))
                  (progn (say 0 "ctr: " (text path len) " (--update) is the title " (hex title 16)
                              ", not this game's update (" (hex want 16) ")")
                         (setq r fmt-e-format)))))
          r))))

(defun ctr-load-image (path len update update-len dlc dlc-len)
  "the program the image at the host path PATH (LEN bytes) holds, told by its bytes, with the update at UPDATE
   (UPDATE-LEN bytes, 0: none) laid over it and the DLC at DLC (DLC-LEN bytes, 0: none) beside it: its code
   placed, its parameters kept -> FMT-OK or an error (said)"
  (declare (type u32 path len update update-len dlc dlc-len))
  (let ((fh (host-file-open path len)))
    (if (< fh 0)
        fmt-e-io
        (progn
          (mem-set-mode 0)
          (crypt-reset)
          (dlc-reset)
          (z3-reset)
          (setq *img-handle* fh *title-len* 0 *title-id* 0 *has-update* 0)
          (dotimes (v +ncch-views+) (setf (aref *v-lv3-size* v) 0 (aref *v-hdr* v) 0))
          (let* ((z (z3-open fh)) (r (if (= z fmt-ok) (bundle-find fh (wrap 64 (src-size fh))) z))
                 (h (if (= r fmt-ok) (stage-read 0 #x200) 0)))
            (declare (type s32 r))
            (cond ((/= r fmt-ok) nil)
                  ((= h 0) (setq r fmt-e-format))
                  ((bytes= h "3DSX") (setq *image-kind* +kind-3dsx+ r (tdsx-load)))
                  ((bytes= (+ h #x100) "NCSD") (setq *image-kind* +kind-ncsd+ r (ncsd-load *img-handle*)))
                  ((bytes= (+ h #x100) "NCCH")
                   (setq *image-kind* +kind-ncch+)
                   (view-reset 0 *img-handle* *ld-base*)
                   (setq r (ncch-open 0)))
                  ((= (rd32 h) #x2020) (setq *image-kind* +kind-cia+ r (cia-load *img-handle* 0)))
                  (t (say 0 "ctr: the image is no CIA, NCSD, NCCH or 3DSX") (setq r fmt-e-format)))
            (when (and (= r fmt-ok) (> update-len 0))
              (setq r (if (= *image-kind* +kind-3dsx+)
                          (progn (say 0 "ctr: a 3DSX has no update: --update " (text update update-len)
                                      " is not taken") fmt-e-unsupported)
                          (update-load update update-len))))
            (when (and (= r fmt-ok) (/= *image-kind* +kind-3dsx+)) (setq r (ncch-load 0)))
            (when (and (= r fmt-ok) (> dlc-len 0))
              (setq r (if (= *image-kind* +kind-3dsx+)
                          (progn (say 0 "ctr: a 3DSX has no add-on content: --dlc " (text dlc dlc-len)
                                      " is not taken") fmt-e-unsupported)
                          (dlc-load dlc dlc-len))))
            (ctr-keys-forget)
            r)))))
