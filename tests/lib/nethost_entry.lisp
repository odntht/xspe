;;;; nethost_entry.lisp - C-callable entry points for tests/lib/nethost.c over src/hostisa/netbody.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :lib)

(define-entry nh-open "host_net_open" (d tp p) (declare (type u32 d tp p)) (the s32 (host-net-open d tp p)))
(define-entry nh-close "host_net_close" (h) (declare (type u32 h)) (the s32 (host-net-close h)))
(define-entry nh-reset "host_net_reset" () (host-net-reset))
(define-entry nh-bind "host_net_bind" (h ea) (declare (type u32 h ea)) (the s32 (host-net-bind h ea)))
(define-entry nh-connect "host_net_connect" (h ea) (declare (type u32 h ea)) (the s32 (host-net-connect h ea)))
(define-entry nh-listen "host_net_listen" (h bl) (declare (type u32 h bl)) (the s32 (host-net-listen h bl)))
(define-entry nh-accept "host_net_accept" (h ea) (declare (type u32 h ea)) (the s32 (host-net-accept h ea)))
(define-entry nh-send "host_net_send" (h ea n fl to) (declare (type u32 h ea n fl to)) (the s32 (host-net-send h ea n fl to)))
(define-entry nh-recv "host_net_recv" (h ea n fl from) (declare (type u32 h ea n fl from)) (the s32 (host-net-recv h ea n fl from)))
(define-entry nh-shutdown "host_net_shutdown" (h how) (declare (type u32 h how)) (the s32 (host-net-shutdown h how)))
(define-entry nh-name "host_net_name" (h peer ea) (declare (type u32 h peer ea)) (the s32 (host-net-name h peer ea)))
(define-entry nh-setopt "host_net_setopt" (h lvl nm val) (declare (type u32 h lvl nm val)) (the s32 (host-net-setopt h lvl nm val)))
(define-entry nh-error "host_net_error" (h) (declare (type u32 h)) (the s32 (host-net-error h)))
(define-entry nh-pending "host_net_pending" (h) (declare (type u32 h)) (the s32 (host-net-pending h)))
(define-entry nh-poll "host_net_poll" (ea cnt) (declare (type u32 ea cnt)) (the s32 (host-net-poll ea cnt)))
(define-entry nh-iface "host_net_iface" (ea) (declare (type u32 ea)) (the s32 (host-net-iface ea)))
(define-entry nh-resolve "host_net_resolve" (ea n out mx) (declare (type u32 ea n out mx)) (the s32 (host-net-resolve ea n out mx)))
(define-entry nh-rname "host_net_rname" (a4 out mx) (declare (type u32 a4 out mx)) (the s32 (host-net-rname a4 out mx)))
