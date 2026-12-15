#!/bin/sh
# apply-patches.sh — apply qualified patch series for a profile, fail hard on drift
# Usage: ./scripts/apply-patches.sh --profile g615-v11-csf [--mesa work/mesa]
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE=""; MESA="$ROOT/work/mesa"
while [ $# -gt 0 ]; do case "$1" in
  --profile) PROFILE="$2"; shift 2;;
  --mesa) MESA="$2"; shift 2;;
  *) echo "unknown arg $1" >&2; exit 2;;
esac; done
[ -n "$PROFILE" ] || { echo "--profile required" >&2; exit 2; }
PROFILE_FILE="$ROOT/profiles/$PROFILE.json"
[ -f "$PROFILE_FILE" ] || { echo "PROFILE-MISSING: $PROFILE_FILE" >&2; exit 1; }
ARCH="$(python3 -c "import json;print(json.load(open('$PROFILE_FILE'))['panArch'])")"
FRONTEND="$(python3 -c "import json;print(json.load(open('$PROFILE_FILE'))['frontend'])")"
SERIES="common android kbase-common app-loader wsi"
if [ "$FRONTEND" = "CSF" ]; then
  SERIES="$SERIES csf"
  # The current v10-v14 implementation is carried by the shared csf-v11
  # patch series. There are no csf-v12/csf-v13/csf-v14 directories in this
  # repository: those profiles select PanVK arch at runtime, not patch dirs.
  if [ "$ARCH" -ge 10 ]; then SERIES="$SERIES csf-v11"; else SERIES="$SERIES csf-v$ARCH"; fi
else
  SERIES="$SERIES jm-v$ARCH"
fi
# Build the universal ICD stack: CSF v10-v14 plus the JM v9 and Bifrost v6/v7
# backends. Keep this identical for every CSF target profile.
if [ "$FRONTEND" = "CSF" ] && [ "$ARCH" -ge 10 ]; then SERIES="$SERIES jm-v9 jm-v7"; fi
echo "profile=$PROFILE arch=$ARCH frontend=$FRONTEND series: $SERIES"

# Fail closed: a missing architecture family must never produce an apparently
# successful "build" from unpatched upstream Mesa.
for fam in $SERIES; do
  [ -d "$ROOT/patches/$fam" ] || {
    echo "PATCH-FAMILY-MISSING: required family '$fam' for profile '$PROFILE' is absent" >&2
    exit 1
  }
  if ! find "$ROOT/patches/$fam" -maxdepth 1 -type f -name '*.patch' -print -quit | grep -q .; then
    echo "PATCH-FAMILY-EMPTY: required family '$fam' for profile '$PROFILE' has no patches" >&2
    exit 1
  fi
done

git -C "$MESA" status --porcelain | head -n 5
APPLIED=0
for fam in $SERIES; do
  for p in "$ROOT"/patches/"$fam"/*.patch; do
    [ -e "$p" ] || continue
    echo "APPLY [$fam] $(basename "$p")"
    RECOUNT=""
    if ! git -C "$MESA" apply --check "$p" 2>/dev/null; then
      RECOUNT="--recount"
    fi
    # git apply accepts shifted hunks silently; -v reports them, so fail on any offset.
    # shellcheck disable=SC2086
    if ! VOUT="$(git -C "$MESA" apply $RECOUNT --check -v "$p" 2>&1)"; then
      echo "$VOUT" >&2
      echo "PATCH-DRIFT: $p does not apply" >&2
      exit 1
    fi
    if echo "$VOUT" | grep -qiE 'offset|fuzz'; then
      echo "$VOUT" | grep -iE 'offset|fuzz|Checking' >&2
      echo "PATCH-DRIFT: $p applies only with offset/fuzz (refresh hunk headers)" >&2
      exit 1
    fi
    # shellcheck disable=SC2086
    git -C "$MESA" apply $RECOUNT "$p"
    APPLIED=$((APPLIED+1))
  done
  if [ -d "$ROOT/patches/$fam/files" ]; then
    echo "COPY [$fam] files/ -> mesa tree"
    (cd "$ROOT/patches/$fam/files" && find . -type f ! -name README -print0 | tar --null -cf - -T -) | (cd "$MESA" && tar -xf -)
  fi
done
echo "OK applied=$APPLIED profile=$PROFILE"
