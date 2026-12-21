#!/usr/bin/env bash
# Real gpg/rpm signature verification tests for rocky10.3/rpm_sigcheck.py
# (M-10 / M-11). Must run on Linux with rpm, rpmbuild, rpmsign, gpg and
# createrepo_c. Uses ONLY throwaway keys generated under an isolated temporary
# GNUPGHOME; never touches the user's keyring or production keys.
#
#   bash rocky10.3/tests/test-rpm-signature-real.sh
#
# Missing prerequisites exit 2 (NOT a pass). No test is skipped.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SIG="$HERE/../rpm_sigcheck.py"
[ "${BASH_VERSINFO[0]}" -ge 4 ] || { echo "needs bash 4 or later" >&2; exit 2; }
for t in rpm rpmbuild rpmsign gpg createrepo_c sha256sum python3; do
    command -v "$t" >/dev/null || { echo "missing required tool: $t" >&2; exit 2; }
done
T="$(mktemp -d "${TMPDIR:-/tmp}/hs-real-sig.XXXXXX")" || exit 2
cleanup() {
    for h in "$T/gnupg" "$T/gnupg-bad" "$T/gnupg-expired"; do
        [ -d "$h" ] && gpgconf --homedir "$h" --kill all >/dev/null 2>&1 || true
    done
    rm -rf "$T"
}
trap cleanup EXIT
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2" | head -20; }

gen_key() {   # gen_key <homedir> <name> [gpg extra args...]
    local home="$1" name="$2"; shift 2
    mkdir -p "$home"; chmod 700 "$home"
    GNUPGHOME="$home" gpg --batch --pinentry-mode loopback --passphrase '' "$@" \
        --quick-generate-key "$name <test@example.invalid>" rsa3072 sign 2d >/dev/null 2>&1
}
key_fpr() { GNUPGHOME="$1" gpg --batch --with-colons --with-fingerprint --list-keys | awk -F: '$1=="fpr"{print $10; exit}'; }
export_key() { GNUPGHOME="$1" gpg --batch --armor --export "$2" > "$3"; }

gen_key "$T/gnupg" "Hagistack Test Signing Key" || { echo "cannot generate test key" >&2; exit 2; }
FPR="$(key_fpr "$T/gnupg")"
[ -n "$FPR" ] || { echo "cannot read test key fingerprint" >&2; exit 2; }
export_key "$T/gnupg" "$FPR" "$T/test-key.asc"
KSHA="$(sha256sum "$T/test-key.asc" | cut -d' ' -f1)"
printf '%s %s test-key.asc\n' "$FPR" "$KSHA" > "$T/approved-keys"

gen_key "$T/gnupg-bad" "Other Test Signing Key" || { echo "cannot generate second test key" >&2; exit 2; }
FPR_BAD="$(key_fpr "$T/gnupg-bad")"

# Expired throwaway key: created with faked system time so its expiry is in the past.
mkdir -p "$T/gnupg-expired"; chmod 700 "$T/gnupg-expired"
GNUPGHOME="$T/gnupg-expired" gpg --batch --faked-system-time 20200101T000000 \
    --pinentry-mode loopback --passphrase '' \
    --quick-generate-key "Expired Test Key <test@example.invalid>" rsa3072 sign 1d >/dev/null 2>&1 || true
FPR_EXPIRED="$(GNUPGHOME="$T/gnupg-expired" gpg --batch --with-colons --with-fingerprint --list-keys 2>/dev/null | awk -F: '$1=="fpr"{print $10; exit}')"
if [ -n "$FPR_EXPIRED" ]; then
    export_key "$T/gnupg-expired" "$FPR_EXPIRED" "$T/expired-key.asc"
fi

mkdir -p "$T/rpmbuild/SPECS" "$T/signed" "$T/unsigned"
for n in alpha beta; do
    cat > "$T/rpmbuild/SPECS/hs-test-$n.spec" <<EOF
