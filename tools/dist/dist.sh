#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# dist.sh - the archive of xspe for one platform. .github/workflows/dist.yml runs it for each platform; a person
# can run it too. The archive holds, at its top and nothing else:
#
#   xcc       tools/xcc, the C compiler to the C bitcode, built for the platform (xcc.exe on Windows, XCC.EXE on DOS)
#   cbcaot, cbcaot_exe, libc   (linux-x86_64; cbcaot_a64, cbcaot_exe_a64, libcbcaot_lib_a64.so, libc on
#             linux-arm64; cbcaot/cbcaot_a64, cbcaot_exe/cbcaot_exe_a64, libcbcaot_lib.dylib, libc on
#             macos-x86_64/macos-arm64; cbcaot.exe, cbcaot_exe_win64.exe, libc on windows-x86_64; cbcaot_a64.exe,
#             cbcaot_exe_winarm64.exe, libc on windows-arm64) xcc's link: tools/cbcaot, its runtime and xcc's
#             C library, so that xspe makes a kit with xcc where no system C compiler is
#   xspe      the GUI: xmb on Linux/macOS/Windows (xspe.exe on Windows), xspe.apk on Android, xspe.app on iOS,
#             XSPE.EXE (xmb on the VGA, flat look) and XSPE.COM (32-bit DOS kit loader) on MS-DOS
#   src/      the source of the commit (git archive): bundled by default only on targets without libgit2 (dos-*),
#             or when -S / --bundle-src is passed; libgit2-enabled GUIs clone and update src/ on demand
#   LICENSE   COPYING, GPL-3.0-or-later
#   README    how to start xspe, what xcc is for, where the source is
#
# usage: dist.sh [-t TARGET] [-o OUT] [-w WORK] [-j JOBS] [-r REV] [-x XCCDIR] [-S|--bundle-src] [--system-deps]
#                [--android-package ID]
#
#   -t TARGET      linux-x86_64 linux-arm64 linux-i686 linux-armhf linux-armel linux-riscv64 linux-ppc64le
#                  linux-ppc64 linux-ppc linux-s390x linux-loongarch64 linux-mips64el linux-mipsel linux-sparc64
#                  linux-alpha linux-hppa linux-m68k linux-sh4 linux-ia64
#                  windows-x86_64 windows-x86 windows-arm64 windows-arm
#                  dos-i486
#                  macos-x86_64 macos-arm64
#                  android-x86_64 android-arm64 android-arm android-x86
#                  ios-x86_64 (the simulator) ios-arm64; default: this machine's
#   -o OUT         the folder for the archive (./dist)
#   -w WORK        the work folder (a new one under TMPDIR, removed at the end)
#   -j JOBS        jobs for make and for the dependencies' builds (2)
#   -r REV         the commit (HEAD)
#   -x XCCDIR      keep the built xcc in XCCDIR, and use it again while its sources, compiler and flags are the
#                  same (XCCDIR/xcc.stamp holds them)
#   -S, --bundle-src  include src/ (git archive) in the archive even when the GUI has libgit2 auto-clone
#   --android-package ID  the APK's package (dev.xspe.gui): another one installs beside the app, for a test, and is
#                  debuggable (adb's run-as runs its programs as the app)
#   --system-deps  SDL 3, FreeType and libgit2 from this machine's pkg-config, not the pinned sources (Linux and
#                  macOS, the target this machine's own)
#
# The pins are cpmfile.json's: sdl3, freetype, libgit2, mbedtls, android-ndk, android-build-tools, android-platform,
# llvm-mingw, djgpp, and ia64-{gcc,libc,libc-dev,linux-headers}. They go to the package cache (CPM_SOURCE_CACHE, else
# <source>/.cache/cpm), checked by SHA-512 (tools/dist/fetch.cmake). It needs cmake, git, make, pkg-config, tar
# and a C compiler; zip for the zip archives; for Android also javac, java, keytool and unzip; for macOS and iOS
# Xcode; for linux-ia64 also ar and python3.
#
# The environment: CC (the C compiler of a native Linux or macOS target, cc), CC_FOR_BUILD or HOSTCC (the compiler
# of this machine for the GUI's ctil0, which runs during the build; else cc, gcc or clang on the PATH), XCC_CFLAGS
# (xcc's optimisation, -O2),
# LLVM_MINGW (unpacked llvm-mingw prefix for Windows targets, else pinned), DJGPP (path to i586-pc-msdosdjgpp-gcc
# for dos-i486, else pinned), DOSLOAD_CC and DOSLOAD_LLD (clang and ld.lld for XSPE.COM, else PATH or llvm-mingw),
# ANDROID_NDK, ANDROID_BUILD_TOOLS, ANDROID_JAR (else the pins, on a Linux x86-64 machine), DIST_KEYSTORE and
# DIST_KEYPASS (the APK's key; else a new key in WORK, with a warning), DIST_IOS_IDENTITY (codesign's identity
# for an iOS device; else an ad-hoc signature, with a warning).
#
# Refused, by name, with status 3: macOS and iOS targets off macOS, Linux targets off Linux, Windows/DOS cross
# targets off Linux x86-64 without an explicit toolchain override.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
target='' out=$PWD/dist work='' jobs=2 rev=HEAD xccdir='' sysdeps=0 keepwork=0 bundle_src='' apkid=dev.xspe.gui

die() {
	echo "dist.sh: $*" >&2
	exit 1
}
usage() {
	sed -n '/^# usage:/,/^#   --system-deps/p' "$0" | sed 's/^# \{0,1\}//' >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case $1 in
	-t) target=${2:?}; shift 2 ;;
	-o) out=${2:?}; shift 2 ;;
	-w) work=${2:?}; keepwork=1; shift 2 ;;
	-j) jobs=${2:?}; shift 2 ;;
	-r) rev=${2:?}; shift 2 ;;
	-x) xccdir=${2:?}; shift 2 ;;
	-S | --bundle-src) bundle_src=1; shift ;;
	--system-deps) sysdeps=1; shift ;;
	--android-package) apkid=${2:?}; shift 2 ;;
	-h | --help) usage ;;
	*) echo "dist.sh: $1: not an option" >&2; usage ;;
	esac
done

# ---- the target ----

host_os=$(uname -s)
case $(uname -m) in
x86_64 | amd64) host_arch=x86_64 ;;
aarch64 | arm64) host_arch=arm64 ;;
*) host_arch=$(uname -m) ;;
esac
case $host_os in
Linux) host=linux-$host_arch ;;
Darwin) host=macos-$host_arch ;;
*) host=unknown-$host_arch ;;
esac
[ -n "$target" ] || target=$host
os=${target%-*} arch=${target#*-}
case $os-$arch in
linux-x86_64 | linux-arm64 | linux-i686 | linux-armhf | linux-armel | linux-riscv64 | linux-ppc64le | \
	linux-ppc64 | linux-ppc | linux-s390x | linux-loongarch64 | linux-mips64el | linux-mipsel | \
	linux-sparc64 | linux-alpha | linux-hppa | linux-m68k | linux-sh4 | linux-ia64 | \
	windows-x86_64 | windows-x86 | windows-arm64 | windows-arm | \
	dos-i486 | \
	macos-x86_64 | macos-arm64 | \
	android-x86_64 | android-arm64 | android-arm | android-x86 | \
	ios-x86_64 | ios-arm64) ;;
*) die "$target: not a target (dist.sh -h)" ;;
esac

refuse() {
	echo "dist.sh: $target: refused: $*" >&2
	exit 3
}
case $os in
linux)
	[ "$host_os" = Linux ] || refuse "a Linux archive is built on Linux (this machine is $host_os)"
	;;
windows)
	if [ -z "${LLVM_MINGW:-}" ] && [ "$host" != linux-x86_64 ]; then
		refuse "the pinned llvm-mingw toolchain is Linux x86-64's; set LLVM_MINGW on this machine ($host)"
	fi
	;;
dos)
	if [ -z "${DJGPP:-}" ] && [ "$host" != linux-x86_64 ]; then
		refuse "the pinned DJGPP toolchain is Linux x86-64's; set DJGPP on this machine ($host)"
	fi
	;;
macos | ios)
	[ "$host_os" = Darwin ] || refuse "the $os archive is built on macOS, with Xcode (this machine is $host_os)"
	;;
esac
if [ $sysdeps = 1 ] && [ "$target" != "$host" ]; then
	die "--system-deps: only for this machine's own target ($host), not $target"
fi

# ---- the work folder ----

mkdir -p "$out"
out=$(cd "$out" && pwd)
if [ -z "$work" ]; then
	work=$(mktemp -d "${TMPDIR:-/tmp}/xspe-dist.XXXXXX")
