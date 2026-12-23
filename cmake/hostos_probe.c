/* hostos_probe.c - compile-only ABI constant and struct-offset extractor for cmake/hostos.cmake.
 * SPDX-License-Identifier: GPL-3.0-or-later
 * Copyright 2026 the ScarletNX contributors
 *
 * Compiled to a static library / object file against the target's real system headers (never linked
 * or executed, so cross-compiles work). Each XABIU/XABIS macro embeds one contiguous ASCII record
 * "@XABI:<key>:<P|M><16 hex digits>!" into the object file for cmake/hostos.cmake to extract into
 * <build>/gen/hostos.lisp. */

#if defined(_WIN32)
#  ifndef WIN32_LEAN_AND_MEAN
#    define WIN32_LEAN_AND_MEAN
#  endif
#  ifndef _WIN32_WINNT
#    define _WIN32_WINNT 0x0600
#  endif
#  include <stddef.h>
#  include <stdint.h>
#  include <winsock2.h>
#  include <ws2tcpip.h>
#  include <mswsock.h>
#  include <iphlpapi.h>
#else
#  ifndef _GNU_SOURCE
#    define _GNU_SOURCE
#  endif
#  include <stddef.h>
#  include <stdint.h>
#  include <errno.h>
#  include <fcntl.h>
#  include <poll.h>
#  include <netdb.h>
#  include <sys/types.h>
#  include <sys/socket.h>
#  include <sys/ioctl.h>
#  include <netinet/in.h>
#  include <netinet/tcp.h>
#  include <net/if.h>
#  include <ifaddrs.h>
#  if defined(__sun)
#    include <sys/filio.h>
#  endif
#  if defined(__linux__) && !defined(__xspe_cc__)
#    include <sys/syscall.h>
#    include <sys/mman.h>
#  endif
#  if defined(XSPE_PROBE_URING)
#    include <linux/io_uring.h>
#  endif
#endif

#define XH(n) ((char)(((n) < 10U) ? ('0' + (n)) : ('A' + ((n) - 10U))))
#define XHEX16(u) \
	XH(((u) >> 60) & 15U), XH(((u) >> 56) & 15U), XH(((u) >> 52) & 15U), XH(((u) >> 48) & 15U), \
	XH(((u) >> 44) & 15U), XH(((u) >> 40) & 15U), XH(((u) >> 36) & 15U), XH(((u) >> 32) & 15U), \
	XH(((u) >> 28) & 15U), XH(((u) >> 24) & 15U), XH(((u) >> 20) & 15U), XH(((u) >> 16) & 15U), \
	XH(((u) >> 12) & 15U), XH(((u) >>  8) & 15U), XH(((u) >>  4) & 15U), XH(((u) >>  0) & 15U)

#if defined(__has_attribute)
#  if __has_attribute(nonstring)
#    define XNONSTRING __attribute__((nonstring))
#  else
#    define XNONSTRING
#  endif
#else
#  define XNONSTRING
#endif

/* a linked probe (XSPE_PROBE_MAIN) keeps the records though nothing reads them */
#if defined(XSPE_PROBE_MAIN)
#  define XUSED __attribute__((used))
#else
#  define XUSED
#endif

#define XABIU(id, name, val) \
	struct { \
		char head[sizeof("@XABI:" name ":") - 1] XNONSTRING; \
		char body[19]; \
	} xspe_u_##id XUSED = { \
		"@XABI:" name ":", \
		{ 'P', XHEX16((unsigned long long)(val)), '!', '\0' } \
	}

#define XABIS(id, name, val) \
	struct { \
		char head[sizeof("@XABI:" name ":") - 1] XNONSTRING; \
		char body[19]; \
	} xspe_s_##id XUSED = { \
		"@XABI:" name ":", \
		{ ((long long)(val) < 0 ? 'M' : 'P'), \
		  XHEX16((long long)(val) < 0 ? (0ULL - (unsigned long long)(long long)(val)) : (unsigned long long)(long long)(val)), \
		  '!', '\0' } \
	}

/* ---- common socket & struct ABI facts ------------------------------------------------------- */

