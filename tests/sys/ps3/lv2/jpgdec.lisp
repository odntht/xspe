;; cellJpgDec's calls over the media layer's stand-in decoder (src/lib/media.lisp:
;; any packet of 4 bytes or more is a 2x2 RGB picture, pixel (x, y) of colour
;; R = byte 2y + x, G = 16x, B = 16y; grey R): the handles, a buffer and a file,
;; the header, each output layout with its alpha, flipped, at a wider pitch,
;; and each refused input with its error code. tests/lower/jpgdec.lisp decodes
;; real JPEGs through FFmpeg.

(in-package :sys.ps3.lv2)

(hle-reset)
(ref-fs-reset)
(defparameter *m* #x00600000)
(defparameter *jpg* #x00800000)         ; the "JPEG": four bytes the stand-in turns into the picture
(defparameter *out* #x00A00000)

(defparameter *lib* (hle-module "cellJpgDec"))
(defparameter *main-p* *m*)
(defparameter *sub-p* (+ *m* 4))
(defparameter *tin* (+ *m* #x10))       ; CellJpgDecThreadInParam
(defparameter *tout* (+ *m* #x30))
(defparameter *src* (+ *m* #x40))       ; CellJpgDecSrc
(defparameter *oinfo* (+ *m* #x60))
(defparameter *info* (+ *m* #x70))      ; CellJpgDecInfo
(defparameter *inp* (+ *m* #x90))       ; CellJpgDecInParam
(defparameter *outp* (+ *m* #xB0))      ; CellJpgDecOutParam
(defparameter *ctrl* (+ *m* #xE0))
(defparameter *dout* (+ *m* #xF0))      ; CellJpgDecDataOutInfo
(defparameter *cmd* (+ *m* #x100))
(defparameter *name* (+ *m* #x200))

(defun jd (cpu name &rest args)
  (apply #'call cpu *lib* (compute-nid name) args)
  (r3 cpu))
(defun main-h () (mem-read 32 *main-p*))
(defun sub-h () (mem-read 32 *sub-p*))
(defun words (ea n) (loop for i below n collect (mem-read 32 (+ ea (* 4 i)))))

(defun set-buffer (n)
  (mem-write 32 *src* 1) (mem-write 32 (+ *src* 20) *jpg*) (mem-write 32 (+ *src* 24) n))
(defun set-file (path)
  (poke-string *name* path)
  (mem-write 32 *src* 0) (mem-write 32 (+ *src* 4) *name*) (mem-write 64 (+ *src* 8) 0) (mem-write 32 (+ *src* 16) 0))
(defun set-in (&key (space 10) (scale 1) (method 0) (mode 0) (alpha #xFF) (cmd 0))
  (mem-write 32 *inp* cmd) (mem-write 32 (+ *inp* 4) scale) (mem-write 32 (+ *inp* 8) method)
  (mem-write 32 (+ *inp* 12) mode) (mem-write 32 (+ *inp* 16) space) (mem-write 8 (+ *inp* 20) alpha))

(defparameter *cpu* (make-cpu))
(guest-fill *tin* 28 0)
(mem-write 32 (+ *tin* 12) #x7000)
(mem-write 32 (+ *tin* 20) #x7008)
(check "create" (list (jd *cpu* "cellJpgDecCreate" *main-p* *tin* *tout*) (/= (main-h) 0)) (list cell_ok t))

(defun decode (&key (space 10) (mode 0) (alpha #xFF) (pitch 8) file)
  "the picture of bytes #x11 #x22 #x33 #x44 decoded -> the four calls' results, then the rows' words"
  (dotimes (i 4) (mem-write 8 (+ *jpg* i) (* #x11 (+ i 1))))
  (if file
      (progn (ref-fs-put file (map 'string #'code-char '(#x11 #x22 #x33 #x44))) (set-file file))
      (set-buffer 4))
  (guest-fill *out* 64 #xCD)
  (let* ((o (jd *cpu* "cellJpgDecOpen" (main-h) *sub-p* *src* *oinfo*))
         (h (jd *cpu* "cellJpgDecReadHeader" (main-h) (sub-h) *info*)))
    (set-in :space space :mode mode :alpha alpha)
    (let ((s (jd *cpu* "cellJpgDecSetParameter" (main-h) (sub-h) *inp* *outp*)))
      (mem-write 64 *ctrl* pitch)
      (let ((d (jd *cpu* "cellJpgDecDecodeData" (main-h) (sub-h) *out* *ctrl* *dout*)))
        (jd *cpu* "cellJpgDecClose" (main-h) (sub-h))
        (list (list o h s d) (hexs (mem-read 32 *out*)) (hexs (mem-read 32 (+ *out* 4)))
              (hexs (mem-read 32 (+ *out* pitch))) (hexs (mem-read 32 (+ *out* pitch 4))))))))

;; RGBA: R from the bytes, G = 16x, B = 16y, alpha outputColorAlpha
(check "RGBA" (decode :alpha #x80) (list '(0 0 0 0) "11000080" "22100080" "33001080" "44101080"))
(check "header" (words *info* 4) '(2 2 3 2))
(check "out param" (list (mem-read 64 *outp*) (words (+ *outp* 8) 7)) (list 8 '(2 2 4 0 10 1 0)))
(check "out info" (words *dout* 3) (list 0 2 cell_jpgdec_dec_status_finish))
(check "ARGB" (decode :space 20 :alpha #x40) (list '(0 0 0 0) "40110000" "40221000" "40330010" "40441010"))
(check "bottom to top" (decode :mode 1) (list '(0 0 0 0) "330010FF" "441010FF" "110000FF" "221000FF"))
(check "pitch 12" (decode :pitch 12) (list '(0 0 0 0) "110000FF" "221000FF" "330010FF" "441010FF"))
(check "pitch 12 padding" (hexs (mem-read 32 (+ *out* 8))) "CDCDCDCD")
;; RGB: 3 bytes a pixel; grey: 1, the stand-in's grey is R
(decode :space 2 :pitch 8)
(check "RGB" (list (hexs (mem-read 32 *out*)) (hexs (mem-read 16 (+ *out* 4))) (mem-read 64 *outp*)
                   (mem-read 32 (+ *outp* 16)))
       (list "11000022" "00001000" 6 3))
(decode :space 1 :pitch 4)
(check "grey" (list (mem-read 8 *out*) (mem-read 8 (+ *out* 1)) (mem-read 8 (+ *out* 4)) (mem-read 8 (+ *out* 5))
                    (mem-read 8 (+ *out* 2)))
       (list #x11 #x22 #x33 #x44 #xCD))
(check "from a file" (decode :file "/dev_hdd0/p.jpg") (list '(0 0 0 0) "110000FF" "221000FF" "330010FF" "441010FF"))

;; a state load between the header and the picture: the stream's media decoder was the other run's, whose handle now names
;; none or another stream's (the stand-in has one packet for all: here another's), so the picture is decoded again
(check "over a state load"
       (progn
         (dotimes (i 4) (mem-write 8 (+ *jpg* i) (* #x11 (+ i 1))))
         (set-buffer 4)
         (jd *cpu* "cellJpgDecOpen" (main-h) *sub-p* *src* *oinfo*)
         (jd *cpu* "cellJpgDecReadHeader" (main-h) (sub-h) *info*)
         (set-in)
         (jd *cpu* "cellJpgDecSetParameter" (main-h) (sub-h) *inp* *outp*)
         (dotimes (i 4) (lib:host-media-put 0 i #xEE))
         (jpgdec-loaded)
         (mem-write 64 *ctrl* 8)
         (let ((d (jd *cpu* "cellJpgDecDecodeData" (main-h) (sub-h) *out* *ctrl* *dout*)))
           (jd *cpu* "cellJpgDecClose" (main-h) (sub-h))
           (list d (hexs (mem-read 32 *out*)) (hexs (mem-read 32 (+ *out* 12))))))
       (list cell_ok "110000FF" "441010FF"))

;;; ---- refused ---------------------------------------------------------------------------

(defun open-buffer (n)
  (set-buffer n)
  (jd *cpu* "cellJpgDecOpen" (main-h) *sub-p* *src* *oinfo*))

(check "create, null threadOutParam" (jd *cpu* "cellJpgDecCreate" (+ *m* #x400) *tin* 0) cell_jpgdec_error_arg)
(mem-write 32 *tin* 2)
(check "create, spuThreadEnable 2" (jd *cpu* "cellJpgDecCreate" (+ *m* #x400) *tin* *tout*) cell_jpgdec_error_arg)
(mem-write 32 *tin* 0)
(mem-write 32 (+ *tin* 12) 0)
(check "create, no malloc callback" (jd *cpu* "cellJpgDecCreate" (+ *m* #x400) *tin* *tout*) cell_jpgdec_error_arg)
(mem-write 32 (+ *tin* 12) #x7000)
(check "open, no decoder" (progn (set-buffer 4) (jd *cpu* "cellJpgDecOpen" #x1234 *sub-p* *src* *oinfo*))
       cell_jpgdec_error_arg)
(mem-write 32 *src* 5)
(check "open, srcSelect 5" (jd *cpu* "cellJpgDecOpen" (main-h) *sub-p* *src* *oinfo*) cell_jpgdec_error_arg)
(set-file "/dev_hdd0/none.jpg")
(check "open, no such file" (jd *cpu* "cellJpgDecOpen" (main-h) *sub-p* *src* *oinfo*) cell_jpgdec_error_open_file)
;; two bytes: the stand-in decodes nothing
(check "header, no picture" (list (open-buffer 2) (jd *cpu* "cellJpgDecReadHeader" (main-h) (sub-h) *info*))
       (list cell_ok cell_jpgdec_error_header))
(jd *cpu* "cellJpgDecClose" (main-h) (sub-h))
(defun set-with (&rest keys)
  (open-buffer 4)
  (apply #'set-in keys)
  (prog1 (jd *cpu* "cellJpgDecSetParameter" (main-h) (sub-h) *inp* *outp*)
    (jd *cpu* "cellJpgDecClose" (main-h) (sub-h))))
(check "set, YCbCr output" (set-with :space 3) cell_jpgdec_error_arg)
(check "set, grey to alpha" (set-with :space 40) cell_jpgdec_error_arg)
(check "set, downScale 2" (set-with :scale 2) cell_jpgdec_error_arg)
(check "set, method 2" (set-with :method 2) cell_jpgdec_error_arg)
(check "set, mode 2" (set-with :mode 2) cell_jpgdec_error_arg)
(open-buffer 4)
(mem-write 64 *ctrl* 8)
(check "decode before SetParameter"
       (list (jd *cpu* "cellJpgDecDecodeData" (main-h) (sub-h) *out* *ctrl* *dout*) (mem-read 32 (+ *dout* 8)))
       (list cell_jpgdec_error_seq cell_jpgdec_dec_status_stop))
(set-in)
(jd *cpu* "cellJpgDecSetParameter" (main-h) (sub-h) *inp* *outp*)
(mem-write 64 *ctrl* 7)
(check "decode, pitch 7 for 8 bytes" (jd *cpu* "cellJpgDecDecodeData" (main-h) (sub-h) *out* *ctrl* *dout*)
       cell_jpgdec_error_arg)
(mem-write 32 *cmd* 1)
(set-in :cmd *cmd*)
(jd *cpu* "cellJpgDecSetParameter" (main-h) (sub-h) *inp* *outp*)
(mem-write 64 *ctrl* 8)
(check "decode, commandPtr STOP"
       (list (jd *cpu* "cellJpgDecDecodeData" (main-h) (sub-h) *out* *ctrl* *dout*) (mem-read 32 (+ *dout* 8)))
       (list cell_ok cell_jpgdec_dec_status_stop))
(jd *cpu* "cellJpgDecClose" (main-h) (sub-h))
(check "close, no stream" (jd *cpu* "cellJpgDecClose" (main-h) (+ (main-h) 4)) cell_jpgdec_error_arg)
(open-buffer 4)
(open-buffer 4)
(check "destroy with 2 streams open" (jd *cpu* "cellJpgDecDestroy" (main-h)) cell_ok)
(check "destroyed" (jd *cpu* "cellJpgDecDestroy" (main-h)) cell_jpgdec_error_arg)
