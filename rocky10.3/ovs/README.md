# Open vSwitch own-RPM candidate: openvswitch3.5 3.5.5

**Status: P3-D candidate integrated, built and accepted by the implementer on
disposable Rocky Linux 10.3 KVM VMs; independent audit of patches 0002/0003
and a published signed release remain pending.** The own `openvswitch3.5`
3.5.5 RPM is part of the 253-RPM/116-SRPM candidate set
(`d6f3c4ffed8ae446…`) and is selected by `hagistack`; the signed NFV SIG
repository is used only for OVN `ovn26.03-26.03.3-109.el10s` and excludes
`openvswitch3.5*`. No production signing key exists; candidate RPMs are
unsigned. P3-B2 preparation details and P3-D acceptance results are below.

## Why an own OVS candidate exists

Facts read from live repositories, upstream source and CVE records on
2026-12-18 (UTC) / 2026-12-19 JST:

| Supply | Observation |
|---|---|
| Rocky Linux 10.3 BaseOS/AppStream/CRB | No openvswitch/ovn RPM directories found (`dl.rockylinux.org/pub/rocky/10/`, 2026-12-18) |
| EPEL 10 | No openvswitch/ovn RPMs in `Everything/x86_64` (repomd Last-Modified 2026-12-18 00:46Z) |
| CentOS Stream 10 NFV SIG mirror `openvswitch-2` | repo signed (repomd.xml.asc issuer `35154228174901BEFA8E69A621465E289D2A76A7`, key SHA-256 `a0d3923427e61b04c1992bf292aab4481f548b9a46ace3e5c689a07c8fb5a882`). Newest OVS is `openvswitch3.5-3.5.3-5.el10s` built 2026-03-19 (SHA-256 `52f6605bc33adf8574a6bea45eb367685a1fbc2c82180c74aa3d9432fc3b27df`); newest OVN is `ovn26.03-26.03.3-109.el10s` built 2026-11-30 and `ovn26.09-26.09.0-94.el10s` built 2026-11-30. No source RPMs in the repo; buildlogs area has the same OVS versions. |
| RDO centos10-master | `deps/latest` Last-Modified 2026-07-15, `build-deps/latest` 2026-01-15, `rabbitmq` 2024-10-31; no OVS/OVN. No stable EL10 branch; core services FAILED on status report. |
| Upstream Open vSwitch | GitHub tags include `v3.5.5`, `v3.6.4`, `v3.7.2`, `v4.0.1` (all dated 2026-12-16). `openvswitch-3.5.5.tar.gz` at `openvswitch.org/releases/` is 9,742,403 bytes, SHA-256 `be21d92adeb348df18c8b889ac6f450c4a3c2c7deb97d3f5a9289221d5f2b305`. |

No maintained fixed OVS package is available from the preferred suppliers.
OVN 26.03.3-109 (released NFV mirror, signed) already contains the 26.03.1
fixes for CVE-2026-5265/CVE-2026-5367 and is **not** converted to an own RPM;
the newer 26.09.0-94 is present in the same signed NFV repo but is not adopted
without real-OS acceptance and compatibility review.

### Vulnerability findings (source-checked, not version-only)

- **CVE-2026-34956** (OVS userspace conntrack FTP helper buffer overflow, fixed
  in 3.5.4 / 3.6.3 / 3.7.1 / 4.0.x): fixed in the pinned OVS **3.5.5** source.
  `NEWS-3.5.5.txt` records the fix in 3.5.4; source `lib/conntrack.c` has the
  bounded FTP parser (`value > 255` checks in `process_ftp_ctl_v4`). NFV
  `3.5.3-5` predates the fix and is vulnerable.
