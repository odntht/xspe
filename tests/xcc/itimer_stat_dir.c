/* SPDX-License-Identifier: GPL-3.0-or-later */
/* End-to-end B10 (sys 83 setitimer/getitimer + SIGALRM/SIGVTALRM/SIGPROF + CLOCK_PROCESS_CPUTIME_ID)
 * with pause (B4), and B11 (sys 26/35/36 stat nanoseconds + sys 27 readdir d_ino/d_type) verification under xcc -o. */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t alrm_hits;
static volatile sig_atomic_t vtalrm_hits;
static volatile sig_atomic_t prof_hits;

static void on_alrm(int s) { if (s == SIGALRM) alrm_hits++; }
static void on_vtalrm(int s) { if (s == SIGVTALRM) vtalrm_hits++; }
static void on_prof(int s) { if (s == SIGPROF) prof_hits++; }

static void fail(const char *what)
{
	fprintf(stderr, "FAIL: %s (errno=%d)\n", what, errno);
	exit(1);
}

static unsigned long spin_work(unsigned long n)
{
	volatile unsigned long acc = 1;
	unsigned long i;

	for (i = 0; i < n; i++)
		acc = acc * 1664525ul + 1013904223ul;
	return acc;
}

static void test_itimer(void)
{
	struct sigaction sa;
	struct itimerval it, old, zero;
	struct timespec c0, c1, slp;
	int tries;

	memset(&zero, 0, sizeof zero);

	/* invalid arguments */
	errno = 0;
	if (setitimer(99, &zero, NULL) != -1 || errno != EINVAL)
		fail("setitimer invalid which");
	memset(&it, 0, sizeof it);
	it.it_value.tv_usec = 1000000;
	errno = 0;
	if (setitimer(ITIMER_REAL, &it, NULL) != -1 || errno != EINVAL)
		fail("setitimer invalid tv_usec");

	/* ITIMER_REAL -> SIGALRM + getitimer + old value */
	memset(&sa, 0, sizeof sa);
	sa.sa_handler = on_alrm;
	sa.sa_flags = SA_RESTART;
	sigemptyset(&sa.sa_mask);
	if (sigaction(SIGALRM, &sa, NULL) != 0)
		fail("sigaction SIGALRM");
	memset(&it, 0, sizeof it);
	it.it_interval.tv_usec = 10000;
	it.it_value.tv_usec = 10000;
	if (setitimer(ITIMER_REAL, &it, NULL) != 0)
		fail("setitimer ITIMER_REAL arm");
	memset(&old, 0, sizeof old);
	if (getitimer(ITIMER_REAL, &old) != 0 || old.it_interval.tv_usec != 10000)
		fail("getitimer ITIMER_REAL");
	/* the timer goes on, so a signal that comes before the pause is followed by one that ends it */
	tries = alrm_hits;
	errno = 0;
	if (pause() != -1 || errno != EINTR || alrm_hits == tries)
		fail("pause");
	for (tries = 0; tries < 200 && alrm_hits < 1; tries++) {
		slp.tv_sec = 0;
		slp.tv_nsec = 5000000;
		nanosleep(&slp, NULL);
	}
	memset(&old, 0, sizeof old);
	if (setitimer(ITIMER_REAL, &zero, &old) != 0 || old.it_interval.tv_usec != 10000)
		fail("setitimer ITIMER_REAL disarm");
	if (alrm_hits < 1)
		fail("SIGALRM not delivered");

	/* ITIMER_PROF -> SIGPROF + CLOCK_PROCESS_CPUTIME_ID (ctil --profile pattern) */
	memset(&sa, 0, sizeof sa);
	sa.sa_handler = on_prof;
	sa.sa_flags = SA_RESTART;
	sigemptyset(&sa.sa_mask);
	if (sigaction(SIGPROF, &sa, NULL) != 0)
		fail("sigaction SIGPROF");
	if (clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &c0) != 0)
		fail("clock_gettime CLOCK_PROCESS_CPUTIME_ID start");
	memset(&it, 0, sizeof it);
	it.it_interval.tv_usec = 2000;
	it.it_value.tv_usec = 2000;
	if (setitimer(ITIMER_PROF, &it, NULL) != 0)
		fail("setitimer ITIMER_PROF arm");
	for (tries = 0; tries < 4000 && prof_hits < 2; tries++)
		(void)spin_work(50000ul);
	memset(&old, 0, sizeof old);
	if (setitimer(ITIMER_PROF, &zero, &old) != 0 || old.it_interval.tv_usec == 0)
		fail("setitimer ITIMER_PROF disarm");
	if (clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &c1) != 0)
		fail("clock_gettime CLOCK_PROCESS_CPUTIME_ID end");
	if (prof_hits < 2)
		fail("SIGPROF not delivered");
	if (c1.tv_sec < c0.tv_sec || (c1.tv_sec == c0.tv_sec && c1.tv_nsec <= c0.tv_nsec))
		fail("CLOCK_PROCESS_CPUTIME_ID did not advance");

	/* ITIMER_VIRTUAL -> SIGVTALRM */
	memset(&sa, 0, sizeof sa);
	sa.sa_handler = on_vtalrm;
	sa.sa_flags = SA_RESTART;
	sigemptyset(&sa.sa_mask);
	if (sigaction(SIGVTALRM, &sa, NULL) != 0)
		fail("sigaction SIGVTALRM");
	memset(&it, 0, sizeof it);
	it.it_interval.tv_usec = 2000;
	it.it_value.tv_usec = 2000;
	if (setitimer(ITIMER_VIRTUAL, &it, NULL) != 0)
		fail("setitimer ITIMER_VIRTUAL arm");
	for (tries = 0; tries < 4000 && vtalrm_hits < 1; tries++)
		(void)spin_work(50000ul);
	if (setitimer(ITIMER_VIRTUAL, &zero, NULL) != 0)
		fail("setitimer ITIMER_VIRTUAL disarm");
	if (vtalrm_hits < 1)
		fail("SIGVTALRM not delivered");
}

