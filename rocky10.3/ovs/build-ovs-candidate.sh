#!/bin/bash
# Builder for Hagistack's own openvswitch3.5 RPM (P2-R1-B candidate, wired into
# the P3-D product build by build-in-container.sh).
#
#   ./build-ovs-candidate.sh --work DIR [--tarball FILE] [--out DIR] [--verify-only]
#                            [--with-check] [--install-builddeps]
#
# Verifies the pinned Open vSwitch 3.5.5 tarball and every patch by SHA-256
# against ovs-candidate.manifest, applies the patches with zero fuzz, and
# (unless --verify-only) runs rpmbuild on Rocky Linux 10.3. --install-builddeps
# is for a disposable builder only: it runs dnf builddep on the generated spec.
# It never installs the built RPMs, touches the network configuration or enables
# services.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFEST="$HERE/ovs-candidate.manifest"
VERIFY_ONLY=0; WITH_CHECK=0; INSTALL_BUILDDEPS=0; TARBALL=""; WORK=""; OUT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --work) WORK="${2:?}"; shift 2 ;;
        --tarball) TARBALL="${2:?}"; shift 2 ;;
        --out) OUT="${2:?}"; shift 2 ;;
        --verify-only) VERIFY_ONLY=1; shift ;;
        --with-check) WITH_CHECK=1; shift ;;
        --install-builddeps) INSTALL_BUILDDEPS=1; shift ;;
        -h|--help) echo "usage: $0 --work DIR [--tarball FILE] [--out DIR] [--verify-only] [--with-check] [--install-builddeps]"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
[ -n "$WORK" ] || { echo "--work DIR is required (use a directory on the external SSD)" >&2; exit 2; }
field(){ awk -F= -v k="$1" '$1==k {print substr($0, length(k)+2); exit}' "$MANIFEST"; }
version="$(field OVS_VERSION)"; tarname="$(field OVS_TARBALL)"; url="$(field OVS_TARBALL_URL)"; want_sha="$(field OVS_TARBALL_SHA256)"
[ -n "$version" ] && [ -n "$tarname" ] && [ -n "$url" ] && [ -n "$want_sha" ] || { echo "manifest is incomplete" >&2; exit 2; }
mkdir -p "$WORK"
if [ -z "$TARBALL" ]; then TARBALL="$WORK/$tarname"; fi
if [ ! -f "$TARBALL" ]; then
    echo "== fetching $url"
    curl -fsSL --retry 3 --retry-delay 2 -o "$TARBALL.part" "$url"
    mv "$TARBALL.part" "$TARBALL"
fi
got_sha="$(sha256sum "$TARBALL" | cut -d' ' -f1)"
[ "$got_sha" = "$want_sha" ] || { echo "STOP: tarball SHA-256 mismatch: expected $want_sha got $got_sha" >&2; exit 1; }
echo "ok pinned tarball $tarname sha256=$got_sha"

# Verify every PATCH row before unpacking/applying.
prows=()
while IFS= read -r line; do
    [ -n "$line" ] || continue
    set -- $line
    [ "$1" = "PATCH" ] || continue
    [ "$#" -ge 3 ] || { echo "STOP: malformed PATCH row" >&2; exit 1; }
    pfile="$HERE/patches/$2"; psha="$3"
    [ -f "$pfile" ] || { echo "STOP: patch missing: $pfile" >&2; exit 1; }
    got="$(sha256sum "$pfile" | cut -d' ' -f1)"
    [ "$got" = "$psha" ] || { echo "STOP: patch SHA-256 mismatch: $2" >&2; exit 1; }
    prows+=("$pfile")
done < <(grep '^PATCH ' "$MANIFEST")
[ "${#prows[@]}" -gt 0 ] || { echo "STOP: no PATCH rows" >&2; exit 1; }

src="$WORK/src-$version"
rm -rf "$src"; mkdir -p "$src"
tar -xzf "$TARBALL" -C "$src" --strip-components=1
base_spec_sha="$(field OVS_BASE_SPEC_SHA256)"
got="$(sha256sum "$src/$(field OVS_BASE_SPEC)" | cut -d' ' -f1)"
[ "$got" = "$base_spec_sha" ] || { echo "STOP: upstream spec SHA-256 mismatch" >&2; exit 1; }
for p in "${prows[@]}"; do
    echo "== applying $(basename "$p")"
    patch -d "$src" -p1 --fuzz=0 --no-backup-if-mismatch < "$p"
