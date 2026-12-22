/* ctil: where this build's tree has the Lisp files ctil loads first (the prelude, the symbols' file).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each path in a field of a fixed length, in a file of its own: the only bytes of the binary that say
 * where it was built, at the same place in the binaries of two trees built the same. The digest of the
 * binary leaves them out (digest.c, ctil_self_digest), so both are the same ctil to a cache; the files'
 * bytes are inputs as loads.
 *
 * And ctil's identity from its sources (cmake/ctilid.cmake), here because each program has this file of its own;
 * empty in a build that makes none (tools/gui/Makefile): the binary's digest stands in for it.
 */
#include "lisp.h"
#ifdef CTIL_HAVE_ID
#include "ctilid.h"
#else
#define CTIL_SOURCES_ID ""
#endif

typedef char ctil_prelude_path_fits[sizeof(CTIL_PRELUDE) <= CTIL_LISP_PATH_MAX ? 1 : -1];
typedef char ctil_clsyms_path_fits[sizeof(CTIL_CLSYMS) <= CTIL_LISP_PATH_MAX ? 1 : -1];
const char ctil_lisp_paths[2][CTIL_LISP_PATH_MAX] = {CTIL_PRELUDE, CTIL_CLSYMS};
const char ctil_sources_id[] = CTIL_SOURCES_ID;