static void test_stat_and_dir(const char *dir)
{
	char reg_p[512], sub_p[512], lnk_p[512];
	struct timespec ts[2];
	struct stat st_reg, st_f, st_l, st_sub, st_lnk;
	DIR *d;
	struct dirent *e;
	int fd, got_reg = 0, got_sub = 0, got_lnk = 0;

	snprintf(reg_p, sizeof reg_p, "%s/reg.txt", dir);
	snprintf(sub_p, sizeof sub_p, "%s/sub", dir);
	snprintf(lnk_p, sizeof lnk_p, "%s/lnk", dir);

	/* B11: sub-second nanoseconds through stat, fstat, lstat */
	ts[0].tv_sec = 1700000123;
	ts[0].tv_nsec = 123456000;
	ts[1].tv_sec = 1700000456;
	ts[1].tv_nsec = 654321000;
	if (utimensat(AT_FDCWD, reg_p, ts, 0) != 0)
		fail("utimensat reg.txt");
	if (stat(reg_p, &st_reg) != 0)
		fail("stat reg.txt");
	if (st_reg.st_atim.tv_sec != 1700000123 || st_reg.st_atim.tv_nsec != 123456000)
		fail("stat st_atim nanoseconds");
	if (st_reg.st_mtim.tv_sec != 1700000456 || st_reg.st_mtim.tv_nsec != 654321000)
		fail("stat st_mtim nanoseconds");
	if (st_reg.st_ctim.tv_nsec < 0 || st_reg.st_ctim.tv_nsec >= 1000000000)
		fail("stat st_ctim nanoseconds range");
	if (st_reg.st_ino == 0)
		fail("stat st_ino zero");

	fd = open(reg_p, O_RDONLY);
	if (fd < 0)
		fail("open reg.txt");
	if (fstat(fd, &st_f) != 0)
		fail("fstat reg.txt");
	close(fd);
	if (st_f.st_atim.tv_nsec != 123456000 || st_f.st_mtim.tv_nsec != 654321000 || st_f.st_ino != st_reg.st_ino)
		fail("fstat nanoseconds/ino mismatch");

	if (lstat(reg_p, &st_l) != 0 || st_l.st_mtim.tv_nsec != 654321000)
		fail("lstat reg.txt nanoseconds");
	if (lstat(sub_p, &st_sub) != 0 || !S_ISDIR(st_sub.st_mode) || st_sub.st_ino == 0)
		fail("lstat sub");
	if (lstat(lnk_p, &st_lnk) != 0 || !S_ISLNK(st_lnk.st_mode) || st_lnk.st_ino == 0)
		fail("lstat lnk");

	/* B11: readdir d_ino and d_type */
	d = opendir(dir);
	if (!d)
		fail("opendir");
	while ((e = readdir(d)) != NULL) {
		if (strcmp(e->d_name, "reg.txt") == 0) {
			if (e->d_ino != st_reg.st_ino || e->d_ino == 0)
				fail("readdir reg.txt d_ino");
			if (e->d_type != DT_REG)
				fail("readdir reg.txt d_type");
			got_reg = 1;
		} else if (strcmp(e->d_name, "sub") == 0) {
			if (e->d_ino != st_sub.st_ino || e->d_ino == 0)
				fail("readdir sub d_ino");
			if (e->d_type != DT_DIR)
				fail("readdir sub d_type");
			got_sub = 1;
		} else if (strcmp(e->d_name, "lnk") == 0) {
			if (e->d_ino != st_lnk.st_ino || e->d_ino == 0)
				fail("readdir lnk d_ino");
			if (e->d_type != DT_LNK)
				fail("readdir lnk d_type");
			got_lnk = 1;
		}
	}
	closedir(d);
	if (!got_reg || !got_sub || !got_lnk)
		fail("readdir missing entries");
}

int main(int argc, char **argv)
{
	if (argc != 2)
		return 2;
	test_itimer();
	test_stat_and_dir(argv[1]);
	puts("itimer_stat_dir ok");
	return 0;
}
