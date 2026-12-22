/* ebcdic_probe.h - runtime probe proving kit C literals are compiled as IBM-1047 EBCDIC.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef XSPE_EBCDIC_PROBE_H
#define XSPE_EBCDIC_PROBE_H
#include <stdint.h>
#include "ctilrt.h"

uint32_t CTIL_N(host_ebcdic_lit_byte)(uint32_t idx);
#endif
