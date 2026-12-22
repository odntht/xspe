/* hostvar_c.c - C side reading and writing Lisp-declared DEFINE-HOST-VAR state directly.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "hostvar_c.h"

#if !defined(CTIL_HAVE_HOST_VAR_PROBE_REC) || !defined(CTIL_HAVE_HOST_VAR_PROBE_SIG)
#error "CTIL_HOST_H did not export probe_rec and probe_sig"
#endif

void CTIL_N(host_probe_poke)(uint32_t delta, int32_t sig)
{
	CTIL_N(probe_rec).count += delta;
	CTIL_N(probe_rec).flag = 1;
	CTIL_N(probe_rec).total += (uint64_t)delta * 10u;
	CTIL_N(probe_sig) = sig;
}

uint32_t CTIL_N(host_probe_check_from_c)(void)
{
	return CTIL_N(probe_rec).count;
}
