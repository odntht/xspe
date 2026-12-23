/* SPDX-License-Identifier: GPL-3.0-or-later */
/* End-to-end xcc -o test for portable sys 33..56 and tools/xcc/libc B1, B2, B4, B5:
 *   B1: mkdtemp, mkdir, pwrite, pread, fstat, lstat, ftruncate, fcntl, access, pathconf,
 *       utimensat, futimens (explicit times), fsync, fdatasync, readlink, nftw, rmdir
 *   B2: mmap, mprotect, mincore, munmap, memfd_create (file-backed mmap)
 *   B4: nanosleep, sigprocmask (SIG_BLOCK / SIG_UNBLOCK), sigaction (SA_SIGINFO)
 *   B5: ioctl (FIONREAD on pipe), syscall (SYS_gettid), sysconf (_SC_PAGESIZE), getuid,
 *       flock (two openers of one file), fchmod */
#include <errno.h>
#include <fcntl.h>
#include <ftw.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/auxv.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef SIG_BLOCK
#define SIG_BLOCK 0
#define SIG_UNBLOCK 1
#define SIG_SETMASK 2
int sigprocmask(int how, const sigset_t *restrict set, sigset_t *restrict oldset);
#endif

static volatile sig_atomic_t got_usr1;
static volatile sig_atomic_t got_usr2;
static volatile sig_atomic_t got_si_signo;
static int nftw_files, nftw_dirs;

static void
on_usr1(int s)
{
	got_usr1 = s;
}

static void
on_usr2_info(int s, siginfo_t *info, void *uctx)
{
	(void)uctx;
	got_usr2 = s;
	got_si_signo = info != NULL ? info->si_signo : 0;
}

static int
rm_cb(const char *path, const struct stat *sb, int tf, struct FTW *info)
{
	(void)sb;
	(void)info;
	if (tf == FTW_DP || tf == FTW_D) {
		nftw_dirs++;
		return rmdir(path);
	}
	nftw_files++;
	return unlink(path);
}

static int
fail(int code, const char *msg)
{
	fprintf(stderr, "sys_ext fail %d: %s (errno=%d %s)\n", code, msg, errno, strerror(errno));
	return code;
}