- **CVE-2026-46433** (lldpd heap OOB read in `memmove` during VLAN
  decapsulation, GHSA-2g8p-2h3j-63m3, fixed by lldpd commit
  `ca931be63a9cae0fcd8e9b6ae4e916d49f141cd6` / lldpd 1.0.22): Open vSwitch
  3.5.5 still carries the vulnerable `memmove(..., s - 2 * ETH_ADDR_LEN)` in
  `lib/lldp/lldpd.c` (verified against the 3.5.5 tarball). Patch `0001` is the
  exact upstream lldpd length fix (`- 4`).
- **CVE-2026-132049** (lldpd `liblldpctl` out-of-bounds read on a short
  LLDP-MED location TLV, lldpd 1.0.23): this is in the lldpd daemon/client
  location handling (`src/daemon/lldpd.c`, `src/lib/lldpctl`), which OVS's
  bundled `lib/lldp` does not ship; OVS only defines the MED constants in
  `lib/lldp/lldp-const.h` and does not decode/store MED location records.
  **Not applicable to the OVS package**; standalone lldpd is not installed by
  Hagistack. Recheck if OVS later imports that code.
- **CVE-2026-36499** (missing upper bound in `udpif_set_threads`, OVSDB write
  access required): no fix was found in OVS 3.5.5, 3.6.4, 4.0.1 or master as
  of 2026-12-18; `udpif_set_threads()` takes `uint32_t` request values without
  an upper bound. Patch `0002` is a **Hagistack candidate mitigation** (not an
  upstream patch), clamping request inputs and computed counts to
  `max(4 * CPU count, 16)`. It requires security and build/system-test review
  before acceptance. On Hagistack the OVSDB manager is loopback-only
  (`ptcp:6640:127.0.0.1` plus the local socket) and OVSDB write access already
  requires root; this lowers but does not eliminate the risk.

## Contents and provenance

| File | Purpose | SHA-256 |
|---|---|---|
| `ovs-candidate.manifest` | pins tarball, signed tag metadata, base spec and every patch | see file |
| `build-ovs-candidate.sh` | verify-only / candidate `rpmbuild` wrapper (never installs) | see manifest/SHA256SUMS evidence |
| `patches/0001-lib-lldp-fix-heap-OOB-read-in-VLAN-decapsulation.patch` | CVE-2026-46433 fix (lldpd ISC) | `3f728f9d08824d206d0ddc8cebd22b8a3242f64df35af8ef453e9cee55127b87` |
| `patches/0002-ofproto-dpif-upcall-bound-udpif-thread-counts.patch` | CVE-2026-36499 candidate mitigation | `d3b0b68fdf321d24864f5d8100d7ea0e2101559a3b2a572514974d7ff829a326` |
| `patches/0003-rhel-spec-port-to-openvswitch3.5-package-names.patch` | port upstream El spec to EL10 versioned names, including Python dist provides | `6e3f5f5a74f5ffb5ac3ac00af3275d0e0f1c81dd9d9277c337917c890146fb91` |
| `LICENSE-lldpd.txt` | ISC license of lldpd-derived patch | — |
| `README.md`, `NOTICE.md` | candidate scope, provenance, compatibility and acceptance requirements | — |

- P3-E (NB-11): the header comment in `ovs-candidate.manifest` now records the
  actual P2-R1-B/P3-D/P3-E status (built, included and selected as an unsigned
  candidate); its SHA-256 therefore changed from the P3-D manifest hash
  (`fb18870c6c88d64b…`) and is recorded in the P3-E candidate provenance. The
  pinned tarball/spec/patch values are unchanged.
- **Source tarball:** `https://www.openvswitch.org/releases/openvswitch-3.5.5.tar.gz`,
  SHA-256 `be21d92adeb348df18c8b889ac6f450c4a3c2c7deb97d3f5a9289221d5f2b305`.
  Upstream did not publish a detached `.asc` at that URL (`.asc`/`.sig`/`.sha256`
  returned 404 on 2026-12-18). The **git tag `v3.5.5` is OpenPGP-signed** (GitHub
  API tag object `e2470dd00709fa7420db0e5a4954e43de5cfdef6` reports
  `verified=true, reason=valid, verified_at=2026-12-16T13:11:20Z`, commit
  `3ef8abde9a00c918d8560615225223be786fec5d`). No local `gpg` is available on
  the development host, so local cryptographic verification of the tag is
  **NOT VERIFIED**; a builder must verify the tag/key independently and record
  the key fingerprint before accepting the tarball.
