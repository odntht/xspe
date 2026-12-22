/* net.c - the unix resolute's host network (src/lib/nethost.lisp): the
 * network state's sockets on the host's BSD sockets.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The description gives each number in Linux's numbering, as the network
 * state has it (src/lib/net.lisp): domains, types, option levels and names,
 * MSG flags, poll bits and error numbers. This file maps each one by name to
 * the host's constant, so that it is right on FreeBSD and macOS too, whose
 * numbers are not Linux's. The errno map is ScarletNX's
 * src/common/network/abi/errno.inc (GPL-3.0-or-later, [SCARLETNX] in
 * docs/refs.md); the others, and the net-addr, are netaddr.h's, which the
 * win32 resolute's net.c shares.
 *
 * A handle is an index in this file's table, never a host descriptor: a
 * handle that is not open is EBADF. Each host socket is non-blocking from its
 * open and never raises SIGPIPE: no call here waits.
 *
 * host_net_iface is ScarletNX's src/common/network/net_iface.c (a port of
 * Eden's network_interface.cpp): the interfaces with an IPv4 address that
 * are up, loopback left out, and the one that the host routes the internet
 * through first (a datagram socket connected to a public address, which
 * sends nothing, is bound to its address). The gateway and the Wi-Fi flag
 * come from Linux's /proc and /sys; on the other hosts they are 0. The DNS
 * servers are /etc/resolv.conf's.
 *
 * host_net_resolve and host_net_rname are the host's resolver
 * (getaddrinfo, getnameinfo), IPv4 alone, with its errors in FreeBSD's
 * numbers (netaddr.h). They wait for the resolver's answer: the only calls
 * here that can wait.
 */
#if defined(__APPLE__)
#define _DARWIN_C_SOURCE /* Darwin: SO_NOSIGPIPE and the BSD error names under -std=c99 */
#endif
#if defined(__FreeBSD__)
#define __BSD_VISIBLE 1
#endif
#define _DEFAULT_SOURCE /* glibc: the BSD socket names (ETOOMANYREFS, EHOSTDOWN) under -std=c99 */
#include <errno.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <netdb.h>
#include <net/if.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#if defined(__sun)
#include <sys/filio.h> /* FIONREAD: Solaris and illumos keep it here, not in <sys/ioctl.h> */
#endif
#include <sys/socket.h>
#include <unistd.h>

#include "netaddr.h"
#include "netpoll.h"

static int net_fd[NET_MAX];
static uint8_t net_used[NET_MAX];
static uint8_t net_buf[NET_CHUNK];

/* the host's errno as the state's number: each name the hosts share, as ScarletNX's errno.inc gives it */
static int32_t net_errno(int e)
{
	static const struct {
		int host;
		int32_t num;
	} map[] = {
		{EPERM, 1}, {ENOENT, 2}, {EINTR, 4}, {EIO, 5}, {EBADF, 9}, {EAGAIN, 11}, {ENOMEM, 12},
		{EACCES, 13}, {EFAULT, 14}, {EBUSY, 16}, {EEXIST, 17}, {EINVAL, 22}, {ENFILE, 23}, {EMFILE, 24},
		{ENOSPC, 28}, {EPIPE, 32}, {EDOM, 33}, {ERANGE, 34}, {ENAMETOOLONG, 36}, {ENOSYS, 38},
		{ENOTSOCK, 88}, {EDESTADDRREQ, 89}, {EMSGSIZE, 90}, {EPROTOTYPE, 91}, {ENOPROTOOPT, 92},
		{EPROTONOSUPPORT, 93}, {ESOCKTNOSUPPORT, 94}, {EOPNOTSUPP, 95}, {EPFNOSUPPORT, 96},
		{EAFNOSUPPORT, 97}, {EADDRINUSE, 98}, {EADDRNOTAVAIL, 99}, {ENETDOWN, 100}, {ENETUNREACH, 101},
		{ENETRESET, 102}, {ECONNABORTED, 103}, {ECONNRESET, 104}, {ENOBUFS, 105}, {EISCONN, 106},
		{ENOTCONN, 107}, {ESHUTDOWN, 108}, {ETOOMANYREFS, 109}, {ETIMEDOUT, 110}, {ECONNREFUSED, 111},
		{EHOSTDOWN, 112}, {EHOSTUNREACH, 113}, {EALREADY, 114}, {EINPROGRESS, 115},
	};
	if (e == EWOULDBLOCK)
		return L_EAGAIN;
#ifdef ENOTSUP
	if (e == ENOTSUP)
		return L_EOPNOTSUPP;
#endif
	for (size_t i = 0; i < sizeof map / sizeof map[0]; i++)
		if (map[i].host == e)
			return map[i].num;
	return L_EIO;
}

