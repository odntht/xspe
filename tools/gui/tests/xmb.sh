#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# xmb.sh XMB: the cross-bar GUI driven by keys and presses with SDL's offscreen driver, on the tree of the tests
# (tests/tree), with kits that are shell scripts and games that are empty files. Each case prints what the screen
# shows (xmb --dump). make check-xmb compares the output with tests/xmb.txt. The user's display is not used.
set -e
XMB=$1
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/xmb-test.XXXXXX")
trap 'rm -rf "$work"' EXIT INT TERM
cp -R "$here/tree" "$work/tree"
tree=$work/tree

# a kit: a script that says its arguments; its build folder has the switches of a build (gen/build.lisp)
kit() {
	d=$tree/build-kit/$1.$3
	mkdir -p "$d/gen"
	printf '#!/bin/sh\necho "kit: $*"\n' > "$d/kit.$1.$2.$3"
	chmod +x "$d/kit.$1.$2.$3"
	printf '(build :features (:%s))\n' "$3" > "$d/gen/build.lisp"
}
kit ps1 r3000 hle
kit xpsh266 pentium2 lle

mkdir -p "$work/g1" "$work/g2/sub"
: > "$work/g1/Alpha.cue"
: > "$work/g1/Beta.iso"
: > "$work/g2/sub/Gamma.gba"
: > "$work/g2/Delta.z64"

# run NAME [ARG...]: one case, its own configuration file (tests/xmb.txt names the case)
run() {
	name=$1
	shift
	echo "== $name"
	SDL_VIDEODRIVER=offscreen "$XMB" --src "$tree" --conf "${conf:-$work/$name.cfg}" --dump "$work/$name.txt" \
		--wait 0 "$@" 2>&1 | sed "s|$work|WORK|g"
	# the sources' items say whether this program has libgit2 (Sources branch is there only with it): not the same
	# on each computer
	sed -e "s|$work|WORK|g" -e "/xspe sources = /d" -e "/item Sources branch = /d" "$work/$name.txt"
}

printf 'games=%s\n' "$work/g1" > "$work/start.cfg"
run start
printf 'games=%s\n' "$work/g1" > "$work/consoles.cfg"
run consoles --key right --more
printf 'games=%s\n' "$work/g1" > "$work/console.cfg"
run console --more --key right --key down --key enter

# a setting changes only after ENTER: Left and Right move, ENTER edits, ESC drops, ENTER keeps
S="--key right --key right --key right --key right --key right --key right --key right --key right --key right --key right"
for c in set_move set_editing set_drop set_keep set_cc flag_keep; do printf 'games=%s\njobs=4\n' "$work/g1" > "$work/$c.cfg"; done
run set_move $S --key right --key left --key right
run set_editing $S --key enter --key right --key right --key up
run set_drop $S --key enter --key right --key right --key esc
run set_keep $S --key enter --key right --key right --key enter --key down --key enter --key right --key enter
run set_cc $S --key down --key down --key enter --key right --key right --key enter
run flag_keep --more --key right --key down --key enter --key down --key down --key down --key right --key enter --key right --key enter

# the machines in the groups of their kinds (tests/tree/cmake/kinds.cmake), zz of a kind that it does not declare
R=
for n in 2 3 4 5; do R="$R --key right"; printf 'games=%s\n' "$work/g1" > "$work/group$n.cfg"; run group$n --more $R; done
printf 'games=%s\n' "$work/g1" > "$work/group_kind.cfg"
run group_kind --more $R --key right --key down

# more than one folder of games: their games in the folders' order, a folder moved, a folder removed
for c in folders folders_move folders_remove; do printf 'games.0=%s\ngames.1=%s\n' "$work/g1" "$work/g2" > "$work/$c.cfg"; done
run folders --key pgdn --key enter
run folders_move --key pgdn --key enter --key down --key enter --key enter
run folders_remove --key pgdn --key enter --key enter --key right --key right --key enter