fi
mkdir -p "$work"
work=$(cd "$work" && pwd)
[ $keepwork = 1 ] || trap 'rm -rf "$work"' EXIT
cache=${CPM_SOURCE_CACHE:-$root/.cache/cpm}

fetch() { # fetch KEY -> the path of the pinned file
	cmake -DJSON="$root/cpmfile.json" -DKEY="$1" -DCACHE="$cache" -P "$here/fetch.cmake"
}
pinned() { # pinned KEY FIELD -> the field of cpmfile.json's entry
	cmake -DJSON="$root/cpmfile.json" -DKEY="$1" -DFIELD="$2" -P "$here/pin.cmake"
}
unpack_zip() { # unpack_zip KEY DIR -> DIR/<the zip's top folder>
	if [ ! -f "$2/.done" ]; then
		rm -rf "$2"
		mkdir -p "$2"
		unzip -q "$(fetch "$1")" -d "$2"
		touch "$2/.done"
	fi
	for d in "$2"/*/; do printf '%s\n' "${d%/}"; break; done
}
unpack_tar() { # unpack_tar KEY DIR -> DIR/<the archive's top folder>
	if [ ! -f "$2/.done" ]; then
		rm -rf "$2"
		mkdir -p "$2"
		tar -xf "$(fetch "$1")" -C "$2"
		touch "$2/.done"
	fi
	for d in "$2"/*/; do printf '%s\n' "${d%/}"; break; done
}

full=$(git -c safe.directory="$root" -C "$root" rev-parse --verify "$rev^{commit}") || die "$rev: not a commit"
short=$(printf %.12s "$full")
echo "dist.sh: $target, commit $full"

# default src/ bundling: off when the GUI ships with libgit2 auto-clone, on for MS-DOS (or when --system-deps
# lacks libgit2)
have_libgit2=0
if [ "$os" != dos ]; then
	if [ $sysdeps = 1 ]; then
		if pkg-config --exists libgit2; then
			have_libgit2=1
		else
			echo "dist.sh: note: --system-deps has no libgit2; bundling src/ in the archive" >&2
		fi
	else
		have_libgit2=1
	fi
fi
if [ -z "$bundle_src" ]; then
	if [ $have_libgit2 = 1 ]; then
		bundle_src=0
	else
		bundle_src=1
	fi
fi

# the commit's tree: always unpacked into $tree to build from; also into $stage/src when bundling src/
git -c safe.directory="$root" -C "$root" archive --format=tar "$full" >"$work/src.tar"
tree=$work/tree
stage=$work/stage
rm -rf "$tree" "$stage"
mkdir -p "$tree" "$stage"
tar -xf "$work/src.tar" -C "$tree"
if [ "$bundle_src" = 1 ]; then
	mkdir -p "$stage/src"
	if [ "$os" = dos ]; then
		# DOS's editors and tools want CRLF: the bundled src/ is the commit's text files with CRLF ends (git's own
		# text detection, so binary files are untouched); $tree, which the build reads, keeps LF
		git -c safe.directory="$root" -c core.autocrlf=true -C "$root" archive --format=tar "$full" |
			tar -xf - -C "$stage/src"
	else
		tar -xf "$work/src.tar" -C "$stage/src"
	fi
fi
rm -f "$work/src.tar"

# ---- the toolchain of the target ----

gen=''
if command -v ninja >/dev/null 2>&1; then gen='-G Ninja'; fi
cmake_args=''
sdl_extra=''
linux_cross=0
exe=''
xcc_extra_flags=''
# Android: API 28, the first whose bionic has glob and globfree (tools/gui/cmk.c; glob.h of NDK r30 [NDK-R30])
min_ios=15.0 min_macos=11.0 api=28

case $os in
linux)
	if [ "$arch" = "$host_arch" ]; then
		cc=${CC:-cc}
	else
		linux_cross=1
		# Cross-compiled Linux builds resolve X11/Wayland headers from the build host (-idirafter /usr/include)
		# and dlopen libX11/libwayland-client at run time (SDL_X11_SHARED=ON, SDL_WAYLAND_SHARED=ON), so the
		# resulting binary links only libc and libm of the target architecture.
		sdl_extra="-DSDL_X11=ON -DSDL_X11_SHARED=ON -DSDL_WAYLAND=ON -DSDL_WAYLAND_SHARED=ON"
		sdl_extra="$sdl_extra -DSDL_WAYLAND_LIBDECOR=OFF -DSDL_AUDIO=OFF -DSDL_DBUS=OFF -DSDL_IBUS=OFF"
		sdl_extra="$sdl_extra -DSDL_LIBUDEV=OFF -DSDL_KMSDRM=OFF -DSDL_VULKAN=OFF -DSDL_OPENGL=OFF -DSDL_OPENGLES=OFF"
		tc=$work/toolchain.cmake
		if [ "$arch" = ia64 ]; then
			ia64_gcc_dir=$(unpack_tar ia64-gcc "$cache/ia64/gcc-$(pinned ia64-gcc version)")
			ia64_bin=$ia64_gcc_dir/ia64-linux/bin
			[ -x "$ia64_bin/ia64-linux-gcc" ] || die "linux-ia64: no ia64-linux-gcc in $ia64_bin"
			ia64_libc=$(fetch ia64-libc)
			ia64_libc_dev=$(fetch ia64-libc-dev)
			ia64_khdr=$(fetch ia64-linux-headers)
			sr=$work/ia64-sysroot
			rm -rf "$sr"
			mkdir -p "$sr"
			for deb in "$ia64_libc" "$ia64_libc_dev" "$ia64_khdr"; do
				d=$work/deb_tmp
				rm -rf "$d"
				mkdir -p "$d"
				(cd "$d" && ar x "$deb")
				for dt in "$d"/data.tar*; do
					tar -xf "$dt" -C "$sr"
				done
			done
			python3 - "$sr" <<'PYEOF'
import os, re, sys
sr = sys.argv[1]
for root, _, files in os.walk(sr):
    for f in files:
        fp = os.path.join(root, f)
        if os.path.islink(fp):
            tgt = os.readlink(fp)
            if tgt.startswith('/'):
                rel = os.path.relpath(sr + tgt, root)
                os.unlink(fp)
                os.symlink(rel, fp)
for fn in ('libc.so', 'libm.so', 'libpthread.so'):
    p = os.path.join(sr, 'usr/lib/ia64-linux-gnu', fn)
    if os.path.isfile(p) and not os.path.islink(p):
        t = open(p).read()
        t = re.sub(r'(?<![A-Za-z0-9_/-])(/usr/lib/|/lib/)', lambda m: sr + m.group(1), t)
        open(p, 'w').write(t)
PYEOF
			cc=$work/ia64-gcc
			cat >"$cc" <<EOW
#!/bin/sh
exec "$ia64_bin/ia64-linux-gcc" \\
  -B"$sr/usr/lib/ia64-linux-gnu" \\
  -L"$sr/usr/lib/ia64-linux-gnu" \\
  -L"$sr/lib/ia64-linux-gnu" \\
  -L"$sr/lib" \\
  -Wl,-rpath-link,"$sr/lib/ia64-linux-gnu" \\
  -Wl,-rpath-link,"$sr/usr/lib/ia64-linux-gnu" \\
  -Wl,-rpath-link,"$sr/lib" \\
  "\$@" \\
  -isystem "$sr/usr/include/ia64-linux-gnu" \\
  -isystem "$sr/usr/include"
