#!/usr/bin/env bash
# sign-rpm-set.sh — create a signed copy of an unsigned Hagistack RPM set
# (P3-E6 release preparation).
#
#   GNUPGHOME=/isolated/signing/keyring ./sign-rpm-set.sh \
#       --in DIR --out NEW_DIR --key FPR [--verify-keys FILE --verify-key-dir DIR]
#
# The input is never modified. The output gets:
#   repo/*.rpm                 every binary RPM signed with rpmsign
#   repo/RPM-SHA256SUMS?       no: RPM-SHA256SUMS at the set root, recalculated
#   repo/repodata/...          regenerated, with repomd.xml.asc (SHA-256, armored)
#   srpms/*.src.rpm            every source RPM signed with rpmsign
#   build-env.lock             copied if present
#
# The private key stays in GNUPGHOME (or the gpg-agent); this script never
# copies, prints or stores it. It refuses a key it cannot find, an input that
# already carries signatures, symlinks/non-regular files, and an output that
# exists. If --verify-keys is given, rpm_sigcheck.py must accept the signed
# RPMs and the repomd signature with that approved-key file before success.
# The output is a new set with its own identity: never treat the unsigned
# input identity and this signed identity as the same hash.
set -euo pipefail

die(){ printf 'STOP: %s\n' "$*" >&2; exit 1; }
ok(){ printf '  ok    %s\n' "$*"; }
IN=""; OUT=""; KEY=""; VKEYS=""; VKEYDIR=""
while [ $# -gt 0 ]; do
    case "$1" in
        --in) IN="${2:-}"; shift 2 ;;
        --out) OUT="${2:-}"; shift 2 ;;
        --key) KEY="${2:-}"; shift 2 ;;
        --verify-keys) VKEYS="${2:-}"; shift 2 ;;
        --verify-key-dir) VKEYDIR="${2:-}"; shift 2 ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
        *) die "unknown option $1" ;;
    esac
done
[ -n "$IN" ] && [ -n "$OUT" ] && [ -n "$KEY" ] || die "--in, --out and --key are required"
[[ "$KEY" =~ ^[0-9A-Fa-f]{40}$ ]] || die "--key must be a full 40-hex primary fingerprint"
for t in rpm rpmsign gpg createrepo_c sha256sum python3 realpath; do
    command -v "$t" >/dev/null || die "$t is required"
done
HERE="$(cd "$(dirname "$0")" && pwd)"
IN="$(realpath -e -- "$IN")" || die "cannot resolve --in"
[ -d "$IN/repo" ] && [ ! -L "$IN/repo" ] || die "--in has no repo directory"
[ -d "$IN/srpms" ] && [ ! -L "$IN/srpms" ] || die "--in has no srpms directory"
[ -f "$IN/RPM-SHA256SUMS" ] && [ ! -L "$IN/RPM-SHA256SUMS" ] || die "--in has no RPM-SHA256SUMS"
[ ! -e "$OUT" ] || [ -z "$(ls -A "$OUT" 2>/dev/null)" ] || die "--out exists and is not empty"
OUT="$(realpath -m -- "$OUT")"
case "$OUT/" in "$IN"/*) die "--out must not be inside --in" ;; esac
case "$IN/" in "$OUT"/*) die "--in must not be inside --out" ;; esac
[ ! -e "$OUT/repo/repodata/repomd.xml.asc" ] || die "output already has a repomd signature"
if [ -n "$VKEYS" ] && [ -z "$VKEYDIR" ]; then VKEYDIR="$(dirname "$VKEYS")"; fi

# The key must be present in the explicitly selected keyring.
GH="${GNUPGHOME:-}"
[ -n "$GH" ] || die "GNUPGHOME must name the isolated signing keyring (never the user's default keyring)"
[ -d "$GH" ] || die "GNUPGHOME $GH is not a directory"
GNUPGHOME="$GH" gpg --batch --no-tty --list-secret-keys --with-colons -- "$KEY" 2>/dev/null \
    | awk -F: '$1=="sec"||$1=="ssb"{found=1} END{exit !found}' \
    || die "signing key $KEY is not in GNUPGHOME"

# Refuse symlinks/non-regular files in the input and any already-signed RPM.
bad="$(find "$IN/repo" "$IN/srpms" -mindepth 1 ! -type f ! -type d -printf '%p\n' | head -5)"
[ -z "$bad" ] || die "input contains non-regular entries: $bad"
for pattern in "$IN"/repo/*.rpm "$IN"/srpms/*.src.rpm; do
    [ -f "$pattern" ] || continue
    sig="$(rpm -qp --qf '%{SIGPGP:pgpsig}\n%{SIGGPG:pgpsig}\n%{RSAHEADER:pgpsig}\n%{DSAHEADER:pgpsig}\n' "$pattern" 2>/dev/null || true)"
    if printf '%s\n' "$sig" | grep -q '[^[:space:]]' && printf '%s\n' "$sig" | grep -vqx '(none)'; then
        die "input RPM already carries a signature: ${pattern##*/} (sign an unsigned candidate set only)"
    fi