Name: hs-test-$n
Version: 1.0
Release: 1
Summary: hagistack signature test fixture $n
License: MIT
BuildArch: noarch
%description
fixture
%install
mkdir -p %{buildroot}/usr/share/hs-test
echo $n > %{buildroot}/usr/share/hs-test/$n
%files
/usr/share/hs-test/$n
EOF
    rpmbuild --define "_topdir $T/rpmbuild" -bb "$T/rpmbuild/SPECS/hs-test-$n.spec" >/dev/null 2>&1 \
        || { echo "fixture rpmbuild failed" >&2; exit 2; }
    cp "$T"/rpmbuild/RPMS/noarch/hs-test-$n-1.0-1.noarch.rpm "$T/unsigned/"
done

make_set() {   # make_set <dir> <source-rpm-dir>
    local dest="$1" src="$2"
    rm -rf "$dest"; mkdir -p "$dest/repo"
    cp "$src"/*.rpm "$dest/repo/"
    ( cd "$dest/repo" && ls *.rpm | LC_ALL=C sort | while IFS= read -r n; do
        printf '%s  %s\n' "$(sha256sum "$n" | cut -d' ' -f1)" "$n"; done ) > "$dest/RPM-SHA256SUMS"
}
run_sig() {   # run_sig <set> [keys-file] [key-dir] [gpg-home] [rpm-cmd]
    local set="$1" keys="${2:-$T/approved-keys}" kdir="${3:-$T}" ghome="${4:-$T/gnupg}" rpmcmd="${5:-rpm}"
    GNUPGHOME="$ghome" python3 -I "$SIG" --keys-file "$keys" --key-dir "$kdir" \
        --rpm-dir "$set/repo" --sums "$set/RPM-SHA256SUMS" --gpg-cmd gpg --rpm-cmd "$rpmcmd" 2>&1
}
expect_ok() { local n="$1" out="$2" rc="$3"; if [ "$rc" -eq 0 ]; then pass "$n"; else fail "$n" "rc=$rc $out"; fi; }
expect_bad() { local n="$1" out="$2" rc="$3" re="$4"; if [ "$rc" -ne 0 ] && grep -qE "$re" <<<"$out"; then pass "$n"; else fail "$n" "rc=$rc wanted /$re/: $out"; fi; }

# Keep the pristine unsigned fixtures separate; sign dedicated copies.
cp -a "$T/unsigned" "$T/good-src"
mkdir -p "$T/bad-src"; cp -a "$T/unsigned/." "$T/bad-src/"
GNUPGHOME="$T/gnupg" rpmsign --addsign --define "_gpg_name $FPR" \
    "$T/good-src/hs-test-alpha-1.0-1.noarch.rpm" "$T/good-src/hs-test-beta-1.0-1.noarch.rpm" >/dev/null 2>&1 \
    || { echo "rpmsign (approved key) failed" >&2; exit 2; }
GNUPGHOME="$T/gnupg-bad" rpmsign --addsign --define "_gpg_name $FPR_BAD" \
    "$T/bad-src/hs-test-beta-1.0-1.noarch.rpm" >/dev/null 2>&1 \
    || { echo "rpmsign (second key) failed" >&2; exit 2; }
rm -f "$T/bad-src/hs-test-alpha-1.0-1.noarch.rpm"
make_set "$T/good" "$T/good-src"
# P3-E6: signed repodata (repomd.xml.asc, SHA-256) for the same signed set.
createrepo_c --quiet --general-compress-type=gz "$T/good/repo" >/dev/null 2>&1 || { echo "createrepo_c failed" >&2; exit 2; }
GNUPGHOME="$T/gnupg" gpg --batch --yes --armor --detach-sign --digest-algo SHA256 \
    --local-user "$FPR" --output "$T/good/repo/repodata/repomd.xml.asc" \
    "$T/good/repo/repodata/repomd.xml" >/dev/null 2>&1 || { echo "repomd signing failed" >&2; exit 2; }
run_repomd() {   # run_repomd <set> [keys-file] [key-dir] [gpg-home]
    local set="$1" keys="${2:-$T/approved-keys}" kdir="${3:-$T}" ghome="${4:-$T/gnupg}"
    GNUPGHOME="$ghome" python3 -I "$SIG" --keys-file "$keys" --key-dir "$kdir" \
        --rpm-dir "$set/repo" --sums "$set/RPM-SHA256SUMS" --repomd-repo "$set/repo" \
        --gpg-cmd gpg --rpm-cmd rpm 2>&1
}

out="$(run_sig "$T/good")"; rc=$?
expect_ok "real: two approved-key-signed RPMs pass with isolated approved keyring" "$out" "$rc"
out="$(run_repomd "$T/good")"; rc=$?
expect_ok "real: approved-key SHA-256 repomd signature passes" "$out" "$rc"

# Isolated rpmdb effectiveness: the system/default rpmdb must not trust the test key.
rpm --dbpath "$T/empty-rpmdb" --initdb >/dev/null 2>&1 || true
sysout="$(GNUPGHOME="$T/gnupg" rpm --dbpath "$T/empty-rpmdb" -Kv "$T/good/repo/hs-test-alpha-1.0-1.noarch.rpm" 2>&1)"; sysrc=$?
if [ "$sysrc" -ne 0 ] || grep -qE 'NOKEY|NOTTRUSTED|NOT OK|NOKEY' <<<"$sysout"; then
    pass "real: empty rpmdb reports NOKEY/NOTTRUSTED for the test-signed RPM (isolated keyring is meaningful)"
else
    fail "real: empty rpmdb unexpectedly trusted the test key" "rc=$sysrc $sysout"
fi

# Replacement during signature verification: a wrapper appends to the RPM only
# after the real `rpm --dbpath ... -Kv` succeeds. rpm_sigcheck.py must notice
# the post-verification SHA-256 change and refuse the set.
REAL_RPM="$(command -v rpm)"
cat > "$T/rpm-replace-wrapper" <<WRAP
#!/usr/bin/env bash
target="\${!#}"
case " \$* " in *" -Kv "*) mark=1 ;; *) mark=0 ;; esac
"$REAL_RPM" "\$@"
rc=\$?
if [ "\$mark" = 1 ] && [ "\$rc" -eq 0 ] && [ -f "\$target" ]; then
    printf 'replaced' >> "\$target"
fi
exit "\$rc"
WRAP
chmod +x "$T/rpm-replace-wrapper"
rm -rf "$T/replaced"; cp -a "$T/good" "$T/replaced"
out="$(run_sig "$T/replaced" "$T/approved-keys" "$T" "$T/gnupg" "$T/rpm-replace-wrapper")"; rc=$?
expect_bad "real: RPM replaced during verification is refused" "$out" "$rc" "changed during verification"

make_set "$T/unsigned-set" "$T/unsigned"
out="$(run_sig "$T/unsigned-set")"; rc=$?
expect_bad "real: unsigned RPMs are refused" "$out" "$rc" "unsigned|no valid OpenPGP signature"

make_set "$T/unapproved" "$T/good-src"
# beta only was replaced with the copy signed by the unapproved key
cp "$T/bad-src/hs-test-beta-1.0-1.noarch.rpm" "$T/unapproved/repo/"
( cd "$T/unapproved/repo" && ls *.rpm | LC_ALL=C sort | while IFS= read -r n; do
    printf '%s  %s\n' "$(sha256sum "$n" | cut -d' ' -f1)" "$n"; done ) > "$T/unapproved/RPM-SHA256SUMS"
out="$(run_sig "$T/unapproved")"; rc=$?
expect_bad "real: RPM signed by an unapproved key is refused" "$out" "$rc" "unapproved|NOKEY|NOTTRUSTED|signature"

make_set "$T/tampered" "$T/good-src"
cp "$T/good/repo/hs-test-alpha-1.0-1.noarch.rpm" "$T/tampered/repo/"
# Append a byte and publish a matching manifest: internal digest/signature must fail.
printf 'x' >> "$T/tampered/repo/hs-test-alpha-1.0-1.noarch.rpm"
( cd "$T/tampered/repo" && ls *.rpm | LC_ALL=C sort | while IFS= read -r n; do
    printf '%s  %s\n' "$(sha256sum "$n" | cut -d' ' -f1)" "$n"; done ) > "$T/tampered/RPM-SHA256SUMS"
out="$(run_sig "$T/tampered")"; rc=$?
expect_bad "real: tampered RPM is refused" "$out" "$rc" "digest|signature|FAILED"

# P3-E6: unsigned, tampered and unapproved repodata signatures are refused.
rm -rf "$T/repomd-missing"; cp -a "$T/good" "$T/repomd-missing"
rm -f "$T/repomd-missing/repo/repodata/repomd.xml.asc"
out="$(run_repomd "$T/repomd-missing")"; rc=$?
expect_bad "real: missing repomd signature is refused" "$out" "$rc" "repomd|repomd.xml.asc"

rm -rf "$T/repomd-tampered"; cp -a "$T/good" "$T/repomd-tampered"
printf ' ' >> "$T/repomd-tampered/repo/repodata/repomd.xml"
out="$(run_repomd "$T/repomd-tampered")"; rc=$?
expect_bad "real: tampered repomd.xml is refused" "$out" "$rc" "repomd.*invalid|signature"

rm -rf "$T/repomd-asc-tampered"; cp -a "$T/good" "$T/repomd-asc-tampered"
python3 - "$T/repomd-asc-tampered/repo/repodata/repomd.xml.asc" <<'PYTAMPER'
import sys
p = sys.argv[1]
lines = open(p).read().splitlines(keepends=True)
for i, line in enumerate(lines):
    if line and not line.startswith(("-----", "=", "\n")) and line.strip():
        lines[i] = ("A" if line[0] != "A" else "B") + line[1:]
        break
open(p, "w").write("".join(lines))
PYTAMPER
out="$(run_repomd "$T/repomd-asc-tampered")"; rc=$?
expect_bad "real: tampered repomd.xml.asc is refused" "$out" "$rc" "repomd.*invalid|signature"

rm -rf "$T/repomd-asc-trailing"; cp -a "$T/good" "$T/repomd-asc-trailing"
printf 'TRAILING-NOT-SIGNATURE\n' >> "$T/repomd-asc-trailing/repo/repodata/repomd.xml.asc"
out="$(run_repomd "$T/repomd-asc-trailing")"; rc=$?
expect_bad "real: repomd.xml.asc with trailing non-signature data is refused" "$out" "$rc" "single armored|signature"

rm -rf "$T/repomd-unapproved"; cp -a "$T/good" "$T/repomd-unapproved"
GNUPGHOME="$T/gnupg-bad" gpg --batch --yes --armor --detach-sign --digest-algo SHA256 \
    --local-user "$FPR_BAD" --output "$T/repomd-unapproved/repo/repodata/repomd.xml.asc" \
    "$T/repomd-unapproved/repo/repodata/repomd.xml" >/dev/null 2>&1 || { echo "unapproved repomd signing failed" >&2; exit 2; }
out="$(run_repomd "$T/repomd-unapproved")"; rc=$?
expect_bad "real: repomd signed by an unapproved key is refused" "$out" "$rc" "repomd.*invalid|unapproved|signature"

rm -rf "$T/repomd-sha512"; cp -a "$T/good" "$T/repomd-sha512"
GNUPGHOME="$T/gnupg" gpg --batch --yes --armor --detach-sign --digest-algo SHA512 \
    --local-user "$FPR" --output "$T/repomd-sha512/repo/repodata/repomd.xml.asc" \
    "$T/repomd-sha512/repo/repodata/repomd.xml" >/dev/null 2>&1 || { echo "sha512 repomd signing failed" >&2; exit 2; }
out="$(run_repomd "$T/repomd-sha512")"; rc=$?
expect_bad "real: non-SHA-256 repomd signature is refused" "$out" "$rc" "not SHA-256"

cp "$T/good/RPM-SHA256SUMS" "$T/dup-manifest"
head -1 "$T/dup-manifest" >> "$T/dup-manifest"
out="$(GNUPGHOME="$T/gnupg" python3 -I "$SIG" --keys-file "$T/approved-keys" --key-dir "$T" \
    --rpm-dir "$T/good/repo" --sums "$T/dup-manifest" --gpg-cmd gpg --rpm-cmd rpm 2>&1)"; rc=$?
expect_bad "real: duplicate manifest entry is refused" "$out" "$rc" "duplicate"

rm -rf "$T/extra"; cp -a "$T/good" "$T/extra"
cp "$T/extra/repo/hs-test-alpha-1.0-1.noarch.rpm" "$T/extra/repo/extra-1-1.noarch.rpm"
out="$(run_sig "$T/extra")"; rc=$?
expect_bad "real: unlisted RPM in directory is refused" "$out" "$rc" "not listed"

rm -rf "$T/missing"; cp -a "$T/good" "$T/missing"
rm -f "$T/missing/repo/hs-test-beta-1.0-1.noarch.rpm"
out="$(run_sig "$T/missing")"; rc=$?
expect_bad "real: missing listed RPM is refused" "$out" "$rc" "missing"

rm -rf "$T/symlink"; cp -a "$T/good" "$T/symlink"
mv "$T/symlink/repo/hs-test-beta-1.0-1.noarch.rpm" "$T/beta-outside.rpm"
ln -s "$T/beta-outside.rpm" "$T/symlink/repo/hs-test-beta-1.0-1.noarch.rpm"
out="$(run_sig "$T/symlink")"; rc=$?
expect_bad "real: symlink RPM is refused" "$out" "$rc" "symbolic link"

if [ -n "$FPR_EXPIRED" ] && [ -f "$T/expired-key.asc" ]; then
    ESHA="$(sha256sum "$T/expired-key.asc" | cut -d' ' -f1)"
    printf '%s %s expired-key.asc\n' "$FPR_EXPIRED" "$ESHA" > "$T/expired-keys"
    out="$(run_sig "$T/good" "$T/expired-keys" "$T" "$T/gnupg-expired")"; rc=$?
    expect_bad "real: expired approved key is refused" "$out" "$rc" "expired"
else
    fail "real: expired key fixture could not be generated"
fi

# P3-E6: sign-rpm-set.sh on a tiny unsigned set produces a distinct signed set
# with RPM signatures and a signed repomd; signed input is refused.
mkdir -p "$T/signin/repo" "$T/signin/srpms"
cp "$T/unsigned"/*.rpm "$T/signin/repo/"
rpmbuild --define "_topdir $T/rpmbuild" -bs "$T/rpmbuild/SPECS/hs-test-alpha.spec" >/dev/null 2>&1 \
    || { echo "srpm fixture build failed" >&2; exit 2; }
cp "$T"/rpmbuild/SRPMS/hs-test-alpha-1.0-1.src.rpm "$T/signin/srpms/"
( cd "$T/signin/repo" && ls *.rpm | LC_ALL=C sort | while IFS= read -r n; do
    printf '%s  %s\n' "$(sha256sum "$n" | cut -d' ' -f1)" "$n"; done ) > "$T/signin/RPM-SHA256SUMS"
printf 'test build-env\n' > "$T/signin/build-env.lock"
IN_BEFORE="$(cd "$T/signin" && sha256sum RPM-SHA256SUMS build-env.lock repo/*.rpm srpms/*.src.rpm)"
out="$(GNUPGHOME="$T/gnupg" bash "$HERE/../sign-rpm-set.sh" --in "$T/signin" --out "$T/signed" \
    --key "$FPR" --verify-keys "$T/approved-keys" --verify-key-dir "$T" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ] && [ -s "$T/signed/repo/repodata/repomd.xml.asc" ]; then
    pass "real: sign-rpm-set.sh signs RPMs and repomd into a new set"
else
    fail "real: sign-rpm-set.sh failed" "rc=$rc $out"
fi
IN_AFTER="$(cd "$T/signin" && sha256sum RPM-SHA256SUMS build-env.lock repo/*.rpm srpms/*.src.rpm)"
if [ "$IN_BEFORE" = "$IN_AFTER" ]; then pass "real: sign-rpm-set.sh leaves the unsigned input unchanged"; else fail "real: sign-rpm-set.sh modified its input"; fi
if [ "$(sha256sum "$T/signin/RPM-SHA256SUMS" | cut -d' ' -f1)" != "$(sha256sum "$T/signed/RPM-SHA256SUMS" | cut -d' ' -f1)" ]; then
    pass "real: signed set has a different identity from the unsigned input"
else
    fail "real: signed set identity equals the unsigned identity"
fi
out="$(GNUPGHOME="$T/gnupg" bash "$HERE/../sign-rpm-set.sh" --in "$T/signed" --out "$T/signed2" --key "$FPR" 2>&1)"; rc=$?
expect_bad "real: sign-rpm-set.sh refuses an already signed input" "$out" "$rc" "already carries a signature"

echo
echo "real signature tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