EOW
			chmod +x "$cc"
			cat >"$tc" <<EOT
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR ia64)
set(CMAKE_C_COMPILER "$cc")
set(CMAKE_AR "$ia64_bin/ia64-linux-ar")
set(CMAKE_RANLIB "$ia64_bin/ia64-linux-ranlib")
# GCC 13 IA-64 hits an ICE in expand_expr_real_2 when vectorising stb_image at -O3
set(CMAKE_C_FLAGS_INIT "-idirafter /usr/include -fno-tree-vectorize -fno-tree-slp-vectorize")
set(CMAKE_C_FLAGS_RELEASE_INIT "-O2 -DNDEBUG")
EOT
		else
			case $arch in
			x86_64) triple=x86_64-linux-gnu cproc=x86_64 ;;
			arm64) triple=aarch64-linux-gnu cproc=aarch64 ;;
			i686) triple=i686-linux-gnu cproc=i686 ;;
			armhf) triple=arm-linux-gnueabihf cproc=arm ;;
			armel) triple=arm-linux-gnueabi cproc=arm ;;
			riscv64) triple=riscv64-linux-gnu cproc=riscv64 ;;
			ppc64le) triple=powerpc64le-linux-gnu cproc=ppc64le ;;
			ppc64) triple=powerpc64-linux-gnu cproc=ppc64 ;;
			ppc) triple=powerpc-linux-gnu cproc=ppc ;;
			s390x) triple=s390x-linux-gnu cproc=s390x ;;
			loongarch64) triple=loongarch64-linux-gnu cproc=loongarch64 ;;
			mips64el) triple=mips64el-linux-gnuabi64 cproc=mips64el ;;
			mipsel) triple=mipsel-linux-gnu cproc=mipsel ;;
			sparc64) triple=sparc64-linux-gnu cproc=sparc64 ;;
			alpha) triple=alpha-linux-gnu cproc=alpha ;;
			hppa) triple=hppa-linux-gnu cproc=hppa ;;
			m68k) triple=m68k-linux-gnu cproc=m68k ;;
			sh4) triple=sh4-linux-gnu cproc=sh4 ;;
			*) die "$target: no cross-compiler mapping" ;;
			esac
			cc=${CC:-$triple-gcc}
			command -v "$cc" >/dev/null 2>&1 || die "$target: cross-compiler $cc not found on PATH"
			ar_bin=$(command -v "$triple-ar" || echo ar)
			ranlib_bin=$(command -v "$triple-ranlib" || echo ranlib)
			cat >"$tc" <<EOT
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR $cproc)
set(CMAKE_C_COMPILER "$(command -v "$cc")")
set(CMAKE_AR "$ar_bin")
set(CMAKE_RANLIB "$ranlib_bin")
set(CMAKE_C_FLAGS_INIT "-idirafter /usr/include")
EOT
		fi
		cmake_args="-DCMAKE_TOOLCHAIN_FILE=$tc"
	fi
	;;
windows)
	exe=.exe
	case $arch in
	x86_64) triple=x86_64-w64-mingw32 cproc=x86_64 ;;
	x86) triple=i686-w64-mingw32 cproc=i686 ;;
	arm64) triple=aarch64-w64-mingw32 cproc=ARM64 ;;
	arm) triple=armv7-w64-mingw32 cproc=ARM ;;
	*) die "$target: unsupported Windows architecture" ;;
	esac
	if [ -z "${LLVM_MINGW:-}" ]; then
		LLVM_MINGW=$(unpack_tar llvm-mingw "$cache/llvmmingw/llvm-mingw-$(pinned llvm-mingw version)")
	fi
	lmbin=$LLVM_MINGW/bin
	[ -x "$lmbin/$triple-clang" ] || die "$target: no $triple-clang in $lmbin"
	cc="$lmbin/$triple-clang"
	tc=$work/toolchain.cmake
	cat >"$tc" <<EOT
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR $cproc)
set(CMAKE_C_COMPILER "$lmbin/$triple-clang")
set(CMAKE_CXX_COMPILER "$lmbin/$triple-clang++")
set(CMAKE_RC_COMPILER "$lmbin/$triple-windres")
set(CMAKE_AR "$lmbin/$triple-ar")
set(CMAKE_RANLIB "$lmbin/$triple-ranlib")
EOT
	cmake_args="-DCMAKE_TOOLCHAIN_FILE=$tc"
	;;
dos)
	exe=.EXE
	if [ -z "${DJGPP:-}" ]; then
		djgpp_dir=$(unpack_tar djgpp "$cache/djgpp/djgpp-$(pinned djgpp version)")
		DJGPP=$djgpp_dir/bin/i586-pc-msdosdjgpp-gcc
	fi
	[ -x "$DJGPP" ] || die "dos: no DJGPP compiler at $DJGPP"
	cc="$DJGPP"
	xcc_extra_flags="-U__STRICT_ANSI__ -march=i486"
	# XSPE.COM (tools/dosload) needs clang + a linker supporting OUTPUT_FORMAT("binary") (ld.bfd, or lld >= 19)
	dosload_cc=${DOSLOAD_CC:-}
	dosload_lld=${DOSLOAD_LLD:-}
	if [ -z "$dosload_cc" ] && command -v clang >/dev/null 2>&1; then dosload_cc=$(command -v clang); fi
	if [ -z "$dosload_lld" ]; then
		if command -v ld.bfd >/dev/null 2>&1; then
			dosload_lld=$(command -v ld.bfd)
		elif command -v ld.lld >/dev/null 2>&1; then
			dosload_lld=$(command -v ld.lld)
		fi
	fi
	if [ -z "$dosload_cc" ] || [ -z "$dosload_lld" ]; then
		if [ -z "${LLVM_MINGW:-}" ]; then
			LLVM_MINGW=$(unpack_tar llvm-mingw "$cache/llvmmingw/llvm-mingw-$(pinned llvm-mingw version)")
		fi
		[ -n "$dosload_cc" ] || dosload_cc="$LLVM_MINGW/bin/clang"
		[ -n "$dosload_lld" ] || dosload_lld="$LLVM_MINGW/bin/ld.lld"
	fi
	[ -x "$dosload_cc" ] && [ -x "$dosload_lld" ] || die "dos: XSPE.COM needs clang and ld.bfd/ld.lld (DOSLOAD_CC, DOSLOAD_LLD)"
	;;
macos)
	cc="${CC:-cc} -arch $arch -mmacosx-version-min=$min_macos"
	cmake_args="-DCMAKE_OSX_ARCHITECTURES=$arch -DCMAKE_OSX_DEPLOYMENT_TARGET=$min_macos"
	;;
ios)
	if [ "$arch" = arm64 ]; then
		sdk=iphoneos plat=iPhoneOS
		cc="xcrun -sdk $sdk clang -arch arm64 -miphoneos-version-min=$min_ios"
	else
		sdk=iphonesimulator plat=iPhoneSimulator
		cc="xcrun -sdk $sdk clang -arch x86_64 -mios-simulator-version-min=$min_ios"
	fi
	cmake_args="-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$sdk -DCMAKE_OSX_ARCHITECTURES=$arch"
	cmake_args="$cmake_args -DCMAKE_OSX_DEPLOYMENT_TARGET=$min_ios"
	;;
android)
	case $arch in
	arm64) abi=arm64-v8a triple=aarch64-linux-android ;;
	x86_64) abi=x86_64 triple=x86_64-linux-android ;;
	arm) abi=armeabi-v7a triple=armv7a-linux-androideabi ;;
	x86) abi=x86 triple=i686-linux-android ;;
	*) die "$target: unsupported Android ABI" ;;
	esac
	if [ -z "${ANDROID_NDK:-}" ] || [ -z "${ANDROID_BUILD_TOOLS:-}" ] || [ -z "${ANDROID_JAR:-}" ]; then
		[ "$host" = linux-x86_64 ] || die "android: the pinned NDK and SDK parts are Linux x86-64's; set ANDROID_NDK," \
			"ANDROID_BUILD_TOOLS and ANDROID_JAR on this machine ($host)"
	fi
	if [ -z "${ANDROID_NDK:-}" ]; then
		ANDROID_NDK=$(unpack_zip android-ndk "$cache/android/ndk-$(pinned android-ndk version)")
	fi
	if [ -z "${ANDROID_BUILD_TOOLS:-}" ]; then
		ANDROID_BUILD_TOOLS=$(unpack_zip android-build-tools "$cache/android/build-tools-$(pinned android-build-tools version)")
	fi
	if [ -z "${ANDROID_JAR:-}" ]; then
		ANDROID_JAR=$(unpack_zip android-platform "$cache/android/platform-$(pinned android-platform version)")/android.jar
	fi
	ndkbin=$(ls -d "$ANDROID_NDK"/toolchains/llvm/prebuilt/*/bin | head -n 1)
	[ -x "$ndkbin/clang" ] || die "android: no clang in $ANDROID_NDK/toolchains/llvm/prebuilt/*/bin"
	cc="$ndkbin/clang --target=$triple$api -fPIC"
	cmake_args="-DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK/build/cmake/android.toolchain.cmake -DANDROID_ABI=$abi"
	cmake_args="$cmake_args -DANDROID_PLATFORM=android-$api"
	;;
esac

# ---- xcc ----

# the compiler of this machine for ctil0 (which lowers tools/xcc/src and tools/gui/ui during the build):
# a cross target's container can have its cross compiler and no cc
hostcc=${CC_FOR_BUILD:-${HOSTCC:-}}
if [ -z "$hostcc" ]; then
	for c in cc gcc clang; do
		if command -v "$c" >/dev/null 2>&1; then
			hostcc=$c
			break
		fi
	done
fi
[ -n "$hostcc" ] || die "$target: no C compiler of this machine for ctil0 (cc, gcc or clang; or CC_FOR_BUILD)"

if [ "$os" = dos ]; then
	xcc_name=XCC.EXE
else
	xcc_name=xcc$exe
fi
case $target in
linux-x86_64) xcc_tgt=x86_64-sysv ;;
macos-x86_64) xcc_tgt=x86_64-darwin ;;
windows-x86_64) xcc_tgt=x86_64-win64 ;;
linux-arm64 | android-arm64) xcc_tgt=aarch64-aapcs ;;
macos-arm64 | ios-arm64) xcc_tgt=aarch64-darwin ;;
dos-i386) xcc_tgt=i386-sysv ;;
*) xcc_tgt=x86_64-sysv ;;
esac
xcc_flags=${XCC_CFLAGS:--O2}
xcc_ctil_set="--set xcc-host-target-name=$xcc_tgt --set xcc-text=134217728"
case $os in
linux) xcc_ctil_set="$xcc_ctil_set --set xcc-host-linux=1" ;;
macos | ios) xcc_ctil_set="$xcc_ctil_set --set xcc-host-apple=1" ;;
windows) xcc_ctil_set="$xcc_ctil_set --set xcc-host-win32=1" ;;
esac
xcc_stamp=$work/xcc.stamp
mkdir -p "$work/xccgen"
# gen/cpumodel.lisp and gen/targets.lisp (tools/xcc/cpumodel.cmake, tools/xcc/targets.cmake)
cmake -DSRC="$tree" -DOUT="$work/xccgen/cpumodel.h" -DOUT_LISP="$work/xccgen/cpumodel.lisp" \
	-P "$tree/tools/xcc/cpumodel.cmake"
