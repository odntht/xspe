;;;; ncp.lisp - the 3705's NCP answers VTAM's PIUs: ACTPU, ACTLU, CONTACT, BIND and the others, all positively.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What Hercules' 3705 does with a PIU the host writes ([HYPERION] comm3705.c,
;;;; make_sna_response and make_sna_requests; facts only), in the formats of
;;;; [SNARS] chapter 4. A PIU that is not FID1, or is shorter than its TH and
;;;; RH, is left.
;;;;
;;;;   * A response is left. FMD data for the client's LU (RH byte 0 X'00' to
;;;;     X'03', the DAF the LU's) go to the client (tn.lisp).
;;;;   * A request that asks a definite response, DR1 alone (RH byte 1 bits 0-3
;;;;     1000), is answered positively: the TH's addresses swapped, its sequence
;;;;     number kept, the RH the request's with RRI, BCI and ECI, byte 2 zero;
;;;;     the RU the request code (a formatted RU) and:
;;;;       ACTPU (X'11') with type activation ERP (byte 1 X'02', [SNARS] 4-16): an
;;;;         NCP. Its address is kept; the response's byte 1 is X'02' (ERP) and
;;;;         bytes 2-9 the contents ID ([SNARS] 4-171: the load module operating
;;;;         in the node), LOCNCPNM when the DAF's high byte is LOCSUBA's,
;;;;         RMTNCPNM when it is RMTSUBA's, and that NCP's sequence number starts
;;;;         again from 0. This is how the NCP is "loaded": VTAM is told the
;;;;         module it would load runs already, so it sends no load (Hercules
;;;;         answers so; that VTAM then loads nothing is *(unverified)* from a
;;;;         manual: TK4-'s VTAM activates its NCPs N07 and N10 this way).
;;;;       ACTPU, cold (byte 1 X'01'): the switched PU. Its address is kept; the
;;;;         response's byte 1 is X'01'.
;;;;       A network services RU (X'01'): its three-byte NS header.
;;;;       ANA (X'010219'): a line-mode client is told the first address.
;;;;       ACTLU (X'0D'): the LU's address (the DAF) and the SSCP's (the OAF) are
;;;;         kept; the LU is not bound.
;;;;       DACTLU (X'0E'), ABCONN (X'01020F'): the client's connection ends.
;;;;       ACTCONNIN (X'010216') of the remote NCP's link (RMTSUBA, element 1): from
;;;;         now on it answers calls. VTAM sends it once, after the link's
;;;;         ACTLINK. A client that connects before waits in the port's backlog
;;;;         (Hercules takes it, and its REQCONT is lost on a VTAM that has no
;;;;         such line yet: the terminal hangs).
;;;;       ABCONN of that link: the call has ended, the line answers the next.
;;;;         VTAM sends it some time after INOP. A client taken before it would
;;;;         be the one it ends.
;;;;       ACTPU of the remote NCP (ERP), DACTLINK (X'01020B') and DACTCONNIN
;;;;         (X'010217') of the link: no calls, and the one there is ends.
;;;;       BIND (X'31'): the LU's partner (the OAF) is kept, the LU session's
;;;;         sequence number starts again from 0, the LU is bound.
;;;;       UNBIND (X'32') but type X'02' (unbind with BIND forthcoming): the LU
;;;;         is not bound.
;;;;     Everything else (DACTPU, the load RUs IPLINIT, IPLTEXT and IPLFINAL,
;;;;     SDT, ACTLINK, SETCV ...) gets the request code alone, or its NS header.
;;;;     A request that asks an exception response, or none, gets none.
;;;;   * CONTACT (X'010201', [SNARS] 4-54) is followed by CONTACTED (X'010280')
;;;;     from the NCP to the SSCP: the adjacent link station's address of the
;;;;     CONTACT and status X'01', loaded; the NCP's sequence number of the
;;;;     DAF's high byte.
;;;;
;;;; Hercules reads byte 13 as a request code in every PIU, a response or a
;;;; character-coded RU too, and answers CONTACT in a response; the controller
;;;; reads it in a formatted request alone (RH byte 0: RRI 0, FI 1).

(in-package :dev.net.c3705)

(defun buf16 (i)
  (declare (type u32 i))
  (logior (ash (aref *css-buf* i) 8) (aref *css-buf* (+ i 1))))

(defun ncp-name (u o at rmt)
  "the load module name of the local (RMT 0) or remote NCP, to the PIU at O, byte AT"
  (declare (type u32 u o at rmt))
  (dotimes (i 8) (qb o (+ at i) (aref *ca-names* (+ (* u 16) (* rmt 8) i))))
  nil)

(defun ncp-answer (u count)
  "the positive response to the request of COUNT bytes in *css-buf*, when it asks one"
  (declare (type u32 u count))
  (let* ((r10 (aref *css-buf* 10)) (r11 (aref *css-buf* 11))
         (daf (buf16 2)) (oaf (buf16 4)) (hi (aref *css-buf* 2))
         (fmt (= (logand r10 #x88) #x08))
         (rq (if (> count 13) (aref *css-buf* 13) 0)) (r14 (if (> count 14) (aref *css-buf* 14) 0))
         (r15 (if (> count 15) (aref *css-buf* 15) 0)))
    (declare (type u8 r10 r11 rq r14 r15) (type u32 daf oaf hi))
    (unless (/= (logand r10 #x80) 0)
      ;; FMD data for the LU
      (when (and (= (logand r10 #xFC) 0) (/= daf 0) (= daf (aref *ca-lu* u)))
        (tn-host-data u +piu-hdr+ (min (- (max (buf16 8) 3) 3) (- count +piu-hdr+)) (logand r10 1)))
      (when (= (logand r11 #xF0) #x80)
        (let ((o (q-new u)) (n 0))
          (declare (type u32 o n))
          (unless (= o +q-full+)
            (qb o 0 (aref *css-buf* 0)) (qb o 1 (aref *css-buf* 1))
            (q16 o 2 oaf) (q16 o 4 daf) (q16 o 6 (buf16 6))
            (rh o (logior r10 #x83) r11 0)
            (when (and fmt (> count 13))
              (qb o 13 rq)
              (setq n 1)
              (cond
                ((and (= rq #x11) (= r14 #x02))
                 (setf (aref *ca-ncp* u) daf)
                 (qb o 14 #x02)
                 (setq n 2)
                 (cond ((= hi (ash (aref *ca-rmtsuba* u) -8))
                        (ncp-name u o 15 1) (setq n 10) (setf (aref *ca-seq-b* u) 0)
                        (tn-line u +line-off+))
                       ((= hi (ash (aref *ca-locsuba* u) -8))
                        (ncp-name u o 15 0) (setq n 10) (setf (aref *ca-seq-a* u) 0))))
                ((and (= rq #x11) (= r14 #x01))
                 (qb o 14 #x01)
                 (setq n 2)
                 (setf (aref *ca-pu* u) daf))
                ((= rq #x01)
                 (qb o 14 r14) (qb o 15 r15)
                 (setq n 3)
                 (cond ((and (= r14 #x02) (= r15 #x19) (> count 21))
                        (tn-say-node u (buf16 20)))
                       ((and (= r14 #x02) (= r15 #x0F))
                        (tn-hangup u)
                        (when (/= (aref *ca-line* u) +line-off+) (setf (aref *ca-line* u) +line-free+)))
                       ((or (/= r14 #x02) (< count 18) (/= (buf16 16) (logior (aref *ca-rmtsuba* u) 1))) nil)
                       ((= r15 #x16)
                        (when (= (aref *ca-line* u) +line-off+) (setf (aref *ca-line* u) +line-free+)))
                       ((or (= r15 #x0B) (= r15 #x17)) (tn-line u +line-off+))))
                ((= rq #x0D)
                 (setf (aref *ca-lu* u) daf (aref *ca-sscp* u) oaf (aref *ca-bound* u) 0))
                ((= rq #x0E) (tn-hangup u))
                ((= rq #x31)
                 (setf (aref *ca-plu* u) oaf (aref *ca-seq-lu* u) 0 (aref *ca-bound* u) 1))
                ((and (= rq #x32) (/= r14 #x02))
                 (setf (aref *ca-bound* u) 0))))
            (q-put u o n))))))
  nil)

(defun ncp-contact (u count)
  "CONTACT, in the request of COUNT bytes in *css-buf*: CONTACTED"
  (declare (type u32 u count))
  (when (and (>= count 18) (= (logand (aref *css-buf* 10) #x88) #x08)
             (= (aref *css-buf* 13) #x01) (= (aref *css-buf* 14) #x02) (= (aref *css-buf* 15) #x01))
    (let ((o (q-new u)))
      (declare (type u32 o))
      (unless (= o +q-full+)
        (th1 o 0 (buf16 4) (buf16 2) (ncp-seq u (aref *css-buf* 2)))
        (rh o (aref *css-buf* 10) 0 (aref *css-buf* 12))
        (qb o 13 #x01) (qb o 14 #x02) (qb o 15 #x80)
        (qb o 16 (aref *css-buf* 16)) (qb o 17 (aref *css-buf* 17))
        (qb o 18 #x01)
        (q-put u o 6))))
  nil)

(defun ncp-write (u count)
  "the PIU of COUNT bytes the host wrote, in *css-buf*"
  (declare (type u32 u count))
  (when (>= *fmt-verbose* 2) (piu-say u 0 count 0))
  (if (or (< count +piu-hdr+) (/= (logand (aref *css-buf* 0) #xF0) #x10))
      (when (ca-say-once 2)
        (say 1 "3705 " (hex (aref *ca-addr* u) 4) ": a write that is not a FID1 PIU is left (" (udec count)
             " bytes, first " (hex (aref *css-buf* 0) 2) ")"))
      (progn
        (ncp-answer u count)
        (ncp-contact u count)))
  nil)
