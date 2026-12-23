/* SPDX-License-Identifier: GPL-3.0-or-later */
/* A host function with variable arguments (hostcall.cmake): the integers and pointers of the call are its signature; a
 * floating one (-DFLT) is refused, and so is a second call with others (-DTWO) */
long host_sys(long nr, ...);

int
main(void)
{
	char c = 1;
	long r = host_sys(3, c, "hi", 5ull);
#ifdef FLT
	r += host_sys(3, 1.0);
#endif
#ifdef TWO
	r += host_sys(3, 1);
#endif
	return (int)r;
}