XABIU(ptr_bytes,    "ptr-bytes",    sizeof(void *));
XABIU(af_inet,      "af-inet",      AF_INET);
XABIU(af_inet6,     "af-inet6",     AF_INET6);
XABIU(sock_stream,  "sock-stream",  SOCK_STREAM);
XABIU(sock_dgram,   "sock-dgram",   SOCK_DGRAM);
XABIU(sock_raw,     "sock-raw",     SOCK_RAW);
XABIU(ipproto_tcp,  "ipproto-tcp",  IPPROTO_TCP);
XABIU(ipproto_udp,  "ipproto-udp",  IPPROTO_UDP);
XABIU(ipproto_icmp, "ipproto-icmp", IPPROTO_ICMP);
XABIU(ipproto_icmpv6, "ipproto-icmpv6", IPPROTO_ICMPV6);
XABIU(ipproto_ipv6, "ipproto-ipv6", IPPROTO_IPV6);
XABIU(ipv6_v6only,  "ipv6-v6only",  IPV6_V6ONLY);
XABIU(msg_oob,      "msg-oob",      MSG_OOB);
XABIU(msg_peek,     "msg-peek",     MSG_PEEK);
#ifdef MSG_NOSIGNAL
XABIU(msg_nosignal, "msg-nosignal", MSG_NOSIGNAL);
#else
XABIU(msg_nosignal, "msg-nosignal", 0);
#endif
XABIU(sol_socket,   "sol-socket",   SOL_SOCKET);
XABIU(so_error,     "so-error",     SO_ERROR);
#ifdef SO_NOSIGPIPE
XABIU(so_nosigpipe, "so-nosigpipe", SO_NOSIGPIPE);
#else
XABIU(so_nosigpipe, "so-nosigpipe", 0);
#endif
XABIU(fionread,     "fionread",     (unsigned long)FIONREAD);
XABIU(fionbio,      "fionbio",      (unsigned long)FIONBIO);
XABIU(ni_namereqd,  "ni-namereqd",  NI_NAMEREQD);

/* sockaddr_in & sockaddr_in6 layouts */
XABIU(sin_size,      "sin-size",      sizeof(struct sockaddr_in));
XABIU(sin_fam_off,   "sin-fam-off",   offsetof(struct sockaddr_in, sin_family));
XABIU(sin_fam_size,  "sin-fam-size",  sizeof(((struct sockaddr_in *)0)->sin_family));
XABIU(sin_port_off,  "sin-port-off",  offsetof(struct sockaddr_in, sin_port));
XABIU(sin_addr_off,  "sin-addr-off",  offsetof(struct sockaddr_in, sin_addr));

XABIU(sin6_size,      "sin6-size",      sizeof(struct sockaddr_in6));
XABIU(sin6_fam_off,   "sin6-fam-off",   offsetof(struct sockaddr_in6, sin6_family));
XABIU(sin6_port_off,  "sin6-port-off",  offsetof(struct sockaddr_in6, sin6_port));
XABIU(sin6_flow_off,  "sin6-flow-off",  offsetof(struct sockaddr_in6, sin6_flowinfo));
XABIU(sin6_addr_off,  "sin6-addr-off",  offsetof(struct sockaddr_in6, sin6_addr));
XABIU(sin6_scope_off, "sin6-scope-off", offsetof(struct sockaddr_in6, sin6_scope_id));

/* addrinfo layout */
XABIU(ai_size,     "ai-size",     sizeof(struct addrinfo));
XABIU(ai_fam_off,  "ai-fam-off",  offsetof(struct addrinfo, ai_family));
XABIU(ai_type_off, "ai-type-off", offsetof(struct addrinfo, ai_socktype));
XABIU(ai_addr_off, "ai-addr-off", offsetof(struct addrinfo, ai_addr));
XABIU(ai_next_off, "ai-next-off", offsetof(struct addrinfo, ai_next));

/* ---- socket options: optl-<linux_lvl>-<linux_opt>-<kind> / optn-... ------------------------ */