done

mkdir -p "$OUT/repo" "$OUT/srpms"
umask 022
chmod 0755 "$OUT" "$OUT/repo" "$OUT/srpms"
cp -p "$IN"/repo/*.rpm "$OUT/repo/"
cp -p "$IN"/srpms/*.src.rpm "$OUT/srpms/"
if [ -f "$IN/build-env.lock" ] && [ ! -L "$IN/build-env.lock" ]; then cp -p "$IN/build-env.lock" "$OUT/"; fi
[ "$(find "$OUT/repo" -maxdepth 1 -name '*.rpm' | wc -l)" -gt 0 ] || die "input repo has no RPMs"
[ "$(find "$OUT/srpms" -maxdepth 1 -name '*.src.rpm' | wc -l)" -gt 0 ] || die "input srpms has no source RPMs"

echo "== signing binary and source RPMs with key $KEY"
mapfile -t rpms < <(find "$OUT/repo" -maxdepth 1 -name '*.rpm' -printf '%f\n' | LC_ALL=C sort)
mapfile -t srpms < <(find "$OUT/srpms" -maxdepth 1 -name '*.src.rpm' -printf '%f\n' | LC_ALL=C sort)
( cd "$OUT/repo" && GNUPGHOME="$GH" rpmsign --addsign --define "_gpg_name $KEY" "${rpms[@]}" ) >/dev/null 2>&1 \
    || die "rpmsign failed for binary RPMs"
( cd "$OUT/srpms" && GNUPGHOME="$GH" rpmsign --addsign --define "_gpg_name $KEY" "${srpms[@]}" ) >/dev/null 2>&1 \
    || die "rpmsign failed for source RPMs"
ok "${#rpms[@]} binary RPMs and ${#srpms[@]} source RPMs signed"

echo "== recalculating RPM-SHA256SUMS and repodata"
( cd "$OUT/repo" && LC_ALL=C ls *.rpm | LC_ALL=C sort | while IFS= read -r n; do
    printf '%s  %s\n' "$(sha256sum "$n" | cut -d' ' -f1)" "$n"
done ) > "$OUT/RPM-SHA256SUMS"
chmod 0644 "$OUT/RPM-SHA256SUMS"
rm -rf "$OUT/repo/repodata"
createrepo_c --quiet --general-compress-type=gz "$OUT/repo" || die "createrepo_c failed"
GNUPGHOME="$GH" gpg --batch --yes --armor --detach-sign --digest-algo SHA256 \
    --local-user "$KEY" --output "$OUT/repo/repodata/repomd.xml.asc" \
    "$OUT/repo/repodata/repomd.xml" || die "could not sign repodata/repomd.xml"
[ -s "$OUT/repo/repodata/repomd.xml.asc" ] || die "repomd signature is empty"
find "$OUT" -type d -exec chmod 0755 {} +
find "$OUT" -type f -exec chmod 0644 {} +
ok "repodata regenerated and repomd.xml.asc written (SHA-256, armored)"

if [ -n "$VKEYS" ]; then
    [ -f "$VKEYS" ] && [ ! -L "$VKEYS" ] || die "--verify-keys is missing or a symlink"
    python3 -I "$HERE/rpm_sigcheck.py" --keys-file "$VKEYS" --key-dir "$VKEYDIR" \
        --rpm-dir "$OUT/repo" --sums "$OUT/RPM-SHA256SUMS" --repomd-repo "$OUT/repo" \
        || die "approved-key verification of the signed set failed"
    ok "approved-key verification passed for RPMs and repomd.xml.asc"
fi

IN_ID=""; [ -f "$IN/RPM-SHA256SUMS" ] && IN_ID="$(sha256sum "$IN/RPM-SHA256SUMS" | cut -d' ' -f1)"
OUT_ID="$(sha256sum "$OUT/RPM-SHA256SUMS" | cut -d' ' -f1)"
echo "input set identity (unsigned): ${IN_ID:-unknown}"
echo "signed set directory: $OUT"
echo "signed set identity: $OUT_ID"
echo "The signed set has a different identity; update the approved transition list, manifest, bundle records and acceptance evidence to name it explicitly. Nothing was published."
