/* hostvar_c.h - declarations for hostvar.lisp's C side.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef TEST_HOSTVAR_C_H
#define TEST_HOSTVAR_C_H

#include "ctilrt.h"
#ifdef CTIL_HOST_H
#include CTIL_HOST_H
#endif

void CTIL_N(host_probe_poke)(uint32_t delta, int32_t sig);
uint32_t CTIL_N(host_probe_check_from_c)(void);

#endif