- **Spec origin:** the unmodified upstream `rhel/openvswitch-fedora.spec`
  shipped in the pinned tarball (SHA-256 `d0e4ab06e7768bf8c13733fbf7123405ed425edd724613529c0ff95053682c90`),
  generated by upstream configure and carrying its own copying permission:
  "Copying and distribution of this file, with or without modification, are
  permitted in any medium without royalty provided the copyright notice and
  this notice are preserved." Patch `0003` is a minimal port to versioned
  package names (`openvswitch3.5`, `python3-openvswitch3.5`, provides aliases
  `openvswitch` and `python3-openvswitch`, fixed Source URL, `%setup -d` dir
  `openvswitch-3.5.5`, and actual `openvswitch.service` unit names in
  scriptlets). No upstream packaging is copied into this repository; the build
  script applies the pinned tarball's own spec.
- **License of OVS:** the pinned tarball ships OVS `LICENSE` and `NOTICE`
  (Apache-2.0 plus LGPLv2+/SISSL portions as stated by upstream). The candidate
  does not redistribute OVS binaries here; generated RPMs must carry the
  upstream notices (`%license`/`%doc` in the spec). Patch 0001 is derived from
  lldpd (ISC) and its license is included; patches 0002/0003 are Hagistack's
  own candidate changes.

## Compatibility requirements (must be verified on real EL10 before use)

- **Package/profile identity:** `openvswitch3.5` EVR `3.5.5-1.hagistack...`
  must upgrade NFV `openvswitch3.5-3.5.3-5.el10s`; SONAME remains
  `libopenvswitch-3.5.so.0` / `libovsdb-3.5.so.0` / `libofproto-3.5.so.0`
  (upstream LT current 0, same 3.5 series). `python3-openvswitch3.5` provides
  the same `python3dist(ovs)` capability and `ovs` module path. Hagistack's
  own `openstack-neutron`, `python-os-ken`, `python-ovsdbapp` definitions now
  require `openvswitch3.5` / `python3-openvswitch3.5` (instead of the
  unsatisfied NFV name `openvswitch`/`python3-openvswitch`), and the
  `python3-openvswitch3.5` subpackage declares `python3dist(ovs)` and
  `python3.12dist(ovs)` = `3.5.5` so dependencies resolve to this own set
  rather than the NFV SIG `openvswitch3.4` fallback. The separate
  `openvswitch3.5-selinux-policy` subpackage supplies the OVS SELinux file
  contexts (`openvswitch_load_module_exec_t` for `ovs-kmod-ctl`, etc.).
- **Kernel module/userspace:** the EL10 kernel's `openvswitch` data-path module
  is used; userspace/kernel ABI compatibility with OVS 3.5.5 must be tested on
  the target kernel (3.5.x is the same LTS series as NFV 3.5.3; not assumed).
- **OVN compatibility:** keep released, signed `ovn26.03-26.03.3-109.el10s`
  (with 26.03.1 security fixes) or evaluate 26.09 separately; OVS 3.5.5 + OVN
  26.03.3 interoperability must be tested (geneve, chassis, metadata).
- **Systemd/SELinux/paths:** upstream units `openvswitch.service`,
  `ovsdb-server.service`, `ovs-vswitchd.service`,
  `ovs-delete-transient-ports.service`; config `/etc/openvswitch/` and
  `/etc/sysconfig/openvswitch`; `/var/lib/openvswitch`; system-id file
  `/etc/openvswitch/system-id.conf` retained. The own build produces
  `openvswitch3.5-selinux-policy`, which supplies the OVS file contexts used
  in Enforcing mode; the old NFV `openvswitch-selinux-extra-policy` package is
  removed on upgrade and replaced by it. P3-D verified OVS 3.5.5 under
  SELinux Enforcing on KVM VMs (0 enforcing AVCs).
