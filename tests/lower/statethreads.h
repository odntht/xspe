/* statethreads.h - tests/lower/statethreads.lisp's test-only host function, declared before the generated C (it is
 * force-included in every file compiled, so it includes nothing: unix.c sets its feature macros first) */
#define STATETHREADS_TEST_CAT_(a, b) a##_##b
#define STATETHREADS_TEST_CAT(a, b) STATETHREADS_TEST_CAT_(a, b)
void STATETHREADS_TEST_CAT(CTIL_PREFIX, host_test_statethreads)(void);
