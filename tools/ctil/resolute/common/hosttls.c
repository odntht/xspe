/* hosttls.c - the thread-local variables that a kit shares with its runtime (DEFINE-HOST-VAR :TLS), for a kit.c of xcc's
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * xcc's thread-local objects are its image's own, so such a kit.c leaves these to the runtime and asks for each one's address
 * once a thread (tools/btil/src/lower.c, emit_host_tls_def). The kit's header has the definitions for this file alone.
 */
#define CTIL_HOST_TLS_HERE 1
#include CTIL_HOST_H