# the look: the colours shown before ENTER keeps them, the background, a category moved, hidden, or not hidden; a
# job count of their own, as the Settings column they show would give this computer's CPUs (ncpu) otherwise
L="$S --key pgdn --key up --key enter"
for c in look_preview look_theme look_bg look_move look_hide look_nohide look_settings; do printf 'games.0=%s\njobs=4\n' "$work/g1" > "$work/$c.cfg"; done
run look_preview $L --key enter --key right
run look_theme $L --key enter --key right --key enter
run look_bg $L --key down --key enter --key right --key right --key enter
run look_move $L --key down --key down --key down --key down --key down --key down --key enter --key up --key up --key enter
run look_hide $L --key down --key down --key down --key down --key down --key enter --key right --key enter
run look_nohide $L --key down --key down --key down --key down --key down --key enter --key right --key esc
run look_settings $L --key pgdn --key pgdn --key enter --key right --key enter

# the disks of a computer: an overlay with changes, one with none, an image written in place, a file that is no
# overlay; a disk marked to commit, then the run with --commit NAME after IMAGE
mkdir -p "$work/d"
# (a mark to commit names the image with its size and time: 2000-01-01 00:00 UTC, 946684800 seconds)
image() { : > "$1"; TZ=UTC touch -t 200001010000 "$1"; }
# the settings file as a case leaves it, and what may be left beside it
kept() { echo "file: $(sed "s|$work|WORK|g" "${conf:-$work/$1.cfg}" | sort | tr '\n' ' ')"; ls "$(dirname "${conf:-$work/$1.cfg}")" | grep "$1.*new" || :; }
for i in win data raw bad; do image "$work/d/$i.img"; done
xov() { printf 'XSPEXOV1'; head -c 24 /dev/zero; printf "$1"; head -c 31 /dev/zero; } # BLOCKS (one byte) at 32
xov '\014' > "$work/d/win.img.xov"
xov '\000' > "$work/d/data.img.xov"
printf 'not an overlay' > "$work/d/bad.img.xov"
disks() {
	printf 'opt.xpsh266.lle.--hda=%s\nopt.xpsh266.lle.--hdb=%s\nopt.xpsh266.lle.--hdc-rw=%s\nopt.xpsh266.lle.--hdd=%s\n' \
		"$work/d/win.img" "$work/d/data.img" "$work/d/raw.img" "$work/d/bad.img" > "$work/$1.cfg"
}
D="--screen console --machine xpsh266 --mode lle"
disks disks; run disks $D
disks disk_each; run disk_each $D --key down --key down --key down --key down --key down --key down --key down
disks disk_boot; run disk_boot $D --key down --key down --key down --key down --key enter --key right --key right --key right --key enter
disks disk_dialog; run disk_dialog $D --key down --key down --key down --key down --key down --key enter
disks disk_commit; run disk_commit $D --key down --key down --key down --key down --key down --key enter --key right --key enter --key up --key enter --key right --key right --key right --key enter
disks disk_rw; run disk_rw $D --key down --key down --key down --key down --key down --key down --key enter --key right --key enter
disks disk_remove; run disk_remove $D --key down --key down --key down --key down --key down --key down --key down --key down --key enter --key right --key right --key enter
disks disk_hda; run disk_hda $D --key down --key down --key down --key down --key down
disks disk_marked; run disk_marked $D --key down --key down --key down --key down --key down --key enter --key right --key enter
disks disk_bad; run disk_bad $D --key down --key down --key down --key down --key down --key down --key down --key down