- **Data/network preservation:** take an OVSDB backup (`/etc/openvswitch/conf.db`,
  versioned copy) and record `ovs-vsctl show`, ports, bridges, tunnels,
  `system-id.conf`, and OVN SB/NB state before test upgrade; service restart
  must retain bridges, provider/tenant networks, existing VM interfaces and
  chassis identity. Schema upgrade by newer ovsdb-server is one-way unless
  tested; rollback to 3.5.3 must be validated on a copy, not assumed.
- **Upgrade/rollback path:** package replacement is performed by `hagistack`
  only through the explicit, allowlisted `upgrade` path; keep the prior OVSDB
  backup because manual restore is the recovery method (automatic rollback is
  not supported). The P3-D implementer matrix (fresh 10.3, 10.2→10.3 staged
  upgrade, all-in-one/controller+compute, reboot, guest network/floating IP,
  SELinux Enforcing and 0 AVCs) passed on disposable KVM VMs; independent
  audit of patches 0002/0003 and a published signed build remain pending.
- **Future maintenance:** monitor upstream OVS 3.5.x and NFV SIG; replace own
  package when a signed fixed NFV package appears; keep patches minimal and
  re-evaluate CVE-2026-36499 if upstream publishes a fix; never leave the
  custom package on a stale branch.

## Local verification performed

`./build-ovs-candidate.sh --verify-only --work <external-tmp> --tarball <pinned
openvswitch-3.5.5.tar.gz>` passed on 2026-12-18: tarball SHA-256 matched, all
three patch SHA-256 pins matched, each patch applied with `--fuzz=0`, and the
sanity checks for the lldpd fix/spec rename passed. That earlier P2-R1-B state
was **NOT BUILT / NOT VERIFIED** (no rpmbuild or EL10 builder used then).

**P3-B2 (2026-12-19, disposable Rocky Linux 10.3 x86_64 VM):** built 9 binary
+ 1 source RPMs with `--with-check`; fixed patch 0003 `Provides` placement so
the RPM header expands `openvswitch = 3.5.5-1.hagistack.el10`; final `%check`
passed 2729 tests with 4 skipped (earlier attempt logged one test 1110 failure
followed by RECHECK pass; final clean rebuild passed); installed on the
disposable VM under SELinux Enforcing with no AVC; `openvswitch.service`
start/restart, vswitch schema 8.8.0, netdev bridge, OpenFlow15 dump and Geneve
interface verified; with signed NFV `ovn26.03-26.03.3-109.el10s` units active,
OVN controller registered a Geneve chassis and metadata/statctrl connections
(OVN NB schema 7.18.0, SB 21.8.0). Those results are recorded in the P3-B
audit evidence.

**P3-D (2026-12-19/20, disposable Rocky Linux 10.3 KVM VMs):** the own
build is integrated into the final 253-RPM/116-SRPM candidate set
(`d6f3c4ffed8ae446…`, bundle SHA-256 `c7b2338bc241842a…`); patch 0003 now
declares `python3.12dist(ovs)`/`python3dist(ovs) = 3.5.5` so dependencies
resolve to the own package, and the NFV repository excludes `openvswitch3.5*`.
The final OVS `%check` passed 2729 successful / 4 skipped / 0 failed.
Fresh `all-in-one`, the 10.2→10.3 staged upgrade, and a controller+compute
pair all installed `openvswitch3.5-3.5.5-1.hagistack.el10`, ran with
`ovn26.03-26.03.3-109.el10s`, kept guests/SSH/metadata/ping/floating IPs
through reboot/rerun, and ran SELinux Enforcing with 0 enforcing AVCs.
Independent security review of patches 0002/0003 and a production-signed
published release remain pending.
**P3-E1 (2026-12-20, fix-level review of patches 0002/0003; no patch changes):**

