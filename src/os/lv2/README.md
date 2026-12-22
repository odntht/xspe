<!-- SPDX-License-Identifier: GPL-3.0-or-later -->
# `src/os/lv2`: LV2's calls

LV2 is the PS3's kernel (GameOS). xspe is on both sides of it: the PS3 machine answers its system calls for a guest
([src/sys/ps3/lv2](../../sys/ps3/lv2/README.md)), and a kit built with `XSPE_PLATFORM=lv2` makes them
([docs/ps3-host.md](../../../docs/ps3-host.md)). A call is declared here once, for both.

- `svc.lisp`: the calls, one `defsvc-decl` each: number, name, result and arguments. The form is that of
  [`src/os/svcdef.lisp`](../svcdef.lisp), which Horizon's table uses too.
- `struct.lisp`: the structs of those calls that both sides use.
- `host.lisp`: host functions of a kit on LV2, in Lisp over the calls (`lv2-call`, which reads a call's declaration): a
  host layer ([docs/ctil.md](../../../docs/ctil.md#resolutes)). The host files, and what a menu needs: a folder's names, a
  file written, another program started. `-DXSPE_LV2_LISP_HOST=ON` puts them in the place of the C ones, where there are
  any. It is off by default until more of the host is in it; a console has read a cartridge through them. `lv2_files` and
  `lv2_files_lisp` (`tests/lv2`) hold both to the same answers, on the guest's kernel.
- The bodies stay with the guest's kernel: `(deflv2 "sys_fs_read" body...)`.
- The kit's C has a header made from the same declarations. A call that is not
  declared does not compile, nor one with another number of arguments.
- No guest ISA is needed: an argument's register follows from its place (r3 to r10).

All the calls that a kit makes are here. One that only a guest makes has its number and arguments in its `deflv2`.