cmake -DSRC="$tree" -DOUT="$work/xccgen/targets.h" -DOUT_LISP="$work/xccgen/targets.lisp" \
	-P "$tree/tools/xcc/targets.cmake"
xcc_lisp_srcs="
	$tree/src/core/package.lisp $tree/src/core/types.lisp $tree/src/core/bits.lisp $tree/src/core/host.lisp
	$tree/src/core/console.lisp $tree/src/core/setting.lisp $tree/src/core/mem.lisp $tree/src/core/float.lisp
	$tree/src/lib/package.lisp $tree/src/lib/hosts.lisp $tree/src/run/package.lisp $tree/src/run/hosts.lisp
	$tree/tools/xcc/ebnf/package.lisp $tree/tools/xcc/ebnf/read.lisp $tree/tools/xcc/ebnf/first.lisp
	$tree/tools/xcc/ebnf/emit.lisp $tree/tools/xcc/src/package.lisp $tree/tools/xcc/src/text.lisp
	$tree/tools/xcc/src/str.lisp $work/xccgen/targets.lisp $tree/tools/xcc/src/target.lisp
	$work/xccgen/cpumodel.lisp $tree/tools/xcc/src/cpu.lisp $tree/tools/xcc/src/ppdata.lisp
	$tree/tools/xcc/src/pp.lisp $tree/tools/xcc/src/ppexpr.lisp $tree/tools/xcc/src/ppdir.lisp
	$tree/tools/xcc/src/ar.lisp $tree/tools/xcc/src/ctype.lisp $tree/tools/xcc/src/ast.lisp
	$tree/tools/xcc/src/parse.lisp $tree/tools/xcc/src/pdecl.lisp $tree/tools/xcc/src/pwarn.lisp
	$tree/tools/xcc/src/lower.lisp $tree/tools/xcc/src/opt.lisp $tree/tools/xcc/src/lobj.lisp $tree/tools/xcc/src/lreg.lisp
	$tree/tools/xcc/src/lexpr.lisp $tree/tools/xcc/src/linl.lisp $tree/tools/xcc/src/lstmt.lisp
	$tree/tools/xcc/src/lout.lisp $tree/tools/xcc/src/main.lisp"
{
	echo "target $target"
	echo "cc $cc $xcc_flags $xcc_extra_flags $xcc_ctil_set"
	$cc --version 2>/dev/null | head -n 1
	# shellcheck disable=SC2086
	cmake -E sha256sum $xcc_lisp_srcs
} >"$xcc_stamp"
if [ -n "$xccdir" ] && [ -f "$xccdir/$xcc_name" ] && cmp -s "$xcc_stamp" "$xccdir/xcc.stamp"; then
	echo "dist.sh: xcc: the same sources, compiler and flags as $xccdir/$xcc_name: not built again"
	cp "$xccdir/$xcc_name" "$stage/$xcc_name"
else
	make -C "$tree/tools/gui" HOSTCC="$hostcc" ctil0
	# shellcheck disable=SC2086
	"$tree/tools/gui/ctil0" $xcc_ctil_set --emit "$work/xccgen/xcc.c" --prefix xcc $xcc_lisp_srcs
	xcc_rt=$tree/tools/ctil/resolute
	case $os in
	windows)
		xcc_rt_srcs="$xcc_rt/win32/win32.c $xcc_rt/unix/media.c"
		xcc_rt_inc="-I$xcc_rt/common -I$xcc_rt/win32 -I$xcc_rt/unix"
		xcc_rt_libs="-lws2_32 -lwinmm"
		;;
	dos)
		xcc_rt_srcs="$xcc_rt/dos/djgpp.c"
		xcc_rt_inc="-DCTIL_ONE_THREAD -I$xcc_rt/common -I$xcc_rt/unix"
		xcc_rt_libs="-lm"
		;;
	android)
		xcc_rt_srcs="$xcc_rt/unix/unix.c $xcc_rt/unix/media.c $xcc_rt/unix/oss.c"
		xcc_rt_inc="-I$xcc_rt/common -I$xcc_rt/unix"
		xcc_rt_libs="-lm"
		;;
	*)
		xcc_rt_srcs="$xcc_rt/unix/unix.c $xcc_rt/unix/media.c $xcc_rt/unix/oss.c"
		xcc_rt_inc="-I$xcc_rt/common -I$xcc_rt/unix"
		xcc_rt_libs="-lm -lpthread"
		;;
	esac
	echo "dist.sh: xcc: $cc -std=c99 $xcc_extra_flags $xcc_flags"
	# shellcheck disable=SC2086
	$cc -std=c99 -ffp-contract=off -w $xcc_extra_flags $xcc_flags \
		-DCTIL_PREFIX=xcc '-DCTIL_ENV_PREFIX="XCC_"' $xcc_rt_inc \
		-o "$stage/$xcc_name" "$work/xccgen/xcc.c" $xcc_rt_srcs $xcc_rt_libs
	if [ -n "$xccdir" ]; then
		mkdir -p "$xccdir"
		cp "$stage/$xcc_name" "$xccdir/$xcc_name"
		cp "$xcc_stamp" "$xccdir/xcc.stamp"
	fi
fi

