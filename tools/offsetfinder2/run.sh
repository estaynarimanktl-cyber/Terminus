#!/bin/bash
# OffsetFinder2 - run.sh
# Constantin Clerc (c22dev) - 0.1.0

HERE="$(cd "$(dirname "$0")" && pwd)"
PY="${PYTHON:-python3}"
TEMPLATES="$HERE/../../resources"
PROFILES="$HERE/../../device_profiles"
OUTDIR="$HERE/offsets"

usage() {
    cat <<'EOF'
usage: ./run.sh [IPSW URL | kernelcache.raw | txt file of IPSW URLs] [options]

options run.sh takes itself:
  --device <id>     product type (iPhone19,2); only for a local kernelcache or
                    an IPSW that holds several kernelcaches
  --build <build>   build id (24A446); only for a local kernelcache
  --version <ver>   iOS version, only for the output file name
  --evidence <json> device profile evidence JSON (default: the repo device_profiles/<device>-<build>.json)
  -o, --out <dir>   where the .h goes (default: offsets/)

anything else goes to terminus_profile.py (try --help there)
EOF
}

echo "OffsetFinder2 (for Terminus) - made by c22dev"
echo "Credits: Revealer-team (Terminus)"

INPUT=""
DEVICE=""
BUILD=""
VERSION=""
EVIDENCE=""
EXTRA=()

while [ $# -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --device|--machine) DEVICE="$2"; shift 2 ;;
        --build) BUILD="$2"; shift 2 ;;
        --version) VERSION="$2"; shift 2 ;;
        --evidence) EVIDENCE="$2"; shift 2 ;;
        -o|--out) OUTDIR="$2"; shift 2 ;;
        --) shift; break ;;
        --soc|--read-sink|--write-sink|--read-post-object-link-offset|\
        --exact-bind-vector-offset|--read-template|--zero-template|--scratch|\
        --trace-ring|--trace-ring-base|--trace-ring-counter|--capabilities)
            EXTRA+=("$1" "$2"); shift 2 ;;
        --no-bulk) EXTRA+=("$1"); shift ;;
        --*=*) EXTRA+=("$1"); shift ;;
        -*) echo "error: unknown option $1 (see --help)" >&2; exit 1 ;;
        *) INPUT="$1"; shift ;;
    esac
done

if [ -z "$INPUT" ]; then
    read -r -p "Enter the IPSW URL or the path to a kernelcache: " INPUT
fi

case "$INPUT" in
    *.txt|*.TXT)
        if [ -f "$INPUT" ]; then
            status=0
            while IFS= read -r line || [ -n "$line" ]; do
                [ -z "$line" ] && continue
                args=("$line")
                [ -n "$DEVICE" ] && args+=(--device "$DEVICE")
                [ -n "$VERSION" ] && args+=(--version "$VERSION")
                [ -n "$EVIDENCE" ] && args+=(--evidence "$EVIDENCE")
                args+=(-o "$OUTDIR")
                args+=("${EXTRA[@]}")
                "$0" "${args[@]}" || status=1
            done < "$INPUT"
            exit $status
        fi
        ;;
esac

