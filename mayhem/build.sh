#!/usr/bin/env bash
#
# mayhem/build.sh — build fut's fuzz harnesses and the test transpiler.
#
# fut has no build system beyond `c++ -std=c++20 fut.cpp libfut.cpp` (libfut.cpp/.hpp are checked-in,
# generated from the *.fu sources). Everything lands in mayhem/out/ (gitignored):
#   out/fut                      fut built with normal flags: the test.sh oracle AND the generator of
#                                the LSP server's C++ source
#   out/lsp/lsp.{cpp,hpp}        editors/lsp/lsp.fu + the compiler front end, transpiled by out/fut
#   out/fuzz_<t>, out/fuzz_<t>-standalone   libFuzzer target + run-once reproducer per target
set -euo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
: "${COVERAGE_FLAGS=}"
: "${SRC:=/mayhem}"
export SANITIZER_FLAGS DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

# Compile jobs run in parallel; a bare `wait` would swallow their failures, so wait on each pid.
PIDS=()
wait_all() { local p; for p in "${PIDS[@]}"; do wait "$p"; done; PIDS=(); }

cd "$SRC"
OUT="$SRC/mayhem/out"
OBJ="$OUT/obj"
mkdir -p "$OUT" "$OBJ" "$OUT/lsp"

# 1) fut with the project's NORMAL flags (Makefile: CXXFLAGS = -Wall -O2, -std=c++20).
$CXX -std=c++20 -O2 $COVERAGE_FLAGS -o "$OUT/fut" fut.cpp libfut.cpp

# 2) The LSP server source, generated exactly as editors/lsp/Makefile does (fut -o lsp.cpp ...).
"$OUT/fut" -o "$OUT/lsp/lsp.cpp" editors/lsp/lsp.fu Lexer.fu AST.fu Parser.fu Sema.fu SymbolReferenceVisitor.fu

# 3) Sanitized objects: the transpiler library, the LSP server, the LSan hook and the standalone driver.
# -fsanitize=fuzzer-no-link: SanCov on the library itself, not only on the harness TU.
FUZZ_CXXFLAGS="-std=c++20 -O1 $SANITIZER_FLAGS -fsanitize=fuzzer-no-link $DEBUG_FLAGS"
$CXX $FUZZ_CXXFLAGS -c libfut.cpp -o "$OBJ/libfut.o" & PIDS+=($!)
$CXX $FUZZ_CXXFLAGS -c "$OUT/lsp/lsp.cpp" -o "$OBJ/lsp.o" & PIDS+=($!)
wait_all
$CXX $SANITIZER_FLAGS $DEBUG_FLAGS -c mayhem/lsan_off.cc -o "$OBJ/lsan_off.o"
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$STANDALONE_FUZZ_MAIN" -o "$OBJ/standalone_main.o"

# 4) Harnesses. fuzz_fut.cpp is one harness compiled per generator group (FUT_LANGS, the
#    languages FuConsoleHost::emit is asked for; empty = parse + Sema only).
build_target() {  # name harness-object lib-object
	$CXX $FUZZ_CXXFLAGS $LIB_FUZZING_ENGINE "$2" "$3" "$OBJ/lsan_off.o" -o "$OUT/$1"
	$CXX $FUZZ_CXXFLAGS "$2" "$3" "$OBJ/lsan_off.o" "$OBJ/standalone_main.o" -o "$OUT/$1-standalone"
}
declare -A LANGS=(
	[fuzz_sema]=""
	[fuzz_gen_java]="java"
	[fuzz_gen_c]="c,cl"
	[fuzz_gen_cpp]="cpp"
	[fuzz_gen_js]="js,ts,d.ts"
	[fuzz_gen_py_swift]="py,swift"
	[fuzz_gen_cs_d]="cs,d"
)
for t in "${!LANGS[@]}"; do
	$CXX $FUZZ_CXXFLAGS -I. "-DFUT_LANGS=\"${LANGS[$t]}\"" -c mayhem/harnesses/fuzz_fut.cpp -o "$OBJ/$t.o" & PIDS+=($!)
done
$CXX $FUZZ_CXXFLAGS -I"$OUT/lsp" -c mayhem/harnesses/fuzz_lsp.cpp -o "$OBJ/fuzz_lsp.o" & PIDS+=($!)
wait_all
for t in "${!LANGS[@]}"; do
	build_target "$t" "$OBJ/$t.o" "$OBJ/libfut.o"
done
build_target fuzz_lsp "$OBJ/fuzz_lsp.o" "$OBJ/lsp.o"
ls -la "$OUT"
