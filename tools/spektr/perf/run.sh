#!/usr/bin/env bash
# Linux x86_64. Optional first argument: a NEW directory for CSVs.
set -euo pipefail
export LC_ALL=C
here=$(cd "$(dirname "$0")" && pwd)
mod="$here/../../../native/shared/spektr"
cxx=${CXX:-g++}
[[ "$(uname -s)/$(uname -m)" == Linux/x86_64 ]] || { echo "Needs Linux x86_64" >&2; exit 2; }
(( $# <= 1 )) || { echo "usage: bash run.sh [new-output-directory]" >&2; exit 2; }
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
export TMPDIR="$tmp"
out=$tmp
if (( $# == 1 )); then mkdir -- "$1"; out=$1; fi
flags=(-std=c++17 -O3 -fwrapv -ffp-contract=off -fno-lto)
{
    printf 'Host: %s\n' "$(uname -smr)"
    grep -m1 '^model name' /proc/cpuinfo || true
    "$cxx" --version | sed -n '1p'
    printf 'Flags: %s\n' "${flags[*]}"
    (cd "$mod" && sha256sum Invizent.h Invizent.cpp)
    (cd "$here" && sha256sum ../Candidates.cpp Reference.cpp Reference.h bench.cpp run.sh report.py)
} | tee "$out/environment.txt" >&2
"$cxx" "${flags[@]}" -c "$mod/Invizent.cpp" -o "$tmp/new.o"
"$cxx" "${flags[@]}" -Dspektr_luma=spektr_old_luma -Dspektr_wavebars=spektr_old_wavebars \
    -c "$here/../Candidates.cpp" -o "$tmp/old.o"
"$cxx" "${flags[@]}" -I"$mod" -Wall -Wextra -c "$here/Reference.cpp" -o "$tmp/reference.o"
"$cxx" "${flags[@]}" -I"$mod" -Wall -Wextra -c "$here/bench.cpp" -o "$tmp/bench.o"
"$cxx" "${flags[@]}" "$tmp/bench.o" "$tmp/reference.o" "$tmp/new.o" "$tmp/old.o" -o "$tmp/bench"
# The timed loop must call external functions in both directions. No LTO.
nm -uC "$tmp/bench.o" > "$tmp/symbols"
for name in wavebars upscale luma choose network_tier; do
    grep -q "original_$name" "$tmp/symbols"
    grep -q "spektr_$name" "$tmp/symbols"
done
grep -q spektr_old_luma "$tmp/symbols"
"$tmp/bench" 2>&1 | tee "$out/parity.txt" >&2
# Each sample starts a new native executable from bash. No Python parent
# or in-process comparisons can inflate the measured process's VmHWM.
triples=(012 210 120 021 201 102)
quads=(0132 1203 2310 3021)
{
    echo 'task,variant,round,calls,elapsed_ns,peak_kib,digest'
    for task in upscale2 upscale4 luma wave600 wave20000 choose2 choose32 tier; do
        for ((r=0;r<12;r++)); do
            case "$task" in
                luma) order=${quads[r%4]} ;;
                tier) if ((r%2)); then order=20; else order=02; fi ;;
                *) order=${triples[r%6]} ;;
            esac
            for ((i=0;i<${#order};i++)); do
                "$tmp/bench" "$task" "${order:i:1}" "$r"
            done
        done
    done
} > "$out/raw.csv"
python3 "$here/report.py" "$out/raw.csv" | tee "$out/summary.csv"
