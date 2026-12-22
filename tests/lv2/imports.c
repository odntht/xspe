/* imports.c - declarations for the test of the import table (tools/lv2/lv2imp.lisp): never compiled.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
LV2_PRX(int32_t, cellPadInit, uint32_t max_connect);
LV2_PRX(int32_t, cellVideoOutGetState, uint32_t output, uint32_t device, uint32_t state);
LV2_PRX(int32_t, cellPadEnd, void);
/* declared again, as another file may: one import */
LV2_PRX(int32_t, cellPadInit, uint32_t max_connect);