int
main(int argc, char **argv)
{
	char tmpl[512], sub[512], fpath[512], buf[64];
	struct stat st;
	struct timespec ts[2], t0, t1, rq;
	int fd, dupfd, pfd[2], avail = 0;
	ssize_t n;
	long pg;
	void *p;
	unsigned char vec[4];
	struct sigaction sa;
	sigset_t set, oldset;

	if (argc != 2)
		return fail(1, "need work dir arg");

	/* ---- B1: filesystem & descriptor ops ---- */
	snprintf(tmpl, sizeof tmpl, "%s/ext-XXXXXX", argv[1]);
	if (mkdtemp(tmpl) == NULL)
		return fail(2, "mkdtemp");
	snprintf(sub, sizeof sub, "%s/sub", tmpl);
	if (mkdir(sub, 0755) != 0)
		return fail(3, "mkdir");
	if (access(sub, F_OK | R_OK | W_OK) != 0)
		return fail(4, "access dir");
	if (pathconf(sub, _PC_NAME_MAX) <= 0 || pathconf(sub, _PC_PATH_MAX) <= 0)
		return fail(5, "pathconf");

	snprintf(fpath, sizeof fpath, "%s/data.bin", sub);
	fd = open(fpath, O_RDWR | O_CREAT | O_TRUNC, 0644);
	if (fd < 0)
		return fail(6, "open");
	if (pwrite(fd, "0123456789abcdef", 16, 0) != 16)
		return fail(7, "pwrite 0");
	if (pwrite(fd, "XYZW", 4, 4) != 4)
		return fail(8, "pwrite 4");
	memset(buf, 0, sizeof buf);
	if (pread(fd, buf, 8, 2) != 8 || memcmp(buf, "23XYZW89", 8) != 0)
		return fail(9, "pread 2");
	if (ftruncate(fd, 10) != 0)
		return fail(10, "ftruncate");
	if (fsync(fd) != 0 || fdatasync(fd) != 0)
		return fail(11, "fsync/fdatasync");
	if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size != 10)
		return fail(12, "fstat");
	if (lstat(fpath, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size != 10)
		return fail(13, "lstat");

	/* fcntl */
	if (fcntl(fd, F_SETFD, FD_CLOEXEC) != 0 || (fcntl(fd, F_GETFD) & FD_CLOEXEC) == 0)
		return fail(14, "fcntl GETFD/SETFD");
	if (fcntl(fd, F_SETFL, O_APPEND) != 0 || (fcntl(fd, F_GETFL) & O_APPEND) == 0)
		return fail(15, "fcntl GETFL/SETFL");
	dupfd = fcntl(fd, F_DUPFD_CLOEXEC, 0);
	if (dupfd < 0 || (fcntl(dupfd, F_GETFD) & FD_CLOEXEC) == 0)
		return fail(16, "fcntl F_DUPFD_CLOEXEC");
	close(dupfd);

	/* explicit timestamps via futimens + utimensat */
	ts[0].tv_sec = 1700000001;
	ts[0].tv_nsec = 123000;
	ts[1].tv_sec = 1700000002;
	ts[1].tv_nsec = 456000;
	if (futimens(fd, ts) != 0)
		return fail(17, "futimens explicit");
	if (fstat(fd, &st) != 0 || st.st_mtime != 1700000002)
		return fail(18, "fstat after futimens");
	ts[1].tv_sec = 1700000010;
	ts[1].tv_nsec = 0;
	if (utimensat(AT_FDCWD, fpath, ts, 0) != 0)
		return fail(19, "utimensat");
	if (stat(fpath, &st) != 0 || st.st_mtime != 1700000010)
		return fail(20, "stat after utimensat");
	close(fd);

	/* readlink on regular file fails with EINVAL */
	errno = 0;
	n = readlink(fpath, buf, sizeof buf);
	if (n != -1 || errno != EINVAL)
		return fail(21, "readlink on regular file");

	/* nftw post-order removal of entire tree */
	if (nftw(tmpl, rm_cb, 16, FTW_DEPTH | FTW_PHYS) != 0)
		return fail(22, "nftw");
	if (nftw_files != 1 || nftw_dirs != 2)
		return fail(23, "nftw counts");
	if (access(tmpl, F_OK) == 0)
		return fail(24, "nftw left root");

	/* ---- B2: mmap / mprotect / mincore / munmap / memfd_create ---- */
	pg = sysconf(_SC_PAGESIZE);
	if (pg < 4096)
		return fail(25, "sysconf pagesize");
	p = mmap(NULL, (size_t)pg * 2, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	if (p == MAP_FAILED)
		return fail(26, "mmap anon");
	((unsigned char *)p)[0] = 0x5A;
	((unsigned char *)p)[(size_t)pg] = 0xA5;
	memset(vec, 0, sizeof vec);
	if (mincore(p, (size_t)pg * 2, vec) != 0 || (vec[0] & 1) == 0 || (vec[1] & 1) == 0)
		return fail(27, "mincore");
	if (mprotect(p, (size_t)pg, PROT_READ) != 0)
		return fail(28, "mprotect ro");
	if (((const unsigned char *)p)[0] != 0x5A)
		return fail(29, "read after mprotect ro");
	if (mprotect(p, (size_t)pg, PROT_READ | PROT_WRITE) != 0)
		return fail(30, "mprotect rw");
	((unsigned char *)p)[0] = 0x77;
	if (munmap(p, (size_t)pg * 2) != 0)
		return fail(31, "munmap anon");

	fd = memfd_create("xcc-test", MFD_CLOEXEC);
	if (fd < 0)
		return fail(32, "memfd_create");
	if (ftruncate(fd, pg) != 0 || pwrite(fd, "memfd-ok", 8, 0) != 8)
		return fail(33, "memfd pwrite");
	p = mmap(NULL, (size_t)pg, PROT_READ, MAP_SHARED, fd, 0);
	if (p == MAP_FAILED || memcmp(p, "memfd-ok", 8) != 0)
		return fail(34, "memfd mmap");
	if (munmap(p, (size_t)pg) != 0 || close(fd) != 0)
		return fail(35, "memfd cleanup");

	/* ---- B4: nanosleep, sigprocmask, sigaction(SA_SIGINFO) ---- */
	if (clock_gettime(CLOCK_MONOTONIC, &t0) != 0)
		return fail(36, "clock t0");
	rq.tv_sec = 0;
	rq.tv_nsec = 2000000; /* 2 ms */
	if (nanosleep(&rq, NULL) != 0)
		return fail(37, "nanosleep");
	if (clock_gettime(CLOCK_MONOTONIC, &t1) != 0)
		return fail(38, "clock t1");
	if (((int64_t)(t1.tv_sec - t0.tv_sec) * 1000000000LL + (t1.tv_nsec - t0.tv_nsec)) < 1000000LL)
		return fail(39, "nanosleep duration");

	memset(&sa, 0, sizeof sa);
	sa.sa_handler = on_usr1;
	sigemptyset(&sa.sa_mask);
	if (sigaction(SIGUSR1, &sa, NULL) != 0)
		return fail(40, "sigaction usr1");
	sigemptyset(&set);
	sigaddset(&set, SIGUSR1);
	if (sigprocmask(SIG_BLOCK, &set, &oldset) != 0)
		return fail(41, "sigprocmask block");
	raise(SIGUSR1);
	if (got_usr1 != 0)
		return fail(42, "signal delivered while blocked");
	if (sigprocmask(SIG_UNBLOCK, &set, NULL) != 0)
		return fail(43, "sigprocmask unblock");
	if (got_usr1 != SIGUSR1)
		return fail(44, "signal not delivered on unblock");

	memset(&sa, 0, sizeof sa);
	sa.sa_sigaction = on_usr2_info;
	sa.sa_flags = SA_SIGINFO;
	sigemptyset(&sa.sa_mask);
	if (sigaction(SIGUSR2, &sa, NULL) != 0)
		return fail(45, "sigaction SA_SIGINFO");
	{
		/* the layout the runtime fills (tools/ctil/resolute/unix/unix.c, cbc_on_siginfo) */
		static siginfo_t si;
		if (sizeof si != 128 || (char *)&si.si_code - (char *)&si != 8 || (char *)&si.si_addr - (char *)&si != 16)
			return fail(45, "siginfo_t layout");
	}
	raise(SIGUSR2);
	if (got_usr2 != SIGUSR2 || got_si_signo != SIGUSR2)
		return fail(46, "SA_SIGINFO handler");

	/* ---- B5: ioctl + syscall ---- */
	if (pipe(pfd) != 0)
		return fail(47, "pipe");
	if (write(pfd[1], "hello", 5) != 5)
		return fail(48, "pipe write");
	if (ioctl(pfd[0], FIONREAD, &avail) != 0 || avail != 5)
		return fail(49, "ioctl FIONREAD");
	close(pfd[0]);
	close(pfd[1]);

	if (syscall(SYS_gettid) <= 0)
		return fail(50, "syscall SYS_gettid");

	/* the user the kernel gave the program at its start (AT_UID; 0 is root's, or a host that gives none) */
	if (getuid() == (uid_t)-1 || (getauxval(11) != 0 && getauxval(11) != getuid()))
		return fail(55, "getuid");

	/* a lock is its opener's: a second opener of the file has to wait for it */
	{
		char lock[512];
		int a, b;

		snprintf(lock, sizeof lock, "%s/lock", argv[1]);
		a = open(lock, O_CREAT | O_RDWR, 0600);
		b = a < 0 ? -1 : open(lock, O_RDWR);
		if (a < 0 || b < 0)
			return fail(51, "flock: the file");
		if (flock(a, LOCK_EX) != 0)
			return fail(52, "flock LOCK_EX");
		errno = 0;
		if (flock(b, LOCK_EX | LOCK_NB) != -1 || errno != EWOULDBLOCK)
			return fail(53, "flock LOCK_NB, held by another");
		if (flock(a, LOCK_UN) != 0 || flock(b, LOCK_EX | LOCK_NB) != 0)
			return fail(54, "flock LOCK_UN, then the other's");
		if (fchmod(a, 0640) != 0 || lstat(lock, &st) != 0 || (st.st_mode & 07777) != 0640)
			return fail(58, "fchmod");
		close(a);
		errno = 0;
		if (fchmod(a, 0600) != -1 || errno != EBADF)
			return fail(59, "fchmod of a closed file");
		close(b);
		unlink(lock);
	}

	/* a child in a group of its own is reached by the group's number */
	{
		int st = 0;
		pid_t kid = fork();

		if (kid == 0)
			for (;;)
				pause();
		if (kid < 0 || setpgid(kid, kid) != 0)
			return fail(56, "setpgid");
		if (kill(-kid, SIGKILL) != 0 || waitpid(kid, &st, 0) != kid || !WIFSIGNALED(st) || WTERMSIG(st) != SIGKILL)
			return fail(57, "the group's signal");
	}

	puts("sys_ext ok");
	return 0;
}
