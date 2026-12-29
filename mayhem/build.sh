#!/usr/bin/env bash
#
# mayhem/build.sh — builds pam-u2f's two upstream libFuzzer harnesses (fuzz/, with the --wrap mocks of
# libc/PAM/OpenSSL/libfido2) with ASan+UBSan, their -standalone reproducers, and the normal-flag
# test suite + known-answer oracle used by mayhem/test.sh.
set -euo pipefail

[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
: "${STANDALONE_FUZZ_MAIN:=/opt/mayhem/StandaloneFuzzTargetMain.c}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"
mkdir -p build

# LeakSanitizer off at build time (ASan/UBSan stay on).
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.c -o build/lsan_off.o

# 0) libcbor + libfido2 (FUZZ=1), from the pinned sources under /opt/toolchains/deps, sanitized, out of tree.
DEPS=/opt/toolchains/deps
PFX="$SRC/build/deps"
DEPFLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS -fsanitize=fuzzer-no-link"
cmake -S "$DEPS/libcbor-0.11.0/src" -B build/libcbor \
  -DBUILD_SHARED_LIBS=ON -DCMAKE_BUILD_TYPE=Debug -DCMAKE_C_FLAGS_DEBUG="$DEPFLAGS" \
  -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_PREFIX="$PFX" -DSANITIZE=OFF -DWITH_EXAMPLES=OFF
cmake --build build/libcbor -j"$MAYHEM_JOBS"
cmake --install build/libcbor
PKG_CONFIG_PATH="$PFX/lib/pkgconfig" cmake -S "$DEPS/libfido2-1.15.0/src" -B build/libfido2 \
  -DBUILD_EXAMPLES=OFF -DBUILD_MANPAGES=OFF -DBUILD_TOOLS=OFF -DBUILD_STATIC_LIBS=OFF \
  -DCMAKE_BUILD_TYPE=Debug -DCMAKE_C_FLAGS_DEBUG="$DEPFLAGS" \
  -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_PREFIX="$PFX" -DCMAKE_INSTALL_RPATH="$PFX/lib" \
  -DFUZZ=1 -DFUZZ_LDFLAGS="-fsanitize=fuzzer"
PKG_CONFIG_PATH="$PFX/lib/pkgconfig" cmake --build build/libfido2 -j"$MAYHEM_JOBS" --target fido2_shared
cmake --install build/libfido2

# 1) Sanitized project + upstream fuzz harnesses (cmake -DBUILD_FUZZER=ON; project sources carry the flags).
PKG_CONFIG_PATH="$PFX/lib/pkgconfig" cmake -S . -B build/fuzz \
  -DCMAKE_BUILD_RPATH="$PFX/lib" \
  -DBUILD_FUZZER=ON -DBUILD_TESTING=OFF -DBUILD_MANPAGES=OFF -DBUILD_PAMU2FCFG=OFF -DBUILD_MODULE=OFF \
  -DCMAKE_EXPORT_COMPILE_COMMANDS=ON \
  -DCMAKE_C_FLAGS="$SANITIZER_FLAGS $DEBUG_FLAGS" \
  -DCMAKE_EXE_LINKER_FLAGS="$SRC/build/lsan_off.o"
cmake --build build/fuzz -j"$MAYHEM_JOBS" --target fuzz_auth fuzz_format_parsers
for t in fuzz_auth fuzz_format_parsers; do
  cp -f "build/fuzz/fuzz/$t" "/mayhem/$t"
done

# 2) Standalone (non-fuzzer) reproducers: same harness compile flags as cmake used, standalone main instead of libFuzzer.
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o build/standalone_main.o
for t in fuzz_auth fuzz_format_parsers; do
  srcs=("fuzz/$t.c"); [ "$t" = fuzz_auth ] && srcs+=(fuzz/pack.c mayhem/standalone_mutate_stub.c)
  flags=$(python3 - "$SRC/build/fuzz/compile_commands.json" "$t.c" <<'PY'
import json, shlex, sys
cmds = json.load(open(sys.argv[1]))
c = [x for x in cmds if x["file"].endswith("/" + sys.argv[2])][0]
a = shlex.split(c["command"])[1:]
out, skip = [], False
for i, x in enumerate(a):
    if skip: skip = False; continue
    if x in ("-o", "-c", "-MF", "-MT", "-MQ"): skip = True; continue
    if x in ("-MD", "-MMD") or x.endswith(".c") or x == "-fsanitize=fuzzer": continue
    out.append(x)
print(" ".join(shlex.quote(x) for x in out))
PY
)
  eval "$CC $flags -fsanitize=fuzzer-no-link build/standalone_main.o ${srcs[*]} build/lsan_off.o \
    -Lbuild/fuzz/fuzz -lpam_u2f_fuzz -L$PFX/lib -lfido2 -Wl,-rpath,$SRC/build/fuzz/fuzz -Wl,-rpath,$PFX/lib -o /mayhem/$t-standalone"
done

# 3) Test suite + oracle with the project's NORMAL flags (clean, independent build).
cmake -S . -B build/tests -DBUILD_TESTING=ON -DBUILD_MANPAGES=OFF -DBUILD_PAMU2FCFG=OFF \
  -DCMAKE_C_FLAGS="$COVERAGE_FLAGS"
cmake --build build/tests -j"$MAYHEM_JOBS"
cmake --build build/tests --target pam_u2f_testing
$CC -O1 $COVERAGE_FLAGS -DPAM_U2F_TESTING -DSCONFDIR='"/etc/security"' -I. mayhem/oracle.c \
  build/tests/tests/libpam_u2f_testing.a $(pkg-config --libs libcrypto libfido2) -lpam -o build/tests/oracle