# ---- xcc's link: cbcaot, its runtime and xcc's C library (Linux x86-64 and Linux arm64) ----
# xcc links a program by cbcaot --exec (tools/xcc/README.md, "The link"), so that xspe makes a kit where no system C
# compiler is: the GUI's build takes the xcc beside it when cc is not on the PATH, and xcc takes cbcaot, cbcaot_exe
# and libc beside itself (on linux-arm64: cbcaot_a64, cbcaot_exe_a64, libcbcaot_lib_a64.so and libc, N2b).
# On x86-64 cbcaot is built for the x86-64-v3 level (XSPE_CPU_MODEL): its x86 pair needs the VEX forms.
if [ "$target" = linux-x86_64 ] && [ "$host" = linux-x86_64 ]; then
	cbw=$work/cbcaot
	gen=''
	command -v ninja >/dev/null 2>&1 && gen='-G Ninja'
	echo "dist.sh: cbcaot: configure and build in $cbw"
	# shellcheck disable=SC2086
	cmake -S "$tree" -B "$cbw" $gen -DXSPE_PLAN_SET=OFF -DCMAKE_C_COMPILER="$cc" -DCMAKE_BUILD_TYPE=Release -DXSPE_MACHINE=a2600 \
		-DXSPE_BUILD_XCC=ON -DXSPE_ENABLE_TESTING=OFF -DXSPE_CPU_MODEL=x86-64-v3 -DXSPE_GPU_MODEL=dynamic \
		-DXSPE_WINDOW_MODEL=dynamic >"$work/cbcaot.log" 2>&1 || {
		tail -n 20 "$work/cbcaot.log"
		die "cbcaot: the configure failed"
	}
	cmake --build "$cbw" --target cbcaot cbcaot_exe -j "$jobs" >>"$work/cbcaot.log" 2>&1 || {
		tail -n 20 "$work/cbcaot.log"
		die "cbcaot: the build failed"
	}
	cp "$cbw/tools/cbcaot/cbcaot" "$cbw/tools/cbcaot/cbcaot_exe" "$stage/"
	mkdir -p "$stage/libc"
	cp "$tree"/tools/xcc/libc/*.c "$tree/tools/xcc/libc/README.md" "$stage/libc/"
elif [ "$target" = linux-arm64 ]; then
	cbw=$work/cbcaot-a64
	gen=''
	command -v ninja >/dev/null 2>&1 && gen='-G Ninja'
	if [ "$host" = linux-arm64 ]; then
		echo "dist.sh: cbcaot_a64 (native): configure and build in $cbw"
		# shellcheck disable=SC2086
		cmake -S "$tree" -B "$cbw" $gen -DXSPE_PLAN_SET=OFF -DCMAKE_C_COMPILER="$cc" -DCMAKE_BUILD_TYPE=Release -DXSPE_MACHINE=a2600 \
			-DXSPE_BUILD_XCC=ON -DXSPE_ENABLE_TESTING=OFF -DXSPE_GPU_MODEL=dynamic \
			-DXSPE_WINDOW_MODEL=dynamic >"$work/cbcaot-a64.log" 2>&1 || {
			tail -n 20 "$work/cbcaot-a64.log"
			die "cbcaot_a64: the configure failed"
		}
		cmake --build "$cbw" --target cbcaot_a64 cbcaot_exe cbcaot_lib_a64 -j "$jobs" >>"$work/cbcaot-a64.log" 2>&1 || {
			tail -n 20 "$work/cbcaot-a64.log"
			die "cbcaot_a64: the build failed"
		}
		cp "$cbw/tools/cbcaot/cbcaot_a64" "$stage/cbcaot_a64"
		cp "$cbw/tools/cbcaot/cbcaot_exe" "$stage/cbcaot_exe_a64"
		cp "$cbw/tools/cbcaot/libcbcaot_lib_a64.so" "$stage/libcbcaot_lib_a64.so"
		mkdir -p "$stage/libc"
		cp "$tree"/tools/xcc/libc/*.c "$tree/tools/xcc/libc/README.md" "$stage/libc/"
	else
		[ -n "$hostcc" ] || die "linux-arm64: cbcaot_a64 needs a host C compiler for ctil (set CC_FOR_BUILD)"
		rm -rf "$cbw/CMakeCache.txt" "$cbw/CMakeFiles"
		echo "dist.sh: cbcaot_a64 (cross via xcc_a64_dist): configure and build in $cbw"
		# shellcheck disable=SC2086
		cmake -S "$tree" -B "$cbw" $gen -DXSPE_PLAN_SET=OFF -DCMAKE_C_COMPILER="$hostcc" -DCMAKE_BUILD_TYPE=Release -DXSPE_MACHINE=cbc \
			-DXSPE_BUILD_XCC=ON -DXSPE_ENABLE_TESTING=OFF "-DXSPE_XCC_A64_CC=$cc" >"$work/cbcaot-a64.log" 2>&1 || {
			tail -n 20 "$work/cbcaot-a64.log"
			die "cbcaot_a64: the configure failed"
		}
		cmake --build "$cbw" --target xcc_a64_dist -j "$jobs" >>"$work/cbcaot-a64.log" 2>&1 || {
			tail -n 20 "$work/cbcaot-a64.log"
			die "cbcaot_a64: the build failed"
		}
		cp "$cbw/xcc-a64/cbcaot_a64" "$cbw/xcc-a64/cbcaot_exe_a64" "$cbw/xcc-a64/libcbcaot_lib_a64.so" "$stage/"
		mkdir -p "$stage/libc"
		cp "$cbw"/xcc-a64/libc/*.c "$cbw/xcc-a64/libc/README.md" "$stage/libc/"
	fi
elif [ "$target" = macos-x86_64 ] || [ "$target" = macos-arm64 ]; then
	cbw=$work/cbcaot-macos
	gen=''
	command -v ninja >/dev/null 2>&1 && gen='-G Ninja'
	cb_extra=''
	cb_tgt=cbcaot
	cb_exe_out=cbcaot_exe
	if [ "$target" = macos-x86_64 ]; then
		cb_extra='-DXSPE_CPU_MODEL=x86-64-v3'
	else
		cb_tgt=cbcaot_a64
		cb_exe_out=cbcaot_exe_a64
	fi
	echo "dist.sh: $cb_tgt (macOS $arch): configure and build in $cbw"
	# shellcheck disable=SC2086
	cmake -S "$tree" -B "$cbw" $gen -DXSPE_PLAN_SET=OFF -DCMAKE_BUILD_TYPE=Release -DXSPE_MACHINE=a2600 \
		-DXSPE_BUILD_XCC=ON -DXSPE_ENABLE_TESTING=OFF -DXSPE_GPU_MODEL=dynamic \
		-DXSPE_WINDOW_MODEL=dynamic $cmake_args $cb_extra >"$work/cbcaot-macos.log" 2>&1 || {
		tail -n 20 "$work/cbcaot-macos.log"
		die "$cb_tgt: the configure failed"
	}
	cmake --build "$cbw" --target "$cb_tgt" cbcaot_exe cbcaot_lib_macos -j "$jobs" >>"$work/cbcaot-macos.log" 2>&1 || {
		tail -n 20 "$work/cbcaot-macos.log"
		die "$cb_tgt: the build failed"
	}
	cp "$cbw/tools/cbcaot/$cb_tgt" "$stage/$cb_tgt"
	cp "$cbw/tools/cbcaot/cbcaot_exe" "$stage/$cb_exe_out"
	cp "$cbw/tools/cbcaot/libcbcaot_lib.dylib" "$stage/libcbcaot_lib.dylib"
	mkdir -p "$stage/libc"
	cp "$tree"/tools/xcc/libc/*.c "$tree/tools/xcc/libc/README.md" "$stage/libc/"
elif [ "$target" = windows-x86_64 ] || [ "$target" = windows-arm64 ]; then
	if [ "$target" = windows-x86_64 ]; then
		wslug=win64 wvar=XSPE_XCC_WIN64_CC wbin=cbcaot.exe wexe=cbcaot_exe_win64.exe wcpu="-DXSPE_CPU_MODEL=x86-64-v3"
	else
		wslug=winarm64 wvar=XSPE_XCC_WINARM64_CC wbin=cbcaot_a64.exe wexe=cbcaot_exe_winarm64.exe wcpu=""
	fi
	cbw=$work/cbcaot-$wslug
	gen=''
	command -v ninja >/dev/null 2>&1 && gen='-G Ninja'
	[ -n "$hostcc" ] || die "$target: cbcaot needs a host C compiler for ctil (set CC_FOR_BUILD)"
	rm -rf "$cbw/CMakeCache.txt" "$cbw/CMakeFiles"
	echo "dist.sh: cbcaot ($target via xcc_${wslug}_dist): configure and build in $cbw"
	# shellcheck disable=SC2086
	cmake -S "$tree" -B "$cbw" $gen -DXSPE_PLAN_SET=OFF -DCMAKE_C_COMPILER="$hostcc" -DCMAKE_BUILD_TYPE=Release -DXSPE_MACHINE=cbc \
		-DXSPE_BUILD_XCC=ON -DXSPE_ENABLE_TESTING=OFF $wcpu "-D${wvar}=$cc" >"$work/cbcaot-$wslug.log" 2>&1 || {
		tail -n 20 "$work/cbcaot-$wslug.log"
		die "cbcaot ($target): the configure failed"
	}
	cmake --build "$cbw" --target "xcc_${wslug}_dist" -j "$jobs" >>"$work/cbcaot-$wslug.log" 2>&1 || {
		tail -n 20 "$work/cbcaot-$wslug.log"
		die "cbcaot ($target): the build failed"
	}
	cp "$cbw/xcc-$wslug/$wbin" "$cbw/xcc-$wslug/$wexe" "$stage/"
	mkdir -p "$stage/libc"
	cp "$cbw/xcc-$wslug"/libc/*.c "$cbw/xcc-$wslug/libc/README.md" "$stage/libc/"
fi

# ---- SDL 3, FreeType and libgit2 (all GUI targets except MS-DOS) ----

deps=$work/deps
pkgc='pkg-config'
if [ "$os" != dos ]; then
	if [ $sysdeps = 1 ]; then
		pkg-config --exists sdl3 freetype2 || die "--system-deps: pkg-config has no sdl3 or no freetype2"
	else
		sdl_shared=OFF sdl_static=ON
		if [ "$os" = android ]; then
			sdl_shared=ON sdl_static=OFF # SDLActivity loads libSDL3.so [SDL3-ANDROID]
		fi
		build_dep() { # build_dep KEY ARGS...
			key=$1
			shift
			tgz=$(fetch "$key")
			rm -rf "$work/$key"
			mkdir -p "$work/$key"
			tar -xf "$tgz" -C "$work/$key"
			srcdir=$(ls -d "$work/$key"/*/ | head -n 1)
			if [ "$key" = sdl3 ] && [ "$arch" = m68k ]; then
				# m68k SysV ABI aligns 4-byte types to 2 bytes: sizeof({Uint8; void*}) is 6, not 2*sizeof(void*)
				sdl_stdinc=${srcdir}include/SDL3/SDL_stdinc.h
				sed 's/sizeof(SDL_alignment_test) == (2 \* sizeof(void \*))/sizeof(SDL_alignment_test) == (sizeof(void *) + __alignof__(void *))/' \
					"$sdl_stdinc" >"$sdl_stdinc.tmp" && mv "$sdl_stdinc.tmp" "$sdl_stdinc"
			fi
			echo "dist.sh: $key: $(basename "$srcdir") for $target"
			# shellcheck disable=SC2086 # the lists are words
			cmake -S "$srcdir" -B "$work/$key/build" $gen -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$deps" \
				-DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_POSITION_INDEPENDENT_CODE=ON $cmake_args "$@" >"$work/$key.log" 2>&1 ||
				{ tail -n 40 "$work/$key.log" >&2; die "$key: the configure failed"; }
			cmake --build "$work/$key/build" --parallel "$jobs" >>"$work/$key.log" 2>&1 ||
				{ tail -n 40 "$work/$key.log" >&2; die "$key: the build failed"; }
			cmake --install "$work/$key/build" >>"$work/$key.log" 2>&1 || die "$key: the install failed"
		}
		# shellcheck disable=SC2086
		build_dep sdl3 -DSDL_SHARED=$sdl_shared -DSDL_STATIC=$sdl_static -DSDL_TEST_LIBRARY=OFF -DSDL_TESTS=OFF \
			-DSDL_EXAMPLES=OFF -DSDL_INSTALL_DOCS=OFF $sdl_extra
		build_dep freetype -DBUILD_SHARED_LIBS=OFF -DFT_DISABLE_ZLIB=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_PNG=ON \
			-DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_HVF=ON
		git2_https=''
		# zlib: the bundled one, but on Android the system's libz.so (the NDK's sysroot has it at each API level),
		# whose inflate has the NEON paths that the bundled plain zlib lacks: libgit2's indexer inflates each object
		# of a clone. libgit2's .pc then requires zlib, which the pinned prefix gets as a .pc of its own
		git2_zlib=ON
		if [ "$os" = android ]; then
			git2_zlib=OFF
			mkdir -p "$deps/lib/pkgconfig"
			printf 'Name: zlib\nDescription: the NDK sysroot libz\nVersion: 1\nLibs: -lz\nCflags:\n' \
				>"$deps/lib/pkgconfig/zlib.pc"
		fi
		case $os in
		linux | android)
			build_dep mbedtls -DENABLE_TESTING=OFF -DENABLE_PROGRAMS=OFF \
				-DUSE_STATIC_MBEDTLS_LIBRARY=ON -DUSE_SHARED_MBEDTLS_LIBRARY=OFF -DMBEDTLS_FATAL_WARNINGS=OFF
			cert_arg=''
			for cp in /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/cert.pem /etc/ssl/certs; do
				if [ -e "$cp" ]; then
					cert_arg="-DCERT_LOCATION=$cp"
					break
				fi
			done
			git2_https="-DUSE_HTTPS=mbedTLS -DMBEDTLS_ROOT_DIR=$deps -DMBEDTLS_INCLUDE_DIR=$deps/include"
			git2_https="$git2_https -DMBEDTLS_LIBRARY=$deps/lib/libmbedtls.a"
			git2_https="$git2_https -DMBEDX509_LIBRARY=$deps/lib/libmbedx509.a"
			git2_https="$git2_https -DMBEDCRYPTO_LIBRARY=$deps/lib/libmbedcrypto.a"
			git2_https="$git2_https -DCMAKE_PREFIX_PATH=$deps $cert_arg"
			;;
		windows)
			git2_https="-DUSE_HTTPS=Schannel"
			;;
		macos | ios)
			git2_https="-DUSE_HTTPS=SecureTransport"
			;;
		esac
		# shellcheck disable=SC2086
		build_dep libgit2 -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF -DBUILD_CLI=OFF -DBUILD_EXAMPLES=OFF \
			-DUSE_SSH=OFF -DUSE_NTLMCLIENT=OFF -DUSE_GSSAPI=OFF -DUSE_ICONV=OFF \
			-DUSE_BUNDLED_ZLIB=$git2_zlib -DUSE_HTTP_PARSER=builtin -DREGEX_BACKEND=builtin \
			-DUSE_SHA1=CollisionDetection -DUSE_SHA256=Builtin $git2_https
		# only the pinned builds: not the machine's own .pc files (and so no fontconfig: ftext.c's list of paths)
		PKG_CONFIG_LIBDIR=$deps/lib/pkgconfig
		export PKG_CONFIG_LIBDIR
		unset PKG_CONFIG_PATH || :
		pkgc='pkg-config --static'
	fi
