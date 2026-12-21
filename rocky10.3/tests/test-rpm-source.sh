#!/usr/bin/env bash
# Tests for hagistack's RPM-source logic: GitHub-release download (against a
# local HTTP server standing in for GitHub), bundle, verification, cache reuse,
# failure handling and the role/consistency guards.
#
#   sudo dnf -y install rpm-build createrepo_c python3   # once
#   bash rocky10.3/tests/test-rpm-source.sh
#
# Runs on Rocky/EL 10 as an ordinary user. It changes nothing outside a
# temporary directory: hagistack is sourced with HAGISTACK_LIB_ONLY=1 and its
# state/etc paths point into that directory. No OpenStack is installed.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HS="$HERE/../hagistack"
for t in rpmbuild createrepo_c python3 curl tar; do
    command -v "$t" >/dev/null || { echo "missing tool: $t" >&2; exit 2; }
done

T="$(mktemp -d "${TMPDIR:-/tmp}/hs-rpmsrc-test.XXXXXX")"
PORT=$((20000 + RANDOM % 20000))
SRV_PID=""
cleanup() { [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT

PASS=0; FAIL=0
pass() { PASS=$((PASS+1)); printf '  PASS  %s\n' "$1"; }
fail() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; [ -n "${2:-}" ] && printf '        %s\n' "$2" | head -12; }

# ---------------------------------------------------------------- fixtures
mkdir -p "$T/rpmbuild/SPECS" "$T/set/repo" "$T/www"
for n in alpha beta gamma; do
    cat > "$T/rpmbuild/SPECS/hs-test-$n.spec" <<EOF
Name: hs-test-$n
Version: 1.0
Release: 1
Summary: hagistack test fixture $n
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
done
find "$T/rpmbuild/RPMS" -name '*.rpm' -exec cp {} "$T/set/repo/" \;
createrepo_c --quiet --general-compress-type=gz "$T/set/repo"
( cd "$T/set/repo" && ls *.rpm | LC_ALL=C sort | while read -r n; do
    printf '%s  %s\n' "$(sha256sum "$n" | cut -d' ' -f1)" "$n"; done ) > "$T/set/RPM-SHA256SUMS"
SET_SHA="$(sha256sum "$T/set/RPM-SHA256SUMS" | cut -d' ' -f1)"
mk_asset() {   # mk_asset <set-dir> <out-tar>
    tar -cf "$2" --owner=0 --group=0 -C "$1" RPM-SHA256SUMS repo
}
mkdir -p "$T/www/v-test"
mk_asset "$T/set" "$T/www/v-test/asset.tar"
ASHA="$(sha256sum "$T/www/v-test/asset.tar" | cut -d' ' -f1)"
ASIZE="$(stat -c %s "$T/www/v-test/asset.tar")"
MSHA="$(sha256sum "$HERE/../gazpacho.manifest" | cut -d' ' -f1)"

write_lock() {  # write_lock <file> [KEY=VAL overrides...]
    local f="$1"; shift
    local -A L=([LOCK_FORMAT]=1 [LOCK_STATUS]=published [RELEASE_TAG]=v-test
                [BASE_URL]="http://127.0.0.1:$PORT" [ASSET_NAME]=asset.tar
                [ASSET_SHA256]="$ASHA" [ASSET_SIZE]="$ASIZE" [RPM_SET_SHA256]="$SET_SHA"
                [RPM_COUNT]=3 [MANIFEST_SHA256]="$MSHA")
    local kv
    for kv in "$@"; do L[${kv%%=*}]="${kv#*=}"; done
    : > "$f"
    for k in LOCK_FORMAT LOCK_STATUS RELEASE_TAG BASE_URL ASSET_NAME ASSET_SHA256 ASSET_SIZE RPM_SET_SHA256 RPM_COUNT MANIFEST_SHA256 RPM_SIGNATURE_POLICY SRPM_ASSET_SHA256; do
        [ -n "${L[$k]:-}" ] && printf '%s=%s\n' "$k" "${L[$k]}" >> "$f"
    done
}

start_server() {
    ( cd "$T/www" && exec python3 -I -m http.server "$PORT" --bind 127.0.0.1 ) >/dev/null 2>&1 &
    SRV_PID=$!
    local _; for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && return 0; sleep 0.1; done
    echo "server did not start" >&2; exit 2
}
stop_server() { [ -n "$SRV_PID" ] && kill "$SRV_PID" 2>/dev/null; wait "$SRV_PID" 2>/dev/null; SRV_PID=""; }

# The release-channel policy normally comes from the shipped rocky10.3/rpm-release.lock.
# Tests use an explicit candidate fixture so they do not depend on whether the
# shipped lock is a candidate or the published release; the shipped lock has its
# own test (g12b) and policy tests set DEFAULT_RPM_LOCK_FILE themselves.
printf 'LOCK_FORMAT=1\nLOCK_STATUS=candidate\n' > "$T/lock.candidate"
# Run a snippet with hagistack's functions loaded and a private state tree.
# Usage: run_hs <state-name> '<bash code>'   -> sets OUT and RC
run_hs() {
    local st="$T/state-$1"; mkdir -p "$st/etc" "$st/var"
    OUT="$(HAGISTACK_LIB_ONLY=1 HAGISTACK_ETC="$st/etc" HAGISTACK_STATE="$st/var" NO_COLOR=1 \
        bash -c '
            set -euo pipefail
            source "$1"
            SUDO=""; trap - ERR
            _need_privilege() { :; }
            podman() { echo "PODMAN-CALLED" >&2; return 99; }
            dnf_install() { echo "DNF-CALLED $*" >&2; return 99; }
            DEFAULT_RPM_LOCK_FILE="$3"
            eval "$2"
        ' _ "$HS" "$2" "$T/lock.candidate" 2>&1)"
    RC=$?
}

expect_ok()   { if [ "$RC" -eq 0 ]; then pass "$1"; else fail "$1" "rc=$RC: $OUT"; fi; }
expect_fail() {  # expect_fail <name> <regex-in-output>
    if [ "$RC" -ne 0 ] && grep -qE "$2" <<<"$OUT"; then pass "$1"
    else fail "$1" "rc=$RC, wanted /$2/: $OUT"; fi
}
no_build_no_dnf() {
    if grep -qE 'PODMAN-CALLED|DNF-CALLED' <<<"$OUT"; then fail "$1: no build/dnf attempted" "$OUT"
    else pass "$1: no build or package install attempted (no silent fallback)"; fi
}

echo "== hagistack RPM source tests (fixture set ${SET_SHA:0:16}…, port $PORT) =="
start_server

# P4-A: SRPM_ASSET_SHA256 (the source-RPM asset pin) must be a SHA-256 when present
write_lock "$T/lock.badsrpm" SRPM_ASSET_SHA256=abc123
run_hs g0s "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.badsrpm; rpm_prepare_github"
expect_fail "github: malformed SRPM_ASSET_SHA256 stops" "SRPM_ASSET_SHA256 is not a SHA-256"
no_build_no_dnf "github: malformed SRPM_ASSET_SHA256"

# 1. github: download, verify, install into the store
write_lock "$T/lock.good"
run_hs g1 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.good; rpm_source_resolve; rpm_prepare_github; echo SET=\$RPM_SET_SHA256 DIR=\$RPM_SET_DIR"
expect_ok "github: published release downloads and verifies"
grep -q "SET=$SET_SHA" <<<"$OUT" && pass "github: set identity is the pinned one" || fail "github: set identity" "$OUT"
[ -f "$T/state-g1/var/rpms/github-v-test-${SET_SHA:0:16}/.hagistack-verified" ] \
    && pass "github: verified marker written" || fail "github: verified marker"
! compgen -G "$T/state-g1/var/rpms/.staging.*" >/dev/null && pass "github: no staging left behind" || fail "github: staging left"

# 2. cache reuse: server down, second run must not download
stop_server
run_hs g1 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.good; rpm_source_resolve; rpm_prepare_github"
expect_ok "github: re-run reuses the verified cache with the server unreachable"
grep -q "not downloaded again" <<<"$OUT" && pass "github: re-run says it reused the cache" || fail "github: reuse message" "$OUT"

# 3. network failure without cache
run_hs g3 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.good; rpm_prepare_github"
expect_fail "github: network failure stops" "could not download"
no_build_no_dnf "github: network failure"
start_server

# 4. 404 (release tag that does not exist)
write_lock "$T/lock.404" RELEASE_TAG=v-missing
run_hs g4 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.404; rpm_prepare_github"
expect_fail "github: 404 stops" "could not download"
no_build_no_dnf "github: 404"

# 5. checksum mismatch
write_lock "$T/lock.badsha" ASSET_SHA256=0000000000000000000000000000000000000000000000000000000000000000
run_hs g5 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.badsha; rpm_prepare_github"
expect_fail "github: asset SHA-256 mismatch stops" "does not match the pinned release"
no_build_no_dnf "github: checksum mismatch"
[ ! -e "$T/state-g5/var/rpms/github-v-test-${SET_SHA:0:16}" ] && pass "github: mismatched asset not installed" || fail "github: mismatched asset installed"

# 6. size mismatch
write_lock "$T/lock.badsize" ASSET_SIZE=1
run_hs g6 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.badsize; rpm_prepare_github"
expect_fail "github: asset size mismatch stops" "does not match the pinned release"

# 7. set identity mismatch (asset fine, RPM set different from the lock)
write_lock "$T/lock.badset" RPM_SET_SHA256=1111111111111111111111111111111111111111111111111111111111111111
run_hs g7 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.badset; rpm_prepare_github"
expect_fail "github: RPM set identity mismatch stops" "identity mismatch"

# 8. incomplete set: one RPM missing but still listed
rm -rf "$T/inc"; cp -a "$T/set" "$T/inc"; rm -f "$T/inc/repo/"hs-test-beta*.rpm
mkdir -p "$T/www/v-inc"; mk_asset "$T/inc" "$T/www/v-inc/asset.tar"
write_lock "$T/lock.inc" RELEASE_TAG=v-inc ASSET_SHA256="$(sha256sum "$T/www/v-inc/asset.tar" | cut -d' ' -f1)" ASSET_SIZE="$(stat -c %s "$T/www/v-inc/asset.tar")"
run_hs g8 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.inc; rpm_prepare_github"
expect_fail "github: incomplete RPM set stops" "do not match RPM-SHA256SUMS"

# 9. repodata inconsistent: an RPM present and listed in RPM-SHA256SUMS but not in repodata
rm -rf "$T/rd"; cp -a "$T/set" "$T/rd"; mv "$T/rd/repo/"hs-test-gamma*.rpm "$T/"
createrepo_c --quiet --general-compress-type=gz "$T/rd/repo"; mv "$T/"hs-test-gamma*.rpm "$T/rd/repo/"
mkdir -p "$T/www/v-rd"; mk_asset "$T/rd" "$T/www/v-rd/asset.tar"
write_lock "$T/lock.rd" RELEASE_TAG=v-rd ASSET_SHA256="$(sha256sum "$T/www/v-rd/asset.tar" | cut -d' ' -f1)" ASSET_SIZE="$(stat -c %s "$T/www/v-rd/asset.tar")"
run_hs g9 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.rd; rpm_prepare_github"
expect_fail "github: repodata that omits an RPM stops" "not in the metadata"

# 10. repodata metadata file altered (checksum in repomd no longer matches)
rm -rf "$T/rd2"; cp -a "$T/set" "$T/rd2"
f="$(ls "$T/rd2/repo/repodata/"*filelists.xml.gz | head -1)"; printf 'x' >> "$f"
mkdir -p "$T/www/v-rd2"; mk_asset "$T/rd2" "$T/www/v-rd2/asset.tar"
write_lock "$T/lock.rd2" RELEASE_TAG=v-rd2 ASSET_SHA256="$(sha256sum "$T/www/v-rd2/asset.tar" | cut -d' ' -f1)" ASSET_SIZE="$(stat -c %s "$T/www/v-rd2/asset.tar")"
run_hs g10 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.rd2; rpm_prepare_github"
expect_fail "github: altered repodata file stops" "checksum mismatch"

# 11. unsafe tar member
mkdir -p "$T/evil/repo"; cp "$T/set/RPM-SHA256SUMS" "$T/evil/"; echo x > "$T/evil/x"
mkdir -p "$T/www/v-evil"
python3 -I - "$T/www/v-evil/asset.tar" "$T/evil/x" <<'PYEOF'
import sys, tarfile
with tarfile.open(sys.argv[1], "w") as t:
    t.add(sys.argv[2], arcname="../escape")
PYEOF
write_lock "$T/lock.evil" RELEASE_TAG=v-evil ASSET_SHA256="$(sha256sum "$T/www/v-evil/asset.tar" | cut -d' ' -f1)" ASSET_SIZE="$(stat -c %s "$T/www/v-evil/asset.tar")"
run_hs g11 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.evil; rpm_prepare_github"
expect_fail "github: tar with '../' member is refused before extraction" "unsafe member|refusing to unpack"
[ ! -e "$T/state-g11/escape" ] && [ ! -e "$T/state-g11/var/escape" ] && pass "github: nothing escaped the staging directory" || fail "github: file escaped"

# 12. unpublished lock
printf 'LOCK_FORMAT=1\nLOCK_STATUS=unpublished\n' > "$T/lock.unpub"
run_hs g12 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.unpub; rpm_prepare_github"
expect_fail "github: unpublished lock stops with guidance" "no published RPM release"
no_build_no_dnf "github: unpublished lock"
# The shipped lock pins the published release rocky10.3-rpms-2026.1 with the
# digest-pinned policy. Pointed at a server that does not have it (and used as
# the channel lock too), it must pass every check before the download (format,
# status, policy, keys, values, the manifest of this checkout) and stop only at
# the download.
SHIPPED="$HERE/../rpm-release.lock"
grep -qx 'LOCK_STATUS=published' "$SHIPPED" && grep -qx 'RPM_SIGNATURE_POLICY=digest-pinned' "$SHIPPED" \
    && grep -qE '^SRPM_ASSET_SHA256=[0-9a-f]{64}$' "$SHIPPED" \
    && pass "shipped lock: published, digest-pinned, SRPM asset pinned" || fail "shipped lock: policy keys" "$(cat "$SHIPPED")"
sed "s#^BASE_URL=.*#BASE_URL=http://127.0.0.1:$PORT/absent#" "$SHIPPED" > "$T/lock.shipped"
run_hs g12b "DEFAULT_RPM_LOCK_FILE=$T/lock.shipped RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.shipped; rpm_source_resolve; rpm_prepare_github"
expect_fail "github: the shipped rpm-release.lock passes every check up to the download" "could not download http://127.0.0.1:$PORT/absent/"
no_build_no_dnf "github: shipped lock, release not reachable"

# 13. manifest mismatch
write_lock "$T/lock.man" MANIFEST_SHA256=2222222222222222222222222222222222222222222222222222222222222222
run_hs g13 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.man; rpm_prepare_github"
expect_fail "github: release built from another manifest stops" "different gazpacho.manifest"

# 14. lock file with an unsafe value or unknown key
printf 'LOCK_FORMAT=1\nLOCK_STATUS=published\nBASE_URL=http://x/$(id)\n' > "$T/lock.meta"
run_hs g14 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.meta; rpm_prepare_github"
expect_fail "lock: shell metacharacters refused" "not allowed"
printf 'LOCK_FORMAT=1\nEVIL=1\n' > "$T/lock.unk"
run_hs g14b "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.unk; rpm_prepare_github"
expect_fail "lock: unknown key refused" "unknown key"

# 15. broken cache: a cached RPM altered -> re-download, broken copy kept aside
run_hs g15 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.good; rpm_prepare_github"
c="$T/state-g15/var/rpms/github-v-test-${SET_SHA:0:16}"
printf 'x' >> "$(ls "$c/repo/"hs-test-alpha*.rpm)"
run_hs g15 "RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.good; rpm_prepare_github"
expect_ok "github: a corrupted cache is not trusted; the asset is fetched again"
ls -d "$c".broken.* >/dev/null 2>&1 && pass "github: corrupted cache moved aside, not deleted" || fail "github: broken cache kept"

# 16. bundle: right and wrong identity
mk_asset "$T/set" "$T/bundle.tar"
run_hs b1 "RPM_SOURCE=bundle RPM_BUNDLE=$T/bundle.tar RPM_SET_EXPECTED=$SET_SHA; rpm_source_resolve; rpm_prepare_bundle"
expect_ok "bundle: verified against the expected identity"
run_hs b2 "RPM_SOURCE=bundle RPM_BUNDLE=$T/bundle.tar RPM_SET_EXPECTED=3333333333333333333333333333333333333333333333333333333333333333; rpm_prepare_bundle"
expect_fail "bundle: wrong identity stops" "identity mismatch|not the RPM set"
run_hs b3 "RPM_SOURCE=bundle RPM_BUNDLE=$T/bundle.tar; rpm_prepare_bundle"
expect_fail "bundle: no expected identity stops" "needs the identity"

# 17. source resolution rules
run_hs r1 "REPO_URL=http://repo.example/x; rpm_source_resolve; echo SRC=\$RPM_SOURCE"
grep -q "SRC=repo-url" <<<"$OUT" && pass "resolve: --repo-url alone means repo-url (compatibility)" || fail "resolve: repo-url compat" "$OUT"
run_hs r2 "rpm_source_resolve; echo SRC=\$RPM_SOURCE"
grep -q "SRC=github" <<<"$OUT" && pass "resolve: default is github" || fail "resolve: default" "$OUT"
run_hs r3 "RPM_SOURCE=github REPO_URL=http://repo.example/x; rpm_source_resolve"
expect_fail "resolve: --repo-url with --rpm-source github refused" "cannot be combined"
run_hs r4 "RPM_SOURCE=repo-url REPO_URL='http://x/a b'; rpm_source_resolve"
expect_fail "resolve: malformed --repo-url refused" "must be http"
run_hs r5 "RPM_SOURCE=magic; rpm_source_resolve"
expect_fail "resolve: unknown source refused" "must be one of"
run_hs r6 "RPM_SOURCE=build BUILD_IMAGE=quay.io/x:latest; rpm_source_resolve"
expect_fail "resolve: build image not pinned by digest refused" "pinned by digest"
run_hs r7 "RPM_SOURCE=repo-url REPO_URL=file:///opt/repo; rpm_source_resolve; echo SRC=\$RPM_SOURCE"
expect_ok "resolve: file:/// repository accepted"

# 18. consistency guard
run_hs c1 "deploy_set RPM_SET_SHA256 aaaa; deploy_load; RPM_SET_SHA256=bbbb; rpm_guard_consistency"
expect_fail "guard: a deployed host refuses a different RPM set" "does not do upgrades implicitly"
run_hs c2 "REMOTE_COMPUTE=1 CONTROLLER_RPM_SET=$SET_SHA RPM_SET_SHA256=5555555555555555555555555555555555555555555555555555555555555555; deploy_load; rpm_guard_consistency"
expect_fail "guard: a compute node refuses a set different from the controller's" "not the controller's"
run_hs c3 "REMOTE_COMPUTE=1 CONTROLLER_RPM_SET=$SET_SHA RPM_SET_SHA256=$SET_SHA; deploy_load; rpm_guard_consistency"
expect_ok "guard: same set as the controller is accepted"
run_hs c4 "deploy_set RPM_SOURCE build; deploy_load; rpm_source_resolve; echo SRC=\$RPM_SOURCE"
grep -q "SRC=build" <<<"$OUT" && pass "resolve: a re-run keeps the recorded source" || fail "resolve: recorded source" "$OUT"
[ "$(stat -c %a "$T/state-c4/etc/deployment.env")" = 600 ] && pass "deployment.env is mode 0600" || fail "deployment.env mode"

# 19. role guard
rg() { run_hs "$1" "deploy_set ROLE '$2'; deploy_load; SUBCOMMAND=$3 LOCAL_COMPUTE=$4; role_guard"; }
rg rg1 controller controller 0;   expect_ok   "role: controller re-run on a controller"
rg rg2 controller all-in-one 0;   expect_ok   "role: controller -> all-in-one allowed"
rg rg3 controller compute-add 1;  expect_ok   "role: compute-add --local on a controller"
rg rg4 all-in-one controller 0;   expect_fail "role: all-in-one -> controller refused" "already all-in-one"
rg rg5 controller compute-add 0;  expect_fail "role: remote compute-add on a controller refused" "separate host"
rg rg6 compute all-in-one 0;      expect_fail "role: compute -> all-in-one refused" "compute node"
run_hs rg7 "SUBCOMMAND=compute-add LOCAL_COMPUTE=1; deploy_load; role_guard"
expect_fail "role: compute-add --local without a controller refused" "runs on a hagistack controller"
rg rg8 compute compute-add 0;     expect_ok   "role: compute-add re-run on a compute node"

# 20. a bundle's own repodata is never trusted: garbage metadata is replaced
rm -rf "$T/bb"; cp -a "$T/set" "$T/bb"; echo garbage > "$T/bb/repo/repodata/repomd.xml"
mk_asset "$T/bb" "$T/bundle-badmeta.tar"
run_hs b4 "RPM_SOURCE=bundle RPM_BUNDLE=$T/bundle-badmeta.tar RPM_SET_EXPECTED=$SET_SHA; rpm_prepare_bundle"
expect_ok "bundle: shipped repodata is discarded and regenerated locally"

# 21. a deployed host re-uses its recorded set without consulting the source
run_hs g1 "deploy_set RPM_SOURCE github RPM_SET_DIR $T/state-g1/var/rpms/github-v-test-${SET_SHA:0:16} RPM_SET_SHA256 $SET_SHA; deploy_load; RPM_SOURCE=github RPM_LOCK_FILE=$T/lock.unpub; phase_rpm_source; echo REPO=\$REPO_URL"
expect_ok "re-run: the recorded set is re-verified and used (lock not even needed)"
grep -q "REPO=file://$T/state-g1/var/rpms/github-v-test-" <<<"$OUT" && pass "re-run: repository points at the recorded set" || fail "re-run: repository path" "$OUT"

# 22. a bundle-deployed host re-runs without the bundle file (found on GCE)
run_hs b1 "deploy_set RPM_SOURCE bundle RPM_SET_DIR $T/state-b1/var/rpms/bundle-${SET_SHA:0:16} RPM_SET_SHA256 $SET_SHA; deploy_load; rpm_source_resolve; phase_rpm_source"
expect_ok "re-run: bundle-deployed host needs no --rpm-bundle when its set still verifies"
run_hs b5 "deploy_set RPM_SOURCE bundle RPM_SET_DIR $T/nonexistent RPM_SET_SHA256 $SET_SHA; deploy_load; RPM_SET_EXPECTED=$SET_SHA; rpm_source_resolve; phase_rpm_source"
expect_fail "re-run: a bundle host whose set is gone asks for --rpm-bundle" "no\s*$|Pass --rpm-bundle"

# ---------------------------------------------------------------- B-3: controller RPM set identity
run_hs i1 "REMOTE_COMPUTE=1 CONTROLLER_RPM_SET=''; deploy_load; controller_rpm_set_check"
expect_fail "identity: a new compute node without the controller's RPM set identity stops" "has no RPM_SET_SHA256"
run_hs i2 "REMOTE_COMPUTE=1 CONTROLLER_RPM_SET=not-a-digest; deploy_load; controller_rpm_set_check"
expect_fail "identity: a malformed controller identity stops (value not shown)" "neither a SHA-256 nor 'repo-url'"
grep -q "not-a-digest" <<<"$OUT" && fail "identity: malformed value must not be echoed" "$OUT" || pass "identity: malformed value is not echoed"
run_hs i3 "deploy_set ROLE compute RPM_SET_SHA256 $SET_SHA; deploy_load; REMOTE_COMPUTE=1 CONTROLLER_RPM_SET='' RPM_SET_SHA256=$SET_SHA; rpm_guard_consistency"
expect_ok "identity: re-run of a recorded compute node with an old secrets file keeps its recorded set"
run_hs i4 "deploy_set ROLE compute RPM_SET_SHA256 $SET_SHA; deploy_load; REMOTE_COMPUTE=1 CONTROLLER_RPM_SET='' RPM_SET_SHA256=4444444444444444444444444444444444444444444444444444444444444444; rpm_guard_consistency"
expect_fail "identity: that re-run still refuses a different set" "does not do upgrades implicitly"
run_hs i5 "deploy_set ROLE controller RPM_SET_SHA256 $SET_SHA; deploy_load; REMOTE_COMPUTE=1 CONTROLLER_RPM_SET=''; controller_rpm_set_check"
expect_fail "identity: the exception is limited to recorded compute nodes" "has no RPM_SET_SHA256"
run_hs i6 "REMOTE_COMPUTE=1 CONTROLLER_RPM_SET=repo-url RPM_SET_SHA256=repo-url; deploy_load; rpm_guard_consistency"
expect_ok "identity: --repo-url on both sides is accepted"
grep -q "cannot verify they install the same RPMs" <<<"$OUT" && pass "identity: --repo-url limitation is reported" || fail "identity: repo-url warning" "$OUT"
run_hs i7 "REMOTE_COMPUTE=1 CONTROLLER_RPM_SET=repo-url RPM_SET_SHA256=$SET_SHA; deploy_load; rpm_guard_consistency"
expect_fail "identity: controller --repo-url vs node verified set stops" "different kinds of RPM source"
run_hs i8 "REMOTE_COMPUTE=1 CONTROLLER_RPM_SET=$SET_SHA RPM_SET_SHA256=repo-url; deploy_load; rpm_guard_consistency"
expect_fail "identity: controller verified set vs node --repo-url stops" "different kinds of RPM source"
# phase_secrets: the stop happens before anything is downloaded or installed
mkdir -p "$T/state-i9/etc"; printf 'RABBIT_PASS=x\nNOVA_SERVICE_PASS=x\nPLACEMENT_SERVICE_PASS=x\nNEUTRON_SERVICE_PASS=x\nMETADATA_PROXY_SECRET=x\n' > "$T/state-i9/etc/secrets.env"
run_hs i9 "REMOTE_COMPUTE=1 SUBCOMMAND=compute-add RPM_SOURCE=github; phase_secrets"
expect_fail "identity: phase_secrets stops a new node whose secrets lack the identity" "has no RPM_SET_SHA256"
no_build_no_dnf "identity: missing identity"
printf 'RPM_SET_SHA256=%s\n' "$SET_SHA" >> "$T/state-i9/etc/secrets.env"
# R3-R2: phase_secrets also validates the chassis certificate (tested in
# test-r3r2-sb-tls.sh); stubbed here, its call is asserted.
run_hs i9 "REMOTE_COMPUTE=1 SUBCOMMAND=compute-add RPM_SOURCE=bundle; ovn_sb_client_load() { echo SB_LOAD=\$1; }; phase_secrets; echo EXP=\$RPM_SET_EXPECTED"
grep -q "EXP=$SET_SHA" <<<"$OUT" && pass "identity: a valid identity from secrets becomes the bundle's expected set" || fail "identity: bundle expected" "$OUT"
grep -q "^SB_LOAD=.*state-i9/etc/secrets.env$" <<<"$OUT" && pass "R3-R2: compute-add phase_secrets validates the chassis certificate from the secrets file" || fail "R3-R2: phase_secrets chassis certificate" "$OUT"

# ---------------------------------------------------------------- B-2: remote compute database settings
NOVA_STUBS='NOVA_CONF="$HAGISTACK_STATE/nova.conf"; CONTROLLER_IP=192.0.2.10; NOVA_SERVICE_PASS=x
_write_nova_common() { :; }; write_authtoken() { :; }; chown() { :; }; chmod() { :; }
phase_nova_compute() { echo SERVICE-TOUCHED; }; service_apply() { echo SERVICE-TOUCHED; }'
seed_nova() {  # seed_nova <state> <content>
    mkdir -p "$T/state-$1/var"; printf '%s\n' "$2" > "$T/state-$1/var/nova.conf"
}
no_service() { if grep -q SERVICE-TOUCHED <<<"$OUT"; then fail "$1: nova-compute must not be started" "$OUT"; else pass "$1: nova-compute not started or restarted"; fi; }

seed_nova d1 $'[DEFAULT]\nhost = n\n[database]\nconnection = mysql+pymysql://nova:x@192.0.2.10/nova\nslave_connection = mysql+pymysql://nova:x@192.0.2.10/nova\n[api_database]\nconnection = mysql+pymysql://nova:x@192.0.2.10/nova_api'
run_hs d1 "$NOVA_STUBS
nova_effective_db_keys() { echo ''; }
phase_compute_nova; echo; grep -nE '^[^#].*connection' \"\$NOVA_CONF\" || echo NO-ACTIVE-LINES"
expect_ok "db: every database/api_database connection (incl. slave_connection) is commented out, then nova-compute starts"
grep -q NO-ACTIVE-LINES <<<"$OUT" && pass "db: no active connection line remains in nova.conf" || fail "db: active lines remain" "$OUT"
grep -q SERVICE-TOUCHED <<<"$OUT" && pass "db: the normal compute path still starts nova-compute" || fail "db: normal path" "$OUT"

seed_nova d2 $'[database]\nconnection = mysql+pymysql://nova:x@192.0.2.10/nova'
run_hs d2 "$NOVA_STUBS
nova_effective_db_keys() { echo 'database.connection'; }
phase_compute_nova"
expect_fail "db: a connection still in effect elsewhere (oslo.config) stops the run" "would still open a database: database.connection"
no_service "db: effective connection left"

seed_nova d3 $'[database]\nconnection = mysql+pymysql://nova:x@192.0.2.10/nova'
run_hs d3 "$NOVA_STUBS
nova_effective_db_keys() { echo 'check failed: boom'; return 3; }
phase_compute_nova"
expect_fail "db: when the effective check cannot run, the run stops (fail closed)" "could not determine nova-compute's effective database settings"
no_service "db: check unavailable"

seed_nova d4 $'[database]\nconnection = mysql+pymysql://nova:x@192.0.2.10/nova'
run_hs d4 "$NOVA_STUBS
nova_effective_db_keys() { echo ''; }
compute_assert_no_db"
expect_fail "db: an active line in nova.conf itself stops the run" "nova.conf still has an active database setting: \[database\] connection"

seed_nova d5 $'[database]\n# connection = mysql+pymysql://nova:x@192.0.2.10/nova\n;connection = old\n[DEFAULT]\ntransport_url = rabbit://x\n# commented out by hagistack: connection = whatever'
run_hs d5 "$NOVA_STUBS
nova_effective_db_keys() { echo ''; }
compute_assert_no_db"
expect_ok "db: commented-out lines and comment text are not mistaken for settings"

run_hs d6 "getent() { echo 'nova:x:1:1::/var/lib/nova:/sbin/nologin'; }
runuser() { printf 'Warning: connection is deprecated\\nHS-DB-KEYS:\\n'; }
echo \"KEYS=[\$(nova_effective_db_keys)]\""
grep -q 'KEYS=\[\]' <<<"$OUT" && pass "db: stray warning output from the check is never read as a key" || fail "db: warning parsing" "$OUT"
run_hs d7 "getent() { echo 'nova:x:1:1::/var/lib/nova:/sbin/nologin'; }
runuser() { printf 'HS-DB-KEYS:database.connection api_database.connection\\n'; }
echo \"KEYS=[\$(nova_effective_db_keys)]\""
grep -q 'KEYS=\[database.connection api_database.connection\]' <<<"$OUT" && pass "db: keys reported by the check are passed through" || fail "db: key pass-through" "$OUT"
run_hs d8 "getent() { echo 'nova:x:1:1::/var/lib/nova:/sbin/nologin'; }
runuser() { echo 'Traceback ...'; return 1; }
nova_effective_db_keys || echo RC=\$?"
grep -q 'RC=3' <<<"$OUT" && pass "db: a failing check returns 'could not check' (3)" || fail "db: check failure code" "$OUT"
run_hs d9 "getent() { :; }
nova_effective_db_keys || echo RC=\$?"
grep -q 'RC=3' <<<"$OUT" && pass "db: no nova user means 'could not check' (3)" || fail "db: no nova user" "$OUT"

# ---------------------------------------------------------------- N-1: build image digest in the cache identity
DA="quay.io/rockylinux/rockylinux:10.2@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
DB="quay.io/rockylinux/rockylinux:10.2@sha256:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
DA2="registry.example/other-name:tag@sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
run_hs n1 "BUILD_IMAGE=$DA; a=\$(rpm_build_input_id); BUILD_IMAGE=$DB; b=\$(rpm_build_input_id); BUILD_IMAGE=$DA; c=\$(rpm_build_input_id); BUILD_IMAGE=$DA2; d=\$(rpm_build_input_id); BUILD_IMAGE=''; e=\$(rpm_build_input_id); echo \"A=\$a B=\$b C=\$c D=\$d E=\$e\""
A="$(grep -oE 'A=[0-9a-f]+' <<<"$OUT" | cut -d= -f2)"; B="$(grep -oE 'B=[0-9a-f]+' <<<"$OUT" | cut -d= -f2)"
C="$(grep -oE 'C=[0-9a-f]+' <<<"$OUT" | cut -d= -f2)"; D="$(grep -oE 'D=[0-9a-f]+' <<<"$OUT" | cut -d= -f2)"
E="$(grep -oE 'E=[0-9a-f]+' <<<"$OUT" | cut -d= -f2)"
[ -n "$A" ] && [ "$A" != "$B" ] && pass "image: a different image digest gives a different build identity" || fail "image: digest change" "$OUT"
[ -n "$A" ] && [ "$A" = "$C" ] && pass "image: the same digest gives the same build identity" || fail "image: same digest" "$OUT"
[ "$A" = "$D" ] && pass "image: the identity follows the content digest, not the name or tag" || fail "image: name independence" "$OUT"
[ -n "$E" ] && [ "$E" != "$A" ] && pass "image: the default pinned image has its own identity" || fail "image: default" "$OUT"
run_hs n2 "BUILD_IMAGE=quay.io/rockylinux/rockylinux:10.2; rpm_build_input_id"
expect_fail "image: a tag without a digest is refused when computing the identity" "pinned by digest"
# cache: a verified result for digest A is reused for A and NOT for B
run_hs n3 "BUILD_IMAGE=$DA; id=\$(rpm_build_input_id); mkdir -p \"\$RPM_BUILD_ROOT/\${id:0:16}\"; cp -a $T/set \"\$RPM_BUILD_ROOT/\${id:0:16}/out\"; rpm_mark_verified \"\$RPM_BUILD_ROOT/\${id:0:16}/out\" $SET_SHA build; rpm_prepare_build; echo SET=\$RPM_SET_SHA256"
expect_ok "image: same digest and inputs reuse the verified build"
grep -q "not rebuilt" <<<"$OUT" && ! grep -q PODMAN-CALLED <<<"$OUT" && pass "image: reuse did not start a build" || fail "image: reuse" "$OUT"
run_hs n3 "BUILD_IMAGE=$DB; rpm_prepare_build"
expect_fail "image: another digest does not reuse that result (a build is attempted)" "PODMAN-CALLED|could not pull"
run_hs n3 "BUILD_IMAGE=$DA; rpm_prepare_build"
grep -q "not rebuilt" <<<"$OUT" && pass "image: the result for the first digest is kept, not deleted, and still reused" || fail "image: earlier result kept" "$OUT"

# ---------------------------------------------------------------- --repo-url behaviour unchanged
run_hs u1 "RPM_SOURCE=repo-url REPO_URL=http://repo.example/hagistack/; deploy_load; rpm_source_resolve; phase_rpm_source; echo REPO=\$REPO_URL SET=\$RPM_SET_SHA256"
grep -q "REPO=http://repo.example/hagistack/ SET=repo-url" <<<"$OUT" && pass "repo-url: the given repository is used as-is and nothing is downloaded" || fail "repo-url: phase" "$OUT"
no_build_no_dnf "repo-url"

# ---------------------------------------------------------------- M-10 / M-11 verification closure and channel policy
echo "== M-10 / M-11 verification closure and channel policy =="

# M-11: channel comes from the shipped default lock, not --rpm-lock-file/env.
run_hs p1 'rpm_signature_policy; echo CH=$RPM_CHANNEL ENF=$RPM_SIGNATURE_ENFORCED'
grep -q 'CH=candidate ENF=0' <<<"$OUT" && pass "M-11: a candidate lock selects the candidate channel, signatures optional by default" || fail "M-11 candidate policy" "$OUT"

run_hs p2 'HAGISTACK_REQUIRE_RPM_SIGNATURES=1 rpm_signature_policy; echo CH=$RPM_CHANNEL ENF=$RPM_SIGNATURE_ENFORCED'
grep -q 'CH=candidate ENF=1' <<<"$OUT" && pass "M-11: candidate channel can explicitly enforce signatures" || fail "M-11 candidate enforce" "$OUT"

run_hs p3 "DEFAULT_RPM_LOCK_FILE=$T/lock.good; rpm_signature_policy; echo CH=\$RPM_CHANNEL ENF=\$RPM_SIGNATURE_ENFORCED"
grep -q 'CH=published ENF=1' <<<"$OUT" && pass "M-11: published lock forces signature enforcement" || fail "M-11 published policy" "$OUT"

run_hs p4 "DEFAULT_RPM_LOCK_FILE=$T/lock.good; export HAGISTACK_REQUIRE_RPM_SIGNATURES=0; rpm_signature_policy"
expect_fail "M-11: published channel refuses HAGISTACK_REQUIRE_RPM_SIGNATURES=0" 'cannot disable RPM signature verification'

run_hs p5 "DEFAULT_RPM_LOCK_FILE=$T/lock.good; export HAGISTACK_REQUIRE_RPM_SIGNATURES=2; rpm_signature_policy"
expect_fail "M-11: invalid signature environment value is refused" 'must be 0 or 1'

run_hs f1 "DEFAULT_RPM_LOCK_FILE=$T/lock.good; rpm_verify_set $T/set $SET_SHA"
expect_fail "M-11: published release with empty approved-key file fails closed" 'no approved signing keys'

run_hs f2 "rpm_verify_set $T/set $SET_SHA >/dev/null"
expect_ok "M-10: candidate unsigned fixture set still verifies internal digests after closure checks"

run_hs f3 "UPGRADE_MODE=0; rpm_verify_set_legacy $T/set $SET_SHA"
expect_fail "M-11: legacy unsigned path refused outside explicit upgrade" 'only during an explicit upgrade'

run_hs f4 "UPGRADE_MODE=1; UPGRADE_ALLOWED_TRANSITIONS='1111111111111111111111111111111111111111111111111111111111111111:2222222222222222222222222222222222222222222222222222222222222222'; rpm_verify_set_legacy $T/set $SET_SHA"
expect_fail "M-11: legacy unsigned path refuses an unlisted old set" 'allowlisted old set'

run_hs f5 "DEFAULT_RPM_LOCK_FILE=$T/lock.good; UPGRADE_MODE=1; UPGRADE_ALLOWED_TRANSITIONS=\"$SET_SHA:1111111111111111111111111111111111111111111111111111111111111111\"; rpm_verify_set_legacy $T/set $SET_SHA >/dev/null"
expect_ok "M-11: legacy unsigned path works only for the exact allowlisted old set"

# P4-A (Owner decision 2026-12-21): published, not GPG-signed, integrity pinned by
# the committed lock. Signature enforcement for RPM_SIGNATURE_POLICY=signed (or
# unset) is unchanged and tested above (p3, p4, f1).
echo "== P4-A digest-pinned published channel =="
write_lock "$T/lock.dp" RPM_SIGNATURE_POLICY=digest-pinned
write_lock "$T/lock.dp-other" RPM_SIGNATURE_POLICY=digest-pinned RPM_SET_SHA256=3333333333333333333333333333333333333333333333333333333333333333
run_hs dp1 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; rpm_signature_policy; echo CH=\$RPM_CHANNEL ENF=\$RPM_SIGNATURE_ENFORCED PIN=\$RPM_DIGEST_PINNED"
grep -q 'CH=published ENF=0 PIN=1' <<<"$OUT" && pass "digest-pinned: published channel, no signature requirement, pinned identity" || fail "digest-pinned policy" "$OUT"
run_hs dp2 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; rpm_verify_set $T/set $SET_SHA"
expect_ok "digest-pinned: the pinned set verifies"
grep -q "pinned by the release lock" <<<"$OUT" && ! grep -q "development candidate" <<<"$OUT" && pass "digest-pinned: says the set is the pinned one, no candidate warning" || fail "digest-pinned: message" "$OUT"
run_hs dp3 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp-other; rpm_verify_set $T/set $SET_SHA"
expect_fail "digest-pinned: a set other than the pinned one is refused" "accepts only the RPM set pinned"
run_hs dp3b "DEFAULT_RPM_LOCK_FILE=$T/lock.dp-other; rpm_verify_set $T/set"
expect_fail "digest-pinned: a set other than the pinned one is refused even without an expected identity (build/bundle)" "accepts only the RPM set pinned"
rm -rf "$T/dp-tamper"; cp -a "$T/set" "$T/dp-tamper"
f="$(ls "$T/dp-tamper/repo/"hs-test-gamma*.rpm)"; printf 'X' | dd of="$f" bs=1 seek=300 conv=notrunc 2>/dev/null
run_hs dp4 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; rpm_verify_set $T/dp-tamper $SET_SHA"
expect_fail "digest-pinned: an altered RPM in the pinned set is refused" "do not match RPM-SHA256SUMS"
rm -rf "$T/dp-extra"; cp -a "$T/set" "$T/dp-extra"; cp "$T/dp-extra/repo/"hs-test-alpha*.rpm "$T/dp-extra/repo/zz-extra-1-1.noarch.rpm"
run_hs dp5 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; rpm_verify_set $T/dp-extra $SET_SHA"
expect_fail "digest-pinned: an extra RPM is refused" "do not match RPM-SHA256SUMS|not in the metadata"
rm -rf "$T/dp-miss"; cp -a "$T/set" "$T/dp-miss"; rm -f "$T/dp-miss/repo/"hs-test-beta*.rpm
run_hs dp6 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; rpm_verify_set $T/dp-miss $SET_SHA"
expect_fail "digest-pinned: a missing RPM is refused" "do not match RPM-SHA256SUMS"
mkdir -p "$T/rpmfail"; printf '#!/bin/sh\ncase "$1" in -K) exit 1;; esac\nexec /usr/bin/rpm "$@"\n' > "$T/rpmfail/rpm"; chmod +x "$T/rpmfail/rpm"
run_hs dp7 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; PATH=$T/rpmfail:\$PATH; rpm_verify_set $T/set $SET_SHA"
expect_fail "digest-pinned: a failing header-digest check (rpm -K) refuses the set" "digest check\) failed"
run_hs dp8 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; export HAGISTACK_REQUIRE_RPM_SIGNATURES=1; rpm_verify_set $T/set $SET_SHA"
expect_fail "digest-pinned: HAGISTACK_REQUIRE_RPM_SIGNATURES=1 still enforces signatures (fails closed without keys)" "no approved signing keys|signature verification failed"
write_lock "$T/lock.dp-bad" RPM_SIGNATURE_POLICY=none
run_hs dp9 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp-bad; rpm_signature_policy"
expect_fail "digest-pinned: an unknown RPM_SIGNATURE_POLICY is refused" "unsupported RPM_SIGNATURE_POLICY"
write_lock "$T/lock.dp-nopin" RPM_SIGNATURE_POLICY=digest-pinned RPM_SET_SHA256=
run_hs dp10 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp-nopin; rpm_signature_policy"
expect_fail "digest-pinned: a lock without the RPM_SET_SHA256 pin is refused" "needs the RPM_SET_SHA256 pin"
printf 'LOCK_FORMAT=1\nLOCK_STATUS=candidate\nRPM_SIGNATURE_POLICY=digest-pinned\n' > "$T/lock.cand-dp"
run_hs dp11 "DEFAULT_RPM_LOCK_FILE=$T/lock.cand-dp; rpm_signature_policy"
expect_fail "digest-pinned: a candidate lock may not carry RPM_SIGNATURE_POLICY" "belongs only in a published lock"
run_hs dp12 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp-other; UPGRADE_MODE=1; UPGRADE_ALLOWED_TRANSITIONS=\"$SET_SHA:3333333333333333333333333333333333333333333333333333333333333333\"; rpm_verify_set_legacy $T/set $SET_SHA"
expect_ok "digest-pinned: the allowlisted upgrade source set verifies during an explicit upgrade"
grep -q "allowlisted upgrade source set" <<<"$OUT" && pass "digest-pinned: the upgrade source is reported as allowlisted, not pinned" || fail "digest-pinned: legacy message" "$OUT"
run_hs dp13 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp-other; UPGRADE_MODE=1; UPGRADE_ALLOWED_TRANSITIONS=\"$SET_SHA:3333333333333333333333333333333333333333333333333333333333333333\"; rpm_verify_set $T/set $SET_SHA"
expect_fail "digest-pinned: the upgrade source is not accepted outside the legacy path (no legacy authorization)" "accepts only the RPM set pinned"
run_hs dp14 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; RPM_SOURCE=repo-url REPO_URL=http://repo.example/x/; rpm_source_resolve"
expect_fail "digest-pinned: --repo-url is refused in the published channel" "not allowed in the published channel"
run_hs dp15 "DEFAULT_RPM_LOCK_FILE=$T/lock.dp; own_repo_signing; echo G=\$OWN_GPGCHECK R=\$OWN_REPO_GPGCHECK"
grep -q 'G=0 R=0' <<<"$OUT" && pass "digest-pinned: only the verified local hagistack repo has gpgcheck=0 (upstream repos are untouched)" || fail "digest-pinned: own repo gpgcheck" "$OUT"

# M-10: manifest/tree closure failures.
rm -rf "$T/m10-dup"; cp -a "$T/set" "$T/m10-dup"
head -1 "$T/m10-dup/RPM-SHA256SUMS" >> "$T/m10-dup/RPM-SHA256SUMS"
run_hs m10dup "rpm_check_listing $T/m10-dup"
expect_fail "M-10: duplicate RPM-SHA256SUMS entry is refused" 'duplicate|do not match RPM-SHA256SUMS'

rm -rf "$T/m10-extra"; cp -a "$T/set" "$T/m10-extra"
cp "$T/m10-extra/repo/"hs-test-alpha*.rpm "$T/m10-extra/repo/extra-1-1.noarch.rpm"
run_hs m10extra "rpm_check_listing $T/m10-extra"
expect_fail "M-10: RPM not listed in manifest is refused" 'do not match RPM-SHA256SUMS|unlisted'

rm -rf "$T/m10-missing"; cp -a "$T/set" "$T/m10-missing"
rm -f "$T/m10-missing/repo/"hs-test-beta*.rpm
run_hs m10missing "rpm_check_listing $T/m10-missing"
expect_fail "M-10: listed RPM missing from repo is refused" 'do not match RPM-SHA256SUMS'

rm -rf "$T/m10-symlink"; cp -a "$T/set" "$T/m10-symlink"
alpha_name="$(basename "$(ls "$T/m10-symlink/repo/"hs-test-alpha*.rpm)")"
cp "$T/m10-symlink/repo/$alpha_name" "$T/alpha-outside.rpm"
rm -f "$T/m10-symlink/repo/$alpha_name"
ln -s "$T/alpha-outside.rpm" "$T/m10-symlink/repo/$alpha_name"
run_hs m10sym "rpm_check_listing $T/m10-symlink"
expect_fail "M-10: symlink RPM in repo is refused" 'symbolic link'

rm -rf "$T/m10-dir"; cp -a "$T/set" "$T/m10-dir"
rm -f "$T/m10-dir/repo/"hs-test-gamma*.rpm
mkdir "$T/m10-dir/repo/$(basename "$(ls "$T/set/repo/"hs-test-gamma*.rpm)")"
run_hs m10dir "rpm_check_listing $T/m10-dir"
expect_fail "M-10: non-regular (directory) RPM path is refused" 'not a regular file|do not match RPM-SHA256SUMS'

rm -rf "$T/m10-symsums"; cp -a "$T/set" "$T/m10-symsums"
mv "$T/m10-symsums/RPM-SHA256SUMS" "$T/m10-symsums.real-sums"
ln -s "$T/m10-symsums.real-sums" "$T/m10-symsums/RPM-SHA256SUMS"
run_hs m10symsums "rpm_check_listing $T/m10-symsums"
expect_fail "M-10: symlink RPM-SHA256SUMS is refused" 'symbolic link'

rm -rf "$T/m10-mode"; cp -a "$T/set" "$T/m10-mode"
chmod 0664 "$T/m10-mode/RPM-SHA256SUMS"
run_hs m10mode "rpm_check_listing $T/m10-mode"
expect_fail "M-10: group-writable set file is refused" 'group/other writable'

rm -rf "$T/m10-rd"; cp -a "$T/set" "$T/m10-rd"
printf 'x' > "$T/m10-rd/repo/repodata/unlisted.xml.gz"
run_hs m10rd "rpm_verify_set $T/m10-rd"
expect_fail "M-10: unreferenced extra repodata file is refused" 'does not name|checksum|metadata'

rm -rf "$T/m10-exp"; cp -a "$T/set" "$T/m10-exp"
printf 'x' >> "$T/m10-exp/repo/$(ls "$T/m10-exp/repo/"hs-test-alpha*.rpm | xargs -n1 basename)"
run_hs m10exp "RPM_SOURCE=github; RPM_SET_DIR=$T/m10-exp; RPM_SET_SHA256=$SET_SHA; REPO_URL=file://$T/m10-exp/repo; rpm_assert_verified_for_install"
expect_fail "M-10: tampering after verification is caught by pre-install guard" 'do not match RPM-SHA256SUMS|re-verification'

rm -rf "$T/m10-guardok"; cp -a "$T/set" "$T/m10-guardok"
run_hs m10guard "RPM_SOURCE=github; RPM_SET_DIR=$T/m10-guardok; RPM_SET_SHA256=$SET_SHA; REPO_URL=file://$T/m10-guardok/repo; rpm_assert_verified_for_install; echo GUARD_OK"
expect_ok "M-10: pre-install guard accepts an intact verified set"
grep -q 'GUARD_OK' <<<"$OUT" && pass "M-10: guard printed its success marker" || fail "M-10: guard marker" "$OUT"

run_hs m10map "RPM_SET_DIR=$T/set; rpm_local_files_for_names hs-test-alpha hs-test-beta"
expect_ok "M-10: requested role packages map to exact local RPM files"
grep -q "hs-test-alpha" <<<"$OUT" && grep -q "hs-test-beta" <<<"$OUT" \
    && pass "M-10: local file mapping names the exact verified RPM files" || fail "M-10: local file mapping" "$OUT"

run_hs m10mapmissing "RPM_SET_DIR=$T/set; rpm_local_files_for_names hs-test-alpha no-such-package"
expect_fail "M-10: missing required package in verified set is refused" 'does not contain required package'

run_hs m10split "
DEPLOY_ROLE=controller; LOCAL_COMPUTE=0; RPM_SOURCE=github
RPM_SET_DIR=$T/set; RPM_SET_SHA256=$SET_SHA; REPO_URL=file://$T/set/repo
CONTROLLER_ONLY_PKGS=\"hs-test-alpha httpd\"
rpm_assert_verified_for_install() { echo GUARD_OK; }
rpm_verify_installed_target() { echo VERIFY \"\$@\"; }
rpm_verify_external_runtime() { echo EXT_RUNTIME_OK; }
rpm_record_deployed() { :; }
deploy_set() { :; }
phase_mark_done() { :; }
dnf_install_role_packages() { echo DNF_ROLE \"\$@\"; }
phase_packages
"
expect_ok "M-10: role packages in the verified set are installed as local files while system packages stay named"
if grep -q "DNF_ROLE .*$T/set/repo/hs-test-alpha" <<<"$OUT" && grep -q " httpd" <<<"$OUT" \
   && ! grep -q "\[\]" <<<"$OUT" \
   && ! grep -q "hs-test-alpha.*hs-test-alpha" <<<"$OUT" \
   && grep -q "VERIFY hs-test-alpha httpd" <<<"$OUT" \
   && grep -q "GUARD_OK" <<<"$OUT"; then
    pass "M-10: verified local file and external package are split cleanly and both checked"
else
    fail "M-10: role package split output" "$OUT"
fi

# A missing non-required package must be skipped: rpm -q prints "package ... is
# not installed" on stdout with exit 1 and that text is not an installed NEVRA.
mkdir -p "$T/fakebin"
cat > "$T/fakebin/rpm" <<'SH'
#!/usr/bin/env bash
for a in "$@"; do [ "$a" = "-qp" ] && exec /usr/bin/rpm "$@"; done
fmt="$3"; name="${!#}"
if [[ "$fmt" == *"%{NAME}"* ]]; then printf '%s' "$name"; exit 0; fi
if [ "$name" = "hs-test-alpha" ]; then printf '0:1.0-1\tnoarch'; exit 0; fi
printf 'package %s is not installed\n' "$name"
exit 1
SH
chmod +x "$T/fakebin/rpm"
run_hs m10inst "
RPM_SET_DIR=$T/set; RPM_SET_SHA256=$SET_SHA; PATH=$T/fakebin:\$PATH
rpm_verify_installed_target hs-test-alpha
echo VERIFY_OK
"
expect_ok "M-10: installed-package verification skips uninstalled optional packages"
if ! grep -q "is not installed" <<<"$OUT" && grep -q VERIFY_OK <<<"$OUT"; then
    pass "M-10: rpm -q missing-package text is not treated as an installed NEVRA"
else
    fail "M-10: installed-package verification output" "$OUT"
fi

echo
echo "result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