- **CVE-2026-34956** (OVS userspace conntrack FTP helper over-read/crash;
  NVD 2026-05-05, CVSS 3.1 5.9 MEDIUM; fixed in 3.5.4 as recorded in
  `NEWS-3.5.4.txt`): fixed in the pinned OVS **3.5.5** source; NFV 3.5.3-5
  is vulnerable and excluded.
- **CVE-2026-46433** (lldpd VLAN decapsulation heap over-read, fixed by
  lldpd commit `ca931be63a9cae0fcd8e9b6ae4e916d49f141cd6` / lldpd 1.0.22):
  the vulnerable `memmove(..., s - 2 * ETH_ADDR_LEN)` is still present in
  upstream OVS `v3.5.5`, `v3.6.4`, `v3.7.2`, `v4.0.1` and `master` when
  checked on 2026-12-20. Patch `0001` applies the exact upstream `- 4`
  length change to the bundled lldpd receive code; verified by
  `build-ovs-candidate.sh` with `--fuzz=0` and the 3.5.5 `%check`.
- **CVE-2026-36499** (missing upper bound in `udpif_set_threads`; NVD
  2026-06-04, CVSS 3.1 6.5 MEDIUM; requires OVSDB write access): no upstream
  fix exists in `v3.5.5`, `v3.6.4`, `v3.7.2`, `v4.0.1` or `master` as of
  2026-12-20 (raw source checked). Patch `0002` is a Hagistack candidate
  mitigation, not an upstream fix: it clamps both requested and computed
  handler/revalidator counts to `MAX(4 * CPU cores, 16)` before thread
  creation, with no protocol or schema change. Hagistack configures the OVSDB
  manager only on `ptcp:6640:127.0.0.1` (loopback) plus the root-only local
  unix socket, which limits exposure; residual risk and independent security
  review remain.
- **CVE-2026-132049** (lldpd LLDP-MED location-record out-of-bounds read,
  NVD 2026-11-18, CVSS 3.1 4.3 MEDIUM): the vulnerable `liblldpctl` location
  parser is not shipped by OVS's bundled `lib/lldp` (which has only constants
  and the receive path); standalone lldpd is not installed by Hagistack.
  **Not applicable** to the OVS package; recheck if OVS imports that code.
- **Patch 0003** is packaging-only: EL10 versioned package names
  (`openvswitch3.5`, `python3-openvswitch3.5`), alias Provides,
  `python3.12dist(ovs)`/`python3dist(ovs) = 3.5.5`, pinned Source URL,
  `%setup -d` directory and actual `openvswitch.service` scriptlet names.
  It changes no OVS code, does not weaken systemd scriptlets or SELinux
  policy, and preserves package upgrade ordering (`3.5.5-1.hagistack` upgrades
  NFV `3.5.3-5`; SONAME unchanged). Manual OVSDB backup is required before
  upgrade/rollback because OVSDB schema upgrades are one-way.
- Other NVD hits checked on 2026-12-20: CVE-2026-83535 is
  `openstack-network-exporter` (not deployed); the 2026 Linux kernel OVS
  CVEs apply to the Rocky kernel, not the userspace RPM; CVE-2023-3966 was
  fixed before 3.5.5. No Critical/High unfixed OVS issue was found in the
  shipped 3.5.5 code beyond the mitigated CVE-2026-36499 and patched
  CVE-2026-46433.
- P3-E keeps patches 0002/0003 unchanged; the P3-E rebuild re-runs the OVS
  build and check: the full suite ran 2729 tests with test 1154 failing once
  and passing on the automatic targeted rerun, and 4 tests were skipped.
