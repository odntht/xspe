/* lv2prx.h - the firmware modules' functions, called by their names.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * LV2_PRX(type, name, arguments...); at the start of a line declares a function of a module and asks the build for
 * its import: tools/lv2/lv2imp.lisp reads these lines and writes the stub and the table's entry (<build>/gen/
 * lv2imp.S). Integers alone, at most eight, a pointer as the 32-bit address the module takes (lv2_ptr); void where
 * the function has none.
 */
#ifndef CTIL_LV2PRX_H
#define CTIL_LV2PRX_H

#include "lv2core.h"
#include "lv2sc.h"

#define LV2_PRX(type, name, ...) type name(__VA_ARGS__)

/* LV2_PRX_CALL(WHAT, name, ...): the call, its failure said as LV2_CALL's (lv2core.h) -> the answer, 0 for none */
#define LV2_PRX_CALL(what, name, ...) lv2_answer(#name, 0, what, 0, name(__VA_ARGS__))

#endif