# a disk marked to commit: the run gets --commit, and the next one does not. Marked, then another image chosen: no run
# commits anything, for the mark was for the first image. The same when the settings changed outside of the menu, and for
# a mark of before it named its file (=1, or the image alone). Each case starts twice: the second time nothing is left of the mark
T="$D --key down --key down --key down --key down --key down --key down --key down --key down"
one() { printf 'opt.xpsh266.lle.--hda=%s\nui.picker=builtin\n%s' "$work/d/$2.img" "$3" > "$work/$1.cfg"; }
S7="--key down --key down --key down --key down --key down --key down --key down"
G="--key enter --key right --key right --key right --key enter" # Start it, then the messages
R="$G --key esc --key left --key left --key left --key enter $S7 $G"
O="--key enter --key right --key enter --key enter --key enter --key down --key down --key down --key enter" # mark, another
one disk_mark win ''; run disk_mark $T --key enter --key right --key enter
one disk_mark_run win ''; run disk_mark_run $T --key enter --key right --key enter --key up $R
one disk_mark_other win ''; run disk_mark_other $T $O --key down --key down --key down --key down --key down --key down \
	--key down --key down
one disk_mark_other_run win ''; run disk_mark_other_run $T $O $S7 $R
one disk_mark_emptied win "games.0=$work/d
"; run disk_mark_emptied $T --key enter --key right --key enter --key enter --key right --key right \
	--key right --key enter --key enter --key down --key down --key down --key down --key down --key down --key enter $S7 $R
one disk_mark_outside data "commit.xpsh266.lle.hda=0 946684800 $work/d/win.img
"; run disk_mark_outside $T --key up $R
one disk_mark_old win 'commit.xpsh266.lle.hda=1
'; run disk_mark_old $T --key up $R
one disk_mark_path win "commit.xpsh266.lle.hda=$work/d/win.img
"; run disk_mark_path $T --key up $R

# marked, and then another file under the image's name: one with another time, one with another size, a link that points
# elsewhere. The row says so, no run commits anything, and it can be marked again. A file with the same size and time stays
# marked. (The images are the tests' own, w.img with an overlay as win.img's)
xov '\014' > "$work/d/w.img.xov"
marked() { conf=; image "$work/d/w.img"; one "$1" w ''; run "$1" $T --save --key enter --key right --key enter > "$work/$1.out"
	grep "about:" "$work/$1.out" | sed "s/^/marked/"; conf=$work/$1.cfg; }
marked replaced_time; touch "$work/d/w.img"; run replaced_time_page $T
run replaced_time_run $T --save --key up $R; kept replaced_time
marked replaced_again; touch "$work/d/w.img"; run replaced_again_run $T --key enter --key right --key enter --key up $R
marked replaced_size; echo > "$work/d/w.img"; TZ=UTC touch -t 200001010000 "$work/d/w.img"; run replaced_size_run $T --key up $R
marked replaced_link; echo > "$work/d/other"; rm "$work/d/w.img"; ln -s other "$work/d/w.img"; run replaced_link_run $T --key up $R
rm "$work/d/w.img" "$work/d/other"
marked replaced_same; rm "$work/d/w.img"; image "$work/d/w.img"; run replaced_same_run $T --key up $R; conf=
# a used mark that is in the settings again (a power cut after the run took it out): the commit has changed the image since
marked replaced_used; cp "$conf" "$work/used"; run replaced_used_run $T --save --key up $G; kept replaced_used
touch "$work/d/w.img"; cp "$work/used" "$conf"; run replaced_used_again $T --save --key up $R; kept replaced_used; conf=
rm "$work/d/w.img" "$work/d/w.img.xov"

# a disk with both keys and two images (by hand, or by another menu), in both orders: the row, the
# mark and the run have --hda-rw's, and the other key goes, with a word in Messages
two() { printf '%s\n' "ui.picker=builtin" "$@" > "$work/$two_n.cfg"; }
RW="opt.xpsh266.lle.--hda-rw=$work/d/data.img"; RO="opt.xpsh266.lle.--hda=$work/d/win.img"; CO="commit.xpsh266.lle.hda=0 946684800 $work/d"
two_n=disk_two_page; two "$RO" "$RW" "$CO/win.img"; run disk_two_page $T
two_n=disk_two_run; two "$RO" "$RW" "$CO/win.img"; run disk_two_run $T --key up $R
two_n=disk_two_order; two "$RW" "$RO" "$CO/win.img"; run disk_two_order $T --key up $R
two_n=disk_two_marked; two "$RW" "$RO" "$CO/data.img"; run disk_two_marked $T --key up $R
two_n=disk_two_overlay; two "$RO" "$RW"; run disk_two_overlay $T --key enter --key right --key enter
two_n=disk_two_remove; two "$RO" "$RW" "$CO/data.img"; run disk_two_remove $T --key enter --key right --key right --key enter --key up $R