static int32_t net_fail(void) { return -net_errno(errno); }

static int net_get(uint32_t h)
{
	return h < NET_MAX && net_used[h] ? net_fd[h] : -1;
}

static void net_prepare(int fd)
{
	int on = 1;
	fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
	fcntl(fd, F_SETFD, FD_CLOEXEC);
#ifdef SO_NOSIGPIPE
	setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
#endif
	(void)on;
}

static int32_t net_take(int fd)
{
	for (uint32_t h = 0; h < NET_MAX; h++)
		if (!net_used[h]) {
			net_used[h] = 1;
			net_fd[h] = fd;
			return (int32_t)h;
		}
	close(fd);
	return -L_EMFILE;
}

int32_t CTIL_N(host_net_open)(uint32_t domain, uint32_t type, uint32_t proto)
{
	int d = domain == 2 ? AF_INET : domain == 10 ? AF_INET6 : -1;
	int t = type == 1 ? SOCK_STREAM : type == 2 ? SOCK_DGRAM : type == 3 ? SOCK_RAW : -1;
	int p = proto == 6 ? IPPROTO_TCP : proto == 17 ? IPPROTO_UDP : proto == 1 ? IPPROTO_ICMP
	        : proto == 58 ? IPPROTO_ICMPV6 : proto == 0 ? 0 : -1;
	int fd;
	if (d < 0)
		return -L_EAFNOSUPPORT;
	if (t < 0)
		return -L_ESOCKTNOSUPPORT;
	if (p < 0)
		return -L_EPROTONOSUPPORT;
	fd = socket(d, t, p);
	if (fd < 0)
		return net_fail();
	net_prepare(fd);
	if (d == AF_INET6) {
		/* an inet6 socket takes IPv4 too, as on Linux (FreeBSD's default is IPv6 alone) */
		int off = 0;
		setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &off, sizeof off);
	}
	return net_take(fd);
}

int32_t CTIL_N(host_net_close)(uint32_t h)
{
	int fd = net_get(h);
	if (fd < 0)
		return -L_EBADF;
	net_used[h] = 0;
	netpoll_forget(h);
	close(fd);
	return 0;
}

void CTIL_N(host_net_reset)(void)
{
	for (uint32_t h = 0; h < NET_MAX; h++)
		if (net_used[h]) {
			net_used[h] = 0;
			netpoll_forget(h);
			close(net_fd[h]);
		}
}

int32_t CTIL_N(host_net_bind)(uint32_t h, uint32_t ea)
{
	struct sockaddr_storage ss;
	int fd = net_get(h);
	socklen_t n;
	if (fd < 0)
		return -L_EBADF;
	n = net_addr_in(ea, &ss);
	if (n == 0)
		return -L_EAFNOSUPPORT;
	return bind(fd, (struct sockaddr *)&ss, n) ? net_fail() : 0;
}

int32_t CTIL_N(host_net_connect)(uint32_t h, uint32_t ea)
{
	struct sockaddr_storage ss;
	int fd = net_get(h);
	socklen_t n;
	if (fd < 0)
		return -L_EBADF;
	n = net_addr_in(ea, &ss);
	if (n == 0)
		return -L_EAFNOSUPPORT;
	return connect(fd, (struct sockaddr *)&ss, n) ? net_fail() : 0;
}

int32_t CTIL_N(host_net_listen)(uint32_t h, uint32_t backlog)
{
	int fd = net_get(h);
	if (fd < 0)
		return -L_EBADF;
	return listen(fd, backlog > 1024 ? 1024 : (int)backlog) ? net_fail() : 0;
}

int32_t CTIL_N(host_net_accept)(uint32_t h, uint32_t ea)
{
	struct sockaddr_storage ss;
	socklen_t n = sizeof ss;
	int fd = net_get(h), c;
	if (fd < 0)
		return -L_EBADF;
	c = accept(fd, (struct sockaddr *)&ss, &n);
	if (c < 0)
		return net_fail();
	net_prepare(c);
	net_addr_out(ea, &ss);
	return net_take(c);
}