#define XOPT(id, llvl, lopt, kind, hlvl, hopt) \
	XABIS(optl_##id, "optl-" #llvl "-" #lopt "-" #kind, hlvl); \
	XABIS(optn_##id, "optn-" #llvl "-" #lopt "-" #kind, hopt)

#ifdef SO_REUSEADDR
XOPT(so_reuseaddr, 1, 2, 0, SOL_SOCKET, SO_REUSEADDR);
#endif
#ifdef SO_DONTROUTE
XOPT(so_dontroute, 1, 5, 0, SOL_SOCKET, SO_DONTROUTE);
#endif
#ifdef SO_BROADCAST
XOPT(so_broadcast, 1, 6, 0, SOL_SOCKET, SO_BROADCAST);
#endif
#ifdef SO_SNDBUF
XOPT(so_sndbuf,    1, 7, 0, SOL_SOCKET, SO_SNDBUF);
#endif
#ifdef SO_RCVBUF
XOPT(so_rcvbuf,    1, 8, 0, SOL_SOCKET, SO_RCVBUF);
#endif
#ifdef SO_KEEPALIVE
XOPT(so_keepalive, 1, 9, 0, SOL_SOCKET, SO_KEEPALIVE);
#endif
#ifdef SO_OOBINLINE
XOPT(so_oobinline, 1, 10, 0, SOL_SOCKET, SO_OOBINLINE);
#endif
#ifdef SO_REUSEPORT
XOPT(so_reuseport, 1, 15, 0, SOL_SOCKET, SO_REUSEPORT);
#endif
#ifdef SO_RCVLOWAT
XOPT(so_rcvlowat,  1, 18, 0, SOL_SOCKET, SO_RCVLOWAT);
#endif

#ifdef IP_TOS
XOPT(ip_tos,             0, 1, 0, IPPROTO_IP, IP_TOS);
#endif
#ifdef IP_TTL
XOPT(ip_ttl,             0, 2, 0, IPPROTO_IP, IP_TTL);
#endif
#ifdef IP_MULTICAST_IF
XOPT(ip_multicast_if,    0, 32, 1, IPPROTO_IP, IP_MULTICAST_IF);
#endif
#ifdef IP_MULTICAST_TTL
XOPT(ip_multicast_ttl,   0, 33, 0, IPPROTO_IP, IP_MULTICAST_TTL);
#endif
#ifdef IP_MULTICAST_LOOP
XOPT(ip_multicast_loop,  0, 34, 0, IPPROTO_IP, IP_MULTICAST_LOOP);
#endif
#ifdef IP_ADD_MEMBERSHIP
XOPT(ip_add_membership,  0, 35, 2, IPPROTO_IP, IP_ADD_MEMBERSHIP);
#endif
#ifdef IP_DROP_MEMBERSHIP
XOPT(ip_drop_membership, 0, 36, 2, IPPROTO_IP, IP_DROP_MEMBERSHIP);
#endif

#ifdef IPV6_UNICAST_HOPS
XOPT(ipv6_unicast_hops,   41, 16, 0, IPPROTO_IPV6, IPV6_UNICAST_HOPS);
#endif
#ifdef IPV6_MULTICAST_HOPS
XOPT(ipv6_multicast_hops, 41, 18, 0, IPPROTO_IPV6, IPV6_MULTICAST_HOPS);
#endif
#ifdef IPV6_MULTICAST_LOOP
XOPT(ipv6_multicast_loop, 41, 19, 0, IPPROTO_IPV6, IPV6_MULTICAST_LOOP);
#endif
#ifdef IPV6_V6ONLY
XOPT(ipv6_v6only_opt,     41, 26, 0, IPPROTO_IPV6, IPV6_V6ONLY);
#endif

#ifdef TCP_NODELAY
XOPT(tcp_nodelay, 6, 1, 0, IPPROTO_TCP, TCP_NODELAY);
#endif

/* ---- getaddrinfo / getnameinfo error codes -> FreeBSD EAI_* --------------------------------- */

#ifdef EAI_AGAIN
XABIS(gai_2,  "gai-2",  EAI_AGAIN);
#endif
#ifdef EAI_BADFLAGS
XABIS(gai_3,  "gai-3",  EAI_BADFLAGS);
#endif
#ifdef EAI_FAIL
XABIS(gai_4,  "gai-4",  EAI_FAIL);
#endif
#ifdef EAI_FAMILY
XABIS(gai_5,  "gai-5",  EAI_FAMILY);
#endif
#ifdef EAI_MEMORY
XABIS(gai_6,  "gai-6",  EAI_MEMORY);
#endif
#ifdef EAI_NODATA
XABIS(gai_7,  "gai-7",  EAI_NODATA);
#endif
#ifdef EAI_NONAME
XABIS(gai_8,  "gai-8",  EAI_NONAME);
#endif
#ifdef EAI_SERVICE
XABIS(gai_9,  "gai-9",  EAI_SERVICE);
#endif
#ifdef EAI_SOCKTYPE
XABIS(gai_10, "gai-10", EAI_SOCKTYPE);
#endif

/* ---- OS-specific poll, interface, syscall, io_uring and errno facts ------------------------- */

#if defined(_WIN32)

XABIU(pollfd_size,    "pollfd-size",    sizeof(WSAPOLLFD));
XABIU(pollfd_fd_off,  "pollfd-fd-off",  offsetof(WSAPOLLFD, fd));
XABIU(pollfd_ev_off,  "pollfd-ev-off",  offsetof(WSAPOLLFD, events));
XABIU(pollfd_rev_off, "pollfd-rev-off", offsetof(WSAPOLLFD, revents));

XABIU(poll_rdnorm, "poll-rdnorm", POLLRDNORM);
XABIU(poll_rdband, "poll-rdband", POLLRDBAND);
XABIU(poll_wrnorm, "poll-wrnorm", POLLWRNORM);
XABIU(poll_err,    "poll-err",    POLLERR);
XABIU(poll_hup,    "poll-hup",    POLLHUP);
XABIU(poll_nval,   "poll-nval",   POLLNVAL);

XABIU(invalid_socket,   "invalid-socket",   (unsigned long long)(SOCKET)INVALID_SOCKET);
XABIS(wsa_ewouldblock,  "wsa-ewouldblock",  WSAEWOULDBLOCK);
XABIS(wsa_econnaborted, "wsa-econnaborted", WSAECONNABORTED);
XABIS(wsa_emsgsize,     "wsa-emsgsize",     WSAEMSGSIZE);
XABIU(sio_udp_connreset, "sio-udp-connreset", (unsigned long)SIO_UDP_CONNRESET);
XABIU(gaa_flags, "gaa-flags", GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_INCLUDE_GATEWAYS);
XABIU(err_buf_overflow, "err-buf-overflow", ERROR_BUFFER_OVERFLOW);
XABIU(if_type_loopback, "if-type-loopback", IF_TYPE_SOFTWARE_LOOPBACK);
XABIU(if_type_wifi,     "if-type-wifi",     IF_TYPE_IEEE80211);
XABIU(if_oper_up,       "if-oper-up",       IfOperStatusUp);
XABIU(cp_utf8,          "cp-utf8",          CP_UTF8);

XABIU(win_aa_next, "win-aa-next", offsetof(IP_ADAPTER_ADDRESSES, Next));
XABIU(win_aa_uni,  "win-aa-uni",  offsetof(IP_ADAPTER_ADDRESSES, FirstUnicastAddress));
XABIU(win_aa_dns,  "win-aa-dns",  offsetof(IP_ADAPTER_ADDRESSES, FirstDnsServerAddress));
XABIU(win_aa_name, "win-aa-name", offsetof(IP_ADAPTER_ADDRESSES, FriendlyName));
XABIU(win_aa_type, "win-aa-type", offsetof(IP_ADAPTER_ADDRESSES, IfType));
XABIU(win_aa_oper, "win-aa-oper", offsetof(IP_ADAPTER_ADDRESSES, OperStatus));
XABIU(win_aa_gw,   "win-aa-gw",   offsetof(IP_ADAPTER_ADDRESSES, FirstGatewayAddress));
XABIU(win_ua_next, "win-ua-next", offsetof(IP_ADAPTER_UNICAST_ADDRESS, Next));
XABIU(win_ua_sa,   "win-ua-sa",   offsetof(IP_ADAPTER_UNICAST_ADDRESS, Address) + offsetof(SOCKET_ADDRESS, lpSockaddr));
XABIU(win_ua_pfx,  "win-ua-pfx",  offsetof(IP_ADAPTER_UNICAST_ADDRESS, OnLinkPrefixLength));
XABIU(win_da_next, "win-da-next", offsetof(IP_ADAPTER_DNS_SERVER_ADDRESS, Next));
XABIU(win_da_sa,   "win-da-sa",   offsetof(IP_ADAPTER_DNS_SERVER_ADDRESS, Address) + offsetof(SOCKET_ADDRESS, lpSockaddr));
XABIU(win_ga_next, "win-ga-next", offsetof(IP_ADAPTER_GATEWAY_ADDRESS, Next));
XABIU(win_ga_sa,   "win-ga-sa",   offsetof(IP_ADAPTER_GATEWAY_ADDRESS, Address) + offsetof(SOCKET_ADDRESS, lpSockaddr));

/* Winsock2 error codes -> canonical Linux errno */
#define XERR(id, canon, sym) XABIS(err_##id, "err-" #canon "-" #id, sym)
XERR(eintr,           4,   WSAEINTR);
XERR(ebadf,           9,   WSAEBADF);
XERR(eacces,          13,  WSAEACCES);
XERR(efault,          14,  WSAEFAULT);
XERR(einval,          22,  WSAEINVAL);
XERR(emfile,          24,  WSAEMFILE);
XERR(ewouldblock,     11,  WSAEWOULDBLOCK);
XERR(einprogress,     115, WSAEINPROGRESS);
XERR(ealready,        114, WSAEALREADY);
XERR(enotsock,        88,  WSAENOTSOCK);
XERR(edestaddrreq,    89,  WSAEDESTADDRREQ);
XERR(emsgsize,        90,  WSAEMSGSIZE);
XERR(eprototype,      91,  WSAEPROTOTYPE);
XERR(enoprotoopt,     92,  WSAENOPROTOOPT);
XERR(eprotonosupport, 93,  WSAEPROTONOSUPPORT);
XERR(esocktnosupport, 94,  WSAESOCKTNOSUPPORT);
XERR(eopnotsupp,      95,  WSAEOPNOTSUPP);
XERR(epfnosupport,    96,  WSAEPFNOSUPPORT);
XERR(eafnosupport,    97,  WSAEAFNOSUPPORT);
XERR(eaddrinuse,      98,  WSAEADDRINUSE);
XERR(eaddrnotavail,   99,  WSAEADDRNOTAVAIL);
XERR(enetdown,        100, WSAENETDOWN);
XERR(enetunreach,     101, WSAENETUNREACH);
XERR(enetreset,       102, WSAENETRESET);
XERR(econnaborted,    103, WSAECONNABORTED);
XERR(econnreset,      104, WSAECONNRESET);
XERR(enobufs,         105, WSAENOBUFS);
XERR(eisconn,         106, WSAEISCONN);
XERR(enotconn,        107, WSAENOTCONN);
XERR(eshutdown,       108, WSAESHUTDOWN);
XERR(etoomanyrefs,    109, WSAETOOMANYREFS);
XERR(etimedout,       110, WSAETIMEDOUT);
XERR(econnrefused,    111, WSAECONNREFUSED);
XERR(eloop,           40,  WSAELOOP);
XERR(enametoolong,    36,  WSAENAMETOOLONG);
XERR(ehostdown,       112, WSAEHOSTDOWN);
XERR(ehostunreach,    113, WSAEHOSTUNREACH);
XERR(edquot,          122, WSAEDQUOT);
XERR(estale,          116, WSAESTALE);
XERR(ecanceled,       125, WSAECANCELLED);
XERR(enomem,          12,  WSA_NOT_ENOUGH_MEMORY);
XERR(notinit,         100, WSANOTINITIALISED);

#else /* POSIX / Linux */

XABIU(f_getfl,    "f-getfl",    F_GETFL);
XABIU(f_setfl,    "f-setfl",    F_SETFL);
XABIU(f_setfd,    "f-setfd",    F_SETFD);
XABIU(fd_cloexec, "fd-cloexec", FD_CLOEXEC);
XABIU(o_nonblock, "o-nonblock", O_NONBLOCK);
#ifdef SOCK_NONBLOCK
XABIU(sock_nonblock, "sock-nonblock", SOCK_NONBLOCK);
#else
XABIU(sock_nonblock, "sock-nonblock", 0);
#endif
#ifdef SOCK_CLOEXEC
XABIU(sock_cloexec,  "sock-cloexec",  SOCK_CLOEXEC);
#else
XABIU(sock_cloexec,  "sock-cloexec",  0);
#endif

XABIU(pollfd_size,    "pollfd-size",    sizeof(struct pollfd));
XABIU(pollfd_fd_off,  "pollfd-fd-off",  offsetof(struct pollfd, fd));
XABIU(pollfd_ev_off,  "pollfd-ev-off",  offsetof(struct pollfd, events));
XABIU(pollfd_rev_off, "pollfd-rev-off", offsetof(struct pollfd, revents));
XABIU(poll_in,   "poll-in",   POLLIN);
XABIU(poll_pri,  "poll-pri",  POLLPRI);
XABIU(poll_out,  "poll-out",  POLLOUT);
XABIU(poll_err,  "poll-err",  POLLERR);
XABIU(poll_hup,  "poll-hup",  POLLHUP);
XABIU(poll_nval, "poll-nval", POLLNVAL);

XABIU(ifa_next_off,  "ifa-next-off",  offsetof(struct ifaddrs, ifa_next));
XABIU(ifa_name_off,  "ifa-name-off",  offsetof(struct ifaddrs, ifa_name));
XABIU(ifa_flags_off, "ifa-flags-off", offsetof(struct ifaddrs, ifa_flags));
XABIU(ifa_addr_off,  "ifa-addr-off",  offsetof(struct ifaddrs, ifa_addr));
XABIU(ifa_mask_off,  "ifa-mask-off",  offsetof(struct ifaddrs, ifa_netmask));
XABIU(iff_up,        "iff-up",        IFF_UP);
XABIU(iff_loopback,  "iff-loopback",  IFF_LOOPBACK);
XABIS(eintr_val,     "eintr",         EINTR);
#ifdef ECANCELED
XABIS(ecanceled_val, "ecanceled",     ECANCELED);
#else
XABIS(ecanceled_val, "ecanceled",     125);
#endif

/* POSIX errno -> canonical Linux errno */
#define XERR(id, canon, sym) XABIS(err_##id, "err-" #canon "-" #id, sym)
#ifdef EPERM
XERR(eperm, 1, EPERM);
#endif
#ifdef ENOENT
XERR(enoent, 2, ENOENT);
#endif
#ifdef EINTR
XERR(eintr, 4, EINTR);
#endif
#ifdef EIO
XERR(eio, 5, EIO);
#endif
#ifdef EBADF
XERR(ebadf, 9, EBADF);
#endif
#ifdef EAGAIN
XERR(eagain, 11, EAGAIN);
#endif
#ifdef EWOULDBLOCK
XERR(ewouldblock, 11, EWOULDBLOCK);
#endif
#ifdef ENOMEM
XERR(enomem, 12, ENOMEM);
#endif
#ifdef EACCES
XERR(eacces, 13, EACCES);
#endif
#ifdef EFAULT
XERR(efault, 14, EFAULT);
#endif
#ifdef EBUSY
XERR(ebusy, 16, EBUSY);
#endif
#ifdef EEXIST
XERR(eexist, 17, EEXIST);
#endif
#ifdef EINVAL
XERR(einval, 22, EINVAL);
#endif
#ifdef ENFILE
XERR(enfile, 23, ENFILE);
#endif
#ifdef EMFILE
XERR(emfile, 24, EMFILE);
#endif
#ifdef ENOSPC
XERR(enospc, 28, ENOSPC);
#endif
#ifdef EPIPE
XERR(epipe, 32, EPIPE);
#endif
#ifdef EDOM
XERR(edom, 33, EDOM);
#endif
#ifdef ERANGE
XERR(erange, 34, ERANGE);
#endif
#ifdef ENAMETOOLONG
XERR(enametoolong, 36, ENAMETOOLONG);
#endif
#ifdef ENOSYS
XERR(enosys, 38, ENOSYS);
#endif
#ifdef ELOOP
XERR(eloop, 40, ELOOP);
#endif
#ifdef ENOTSOCK
XERR(enotsock, 88, ENOTSOCK);
#endif
#ifdef EDESTADDRREQ
XERR(edestaddrreq, 89, EDESTADDRREQ);
#endif
#ifdef EMSGSIZE
XERR(emsgsize, 90, EMSGSIZE);
#endif
#ifdef EPROTOTYPE
XERR(eprototype, 91, EPROTOTYPE);
#endif
#ifdef ENOPROTOOPT
XERR(enoprotoopt, 92, ENOPROTOOPT);
#endif
#ifdef EPROTONOSUPPORT
XERR(eprotonosupport, 93, EPROTONOSUPPORT);
#endif
#ifdef ESOCKTNOSUPPORT
XERR(esocktnosupport, 94, ESOCKTNOSUPPORT);
#endif
#ifdef EOPNOTSUPP
XERR(eopnotsupp, 95, EOPNOTSUPP);
#endif
#ifdef EPFNOSUPPORT
XERR(epfnosupport, 96, EPFNOSUPPORT);
#endif
#ifdef EAFNOSUPPORT
XERR(eafnosupport, 97, EAFNOSUPPORT);
#endif
#ifdef EADDRINUSE
XERR(eaddrinuse, 98, EADDRINUSE);
#endif
#ifdef EADDRNOTAVAIL
XERR(eaddrnotavail, 99, EADDRNOTAVAIL);
#endif
#ifdef ENETDOWN
XERR(enetdown, 100, ENETDOWN);
#endif
#ifdef ENETUNREACH
XERR(enetunreach, 101, ENETUNREACH);
#endif
#ifdef ENETRESET
XERR(enetreset, 102, ENETRESET);
#endif
#ifdef ECONNABORTED
XERR(econnaborted, 103, ECONNABORTED);
#endif
#ifdef ECONNRESET
XERR(econnreset, 104, ECONNRESET);
#endif
#ifdef ENOBUFS
XERR(enobufs, 105, ENOBUFS);
#endif
#ifdef EISCONN
XERR(eisconn, 106, EISCONN);
#endif
#ifdef ENOTCONN
XERR(enotconn, 107, ENOTCONN);
#endif
#ifdef ESHUTDOWN
XERR(eshutdown, 108, ESHUTDOWN);
#endif
#ifdef ETOOMANYREFS
XERR(etoomanyrefs, 109, ETOOMANYREFS);
#endif
#ifdef ETIMEDOUT
XERR(etimedout, 110, ETIMEDOUT);
#endif
#ifdef ECONNREFUSED
XERR(econnrefused, 111, ECONNREFUSED);
#endif
#ifdef EHOSTDOWN
XERR(ehostdown, 112, EHOSTDOWN);
#endif
#ifdef EHOSTUNREACH
XERR(ehostunreach, 113, EHOSTUNREACH);
#endif
#ifdef EALREADY
XERR(ealready, 114, EALREADY);
#endif
#ifdef EINPROGRESS
XERR(einprogress, 115, EINPROGRESS);
#endif
#ifdef ESTALE
XERR(estale, 116, ESTALE);
#endif
#ifdef EDQUOT
XERR(edquot, 122, EDQUOT);
#endif
#ifdef ECANCELED
XERR(ecanceled, 125, ECANCELED);
#endif

/* The kernel's own calls. Not for a program by xcc alone (tools/xcc): its library asks the system, and has no syscall();
 * without these numbers src/hostisa/netbody.lisp calls the library's functions, as on any other Unix. */
#if defined(__linux__) && !defined(__xspe_cc__)
XABIS(at_fdcwd, "at-fdcwd", AT_FDCWD);
XABIU(prot_rw, "prot-rw", PROT_READ | PROT_WRITE);
XABIU(map_shared_pop, "map-shared-pop", MAP_SHARED | MAP_POPULATE);
XABIS(nr_read,        "nr-read",        SYS_read);
XABIS(nr_write,       "nr-write",       SYS_write);
XABIS(nr_close,       "nr-close",       SYS_close);
XABIS(nr_mmap,        "nr-mmap",        SYS_mmap);
XABIS(nr_munmap,      "nr-munmap",      SYS_munmap);
XABIS(nr_ioctl,       "nr-ioctl",       SYS_ioctl);
XABIS(nr_socket,      "nr-socket",      SYS_socket);
XABIS(nr_connect,     "nr-connect",     SYS_connect);
XABIS(nr_sendto,      "nr-sendto",      SYS_sendto);
XABIS(nr_recvfrom,    "nr-recvfrom",    SYS_recvfrom);
XABIS(nr_shutdown,    "nr-shutdown",    SYS_shutdown);
XABIS(nr_bind,        "nr-bind",        SYS_bind);
XABIS(nr_listen,      "nr-listen",      SYS_listen);
XABIS(nr_getsockname, "nr-getsockname", SYS_getsockname);
XABIS(nr_getpeername, "nr-getpeername", SYS_getpeername);
XABIS(nr_setsockopt,  "nr-setsockopt",  SYS_setsockopt);
XABIS(nr_getsockopt,  "nr-getsockopt",  SYS_getsockopt);
XABIS(nr_fcntl,       "nr-fcntl",       SYS_fcntl);
XABIS(nr_openat,      "nr-openat",      SYS_openat);
XABIS(nr_faccessat,   "nr-faccessat",   SYS_faccessat);
XABIS(nr_ppoll,       "nr-ppoll",       SYS_ppoll);
XABIS(nr_accept4,     "nr-accept4",     SYS_accept4);

#if defined(XSPE_PROBE_URING)
XABIS(nr_uring_setup, "nr-io-uring-setup", SYS_io_uring_setup);
XABIS(nr_uring_enter, "nr-io-uring-enter", SYS_io_uring_enter);
XABIU(ur_op_add,      "ur-op-add",      IORING_OP_POLL_ADD);
XABIU(ur_op_rem,      "ur-op-rem",      IORING_OP_POLL_REMOVE);
XABIU(ur_off_sq,      "ur-off-sq",      IORING_OFF_SQ_RING);
XABIU(ur_off_cq,      "ur-off-cq",      IORING_OFF_CQ_RING);
XABIU(ur_off_sqes,    "ur-off-sqes",    IORING_OFF_SQES);
XABIU(ur_p_size,      "ur-p-size",      sizeof(struct io_uring_params));
XABIU(ur_p_sq_ent,    "ur-p-sq-ent",    offsetof(struct io_uring_params, sq_entries));
XABIU(ur_p_cq_ent,    "ur-p-cq-ent",    offsetof(struct io_uring_params, cq_entries));
XABIU(ur_p_sq_head,   "ur-p-sq-head",   offsetof(struct io_uring_params, sq_off) + offsetof(struct io_sqring_offsets, head));
XABIU(ur_p_sq_tail,   "ur-p-sq-tail",   offsetof(struct io_uring_params, sq_off) + offsetof(struct io_sqring_offsets, tail));
XABIU(ur_p_sq_mask,   "ur-p-sq-mask",   offsetof(struct io_uring_params, sq_off) + offsetof(struct io_sqring_offsets, ring_mask));
XABIU(ur_p_sq_arr,    "ur-p-sq-arr",    offsetof(struct io_uring_params, sq_off) + offsetof(struct io_sqring_offsets, array));
XABIU(ur_p_cq_head,   "ur-p-cq-head",   offsetof(struct io_uring_params, cq_off) + offsetof(struct io_cqring_offsets, head));
XABIU(ur_p_cq_tail,   "ur-p-cq-tail",   offsetof(struct io_uring_params, cq_off) + offsetof(struct io_cqring_offsets, tail));
XABIU(ur_p_cq_mask,   "ur-p-cq-mask",   offsetof(struct io_uring_params, cq_off) + offsetof(struct io_cqring_offsets, ring_mask));
XABIU(ur_p_cq_cqes,   "ur-p-cq-cqes",   offsetof(struct io_uring_params, cq_off) + offsetof(struct io_cqring_offsets, cqes));
XABIU(ur_sqe_size,    "ur-sqe-size",    sizeof(struct io_uring_sqe));
XABIU(ur_sqe_op,      "ur-sqe-op",      offsetof(struct io_uring_sqe, opcode));
XABIU(ur_sqe_fd,      "ur-sqe-fd",      offsetof(struct io_uring_sqe, fd));
XABIU(ur_sqe_addr,    "ur-sqe-addr",    offsetof(struct io_uring_sqe, addr));
XABIU(ur_sqe_pev,     "ur-sqe-pev",     offsetof(struct io_uring_sqe, poll32_events));
XABIU(ur_sqe_udata,   "ur-sqe-udata",   offsetof(struct io_uring_sqe, user_data));
XABIU(ur_cqe_size,    "ur-cqe-size",    sizeof(struct io_uring_cqe));
XABIU(ur_cqe_udata,   "ur-cqe-udata",   offsetof(struct io_uring_cqe, user_data));
XABIU(ur_cqe_res,     "ur-cqe-res",     offsetof(struct io_uring_cqe, res));
#endif
#endif /* __linux__ */

#endif /* _WIN32 */

#if defined(XSPE_PROBE_MAIN)
int main(void) { return 0; }
#endif