# the settings in their file (--save): kept, "Write in place" with one key of the disk, and what a file that can't be written
# does: it stays as it was, and a marked disk is not committed, for its mark would stay and commit it again. A file and a
# folder that can't be written, and the menu opened again; a full disk (the file beside the settings is /dev/full, which goes
# with the first try, so that the second start commits)
one save_mark win ''; run save_mark $T --save --key enter --key right --key enter; kept save_mark
one save_rw win ''; run save_rw $T --save --key enter --key right --key right --key enter; kept save_rw
mkdir "$work/tree/ro"; one tree/ro/save_ro win "$CO/win.img
"; conf=$work/tree/ro/save_ro.cfg; chmod 444 "$conf"; chmod 555 "$work/tree/ro"
run save_ro $T --save --key up $R; run save_ro_again $T --save --key up $G; kept save_ro; conf=; chmod 755 "$work/tree/ro"
one save_full win "$CO/win.img
"; ln -s /dev/full "$work/save_full.cfg.new"; run save_full $T --save --key up $R; kept save_full
one save_full_set win ''; ln -s /dev/full "$work/save_full_set.cfg.new"
run save_full_set $T --save --key enter --key right --key enter; kept save_full_set

# the settings changed by another program while the menu is open: the emulator of this case does it. A setting changed here after
# that keeps what the other one did, and the folder that it added is in the list. In the second case both change the same one
other() { printf '#!/bin/sh\necho "kit: $*"\ncat > "%s" <<X\n%s\nX\n' "$work/$1.cfg" "$2" > "$other_kit"; }
other_kit=$tree/build-kit/xpsh266.lle/kit.xpsh266.pentium2.lle; cp "$other_kit" "$work/kit"
mkdir -p "$work/tree/d2"; : > "$work/tree/d2/Epsilon.gba"
J="--key up --key enter --key right --key right --key right --key right --key enter --key right --key enter" # Start it, then the jobs
one other_changes win "games.0=$work/g1
jobs=4
ui.theme=Forest
opt.ps1.hle.--bios=/a/bios.bin
"; other other_changes "opt.xpsh266.lle.--hda=$work/d/win.img
ui.picker=builtin
games.0=$work/g1
games.1=$work/tree/d2
jobs=4
ui.theme=Sunset"
run other_changes $T --save $J --key home --key left --key left --key left --key left --key left --key left --key left --key left \
	--key left; kept other_changes
one other_same win 'jobs=4
'; other other_same "opt.xpsh266.lle.--hda=$work/d/data.img
ui.picker=builtin
jobs=9"
run other_same $T --save $J; kept other_same
# a file that is emptied, cut or damaged is nobody's change: what the menu holds is kept, Messages say so, and what is left of the
# file is beside it. A file where there was none at the start: all that is in it is kept
for c in emptied cut zero; do one other_$c win 'jobs=4
ui.theme=Forest
opt.ps1.hle.--bios=/a/bios.bin
'; done
breaks() { printf '#!/bin/sh\necho "kit: $*"\n%s\n' "$1" > "$other_kit"; }
was() { if [ -e "$work/$1.cfg.was" ]; then tr '\000\n' '0 ' < "$work/$1.cfg.was" | sed 's/^/was: /'; echo; else echo "was: none"; fi; }
Q="$J --key home --key left --key enter" # and then the messages
{ # (how long the paths are and how many CPUs there are is not the same on each computer)
breaks ": > '$work/other_emptied.cfg'"; run other_emptied $T --save $Q; kept other_emptied; was other_emptied
breaks "echo jobs=7 > '$work/other_cut.cfg'"; run other_cut $T --save $Q; kept other_cut; was other_cut
breaks "printf 'jobs=7\\nui.theme=Sunset\\n\\000\\000\\nopt.xpsh266.lle.--hda=/no/disk/of/that/name\\n' > '$work/other_zero.cfg'"
run other_zero $T --save $Q; kept other_zero; was other_zero
other other_first "games.0=$work/g1
ui.theme=Sunset"
run other_first $T --save $J; kept other_first
} | sed -e 's/it had [0-9]*/it had N/' -e 's/at once = [0-9]*/at once = N/' -e '/theme=Sunset/s/jobs=[0-9]* /jobs=N /'
cp "$work/kit" "$other_kit"