int32_t CTIL_N(host_net_send)(uint32_t h, uint32_t ea, uint32_t n, uint32_t flags, uint32_t to)
{
	struct sockaddr_storage ss;
	socklen_t len = 0;
	int fd = net_get(h);
	ssize_t k;
	if (fd < 0)
		return -L_EBADF;
	if (to != 0) {
		len = net_addr_in(to, &ss);
		if (len == 0)
			return -L_EAFNOSUPPORT;
	}
	if (n > NET_CHUNK)
		n = NET_CHUNK;
	CTIL_N(mem_copy_from)(net_buf, ea, n);
	k = to != 0 ? sendto(fd, net_buf, n, net_msg(flags), (struct sockaddr *)&ss, len)
	            : send(fd, net_buf, n, net_msg(flags));
	return k < 0 ? net_fail() : (int32_t)k;
}

int32_t CTIL_N(host_net_recv)(uint32_t h, uint32_t ea, uint32_t n, uint32_t flags, uint32_t from)
{
	struct sockaddr_storage ss;
	socklen_t len = sizeof ss;
	int fd = net_get(h);
	ssize_t k;
	if (fd < 0)
		return -L_EBADF;
	if (n > NET_CHUNK)
		n = NET_CHUNK;
	memset(&ss, 0, sizeof ss);
	k = recvfrom(fd, net_buf, n, net_msg(flags), (struct sockaddr *)&ss, &len);
	if (k < 0)
		return net_fail();
	CTIL_N(mem_copy_to)(ea, net_buf, (uint32_t)k);
	net_addr_out(from, &ss);
	return (int32_t)k;
}

int32_t CTIL_N(host_net_shutdown)(uint32_t h, uint32_t how)
{
	int fd = net_get(h);
	if (fd < 0)
		return -L_EBADF;
	if (how > 2)
		return -L_EINVAL;
	return shutdown(fd, how == 0 ? SHUT_RD : how == 1 ? SHUT_WR : SHUT_RDWR) ? net_fail() : 0;
}

int32_t CTIL_N(host_net_name)(uint32_t h, uint32_t peer, uint32_t ea)
{
	struct sockaddr_storage ss;
	socklen_t len = sizeof ss;
	int fd = net_get(h);
	if (fd < 0)
		return -L_EBADF;
	memset(&ss, 0, sizeof ss);
	if ((peer ? getpeername(fd, (struct sockaddr *)&ss, &len) : getsockname(fd, (struct sockaddr *)&ss, &len)) != 0)
		return net_fail();
	net_addr_out(ea, &ss);
	return 0;
}

int32_t CTIL_N(host_net_setopt)(uint32_t h, uint32_t level, uint32_t name, uint32_t value)
{
	int fd = net_get(h), hl, hn, kind, r;
	if (fd < 0)
		return -L_EBADF;
	if (!net_option(level, name, &hl, &hn, &kind))
		return -L_ENOPROTOOPT;
	if (kind == 1) {
		struct in_addr a;
		a.s_addr = htonl(value);
		r = setsockopt(fd, hl, hn, &a, sizeof a);
	} else if (kind == 2) {
		struct ip_mreq m;
		memset(&m, 0, sizeof m);
		m.imr_multiaddr.s_addr = htonl(value);
		m.imr_interface.s_addr = htonl(INADDR_ANY);
		r = setsockopt(fd, hl, hn, &m, sizeof m);
	} else if (hl == IPPROTO_IP && (hn == IP_MULTICAST_TTL || hn == IP_MULTICAST_LOOP)) {
		unsigned char c = (unsigned char)value; /* a byte on the BSDs, an int or a byte on Linux */
		r = setsockopt(fd, hl, hn, &c, sizeof c);
	} else {
		int v = (int)value;
		r = setsockopt(fd, hl, hn, &v, sizeof v);
	}
	return r ? net_fail() : 0;
}

int32_t CTIL_N(host_net_error)(uint32_t h)
{
	int fd = net_get(h), e = 0;
	socklen_t n = sizeof e;
	if (fd < 0)
		return -L_EBADF;
	if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &e, &n))
		return net_fail();
	return e == 0 ? 0 : net_errno(e);
}

