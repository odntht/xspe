;;;; misc.lisp - the kernel's other calls: the HAL, the video encoder, the settings, Rtl, Xc (SHA-1, HMAC), Dbg.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The console described is a European one (PAL, the rest-of-world game
;;;; region) with the standard AV cable: a German title expects it. Its
;;;; settings (the EEPROM's, ExQueryNonVolatileSetting) are given below,
;;;; each with its source or as *(unverified)*.

(in-package :sys.xbox.kernel)

(declaim (type u32 *av-saved* *av-frame* *av-mode* *stop-said*))
(defparameter *av-saved* 0)
(defparameter *av-frame* 0)        ; the frame buffer AvSetDisplayMode last gave
(defparameter *av-mode* 0)
(defparameter *stop-said* 0)

(defun kernel-stop (code)
  "the program ended the run (a reboot, a shutdown, a bug check)"
  (declare (type u32 code))
  (setq *k-no-return* 1 *exit-code* code)
  (cpu-stop 1)
  nil)

;;; ---- the video encoder [NXDK] (lib/hal/video.h, xboxkrnl.h) ------------------------------------------

;; the encoder settings: the EEPROM's video standard, PAL-I 00800300h ([XBOXDEVWIKI-EEPROM]: its bits 8-15
;; VIDEO_REGION_PAL 300h and bit 23 VIDEO_50Hz 800000h of [NXDK] lib/hal/video.h), with the AV pack in bits
;; 0-7, AV_PACK_STANDARD (1); no HDTV modes *(unverified: the kernel's word is the EEPROM's standard with the
;; pack)*. D3D picks its display modes by the refresh bits (22, 23): with neither its search fails
(defconstant +av-settings+ #x00800301)

(defkernel "AvGetSavedDataAddress" () *av-saved*)
(defkernel "AvSetSavedDataAddress" (a) (setq *av-saved* a) 0)

;; AvSendTVEncoderOption(RegisterBase, Option, Param, Result*): VIDEO_ENC_GET_SETTINGS (6) gives the
;; settings; the other options set the encoder (enable, filters), which has no state here
(defkernel "AvSendTVEncoderOption" (base option param result)
  (unless (= result 0) (wr32 result (if (= option 6) +av-settings+ 0)))
  0)

;; AvSetDisplayMode(RegisterBase, Step, DisplayMode, SourceColorFormat, Pitch, FrameBuffer) -> 0
(defkernel "AvSetDisplayMode" (base step mode format pitch frame)
  (setq *av-mode* mode *av-frame* frame)
  (say 1 "kernel: AvSetDisplayMode mode " (hex mode 8) " format " (hex format 8) " pitch " (udec pitch)
       " frame " (hex frame 8))
  0)

;;; ---- the settings [NXDK] (xboxkrnl.h: the XC_ indices, REG_DWORD 4, REG_BINARY 3) --------------------

;; ExQueryNonVolatileSetting(ValueIndex, Type*, Value, ValueLength, ResultLength*)
(defkernel "ExQueryNonVolatileSetting" (index type-out value len result-len)
  (let ((v 0) (known 1))
    (declare (type u32 v known))
    (case index
      (0 (setq v 0))                 ; XC_TIMEZONE_BIAS: UTC
      (7 (setq v 1))                 ; XC_LANGUAGE: English *(unverified: 1 English)*
      (8 (setq v 0))                 ; XC_VIDEO: no flags (no widescreen, no 480p/720p/1080i, 50 Hz)
      (9 (setq v 0))                 ; XC_AUDIO: stereo *(unverified: 0 stereo)*
      (10 (setq v 0))                ; XC_P_CONTROL_GAMES: no parental limit
      (12 (setq v 0))                ; XC_P_CONTROL_MOVIES
      (17 (setq v 0))                ; XC_MISC
      (18 (setq v 2))                ; XC_DVD_REGION: 2, Europe
      (#x103 (setq v #x00800300))    ; XC_FACTORY_AV_REGION: PAL *(unverified)*
      (#x104 (setq v 4))             ; XC_FACTORY_GAME_REGION: rest of the world *(unverified: 1 NA, 2 JP, 4 RoW)*
      (otherwise (setq known 0)))
    (if (= known 0)
        (progn (say 0 "kernel: ExQueryNonVolatileSetting: setting " (hex index 4) " is not described yet")
               +status-object-name-not-found+)
        (progn
          (unless (= type-out 0) (wr32 type-out 4))
          (unless (= result-len 0) (wr32 result-len 4))
          (if (< len 4) +status-buffer-too-small+ (progn (wr32 value v) +ok+))))))

;;; ---- the HAL -----------------------------------------------------------------------------------------

(defkernel "FscSetCacheSize" (pages) +ok+)

(defkernel "HalRegisterShutdownNotification" (reg register) 0)

;; HalReadWritePCISpace(BusNumber, SlotNumber, RegisterNumber, Buffer, Length, WritePCISpace): the
;; PCI configuration space is not described: a read gives all ones (no device), said one time
(defkernel "HalReadWritePCISpace" (bus slot reg buf len write)
  (when (= (logand *stop-said* 1) 0)
    (setq *stop-said* (logior *stop-said* 1))
    (say 0 "kernel: HalReadWritePCISpace (bus " (udec bus) ", slot " (hex slot 4) ", register " (hex reg 2)
         "): the PCI configuration space is not described yet; reads give no device"))
  (when (= write 0) (dotimes (i len) (wr8 (+ buf i) #xFF)))
  0)

;; HalReturnToFirmware(Routine): the program leaves (a reboot, a dashboard)
(defkernel "HalReturnToFirmware" (routine)
  (say 0 "kernel: HalReturnToFirmware(" (udec routine) "): the program leaves; the run ends")
  (kernel-stop routine)
  0)

(defkernel "HalInitiateShutdown" ()
  (say 0 "kernel: HalInitiateShutdown: the run ends")
  (kernel-stop 0)
  0)

(defkernel "KeBugCheck" (code)
  (say 0 "kernel: KeBugCheck " (hex code 8) " from " (hex (rd32 (gr c 4)) 8) ", thread " (udec *cur*))
  (kernel-stop code)
  0)

;; each thread has its own x87/SSE state (its IA-32 state): there is nothing to save
(defkernel "KeSaveFloatingPointState" (save) +ok+)
(defkernel "KeRestoreFloatingPointState" (save) +ok+)

;;; ---- Rtl ------------------------------------------------------------------------------------------------

(defun c-strlen (a max)
  (declare (type u32 a max))
  (cstr-len a max))

;; RtlInitAnsiString(DestinationString, SourceString)
(defkernel "RtlInitAnsiString" (dest src)
  (let ((n (if (= src 0) 0 (c-strlen src #xFFFE))))
    (wr16 dest n) (wr16 (+ dest 2) (if (= src 0) 0 (+ n 1))) (wr32 (+ dest 4) src)
    0))

;; RtlEqualString(String1, String2, CaseInSensitive) -> BOOLEAN
(defkernel "RtlEqualString" (s1 s2 ci)
  (let ((n (rd16 s1)) (a (rd32 (+ s1 4))) (b (rd32 (+ s2 4))))
    (if (/= n (rd16 s2))
        0
        (if (/= ci 0)
            (if (bytes-equal-ci a b n) 1 0)
            (if (dotimes (i n t) (unless (= (rd8 (+ a i)) (rd8 (+ b i))) (return nil))) 1 0)))))

;; RtlAnsiStringToUnicodeString(DestinationString, SourceString, AllocateDestinationString): bytes to UTF-16
;; code units one for one (ASCII)
(defkernel "RtlAnsiStringToUnicodeString" (dest src alloc)
  (let ((n (rd16 src)) (a (rd32 (+ src 4))))
    (when (/= alloc 0)
      (let ((b (k-exallocatepoolwithtag c (+ (* 2 n) 2) 0)))
        (when (= b 0) (return-from k-rtlansistringtounicodestring +status-no-memory+))
        (wr32 (+ dest 4) b) (wr16 (+ dest 2) (+ (* 2 n) 2))))
    (if (> (* 2 n) (rd16 (+ dest 2)))
        +status-buffer-overflow+
        (let ((b (rd32 (+ dest 4))))
          (dotimes (i n) (wr16 (+ b (* 2 i)) (rd8 (+ a i))))
          (when (>= (rd16 (+ dest 2)) (+ (* 2 n) 2)) (wr16 (+ b (* 2 n)) 0))
          (wr16 dest (* 2 n))
          +ok+))))

;; RtlUnicodeStringToAnsiString(DestinationString, SourceString, AllocateDestinationString): a code unit
;; above FFh becomes '?'
(defkernel "RtlUnicodeStringToAnsiString" (dest src alloc)
  (let ((n (floor (rd16 src) 2)) (a (rd32 (+ src 4))))
    (when (/= alloc 0)
      (let ((b (k-exallocatepoolwithtag c (+ n 1) 0)))
        (when (= b 0) (return-from k-rtlunicodestringtoansistring +status-no-memory+))
        (wr32 (+ dest 4) b) (wr16 (+ dest 2) (+ n 1))))
    (if (> n (rd16 (+ dest 2)))
        +status-buffer-overflow+
        (let ((b (rd32 (+ dest 4))))
          (dotimes (i n) (let ((u (rd16 (+ a (* 2 i))))) (wr8 (+ b i) (if (> u #xFF) 63 u))))
          (when (> (rd16 (+ dest 2)) n) (wr8 (+ b n) 0))
          (wr16 dest n)
          +ok+))))

;; RtlCompareMemoryUlong(Source, Length, Pattern) -> the bytes from the start that match the pattern, in
;; whole words
(defkernel "RtlCompareMemoryUlong" (src len pattern)
  (let ((n (floor len 4)))
    (* 4 (dotimes (i n n) (unless (= (rd32 (+ src (* 4 i))) pattern) (return i))))))

;; RtlNtStatusToDosError(Status): Windows' mapping for the statuses this kernel gives *(unverified against the
;; Xbox's table)*; another status gives ERROR_MR_MID_NOT_FOUND (317)
(defkernel "RtlNtStatusToDosError" (st)
  (case st
    (0 0)
    (#x102 258) (#x103 997)
    (#x80000005 234) (#x80000006 18)
    (#xC0000001 31) (#xC0000008 6) (#xC000000D 87) (#xC0000010 1) (#xC0000011 38) (#xC0000017 8)
    (#xC0000022 5) (#xC0000023 122) (#xC0000024 6) (#xC0000034 2) (#xC0000035 183) (#xC000003A 3)
    (#xC000009A 1450) (#xC00000BA 5) (#xC0000103 267)
    (otherwise 317)))

;; RtlRaiseException(ExceptionRecord): the exceptions are not described yet: the run stops, the code said
(defkernel "RtlRaiseException" (rec)
  (say 0 "kernel: RtlRaiseException code " (hex (rd32 rec) 8) " at " (hex (rd32 (+ rec 12)) 8)
       "; exception dispatch is not described yet")
  (setq *k-refused* 302)
  (kernel-stop (rd32 rec))
  0)

;; the dates: a day count from 1601-01-01 to a civil date and back [HINNANT-DATE] (days_from_civil,
;; civil_from_days), the era of 400 years; 1601-01-01 is day 584389 of that count from 0000-03-01
(defconstant +days-1601+ 584389)

(defun civil-days (y m d)
  "the days from 1601-01-01 to the date Y-M-D"
  (declare (type u32 y m d))
  (let* ((yy (if (<= m 2) (- y 1) y)) (era (floor yy 400)) (yoe (- yy (* era 400)))
         (doy (+ (floor (+ (* 153 (if (> m 2) (- m 3) (+ m 9))) 2) 5) (- d 1)))
         (doe (+ (* yoe 365) (floor yoe 4) (- (floor yoe 100)) doy)))
    (- (+ (* era 146097) doe) +days-1601+)))

;; RtlTimeFieldsToTime(TimeFields, Time*) -> BOOLEAN
(defkernel "RtlTimeFieldsToTime" (tf out)
  (let ((y (rd16 tf)) (mo (rd16 (+ tf 2))) (d (rd16 (+ tf 4))) (h (rd16 (+ tf 6))) (mi (rd16 (+ tf 8)))
        (s (rd16 (+ tf 10))) (ms (rd16 (+ tf 12))))
    (if (or (< y 1601) (< mo 1) (> mo 12) (< d 1) (> d 31) (> h 23) (> mi 59) (> s 59) (> ms 999))
        0
        (progn (wr64 out (* 10000 (+ ms (* 1000 (+ s (* 60 (+ mi (* 60 (+ h (* 24 (civil-days y mo d)))))))))))
               1))))

;; RtlTimeToTimeFields(Time*, TimeFields)
(defkernel "RtlTimeToTimeFields" (in tf)
  (let* ((t100 (rd64 in)) (ms-all (floor t100 10000)) (days (floor ms-all 86400000)) (rest (- ms-all (* days 86400000)))
         (z (+ days +days-1601+)) (era (floor z 146097)) (doe (- z (* era 146097)))
         (yoe (floor (- doe (floor doe 1460) (- (floor doe 36524)) (floor doe 146096)) 365))
         (doy (- doe (+ (* 365 yoe) (floor yoe 4) (- (floor yoe 100)))))
         (mp (floor (+ (* 5 doy) 2) 153)) (d (+ (- doy (floor (+ (* 153 mp) 2) 5)) 1))
         (m (if (< mp 10) (+ mp 3) (- mp 9))) (y (+ yoe (* era 400) (if (<= m 2) 1 0))))
    (declare (type u64 t100 ms-all days rest z era doe yoe doy mp d m y))
    (wr16 tf y) (wr16 (+ tf 2) m) (wr16 (+ tf 4) d)
    (wr16 (+ tf 6) (floor rest 3600000)) (wr16 (+ tf 8) (mod (floor rest 60000) 60))
    (wr16 (+ tf 10) (mod (floor rest 1000) 60)) (wr16 (+ tf 12) (mod rest 1000))
    ;; 1601-01-01 was a Monday (1)
    (wr16 (+ tf 14) (mod (+ days 1) 7))
    0))

;;; ---- Xc: SHA-1 [FIPS180] through lib's (core/crypto/mac.lisp). The context (XcSHAInit's, 116 bytes *(unverified)*)
;;; keeps the five words, the byte count and the block that is not full: the state the lib's one digest
;;; has between calls --------------------------------------------------------------------------------------

(defun sha-load (ctx)
  (declare (type u32 ctx))
  (sha1-start)
  (let ((len (rd64 ctx)) (fill (rd8 (+ ctx 8))))
    (declare (type u64 len))
    (dotimes (i fill) (sha1-byte (rd8 (+ ctx 32 i))))
    (sha1-set-state (rd32 (+ ctx 12)) (rd32 (+ ctx 16)) (rd32 (+ ctx 20)) (rd32 (+ ctx 24)) (rd32 (+ ctx 28)) len))
  nil)

(defkernel "XcSHAInit" (ctx)
  (mem-zero ctx 96)
  (wr32 (+ ctx 12) #x67452301) (wr32 (+ ctx 16) #xEFCDAB89) (wr32 (+ ctx 20) #x98BADCFE)
  (wr32 (+ ctx 24) #x10325476) (wr32 (+ ctx 28) #xC3D2E1F0)
  0)

(defkernel "XcSHAUpdate" (ctx input len)
  (sha-load ctx)
  (sha1-guest input len)
  (sha1-save-state ctx)
  0)

(defkernel "XcSHAFinal" (ctx digest)
  (sha-load ctx)
  (sha1-finish-guest digest)
  0)

;; XcHMAC(KeyMaterial, cbKeyMaterial, Data, cbData, Data2, cbData2, Digest): HMAC-SHA1 [RFC2104] of Data then
;; Data2; a key above 64 bytes is not hashed first here *(unverified: the console's keys are 16 bytes)*
(defkernel "XcHMAC" (key klen data dlen data2 dlen2 digest)
  (let ((kl (min klen 64)))
    (sha1-start)
    (dotimes (i 64) (sha1-byte (logxor #x36 (if (< i kl) (rd8 (+ key i)) 0))))
    (sha1-guest data dlen)
    (unless (= data2 0) (sha1-guest data2 dlen2))
    (sha1-finish-guest digest)
    (sha1-start)
    (dotimes (i 64) (sha1-byte (logxor #x5C (if (< i kl) (rd8 (+ key i)) 0))))
    (sha1-guest digest 20)
    (sha1-finish-guest digest)
    0))

;;; ---- the XBE's sections that are not preloaded --------------------------------------------------------

(defun section-index (h)
  "the index of the section whose header is at H, or -1"
  (declare (type u32 h))
  (if (and (>= h *xbe-sec-headers*) (< h (+ *xbe-sec-headers* (* 56 *xbe-sections*)))
           (= (mod (- h *xbe-sec-headers*) 56) 0))
      (floor (- h *xbe-sec-headers*) 56)
      -1))

;; XeLoadSection(Section): the section's bytes, at its first reference; its reference count at 18h [CAUSTIK-XBE]
(defkernel "XeLoadSection" (h)
  (let ((i (section-index h)))
    (declare (type (signed-byte 32) i))
    (cond ((< i 0) +status-invalid-parameter+)
          ((> (rd32 (+ h #x18)) 0) (wr32 (+ h #x18) (+ (rd32 (+ h #x18)) 1)) +ok+)
          ((/= (xbe-load-section i) 0) +status-insufficient-resources+)
          (t (wr32 (+ h #x18) 1) +ok+))))

;; XeUnloadSection(Section): its count less one; the bytes stay (RAM is not given back)
(defkernel "XeUnloadSection" (h)
  (if (or (< (section-index h) 0) (= (rd32 (+ h #x18)) 0))
      +status-invalid-parameter+
      (progn (wr32 (+ h #x18) (- (rd32 (+ h #x18)) 1)) +ok+)))

;;; ---- DbgPrint (cdecl): its format string at --log 1, not formatted -------------------------------------

(defkernel "DbgPrint" (fmt a1 a2 a3)
  (let ((n (c-strlen fmt 200)))
    (loop while (and (> n 0) (or (= (rd8 (+ fmt n -1)) 10) (= (rd8 (+ fmt n -1)) 13))) do (setq n (- n 1)))
    (say 1 "DbgPrint: " (text fmt n))
    0))