# the RAM from the board's table (its banks in the row's words) and the cards: changed after ENTER, given to the run
mem() { printf 'opt.xpsh266.lle.-m=24\n' > "$work/$1.cfg"; }
M4="$D --key down --key down --key down --key down"
mem mem_banks; run mem_banks $M4
mem mem_preview; run mem_preview $M4 --key enter --key right
mem mem_drop; run mem_drop $M4 --key enter --key right --key right --key esc
mem mem_own; run mem_own $M4 --key enter --key pgdn --key enter
mem mem_run; run mem_run $M4 --key enter --key right --key enter --key down --key enter --key right --key enter \
	--key down --key down --key enter --key right --key right --key right --key enter

# the user's own machine: the choices saved under a name of its own, shown under its machine, given to its run, removed
mem mine_save; run mine_save $M4 --key enter --key right --key enter --key down --key down --key down --key down --key down --key enter
mine() { printf 'opt.xpsh266.lle.-m=24\nmine.1=xpsh266\nmine.1.name=My XPS\nopt.xpsh266~1.lle.-m=48\nopt.xpsh266~1.lle.-device#ne2k=ne2k\n' > "$work/$1.cfg"; }
mine mine_list; run mine_list $D --key esc
mine mine_open; run mine_open $D --key esc --key down --key enter --key down --key down --key down --key down
mine mine_run; run mine_run $D --key esc --key down --key enter --key down --key down --key down --key down --key down --key down --key down --key enter --key right --key right --key right --key enter
mine mine_del; run mine_del $D --key esc --key down --key enter --key down --key down --key down --key down --key down --key down --key down --key down --key down --key enter

# Home and End: the first and the last item, row or button; the category of the last time (ui.cat)
printf 'games.0=%s\n' "$work/g1" > "$work/home_end.cfg"; run home_end --key end --key up --key home --key down --key end
printf 'games.0=%s\n' "$work/g1" > "$work/home_rows.cfg"; run home_rows $D --key end
printf 'games.0=%s\nui.cat=making\n' "$work/g1" > "$work/last_cat.cfg"; run last_cat

# File picker setting (ui.picker) and the built-in folder/file browser (PN_BROWSE)
printf 'games=%s\njobs=4\n' "$work/g1" > "$work/set_picker.cfg"
run set_picker $S --key down --key down --key down --key down --key enter --key right --key enter
printf 'games.0=%s\nui.picker=builtin\n' "$work/g1" > "$work/browse_open.cfg"
run browse_open --key pgdn --key enter --key down --key enter --key down --key enter
printf 'games.0=%s\nui.picker=builtin\n' "$work/g1" > "$work/browse_folder.cfg"
run browse_folder --key pgdn --key enter --key down --key enter --key down --key enter --key down --key down --key down --key down --key enter --key enter
printf 'games.0=%s\nui.picker=builtin\n' "$work/d" > "$work/browse_file.cfg"
run browse_file $D --key down --key down --key down --key down --key down --key down --key down --key down --key enter --key down --key enter
printf 'games.0=%s\nui.picker=builtin\n' "$work/g1" > "$work/browse_cancel.cfg"
run browse_cancel --key pgdn --key enter --key down --key enter --key esc