int32_t CTIL_N(host_net_pending)(uint32_t h)
{
	int fd = net_get(h), n = 0;
	if (fd < 0)
		return -L_EBADF;
	if (ioctl(fd, FIONREAD, &n))
		return net_fail();
	return n < 0 ? 0 : n;
}

int32_t CTIL_N(host_net_poll)(uint32_t ea, uint32_t count)
{
	struct pollfd p[NET_MAX];
	uint32_t hs[NET_MAX];
	uint8_t e[12];
	int32_t got = 0, r;
	if (count > NET_MAX)
		count = NET_MAX;
	for (uint32_t i = 0; i < count; i++) {
		CTIL_N(mem_copy_from)(e, ea + 12u * i, 12);
		hs[i] = net_ld32(e);
		p[i].fd = net_get(hs[i]);
		p[i].events = net_poll_out(net_ld32(e + 4));
		p[i].revents = 0;
	}
	if ((r = netpoll_run(p, hs, count)) < 0)
		return net_errno(-r);
	for (uint32_t i = 0; i < count; i++) {
		uint32_t r = p[i].fd < 0 ? 0x20u : net_poll_in(p[i].revents);
		CTIL_N(mem_copy_from)(e, ea + 12u * i, 12);
		net_st32(e + 8, r);
		CTIL_N(mem_copy_to)(ea + 12u * i, e, 12);
		if (r != 0)
			got++;
	}
	return got;
}

/* the local address of the default route, 0 when the host has none */
static int net_routed(struct in_addr *out)
{
	struct sockaddr_in to, me;
	socklen_t len = sizeof me;
	int fd = socket(AF_INET, SOCK_DGRAM, 0), ok;
	if (fd < 0)
		return 0;
	memset(&to, 0, sizeof to);
	to.sin_family = AF_INET;
	to.sin_port = htons(53);
	to.sin_addr.s_addr = htonl(0x08080808u);
	memset(&me, 0, sizeof me);
	ok = connect(fd, (struct sockaddr *)&to, sizeof to) == 0 && getsockname(fd, (struct sockaddr *)&me, &len) == 0 &&
	     me.sin_addr.s_addr != 0;
	if (ok)
		*out = me.sin_addr;
	close(fd);
	return ok;
}

#ifdef __linux__
/* the gateway of interface NAME's default route, from the routing table */
static void net_gateway(const char *name, uint8_t *out)
{
	FILE *f = fopen("/proc/net/route", "r");
	char line[256], ifname[64];
	unsigned dest, gw, flags;
	if (!f)
		return;
	if (!fgets(line, sizeof line, f))
		line[0] = 0; /* the header */
	while (fgets(line, sizeof line, f))
		if (sscanf(line, "%63s %x %x %x", ifname, &dest, &gw, &flags) == 4 && strcmp(ifname, name) == 0 && dest == 0 &&
		    (flags & 2u)) { /* RTF_GATEWAY */
			memcpy(out, &gw, 4); /* a host-order number of the address's network-order bytes */
			break;
		}
	fclose(f);
}

static int net_wireless(const char *name)
{
	char path[160];
	snprintf(path, sizeof path, "/sys/class/net/%s/wireless", name);
	return access(path, F_OK) == 0;
}
#else
static void net_gateway(const char *name, uint8_t *out)
{
	(void)name;
	(void)out;
}

static int net_wireless(const char *name)
{
	(void)name;
	return 0;
}
#endif

/* the IPv4 DNS servers of /etc/resolv.conf into the record R */
static void net_dns(uint8_t *r)
{
	FILE *f = fopen("/etc/resolv.conf", "r");
	char line[512], key[32], value[256];
	struct in_addr a;
	if (!f)
		return;
	while (fgets(line, sizeof line, f))
		if (r[13] < NET_IFACE_DNS && sscanf(line, "%31s %255s", key, value) == 2 && strcmp(key, "nameserver") == 0 &&
		    inet_pton(AF_INET, value, &a) == 1) {
			memcpy(r + 16 + 4u * r[13], &a, 4);
			r[13]++;
		}
	fclose(f);
}

