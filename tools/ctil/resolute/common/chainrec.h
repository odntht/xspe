/* chainrec.h - where the fields of the record are that recompiled blocks get as their third argument. The emitters
 * (src/rec/emitx86.lisp, emita64.lisp, emitppc.lisp, emitrv64.lisp) write these offsets as numbers; the record itself is
 * HOST-CODE-CHAIN (src/hostisa/body.lisp), or a host's own struct where the kit's Lisp has none.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef CTIL_CHAINREC_H
#define CTIL_CHAINREC_H

#include <stddef.h>

/* the struct type T is laid out as the blocks' code takes it */
#define CTIL_CHAIN_LAYOUT(T)                                                                                           \
	_Static_assert(offsetof(T, total) == 0 && offsetof(T, left) == 4 && offsetof(T, last) == 8 &&                  \
			       offsetof(T, native) == 16 && offsetof(T, pending_cell) == 20 &&                         \
			       offsetof(T, pending_pc) == 24 && offsetof(T, pending_gen) == 32 &&                      \
			       offsetof(T, probed) == 36 && offsetof(T, inst) == 40 && offsetof(T, stamps) == 48,      \
		       "the chain record is not where the recompiled blocks' code looks for it")

#endif
