#!/usr/bin/env sh
# Incremental Windows U-Boot builds occasionally try to refresh already-built
# host helpers even though no host source changed.  Reuse the proven binary or
# object named by -o; fail loudly if there is no existing artifact.
set -eu

out=""
dep=""
source_file=""
want_out=0
for arg in "$@"; do
    if [ "$want_out" -eq 1 ]; then
        out="$arg"
        want_out=0
        continue
    fi
    if [ "$arg" = "-o" ]; then
        want_out=1
        continue
    fi
    case "$arg" in
        -Wp,-MD,*) dep=${arg#-Wp,-MD,} ;;
        *.c|*.cc|*.cpp) source_file="$arg" ;;
    esac
done

make_depfile() {
    if [ -n "$dep" ]; then
        printf '%s: %s\n' "$out" "$source_file" > "$dep"
    fi
}

if [ -z "$out" ]; then
    echo "hostcc_reuse: missing -o output in: $*" >&2
    exit 2
fi

if [ -f "$out" ]; then
    make_depfile
    exit 0
fi

if [ -f "$out.exe" ]; then
    cp "$out.exe" "$out"
    make_depfile
    exit 0
fi

echo "hostcc_reuse: no existing artifact for $out" >&2
exit 3
