;;;; vdhosts.lisp - the platform's screen for a picture in memory (the Voodoo's and the SGX's): a window, or offscreen.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A build whose GPU host is the Voodoo shows on the card when there is one (it drives the
;;;; monitor: src/isa/voodoo/display.lisp). With no card the reference Voodoo draws into memory,
;;;; and the presenter reads its front buffer back through the LFB and gives the picture to the
;;;; platform here, as the vulkan resolute's device layer shows Vulkan's frame: in a window, or
;;;; offscreen, kept for a shot and written as PPMs with <PREFIX>_PRESENT_DUMP. The resolute
;;;; tools/ctil/resolute/screen gives them on unix (its window is the sdl3 resolute's); the dos
;;;; resolute answers "no screen" (the card is the screen there). The reference bodies here are
;;;; offscreen with nothing kept.

(in-package :present)

;; MODE 0 a window when a display is there, else offscreen; 1 a window; 2 offscreen -> 0, -2 no
;; window, -5 a display is there and the build has no window
(defhost host-scr-open ((width u32) (height u32) (mode u32)) s32 (if (= mode 1) -2 0))
;; the next picture is WIDTH x HEIGHT: the screen's memory for it (the window's own, in place) from here
(defhost host-scr-begin ((width u32) (height u32)) nil nil)
;; pixel I of the next picture: R in the low byte, alpha in the top; inline in the screen resolute's header, a
;; store into the window's memory in its pixel order
(defhost host-scr-put ((i u32) (rgba u32)) nil nil)
(storeless-hosts host-scr-put)
;; N pixels of the next picture from pixel I on, out of guest memory at EA: R G B A bytes, packed. One call a picture:
;; what a store of one pixel asks each time (is there room, whose memory is it) is asked once
(defhost host-scr-put-guest ((i u32) (ea u32) (n u32)) nil
  (dotimes (k n) (host-scr-put (wrap 32 (+ i k)) (mem-read 32 (wrap 32 (+ ea (* 4 k))) :le))))
;; the picture of WIDTH x HEIGHT (rows packed) shown -> 0, or -1
(defhost host-scr-show ((width u32) (height u32)) s32 0)
;; the address of the memory of the picture begun (HOST-SCR-BEGIN) when it takes N pixels in one span, rows packed
;; (the window's own, or the screen's): a presenter whose pixels are in memory of its own copies them there in one
;; pass (HOST-AMDGPU-MAP-TO-HOST) -> the address, or 0 when it does not (split between windows, smaller, or none).
;; The reference has no memory
(defhost host-scr-pix ((n u32)) u64 0)
;; the byte order that memory takes: 1 B G R X (a window whose pixels are so, CTIL_WIN_PIC), 0 R G B X; before a
;; picture is begun, the order the window takes (offscreen R G B X). The reference's is R G B X
(defhost host-scr-bgrx () u32 0)
;; display buffer BUF (0..7) of the machine's display memory (HOST-FMEM-DISPLAY), WIDTH x HEIGHT at EA, rows of
;; PITCH bytes, its pixels the DRM format FOURCC, shown in place: the window samples guest memory's own pages (a
;; dma-buf of them), no copy -> 1, or 0 when it is not (the build has no such way, the window refused it, or holds
;; it still): the caller then shows it as a picture. The reference shows nothing in place
(defhost host-scr-guest ((ea u32) (width u32) (height u32) (pitch u32) (fourcc u32) (buf u32)) s32 0)
;; 1 while the window holds display buffer BUF shown in place (it may read it still: the guest must not write it),
;; else 0. The reference holds nothing
(defhost host-scr-guest-held ((buf u32)) s32 0)
;; 1 when a window is open (not offscreen), else 0
(defhost host-scr-has-window () u32 0)
;; raw-GPU scanout target buffers (window.h: win_scanout_get / _show) and PRIME dma-buf import (win_dmabuf_import / _show / _idle)
(defhost host-scr-scanout-get ((i u32) (width u32) (height u32) (fourcc u32) (modifier u64)) s32
  (declare (ignore i width height fourcc modifier))
  -1)
(defhost host-scr-scanout-info ((i u32) (what u32)) u64
  (declare (ignore i what))
  0)
(defhost host-scr-scanout-show ((i u32) (acquire-fence-fd s32)) s32
  (declare (ignore i acquire-fence-fd))
  -1)
(defhost host-scr-dmabuf-import ((i u32) (fd s32) (width u32) (height u32) (stride u32) (offset u32) (fourcc u32) (modifier u64)) s32
  (declare (ignore i fd width height stride offset fourcc modifier))
  -1)
(defhost host-scr-dmabuf-show ((i u32) (acquire-fence-fd s32)) s32
  (declare (ignore i acquire-fence-fd))
  -1)
(defhost host-scr-dmabuf-idle ((i u32)) s32
  (declare (ignore i))
  1)
;; 1 once the window was asked to close
(defhost host-scr-poll () s32 0)
;; the last picture as a PPM file at PATH -> 0, or -1
(defhost host-scr-dump ((path string)) s32 -1)
(defhost host-scr-close () nil nil)

;; the window's title, a character a call: 0 ends it, and the window takes it (the window state's title,
;; tools/ctil/resolute/window); offscreen it is dropped
(defhost host-scr-title ((c u32)) nil nil)
(storeless-hosts host-scr-title)

;; the same as the run layer names it (src/run/machine.lisp, as on Vulkan); the facts a Vulkan device has (its
;; name, the commit) are not the screen's to say
(defun host-vkp-title (c) (declare (type u32 c)) (host-scr-title c))
(defun host-vkp-title-fact (which) (declare (type u32 which) (ignore which)) nil)

;; what the run layer reads of the presenter for the title: open, and the frames shown (the frame files keep it);
;; the draws run, skipped and the uploads forgotten, for a pair over the neutral interface (src/sys/ps3/presentgen.lisp)
(defstruct (present (:conc-name pr-))
  (open 0 :type u1)
  (frames 0 :type u64)
  (draws 0 :type u32)
  (skipped 0 :type u32)
  (uploads 0 :type u32))
(declaim (type present *present*))
(defvar *present* (make-present))