fi

# ---- the GUI (xmb: on SDL 3 platforms, and on the VGA as xmb.exe + XSPE.COM on MS-DOS) ----

gui=$tree/tools/gui
case $os in
linux | macos)
	echo "dist.sh: tools/gui: make xmb"
	make -C "$gui" -j"$jobs" CC="$cc" HOSTCC="$hostcc" PKG_CONFIG="$pkgc" xmb
	cp "$gui/xmb" "$stage/xspe"
	;;
windows)
	echo "dist.sh: tools/gui: make win-xmb"
	make -C "$gui" -j"$jobs" WINCC="$cc" HOSTCC="$hostcc" WINPKG="$pkgc" win-xmb
	cp "$gui/w64/xmb.exe" "$stage/xspe.exe"
	;;
dos)
	echo "dist.sh: tools/gui: make dos"
	make -C "$gui" DJGPP="$cc" HOSTCC="$hostcc" dos
	cp "$gui/xmb.exe" "$stage/XSPE.EXE"
	echo "dist.sh: tools/dosload: XSPE.COM"
	"$dosload_cc" --target=i386-unknown-none-elf -c "$tree/tools/dosload/dosload.S" -o "$work/dosload.o"
	"$dosload_lld" -m elf_i386 -T "$tree/tools/dosload/dosload.ld" "$work/dosload.o" -o "$stage/XSPE.COM"
	;;
android | ios)
	# SDL owns the entry (sdlmain.c): xmb.c's main is renamed, the objects are the Makefile's own
	objs=$(make -s -C "$gui" -f Makefile -f "$here/objs.mk" dist-objs)
	cflags="$(make -s -C "$gui" -f Makefile -f "$here/objs.mk" dist-cflags) -Dmain=xspe_gui_main"
	echo "dist.sh: tools/gui: make $objs"
	# shellcheck disable=SC2086
	make -C "$gui" -j"$jobs" CC="$cc" HOSTCC="$hostcc" CFLAGS="$cflags" PKG_CONFIG="$pkgc" $objs
	# shellcheck disable=SC2086
	$cc -std=c99 -O2 $($pkgc --cflags sdl3) -c "$here/sdlmain.c" -o "$gui/sdlmain.o"
	libs="$($pkgc --libs sdl3 freetype2) $($pkgc --exists libgit2 && $pkgc --libs libgit2) -lm"
	if [ "$os" = android ]; then
		# shellcheck disable=SC2086
		(cd "$gui" && $cc -shared -Wl,-soname,libmain.so -o libmain.so $objs sdlmain.o $libs)
	else
		# shellcheck disable=SC2086
		(cd "$gui" && $cc -o xspe $objs sdlmain.o $libs)
	fi
	;;
esac

