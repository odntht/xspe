/* lv2.h - the lv2 resolute: the host interfaces on the PS3's GameOS, called with no SDK.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The interface is the one every resolute gives, the declarations of ../unix/unix.h, so a machine needs no change.
 * Guest memory is a window (CTIL_MEM_WINDOW) with RAM behind the parts the machine uses (CTIL_LV2_PARTS), as
 * cmake/lv2plat.cmake says. lv2sc.h has LV2's calls.
 */
#ifndef CTIL_LV2_H
#define CTIL_LV2_H

#include <stdint.h>

/* the software table of 4 KiB pages (unix.h) is off: a guest's aliased pages are refused by name, not looked for at
 * every access */
#if defined(CTIL_FORCE_SOFT_ALIAS) && CTIL_FORCE_SOFT_ALIAS
#error "the lv2 resolute has no software page table: CTIL_FORCE_SOFT_ALIAS is not for it"
#endif
#undef CTIL_SOFT_ALIAS
#define CTIL_SOFT_ALIAS 0

#include "unix.h"

#include "lv2sc.h"
#include "../window/window.h"

/* the kit's machine, which main (lv2.c) runs */
void CTIL_N(main)(void);

#endif
