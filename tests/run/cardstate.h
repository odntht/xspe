/* cardstate.h - the test-only host function of tests/sys/ps2/cardstate.lisp and the PS1's, declared before the
 * generated C (it is force-included in every file compiled, so it includes nothing: unix.c sets its macros first) */
#define CARDSTATE_CAT_(a, b) a##_##b
#define CARDSTATE_CAT(a, b) CARDSTATE_CAT_(a, b)
void CARDSTATE_CAT(CTIL_PREFIX, host_test_cardstate)(unsigned machine, unsigned what);