int32_t CTIL_N(host_net_iface)(uint32_t ea)
{
	struct ifaddrs *list, *pick = NULL;
	struct in_addr routed;
	uint8_t r[NET_IFACE_SIZE];
	int have = net_routed(&routed);
	if (getifaddrs(&list) != 0)
		return -L_ENETDOWN;
	for (struct ifaddrs *a = list; a; a = a->ifa_next) {
		if (!a->ifa_addr || !a->ifa_netmask || a->ifa_addr->sa_family != AF_INET || !(a->ifa_flags & IFF_UP) ||
		    (a->ifa_flags & IFF_LOOPBACK))
			continue;
		if (!pick)
			pick = a;
		if (have && ((struct sockaddr_in *)a->ifa_addr)->sin_addr.s_addr == routed.s_addr) {
			pick = a;
			break;
		}
	}
	if (!pick) {
		freeifaddrs(list);
		return -L_ENETDOWN;
	}
	memset(r, 0, sizeof r);
	memcpy(r, &((struct sockaddr_in *)pick->ifa_addr)->sin_addr, 4);
	memcpy(r + 4, &((struct sockaddr_in *)pick->ifa_netmask)->sin_addr, 4);
	snprintf((char *)r + 32, NET_IFACE_NAME, "%s", pick->ifa_name);
	freeifaddrs(list);
	net_gateway((char *)r + 32, r + 8);
	r[12] = (uint8_t)net_wireless((char *)r + 32);
	net_dns(r);
	CTIL_N(mem_copy_to)(ea, r, NET_IFACE_SIZE);
	return 0;
}

/* the IPv4 addresses of the name at EA (N bytes): up to MAX of them, 4 bytes each as written, at OUT -> their
 * count, or -(the getaddrinfo error). The host's resolver waits for its answer */
int32_t CTIL_N(host_net_resolve)(uint32_t ea, uint32_t n, uint32_t out, uint32_t max)
{
	char name[NET_NAME_MAX];
	struct addrinfo hints, *list = NULL;
	int32_t count = 0;
	int r;
	if (n >= NET_NAME_MAX)
		return -8;
	CTIL_N(mem_copy_from)((uint8_t *)name, ea, n);
#if CTIL_EXEC_EBCDIC
	for (uint32_t i = 0; i < n; i++)
		name[i] = (char)ctil_guest_to_host_byte((uint8_t)name[i]);
#endif
	name[n] = 0;
	memset(&hints, 0, sizeof hints);
	hints.ai_family = AF_INET;
	hints.ai_socktype = SOCK_STREAM;
	r = getaddrinfo(name, NULL, &hints, &list);
	if (r != 0)
		return -net_gai(r);
	for (struct addrinfo *a = list; a && (uint32_t)count < max; a = a->ai_next) {
		uint8_t b[4];
		int seen = 0;
		if (a->ai_family != AF_INET)
			continue;
		memcpy(b, &((struct sockaddr_in *)a->ai_addr)->sin_addr, 4);
		for (int32_t k = 0; k < count; k++) {
			uint8_t c[4];
			CTIL_N(mem_copy_from)(c, out + 4u * (uint32_t)k, 4);
			if (memcmp(b, c, 4) == 0)
				seen = 1;
		}
		if (!seen)
			CTIL_N(mem_copy_to)(out + 4u * (uint32_t)count++, b, 4);
	}
	freeaddrinfo(list);
	return count;
}

/* the name of the IPv4 address A4 (127.0.0.1 is 0x7F000001), the host's reverse lookup, at OUT (MAX bytes at
 * most, with no end) -> its length, or -(the getaddrinfo error) */
int32_t CTIL_N(host_net_rname)(uint32_t a4, uint32_t out, uint32_t max)
{
	struct sockaddr_in s;
	char name[NET_NAME_MAX];
	size_t len;
	int r;
	memset(&s, 0, sizeof s);
	s.sin_family = AF_INET;
	s.sin_addr.s_addr = htonl(a4);
	r = getnameinfo((struct sockaddr *)&s, sizeof s, name, sizeof name, NULL, 0, NI_NAMEREQD);
	if (r != 0)
		return -net_gai(r);
	len = strlen(name);
	if (len > max)
		len = max;
#if CTIL_EXEC_EBCDIC
	for (size_t i = 0; i < len; i++)
		name[i] = (char)ctil_host_to_guest_byte((uint8_t)name[i]);
#endif
	CTIL_N(mem_copy_to)(out, (const uint8_t *)name, (uint32_t)len);
	return (int32_t)len;
}