done
# Sanity checks: the lldpd fix changed exactly the vulnerable length and the
# upstream spec now produces the versioned package name.
grep -qF 's - 2 * ETH_ADDR_LEN - 4);' "$src/lib/lldp/lldpd.c" || { echo "STOP: lldpd fix missing" >&2; exit 1; }
grep -qF 'uint32_t max_threads = MAX(count_cpu_cores() * 4, 16);' "$src/ofproto/ofproto-dpif-upcall.c" || { echo "STOP: udpif thread-bound mitigation missing" >&2; exit 1; }
grep -q '^Name: openvswitch3\.5$' "$src/rhel/openvswitch-fedora.spec" || { echo "STOP: spec rename missing" >&2; exit 1; }
grep -q '^%setup -q -n openvswitch-%{version}$' "$src/rhel/openvswitch-fedora.spec" || { echo "STOP: spec setup directory missing" >&2; exit 1; }
echo "ok all ${#prows[@]} patches applied and sanity checks passed"
if [ "$VERIFY_ONLY" -eq 1 ]; then
    echo "verify-only complete; no RPM was built"
    exit 0
fi
command -v rpmbuild >/dev/null || { echo "STOP: rpmbuild is required for building" >&2; exit 2; }
command -v sha256sum >/dev/null || exit 2
top="$WORK/rpmbuild"
mkdir -p "$top"/{BUILD,BUILDROOT,RPMS,SOURCES,SPECS,SRPMS}
cp "$TARBALL" "$top/SOURCES/$tarname"
cp "$src/rhel/openvswitch-fedora.spec" "$top/SPECS/openvswitch3.5.spec"
# P3-D: carry Hagistack's own licence text (packaging work) in the SRPM so the
# release licence check can prove every source RPM ships it. The upstream spec
# itself is untouched apart from this inserted Source row.
[ -f "$HERE/../packaging/HAGISTACK-LICENSE" ] || { echo "STOP: packaging/HAGISTACK-LICENSE is missing" >&2; exit 1; }
cp -p "$HERE/../packaging/HAGISTACK-LICENSE" "$top/SOURCES/HAGISTACK-LICENSE"
# Source tags belong in the preamble; the upstream spec ends with %changelog,
# so append after the changelog would be invalid. Insert after its Source line.
spec="$top/SPECS/openvswitch3.5.spec"
grep -qF 'Source: https://www.openvswitch.org/releases/openvswitch-%{version}.tar.gz' "$spec" \
    || { echo "STOP: OVS spec Source line not found or changed" >&2; exit 1; }
awk '
    index($0, "Source: https://www.openvswitch.org/releases/openvswitch-%{version}.tar.gz") == 1 {
        print
        print "# Hagistack packaging licence text"
        print "Source99: HAGISTACK-LICENSE"
        next
    }
    { print }
' "$spec" > "$spec.tmp"
mv "$spec.tmp" "$spec"
[ "$(grep -c '^Source99: HAGISTACK-LICENSE$' "$spec")" -eq 1 ] \
    || { echo "STOP: OVS spec Source99 insertion failed" >&2; exit 1; }
if [ "$INSTALL_BUILDDEPS" -eq 1 ]; then
    command -v dnf >/dev/null || { echo "STOP: dnf is required for --install-builddeps" >&2; exit 2; }
    dnf_cmd=(dnf); [ "$(id -u)" -eq 0 ] || dnf_cmd=(sudo dnf)
    echo "== dnf builddep openvswitch3.5.spec"
    "${dnf_cmd[@]}" -y --nobest builddep "$top/SPECS/openvswitch3.5.spec" > "$WORK/ovs-builddep.log" 2>&1 \
        || { tail -40 "$WORK/ovs-builddep.log" >&2; echo "STOP: dnf builddep failed (see $WORK/ovs-builddep.log)" >&2; exit 1; }
fi
outdir="${OUT:-$HERE/../rpm-output-ovs}"
mkdir -p "$outdir"
log="$WORK/ovs-rpmbuild.log"
args=(-ba --define "_topdir $top" --define "release_number 1.hagistack")
[ "$WITH_CHECK" -eq 1 ] || args+=(--without check)
echo "== rpmbuild (check=$([ "$WITH_CHECK" -eq 1 ] && echo run || echo NOT_RUN))"
rpmbuild "${args[@]}" "$top/SPECS/openvswitch3.5.spec" > "$log" 2>&1 || { tail -40 "$log" >&2; echo "STOP: rpmbuild failed (see $log)" >&2; exit 1; }
find "$top/RPMS" "$top/SRPMS" -name '*.rpm' -print | sort | while read -r f; do cp -p "$f" "$outdir/"; done
{
  echo "built_utc=$(date -u +%FT%TZ)"
  echo "source=openvswitch-$version.tar.gz sha256=$want_sha"
  echo "patches=${#prows[@]} manifest_sha256=$(sha256sum "$MANIFEST" | cut -d' ' -f1)"
  echo "check=$([ "$WITH_CHECK" -eq 1 ] && echo run || echo NOT_RUN)"
  echo "install_or_activate=never (candidate only)"
} > "$outdir/BUILD-INFO.txt"
( cd "$outdir" && sha256sum *.rpm BUILD-INFO.txt > SHA256SUMS )
echo "built RPMs in $outdir (not installed, not selected by hagistack)"