# ---- xcc in the Android app (arm64) ----
# The app builds kits with xcc (tools/xcc/README.md, "AArch64"): xcc, cbcaot_a64 and its runtime are the APK's
# lib/arm64-v8a, libxcc.so, libcbcaot_a64.so and libcbcaot_exe_a64.so, the one folder an app may run its programs
# from (an app that targets SDK 29 or later may not run files of its own data; extractNativeLibs puts them there),
# and xcc's library is assets/xcc/libc, which the app copies to its data (sdlmain.c). They are xcc_a64_dist's
# (tools/cbcaot/CMakeLists.txt): a tree of this machine configured with XSPE_XCC_A64_CC, the target's C compiler,
# lowers cbcaot_a64 with ctil and builds them. libxspe_cli.so (climain.c) is the GUI's own program, which the app runs
# for its builds and options (tools/gui/front.c, self_path): the app cannot run itself again.
if [ "$target" = android-arm64 ]; then
	[ -n "$hostcc" ] || die "android-arm64: cbcaot_a64 is lowered by ctil on this machine, which has no C compiler (set CC_FOR_BUILD)"
	xaw=$work/xcc-a64
	xgen=''
	command -v ninja >/dev/null 2>&1 && xgen='-G Ninja'
	# a new cache each run: in a WORK used again (-w) with another CC_FOR_BUILD, CMake drops its cache for the new
	# compiler with every -D below and configures the default machine, which has no xcc_a64_dist. Only the
	# configure starts over: the outputs and ctil's caches in $xaw stay
	rm -rf "$xaw/CMakeCache.txt" "$xaw/CMakeFiles"
	echo "dist.sh: xcc for the app: configure and build xcc_a64_dist in $xaw"
	# shellcheck disable=SC2086
	cmake -S "$tree" -B "$xaw" $xgen -DXSPE_PLAN_SET=OFF -DCMAKE_C_COMPILER="$hostcc" -DCMAKE_BUILD_TYPE=Release -DXSPE_MACHINE=cbc \
		-DXSPE_BUILD_XCC=ON -DXSPE_ENABLE_TESTING=OFF "-DXSPE_XCC_A64_CC=$cc" >"$work/xcc-a64.log" 2>&1 || {
		tail -n 20 "$work/xcc-a64.log"
		die "xcc for the app: the configure failed"
	}
	cmake --build "$xaw" --target xcc_a64_dist -j "$jobs" >>"$work/xcc-a64.log" 2>&1 || {
		tail -n 20 "$work/xcc-a64.log"
		die "xcc for the app: the build failed"
	}
	echo "dist.sh: tools/gui: libxspe_cli.so"
	$cc -std=c99 -O2 -c "$here/climain.c" -o "$gui/climain.o"
	# shellcheck disable=SC2086
	(cd "$gui" && $cc -o libxspe_cli.so $objs climain.o $libs '-Wl,-rpath,$ORIGIN')
fi

# ---- the package of the platform ----