TEMP_DIR=""
if case "$INPUT" in http://*|https://*) true ;; *) false ;; esac; then
    if ! command -v ipsw >/dev/null 2>&1; then
        echo "error: the ipsw CLI is needed for IPSW URLs (brew install blacktop/tap/ipsw)" >&2
        exit 1
    fi
    TEMP_DIR="$(mktemp -d)"
    echo "Extracting kernelcache from the IPSW (HTTP ranges, no full download)..."
    IPFW=()
    [ -n "$DEVICE" ] && IPFW+=(--device "$DEVICE")
    if ! ipsw extract --kernel --remote "${IPFW[@]}" -o "$TEMP_DIR" "$INPUT" >/dev/null 2>&1; then
        rm -rf "$TEMP_DIR"
        echo "error: ipsw could not extract the kernelcache from that URL" >&2
        exit 1
    fi
    FOUND="$(find "$TEMP_DIR" -type f -name 'kernelcache.release.*' | sort)"
    COUNT="$(printf '%s\n' "$FOUND" | grep -c . || true)"
    if [ "$COUNT" -ne 1 ]; then
        rm -rf "$TEMP_DIR"
        echo "error: found $COUNT kernelcaches in this IPSW; pass --device <identifier>" >&2
        exit 1
    fi
    KC="$FOUND"
    # ipsw names the folder <build>__<device>, e.g. 24A446__iPhone19,2
    BASEDIR="$(basename "$(dirname "$KC")")"
    BUILD="${BUILD:-${BASEDIR%%__*}}"
    DEVICE="${DEVICE:-${BASEDIR#*__}}"
    case "$DEVICE" in
        *_*)
            # one kernelcache shared by several product types, e.g. iPhone12,3_5:
            # the profile has to know which machine it is for
            rm -rf "$TEMP_DIR"
            echo "error: this IPSW shares one kernelcache between several devices ($DEVICE)" >&2
            echo "       pass --device <identifier> (e.g. ${DEVICE%%_*}) to pick one" >&2
            exit 1
            ;;
    esac
    if [ -z "$VERSION" ]; then
        VERSION="$(basename "$INPUT" | sed -n 's/.*_\([0-9][0-9.]*\)_\([0-9A-Za-z]*\)_Restore\.ipsw$/\1/p')"
    fi
else
    if [ ! -f "$INPUT" ]; then
        echo "error: no such file: $INPUT" >&2
        exit 1
    fi
    KC="$INPUT"
fi

if [ -z "$DEVICE" ] || [ -z "$BUILD" ]; then
    echo "error: need --device <identifier> and --build <build> for a local kernelcache" >&2
    exit 1
fi

if [ -z "$EVIDENCE" ]; then
    lc_device="$(printf '%s' "$DEVICE" | tr '[:upper:]' '[:lower:]')"
    lc_build="$(printf '%s' "$BUILD" | tr '[:upper:]' '[:lower:]')"
    GUESS="$PROFILES/${lc_device}-${lc_build}.json"
    [ -f "$GUESS" ] && EVIDENCE="$GUESS"
fi

TMPOUT="$(mktemp)"
PYARGS=("$HERE/terminus_profile.py" --kernelcache "$KC" --machine "$DEVICE" --build "$BUILD" --templates "$TEMPLATES")
[ -n "$EVIDENCE" ] && PYARGS+=(--evidence "$EVIDENCE")
PYARGS+=("${EXTRA[@]}")

if ! "$PY" "${PYARGS[@]}" > "$TMPOUT"; then
    rm -f "$TMPOUT"
    [ -n "$TEMP_DIR" ] && rm -rf "$TEMP_DIR"
    echo >&2
    echo "error: could not build the profile. If it says a field is missing, pass the" >&2
    echo "ANE kext facts on the command line (see README, 'What it finds')." >&2
    exit 1
fi

mkdir -p "$OUTDIR"
NAME="$DEVICE${VERSION:+ $VERSION} $BUILD.h"
OUTFILE="$OUTDIR/$NAME"
{
    echo "/*"
    if [ -n "$VERSION" ]; then
        echo " * Terminus target profile for $DEVICE on $VERSION ($BUILD)"
    else
        echo " * Terminus target profile for $DEVICE ($BUILD)"
    fi
    echo " * Generated by OffsetFinder2 (for Terminus) - made by c22dev"
    echo " *"
    echo " * Paste this entry into kProfiles[] in sources/krw/target_profile.m"
    echo " */"
    echo
    cat "$TMPOUT"
} > "$OUTFILE"
rm -f "$TMPOUT"
[ -n "$TEMP_DIR" ] && rm -rf "$TEMP_DIR"

echo "Offsets written to $OUTFILE"