ver=$short
case $os in
android)
	# an APK: SDL's Java (org.libsdl.app, its activity the launcher's), libSDL3.so and libmain.so [SDL3-ANDROID]
	a=$work/apk
	rm -rf "$a"
	mkdir -p "$a/lib/$abi" "$a/classes"
	cp "$deps/lib/libSDL3.so" "$gui/libmain.so" "$a/lib/$abi/"
	"$ndkbin/llvm-strip" --strip-unneeded "$a/lib/$abi/libSDL3.so" "$a/lib/$abi/libmain.so"
	if [ "$target" = android-arm64 ]; then
		# cbcaot's runtime keeps its symbols: cbcaot_a64 --exec reads aot_rec_step and cbc_aot_link there
		cp "$xaw/xcc-a64/xcc" "$a/lib/$abi/libxcc.so"
		cp "$xaw/xcc-a64/cbcaot_a64" "$a/lib/$abi/libcbcaot_a64.so"
		cp "$xaw/xcc-a64/cbcaot_exe_a64" "$a/lib/$abi/libcbcaot_exe_a64.so"
		cp "$xaw/xcc-a64/libcbcaot_lib_a64.so" "$a/lib/$abi/libcbcaot_lib_a64.so"
		cp "$gui/libxspe_cli.so" "$a/lib/$abi/"
		"$ndkbin/llvm-strip" --strip-unneeded "$a/lib/$abi/libxcc.so" "$a/lib/$abi/libcbcaot_a64.so" \
			"$a/lib/$abi/libcbcaot_lib_a64.so" "$a/lib/$abi/libxspe_cli.so"
		mkdir -p "$a/assets/xcc/libc"
		cp "$xaw"/xcc-a64/libc/*.c "$a/assets/xcc/libc/"
		(cd "$a/assets/xcc/libc" && ls -- *.c) >"$a/assets/xcc/libc.txt"
	fi
	sdlsrc=$(ls -d "$work/sdl3"/*/ | head -n 1)
	javac -nowarn -source 1.8 -target 1.8 -bootclasspath "$ANDROID_JAR" -d "$a/classes" \
		"$sdlsrc"android-project/app/src/main/java/org/libsdl/app/*.java
	# shellcheck disable=SC2046
	"$ANDROID_BUILD_TOOLS/d8" --release --min-api $api --lib "$ANDROID_JAR" --output "$a" \
		$(find "$a/classes" -name '*.class')
	icon_attr=''
	res_zip=''
	# a test package is debuggable: adb's run-as runs its programs as the app does (its user and sandbox)
	debuggable=''
	[ "$apkid" = dev.xspe.gui ] || debuggable=' android:debuggable="true"'
	if [ -f "$tree/dist/mascot.svg" ] && command -v rsvg-convert >/dev/null 2>&1; then
		mkdir -p "$a/res/drawable" "$a/res/mipmap-anydpi-v26" \
			"$a/res/mipmap-mdpi" "$a/res/mipmap-hdpi" "$a/res/mipmap-xhdpi" \
			"$a/res/mipmap-xxhdpi" "$a/res/mipmap-xxxhdpi"
		for pair in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
			dpi=${pair%:*}
			sz=${pair#*:}
			pad=$((sz * 14 / 100))
			inner=$((sz - 2 * pad))
			rsvg-convert --page-width "$sz" --page-height "$sz" \
				--left "$pad" --top "$pad" -w "$inner" -h "$inner" \
				-b '#0149b7' -f png -o "$a/res/mipmap-$dpi/ic_launcher.png" \
				"$tree/dist/mascot.svg"
		done
		rsvg-convert --page-width 432 --page-height 432 --left 104 --top 104 -w 224 -h 224 \
			-f png -o "$a/res/mipmap-xxxhdpi/ic_launcher_foreground.png" \
			"$tree/dist/mascot.svg"
		cat >"$a/res/drawable/ic_launcher_background.xml" <<'EOB'
<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
  <gradient android:angle="135" android:startColor="#01247A" android:endColor="#03A2FE"/>
</shape>
EOB
		cat >"$a/res/mipmap-anydpi-v26/ic_launcher.xml" <<'EOI'
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
  <background android:drawable="@drawable/ic_launcher_background"/>
  <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
EOI
		"$ANDROID_BUILD_TOOLS/aapt2" compile --dir "$a/res" -o "$a/res.zip"
		res_zip="$a/res.zip"
		icon_attr=' android:icon="@mipmap/ic_launcher"'
	fi
	cat >"$a/AndroidManifest.xml" <<EOM
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="$apkid"
    android:versionCode="1" android:versionName="$ver">
  <uses-sdk android:minSdkVersion="$api" android:targetSdkVersion="36"/>
  <uses-permission android:name="android.permission.INTERNET"/>
  <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>
  <uses-permission android:name="android.permission.MANAGE_EXTERNAL_STORAGE"/>
  <uses-permission android:name="android.permission.READ_EXTERNAL_STORAGE" android:maxSdkVersion="32"/>
  <uses-feature android:glEsVersion="0x00020000"/>
  <uses-feature android:name="android.hardware.touchscreen" android:required="false"/>
  <application android:label="xspe"$icon_attr android:theme="@android:style/Theme.NoTitleBar.Fullscreen"
      android:extractNativeLibs="true" android:hardwareAccelerated="true"$debuggable>
    <activity android:name="org.libsdl.app.SDLActivity" android:exported="true" android:launchMode="singleInstance"
        android:alwaysRetainTaskState="true"
        android:screenOrientation="sensorLandscape"
        android:theme="@android:style/Theme.NoTitleBar.Fullscreen"
        android:configChanges="layoutDirection|locale|orientation|uiMode|screenLayout|screenSize|smallestScreenSize|keyboard|keyboardHidden|navigation|density|fontScale">
      <intent-filter>
        <action android:name="android.intent.action.MAIN"/>
        <category android:name="android.intent.category.LAUNCHER"/>
      </intent-filter>
    </activity>
  </application>
</manifest>
EOM
	if [ -n "$res_zip" ]; then
		"$ANDROID_BUILD_TOOLS/aapt2" link --manifest "$a/AndroidManifest.xml" -I "$ANDROID_JAR" "$res_zip" -o "$a/base.apk"
	else
		"$ANDROID_BUILD_TOOLS/aapt2" link --manifest "$a/AndroidManifest.xml" -I "$ANDROID_JAR" -o "$a/base.apk"
	fi
	assets=''
	[ -d "$a/assets" ] && assets=assets
	# shellcheck disable=SC2086
	(cd "$a" && zip -q -r base.apk classes.dex lib $assets)
	"$ANDROID_BUILD_TOOLS/zipalign" -P 16 -f 4 "$a/base.apk" "$a/aligned.apk"
	if [ -n "${DIST_KEYSTORE:-}" ]; then
		ks=$DIST_KEYSTORE pass=${DIST_KEYPASS:?DIST_KEYSTORE needs DIST_KEYPASS}
	else
		echo "dist.sh: warning: no DIST_KEYSTORE: the APK is signed with a new key; it cannot update an install" \
			"of another build" >&2
		ks=$work/xspe.keystore pass=xspe-dist
		rm -f "$ks"
		keytool -genkeypair -keystore "$ks" -storepass "$pass" -keypass "$pass" -alias xspe -keyalg RSA \
			-keysize 2048 -validity 10000 -dname CN=xspe >/dev/null 2>&1
	fi
	"$ANDROID_BUILD_TOOLS/apksigner" sign --ks "$ks" --ks-pass "pass:$pass" --out "$stage/xspe.apk" "$a/aligned.apk"
	rm -f "$stage/xspe.apk.idsig"
	item=xspe.apk
	;;
ios)
	app=$stage/xspe.app
	mkdir -p "$app"
	cp "$gui/xspe" "$app/xspe"
	cat >"$app/Info.plist" <<EOP
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>xspe</string>
  <key>CFBundleIdentifier</key><string>dev.xspe.gui</string>
  <key>CFBundleName</key><string>xspe</string>
  <key>CFBundleDisplayName</key><string>xspe</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.0</string>
  <key>CFBundleVersion</key><string>$ver</string>
  <key>CFBundleSupportedPlatforms</key><array><string>$plat</string></array>
  <key>DTPlatformName</key><string>$sdk</string>
  <key>MinimumOSVersion</key><string>$min_ios</string>
  <key>LSRequiresIPhoneOS</key><true/>
  <key>UIDeviceFamily</key><array><integer>1</integer><integer>2</integer></array>
  <key>UILaunchScreen</key><dict/>
  <key>UIRequiresFullScreen</key><true/>
</dict>
</plist>
EOP
	if [ -n "${DIST_IOS_IDENTITY:-}" ]; then
		codesign --force --sign "$DIST_IOS_IDENTITY" "$app"
	else
		if [ "$arch" = arm64 ]; then
			echo "dist.sh: warning: no DIST_IOS_IDENTITY: xspe.app has an ad-hoc signature;" \
				"an iPhone or iPad does not install it" >&2
		fi
		codesign --force --sign - "$app"
	fi
	item=xspe.app
	;;
windows)
	item=xspe.exe
	;;
dos)
	item="XSPE.EXE XSPE.COM"
	;;
*)
	item=xspe
	;;
esac

# ---- LICENSE, README, the archive ----

cp "$tree/COPYING" "$stage/LICENSE"
case $os in
linux | macos)
	if [ "$bundle_src" = 1 ]; then
		start="Start it from this folder:

    ./xspe --src src

--src names the source tree, from which xspe makes a kit (an emulator for one
console). xspe makes a kit with a C compiler: cc on the PATH, or the one that
CC names. xcc cannot make a kit yet (\"xcc\", below)."
	else
		start="Start it from this folder:

    ./xspe

On first launch, xspe downloads its source tree from GitHub into src/ using
libgit2. Use Settings -> Update xspe sources (or ./xspe --sync ensure --src src)
to pull updates from origin/main, or pass --src DIR for an existing checkout.
xspe makes a kit with a C compiler: cc on the PATH, or the one that CC names.
xcc cannot make a kit yet (\"xcc\", below)."
	fi
	if [ "$os" = macos ]; then
		start="$start

macOS keeps files from the Internet in quarantine. If macOS refuses to open
xspe or xcc, remove the quarantine first:

    xattr -d com.apple.quarantine xspe xcc"
	fi
	;;
windows)
	if [ "$bundle_src" = 1 ]; then
		start="Start it from this folder:

    xspe.exe --src src

--src names the source tree, from which xspe makes a kit (an emulator for one
console). xspe makes a kit with a C compiler: cc on the PATH, or the one that
CC names. xcc cannot make a kit yet (\"xcc\", below)."
	else
		start="Start it from this folder:

    xspe.exe

On first launch, xspe downloads its source tree from GitHub into src/ using
libgit2. Use Settings -> Update xspe sources (or xspe.exe --sync ensure --src src)
to pull updates from origin/main, or pass --src DIR for an existing checkout.
xspe makes a kit with a C compiler: cc on the PATH, or the one that CC names.
xcc cannot make a kit yet (\"xcc\", below)."
	fi
	;;
dos)
	start="Run XSPE.EXE, the cross-bar GUI (xmb), under a 32-bit DPMI host (such
as CWSDPMI.EXE or HDPMI32), in VGA mode 13h (320x200, 256 colours). Give
the games folder with --games, because MS-DOS has no file dialog:

    XSPE.EXE --src src --games C:/GAMES

XSPE.COM is the 32-bit DOS kit loader (tools/dosload): it runs a static i386
ELF kit built with -DXSPE_PLATFORM=dos:

    XSPE.COM KIT.ELF [options...]

XCC.EXE is xcc built for MS-DOS under DPMI."
	;;
android)
	start="xspe.apk is the app. Install it with adb (or open the file on the phone):

    adb install xspe.apk

The app shows the consoles, the games and the messages. It cannot make a kit
(an emulator for one console) on the phone: that needs a C compiler and the
source tree, which an app does not have. Make a kit on a computer.

xcc is a program for a terminal on the phone (adb shell, or a terminal app)."
	;;
ios)
	if [ "$arch" = x86_64 ]; then
		start="xspe.app is the app for the iOS simulator on an Intel Mac. Install it with:

    xcrun simctl install booted xspe.app
    xcrun simctl launch booted dev.xspe.gui"
	else
		start="xspe.app is the app for an iPhone or an iPad. It has an ad-hoc signature,
unless the build was given an identity: sign it with your own identity
before you install it (Xcode, or codesign and a provisioning profile)."
	fi
	start="$start

The app shows the consoles, the games and the messages. It cannot make a kit
(an emulator for one console) on iOS: that needs a C compiler and the
source tree, which an app does not have. Make a kit on a computer.

xcc is a command-line program built for iOS. iOS does not run such programs
on a device; on the simulator, run it with xcrun simctl spawn."
	;;
esac

if [ "$os" = dos ]; then
	contents="  XSPE.EXE  xmb, the kit builder GUI, on the VGA (tools/gui, make dos)
  XSPE.COM  the 32-bit MS-DOS kit loader (tools/dosload)
  XCC.EXE   a C compiler to C bitcode (tools/xcc)
  src/      the source code of this build
  LICENSE   the licence: GPL-3.0-or-later"
elif [ "$bundle_src" = 1 ]; then
	contents="  $item     the window of xspe (xmb, tools/gui)
  $xcc_name      a C compiler (tools/xcc)
  src/     the source code of this build
  LICENSE  the licence: GPL-3.0-or-later"
else
	contents="  $item     the window of xspe (xmb, tools/gui; clones/updates src/ via libgit2)
  $xcc_name      a C compiler (tools/xcc)
  LICENSE  the licence: GPL-3.0-or-later"
fi

if [ "$bundle_src" = 1 ]; then
	src_note="src/ is the source of commit $full,
from https://github.com/scarletnx/xspe. LICENSE (GPL-3.0-or-later) gives the
terms. Each part of src/ names its own licence and source."
else
	src_note="This build was made from commit $full of
https://github.com/scarletnx/xspe. The source tree is not bundled in this
archive; the GUI clones it into src/ via libgit2 and pulls origin/main on
request. LICENSE (GPL-3.0-or-later) gives the terms."
fi

cat >"$stage/README" <<EOR
xspe $short for $target

xspe is a meta-recompiler: it makes emulators ("kits") from descriptions of
consoles. This archive holds:

$contents

Starting xspe
-------------

$start

xcc
---

xcc compiles C to the C bitcode of xspe (src/isa/cbc), not to machine code
for this computer. Its programs run on the kit of the machine "cbc":

    ./$xcc_name --exe hello.cbc hello.c src/tools/xcc/libc/*.c

The C library of xcc is in src/tools/xcc/libc. xcc with no arguments, and
src/tools/xcc/README.md, tell more. xcc cannot yet replace the C compiler that
makes a kit.

The source
----------

$src_note
EOR

cd "$stage"
if [ "$bundle_src" = 1 ]; then
	items="$xcc_name $item src LICENSE README"
else
	items="$xcc_name $item LICENSE README"
fi
[ -f cbcaot ] && items="$items cbcaot cbcaot_exe libc"
[ -f cbcaot_a64 ] && items="$items cbcaot_a64 cbcaot_exe_a64 libc"
[ -f libcbcaot_lib_a64.so ] && items="$items libcbcaot_lib_a64.so"
[ -f libcbcaot_lib.dylib ] && items="$items libcbcaot_lib.dylib"
name=xspe-$short-$target
case $os in
android | ios | windows | dos)
	rm -f "$out/$name.zip"
	# shellcheck disable=SC2086
	zip -q -r -y "$out/$name.zip" $items
	echo "dist.sh: $out/$name.zip"
	;;
*)
	# shellcheck disable=SC2086
	tar -cf - $items | gzip -9 >"$out/$name.tar.gz"
	echo "dist.sh: $out/$name.tar.gz"
	;;
esac
