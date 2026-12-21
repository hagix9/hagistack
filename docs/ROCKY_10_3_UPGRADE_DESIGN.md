# Rocky Linux 10.3 candidate, security remediation and explicit upgrade design

> **Status (2026-12-21): design record.** Rocky Linux 10.3 is released as
> `rocky10.3-rpms-2026.1` (RPM set `95fdfe6b…`, not GPG-signed; integrity comes from the
> SHA-256 pins in `rocky10.3/rpm-release.lock` at the tag). The text below keeps the
> development history: statements about candidates, placeholder locks, signing plans,
> intermediate identities and "not a release" describe earlier stages and are superseded by
> [rocky10.3/README.md](../rocky10.3/README.md). Section 8 (manual recovery) still applies.
> References to review packs and acceptance evidence point to non-public records.

Status: local candidate implementation for P2-R1/P3-C/P3-D/P3-E (2026-12-18/20).
**Not independently audited and not a release.** Host names, paths and
credentials are deliberately absent.
- **P3-E update (2026-12-20):** P3-E remediates the P3-D audit findings
  M-17..M-24 / NB-10..NB-12. It adds the third Python security rebuild
  (`python-pyOpenSSL` 26.5.1, required because EPEL 26.3 requires
  cryptography<50), suppresses cffi auto-debug subpackages so notices stay
  exact, pins glance_store patch 0002 (CVE-2026-51773), completes SELinux
  confinement and least-privilege rules observed on real Enforcing guest,
  metadata proxy and reboot paths, redirects the Neutron rootwrap/privsep
  helper to the private typed cache, and updates the allowed transition to
  the final P3-E candidate identity `153c0f0a…` (257 binary RPMs / 119 SRPMs,
  bundle `0ddb5298…`). Evidence is in the non-public P3-E review pack.
- **P3-D update (2026-12-19):** the P2/P3-C text below is retained as design
  history. P3-D replaced the 68 unsigned RDO runtime RPMs with 67 own packages
  built from pinned sources (one unused dependency removed), integrated the
  own `openvswitch3.5` 3.5.5 and narrow `openstack-selinux` RPMs, added the
  staged RabbitMQ migration (`3.13.7/26.2.5 -> 4.2.8/27.3.4.21 ->
  4.4.2/29.2`) and quorum/stream queue configuration, and verified fresh
  10.3, 10.2→10.3 upgrade, and controller+compute on disposable KVM VMs.
  Current candidate status, limitations and acceptance results are in
  `rocky10.3/README.md`; exact evidence is in the non-public P3-D review pack.

## 1. Scope and separation

- `rocky10.2/` and the published `rocky10.2-rpms-2026.1` release/tag/assets
  are unchanged. `rocky10.3/` is a candidate tree for the next generation.
- Local work may add code, tests, evidence and review packs; it must not push,
  merge, create releases, generate production signing keys, touch shared
  hosts/VMs/cloud, change DNS/Cloudflare/GitHub Pages or publish RPMs.
- Self-review is not independent audit. Real-OS acceptance, independent audit
  and Owner approval remain required before any production/Current Generation
  claim.

## 2. OS 10.3 compatibility and pinned locations (P2-A)

- Exact OS guard: Rocky 10.3 only; Rocky 10.2 and other Rocky 10.x minors are
  refused with an upgrade/previous-generation message. Same-minor RHEL/Alma/
  CentOS continue with an unverified warning; other OS/arch are refused.
- Build container pinned by digest:
  `quay.io/rockylinux/rockylinux:10.3@sha256:d24beedc58f79b9e0e9289fedaa4fcbcbe692b1438883a86f177fd7c51053ca8`.
- `rocky10.3/rpm-release.lock` is a candidate placeholder (`LOCK_STATUS=candidate`);
  default `github` source fails closed until a published 10.3 release exists.
  Candidate builds/tests use `--rpm-source build`, `bundle` or `--repo-url`.
- Metadata inventory (10.2 vault vs 10.3, 2026-12-18): Python 3.12.13→3.12.16,
  glibc 2.39-121→2.39-147, OpenSSL 3.5.5→3.5.10, systemd 257, MariaDB
  10.11.15→10.11.18, libvirt 11.10.0→12.5.0 (major), QEMU 10.1.0, SELinux
  policy 42.1.18→42.1.27, firewalld 2.4.0→2.4.3, kernel 6.12.0-211→6.12.0-264.
  This is metadata only; real libvirt 12.5/QEMU/MariaDB/OVN/firewalld behavior
  is NOT VERIFIED.
- Future Rocky 10.x minor: create a new candidate directory/profile with its
  own pinned image digest, exact OS guard, manifest, package comparison,
  real-OS acceptance and audit. Never accept a new minor automatically from a
  version wildcard. Sharing packaging definitions between generations may be
  done only as a reviewed refactor preserving per-generation pins.

## 3. Security remediation (P2-B)

| Package | Base → fixed candidate | Mechanism / source |
|---|---|---|
| python-keystonemiddleware | 12.0.0-3 → 12.1.1-1 | upstream tarball `93ed44a8…`; OSSA-2026-050/052 |
| openstack-glance | 32.0.0-3 → 32.0.0-4 | six upstream stable/2026.1 commits, Gerrit 994466, 1003812–1003815, 1021208; OSSA-2026-038/061, OSSN-0105 |
| openstack-nova | 33.0.2-2 → 33.1.0-1 | upstream tarball `8830bfdb…`; OSSA-2026-055, OSSN-0101 |
| python-django-horizon | 25.7.3-3 → 25.7.3-4 | Gerrit 991038 (shellfilter escape); OSSN-0097 / CVE-2026-55748 |
| python-oslo-messaging | 17.3.0-3 → 17.3.2-1 | upstream tarball `d71a1b0f…`; OSSN-0096 / CVE-2026-44393 |
| python-glance-store | 5.4.1-1 → 5.4.1-2 | Gerrit 1021212 (Swift credential SSRF); OSSA-2026-060 / CVE-2026-144710 |

New upstream signing key: primary fingerprint
`0x7f0f63951535b4d12d3fa55dece58d3984d688d7`, key file SHA-256
`cb0163be32540968d5154fd8d8354dc1b6247bcdf4004b377daf6c1367c1fb96`.
All three tarballs' `.asc` issuer fingerprint matched the new key during local
download; local `gpg`/`rpm` were unavailable for cryptographic verification
(builder `%gpgverify` must verify). Glance patch 0003 resolved a test-only
context conflict using upstream commit `9b7334f6`; production code is unchanged
from upstream. Patch SHA-256 and Gerrit metadata are in a non-public acceptance record.

When upstream publishes the real fixed releases (glance 32.0.1, horizon
25.7.4+, glance-store fixed 2026.1), replace the backport patches with the
released tarballs and update pins/manifest; keep the patches until then.

## 4. Explicit upgrade path (P2-C; hardened by P2-R1-A M-06..M-09)

Normal commands keep `rpm_guard_consistency`: changing a deployed host's RPM set
is refused. `hagistack upgrade` is the only explicit path.

### 4.1 Locks and revalidation (M-07)

- One host-wide **operation lock** at `<state>/lock` is acquired by every
  mutating command (`all-in-one`, `controller`, `compute-add`, `rpm-prepare`,
  `upgrade`; `rpm-bundle` also holds it while reading a set). It is acquired
  BEFORE any deployment/state/RPM-cache mutation. `--check`/dry-run never takes
  the lock, creates state, downloads, builds or installs anything.
- Lock owner records PID, `/proc/stat` starttime, kernel boot id, command and
  timestamp. A lock is stale only if the PID is dead, the boot id differs, or
  the recorded `/proc/<pid>/stat` starttime differs (PID reuse). Stale locks
  are moved aside to `lock.stale.<UTC>.<pid>.<n>` and reacquired atomically; a
  fresh ownerless lock is not raced. Signals/exit release only the owner's lock.
- Under the lock, `upgrade` re-reads `deployment.env`, validates role, old set,
  old allowlist, old-set cache, options, existing upgrade state and target set.
  Normal commands under the lock also refuse when an upgrade state file exists.
  Thus install/re-run and upgrade exclude each other (live lock) and a stale
  upgrade state is never silently overwritten by a normal command.

### 4.2 Approved transitions (M-08)

- `UPGRADE_ALLOWED_TRANSITIONS` is a list of exact `OLD_SHA256:NEW_SHA256`
  pairs. Approval of only the old set is insufficient. P3-D's candidate source
  lists only the preserved 10.2 set → its reviewed P3-E candidate target
  (`0b61c809…:153c0f0a…`); no placeholder production target hash is invented,
  and a different target set needs its own approved pair.
- `--from-rpm-set` and `--to-rpm-set` are optional strict checks; the prepared
  target must match `--to-rpm-set` when supplied. The target is accepted only
  if the exact old→new pair is listed. Transition failure happens before state,
  backup, service stop or package installation (the verified target set stays
  only in the local cache for inspection).
- Old/new set integrity uses `RPM-SHA256SUMS` + repodata + internal digests;
  target identity also feeds signature verification and the allowlist. For
  `github`, the lock pins the manifest SHA; for `build`, the input identifier
  includes manifest/packaging/patch/image digest; `bundle` is bound to the
  controller's set identity and repodata is regenerated locally. Remote compute
  requires `compute-secrets`' `RPM_SET_SHA256` to equal the prepared target.
- Development candidates use synthetic test fixtures (tests only) or a
  candidate branch that records the real built target pair after review; they
  are never placed in the production allowlist as a fake hash.

### 4.3 Ordering, backup and service scope (M-06)

Order for a real upgrade:
1. Acquire operation lock; revalidate deployment/state; prepare and verify the
   target RPM set (cache/build only; services untouched).
2. Check transition pair and controller/compute set agreement; check free disk
   space BEFORE stopping anything.
3. Stop only the role's control-plane units (`upgrade_controlled_units`):
   - controller: httpd, glance-api, nova-conductor, nova-scheduler, neutron
     rpc/periodic/maintenance/metadata units;
   - all-in-one: the same plus nova-compute;
   - compute: nova-compute and neutron-ovn-metadata-agent.
   OVS (`openvswitch`, `ovn-controller`, `ovn-northd`), libvirt and running QEMU
   guests, MariaDB, RabbitMQ and memcached stay running. Stopping nova-compute
   does not stop guest QEMU processes; keeping OVS/OVN up preserves guest
   networking during the window.
4. Record originally active units (`WAS_ACTIVE`), write state, verify all
   controlled units are inactive.
5. Make the consistent backup: tar of `/etc/hagistack`, service config dirs,
   `/etc/yum.repos.d`, `/etc/pki/rpm-gpg`, SELinux/memcached config, and (for
   controller/all-in-one) `mariadb-dump --single-transaction --routines
   --events --triggers --databases` for keystone/glance/placement/neutron/nova/
   nova_api/nova_cell0. Services are already stopped so no API writer changes
   the databases during the dump. Write `SHA256SUMS`, then verify the backup
   (checksums, non-empty files, config.tar includes deployment.env, DB dump has
   CREATE DATABASE). A backup/disk failure records state, restarts only the
   originally active units when no package/DB change occurred, and never runs
   dnf.
6. Configure repositories (pinned external deps + own repo + NFV) and run
   `dnf upgrade` for installed packages present in the target set, with
   controlled services stopped. Verify installed NEVRAs equal target; detect
   any controlled service that became active (RPM scriptlet), stop it and fail
   closed without entering DB/config phases. The generated own specs use only
   standard systemd macros (`%systemd_post`, `%systemd_preun`,
   `%systemd_postun_with_restart`); with units stopped, `try-restart` is a
   no-op, and any unexpected activation is detected.
7. Only after packages verify, set `DB_STARTED=1` and persist phase `config`
   BEFORE any DB/config phase. Re-run idempotent phases: controller/all-in-one
   secrets, database, rabbitmq, memcached, keystone, glance, placement, ovn,
   neutron, nova, optional nova_compute, horizon; compute phases secrets, ovn,
   compute_nova, compute_metadata. Existing phases use create-if-absent/update
   semantics and do not delete VMs, networks, images or guest disks.
8. Start any still-inactive controlled units, verify all role health units
   active (including libvirtd where applicable), installed NEVRAs, MariaDB
   reachability, Keystone token issue (non-compute) and that no configuration
   phase was skipped (`SKIPPED_PHASES` empty). A custom provider bridge mapping
   already present in OVSDB is preserved through the re-run.
9. Persist phase `finalize`; update `deployment.env` RPM keys; write/archive
   complete state; release lock. Deployment record is never updated earlier.
   On any failure state records failed phase/line/rc and backup/old set;
   after `DB_STARTED=1` there is no automatic resume or RPM-only rollback.

### 4.4 State, resume and failure handling (M-04/M-09)

- State file `<state>/upgrade/state.env` (0700 dir, 0600 file, atomic rename)
  keys: `STATE FROM_SET TO_SET ROLE BACKUP_DIR PHASE DB_STARTED STARTED_AT
  UPDATED_AT FAILED_PHASE FAILED_LINE FAILED_RC SERVICES_STOPPED WAS_ACTIVE`.
  Unknown/duplicate/malformed values, invalid SHA/role/phase combinations,
  unsafe backup path, missing backup dir for post-backup phases and invalid
  unit lists are refused.
- Phases: `precheck`, `stop_services`, `backup`, `repos`, `packages`,
  `packages_done`, `config`, `verify`, `finalize`, `complete`. `--resume` is
  allowed only with matching old/new/role, `DB_STARTED=0`, a listed pre-config
  phase, and a verified backup before continuing. After `DB_STARTED=1`
  automatic resume is refused; restore backup and old RPM set manually.
- Normal commands refuse any existing upgrade state file (including completed
  but unarchived state) until upgrade resolves it.
- Tests (`tests/test-upgrade.sh`, requires bash>=4/Rocky-like coreutils, not
  run on the macOS host) cover: double-execution live lock, install/upgrade
  conflict, stale lock (dead PID/PID reuse/boot mismatch/partial), lock before
  preparation and revalidation after lock, unapproved old/new pairs, corrupt
  state, backup failure (no dnf, restore active services), insufficient disk
  (no stop), abnormal exit during dnf, scriptlet-caused service state change,
  pre-DB vs post-DB interruption/resume refusal, corrupt backup before resume,
  controller/compute target mismatch, health-check failure, deployment.env
  update failure, and state/recovery consistency. These are mock/system-command
  tests; real-host drills remain NOT VERIFIED.

## 5. External RPM supply and RDO reduction (P2-R1-B / P2-R1-C)

Live read-only audit on 2026-12-18/19 (evidence in a non-public acceptance record):

| Source | Finding |
|---|---|
| Rocky 10 BaseOS/AppStream/CRB | No OVS/OVN RPMs. |
| EPEL 10 | No OVS/OVN. EPEL provides 61 of the external Python distributions needed by own packages (e.g. crudini, cliff, webob, paste, pymemcache, msgpack). EPEL RPMs are signed; repomd has no asc (metadata unsigned). |
| NFV SIG openvswitch-2 | Signed (repomd issuer `3515…76A7`, key SHA-256 `a0d392…`). OVS newest is 3.5.3-5.el10s (built 2026-03-19), unfixed for CVE-2026-34956/46433. OVN 26.03.3-109.el10s (built 2026-11-30; fixes CVE-2026-5265/5367) and OVN 26.09.0-94.el10s are present. |
| RDO centos10-master | deps/latest last updated 2026-07-15, build-deps 2026-01-15, rabbitmq 2024-10-31; unsigned, mutable, no stable branch. No claim that RDO is formally ended; it is stale/unsigned/unpinned. |
| Upstream OVS | 3.5.5 released 2026-12-16 (also 3.6.4/4.0.1); fixed CVE-2026-34956 in code, still has lldpd memmove bug and no upstream bound for udpif_set_threads. |

- **Dependency analysis:** 69 own package definitions (195 binary packages).
  Transitive upstream metadata closure of the 69 source projects gives 148
  external Python distributions before marker/exception cleanup (paramiko
  `invoke` is extra-only, importlib-metadata `lazy-importer` is for old Python,
  tzdata is a system package, win-inet-pton is Windows-only). Provider lookup
  across Rocky/EPEL/RDO/NFV found 39 direct RDO-only distributions; after RPM
  dependency closure P3-B pinned 86 RPMs (67 `rdo-deps` + 19 `rabbitmq`). P3-C
  removed the unused `python3-async-timeout` and the entire EOL RDO
  RabbitMQ/Erlang closure (19 unsigned RPMs: 3.13.7 + OTP 26.2.5). Pristine
  P3-C acceptance then exposed two missing runtime dependencies
  (`python3-typing-extensions` 4.12.2 and `python3-httplib2` 0.22.0, both
  required by candidate package metadata on a clean Rocky 10.3 image; P3-B's
  VM had an RDO copy preinstalled). Both were added and SHA-256 pinned, so 68
  unsigned `rdo-deps` RPMs remain (66 + typing-extensions + httplib2).
  `rdo-builddeps` is build-only and not needed on nodes.
- **Implementation (P3-C, 2026-12-19):** `external-deps.lock` has 70 RPMs:
  68 unsigned RDO Python RPMs plus 2 upstream-published, OpenPGP-signed RPMs
  (`rabbitmq-official` RabbitMQ 4.4.2 and `erlang-official` Erlang/OTP 29.2).
  Each signed row pins the primary signing key fingerprint and SHA-256; the
  public keys are tracked in `rocky10.3/external-deps-keys/SIGNING-KEYS` and
  verified with `rpm_sigcheck.py` plus an exact per-RPM key-ID check. At install
  time `external_deps_prepare()` verifies exact files into two local file://
  repositories: `hagistack-external-deps` (unsigned RDO, `gpgcheck=0`) and
  `hagistack-external-deps-signed` (upstream signed, `gpgcheck=1` with the
  pinned key bundle). The mutable RDO remote repo files are removed and
  fail-closed. Rocky/EPEL packages remain in their signed repos (gpgcheck=1)
  and are not duplicated. `rpm_verify_external_runtime` refuses a node that
  still has the retired split `erlang-*` packages or a RabbitMQ/Erlang version
  other than the pinned signed pair; a direct 3.13→4.4 migration is not claimed
  as supported and must not silently succeed. The trust anchor for the 68 RDO
  RPMs remains the SHA-256 lock only (unsigned); source/license/redistribution
  audit is still a residual HOLD. The first pristine P3-C VM run also found
  RabbitMQ 4.4 rejecting oslo.messaging 17.3.x's transient non-exclusive queues
  with `(541) INTERNAL_ERROR - Feature transient_nonexcl_queues is deprecated`;
  `phase_rabbitmq` now writes the documented compatibility setting
  `deprecated_features.permit.transient_nonexcl_queues = true` to
  `/etc/rabbitmq/rabbitmq.conf` and restarts RabbitMQ when the file changes.
  RabbitMQ marks that feature for removal in a future major release, so it is
  a recorded residual risk. Pristine acceptance further found that the old
  pinned `python3-eventlet` 0.36.1 replaces stdlib `queue.Queue` under
  `eventlet.monkey_patch()` with a non-subscriptable class, which broke
  oslo.cache 4.1.1's PEP 585 annotation on Python 3.12; the lock now pins the
  available maintained RDO build `python3-eventlet` 0.40.0-1.el10s
  (`ACB11828...`, 598,955 bytes), verified to import oslo.cache under eventlet.
  Counts stay 70 RPMs (68 unsigned RDO + 2 signed upstream). Historical P3-B
  80-RPM bytes remain only in the private preservation archive, never installed
  by this tree.
- **OVS candidate:** see `rocky10.3/ovs/README.md`. The own `openvswitch3.5`
  3.5.5 candidate is prepared with pinned tarball and three patches (lldpd
  CVE-2026-46433 fix, candidate CVE-2026-36499 thread bound, EL10
  versioned-name spec port). P3-B2 built 9 binary + 1 SRPM on Rocky Linux 10.3
  with `%check` 2729 passed / 4 skipped, and tested coexistence, Geneve,
  chassis, metadata and OpenFlow under SELinux Enforcing. It is still **not
  wired into `hagistack`**; real upgrade/rollback acceptance and independent
  review of candidate patches 0002/0003 remain pending. OVN stays on the signed
  NFV `ovn26.03-26.03.3-109.el10s` (26.09 not adopted). Own `openstack-neutron`,
  `python-os-ken` and `python-ovsdbapp` definitions require the actual
  `openvswitch3.5`/`python3-openvswitch3.5` names.

## 5.1 P3-C upgrade backup safety (M-12)

- The previous `UPGRADE_EXTRA_CONFIG_DIRS` environment override (introduced for
  test isolation) could remove configuration paths from the upgrade backup.
  M-12 removes every read of it from the product path. The configuration path
  list is now a fixed product constant.
- `upgrade_config_backup_paths(role)` requires `/etc/hagistack` plus the role's
  fixed configuration paths (controller/all-in-one: keystone, glance,
  placement, neutron, nova, httpd/conf.d, openstack-dashboard, my.cnf.d,
  selinux/config, sysconfig/memcached, yum.repos.d, pki/rpm-gpg; compute:
  hagistack/neutron/nova plus existing optional host paths). Missing required
  paths, symlinks or invalid paths fail before stopping services or running
  mariadb-dump/dnf.
- `upgrade_backup` verifies that every configured path actually appears in the
  produced `config.tar` listing before writing SHA256SUMS/state. The test-only
  override `HAGISTACK_TEST_BACKUP_PATHS` is consulted only when
  `HAGISTACK_LIB_ONLY=1` (sourced library tests), never by normal commands, and
  empty/invalid/traversal values are refused. Regression tests cover normal
  backup + extraction restore verification, sudo path, empty/malformed/legacy
  environment, missing required paths and symlinks, and that no DB dump or
  package action happens after a failed backup.

## 6. RPM signature verification and verification closure (P2-R1-D, M-10, M-11)

- **Channel distinction (M-11).** The shipped default `rocky10.3/rpm-release.lock`
  alone determines the channel: `LOCK_STATUS=candidate` is a development
  candidate (unsigned sets allowed by default with a warning; `--repo-url`
  allowed with warning); `LOCK_STATUS=published` is a formal release (signatures
  mandatory, approved-key list must be populated, `--repo-url` refused,
  `HAGISTACK_REQUIRE_RPM_SIGNATURES=0` refused). The channel is never taken from
  `--rpm-lock-file`, `--rpm-source` or an environment variable. Missing/unknown
  lock status fails closed. `make-rpm-release.sh` also verifies every RPM with
  `rpm_sigcheck.py` and the tracked `rpm-signing-keys` before writing its
  `rpm-release.lock.candidate` (`LOCK_STATUS=published`); unsigned sets and an
  empty/unapproved key list are refused before assets or the lock are written.
- `rocky10.3/rpm-signing-keys` is the tracked production approved-key list
  (`FPR SHA256 KEYFILE` per line), empty until the Owner approves a production
  key. Test keys are generated only in isolated temporary GNUPGHOME directories
  and never stored in the repository. Key rotation/revocation: add a new key
  entry, re-sign and verify a reviewed immutable RPM set, pin the new set/pair,
  then remove the old entry; a revoked/compromised key requires immediate
  removal and a new signed release set. Expired/revoked/invalid/disabled
  primary or subkeys are refused; duplicate fingerprints/key files are refused.
- `rpm_sigcheck.py` (stdlib, invoked whenever signatures are enforced):
  1. validates the approved-key file as a regular non-symlink file, rejects
     empty lists, path escapes, symlink components, SHA mismatch and duplicates;
  2. reads each key with `gpg --batch --no-tty --no-options --with-colons
     --show-keys`, requires exactly one primary key, pinned 40-hex fingerprint,
     no revoked/expired/invalid/disabled state; collects key IDs; re-hashes the
     key after gpg;
  3. imports only those keys into an isolated temporary rpmdb;
  4. validates RPM-SHA256SUMS as a regular non-symlink file: strict lines,
     duplicate file names refused, missing/extra RPMs refused, symlink and
     non-regular entries refused, exact directory inventory (listed RPMs and
     optional regular `repodata/` only), safe hash re-check;
  5. for every RPM runs `rpm -K --nosignature` for internal digests and
     `rpm --dbpath tmpdb -Kv` for signatures; requires explicit signature
     `key ID …: OK` line from an approved key, digest OK lines, and no
     NOT OK/NOKEY/NOTTRUSTED/BAD/MISSING/NOTFOUND anywhere; plain `rpm -K`
     exit 0 on an unsigned RPM is never accepted; file hash is re-checked
     before and after the rpm commands.
- **Verification closure (M-10).** `rpm_check_listing` checks exact
  RPM-SHA256SUMS vs regular files, refuses symlink/non-regular/extra/unlisted
  entries and duplicate/malformed manifest lines, and requires the set tree to
  be owned by the invoking effective user (root on a real run) with no
  group/other write bits. `REPODATA_CHECK_PY` rejects symlink/non-regular
  metadata/packages, extra unlisted repo entries, extra unreferenced repodata
  files, duplicate packages, bad checksums and wrong package count. The same
  checks run for GitHub assets, builds, bundles, cached reuse (`rpm_try_cached`
  re-verifies manifest identity, marker safety and full set) and external RDO
  dependency preparation (lock manifest hash/size/exact inventory plus
  repodata consistency after `createrepo_c`). `rpm_verify_set` re-checks the
  whole listing after signature/digest verification. Immediately before DNF,
  `rpm_assert_verified_for_install` re-verifies the selected set, requires
  `REPO_URL=file://$RPM_SET_DIR/repo`, and installs/upgrades role packages from
  exact local RPM file paths resolved from the verified set; DNF runs with
  `--disablerepo='delorean-component-*'` (own repo remains `priority=1`), and
  installed packages are checked for exact NEVRA+arch against the set before
  `deployment.env` is updated. Residual root-level TOCTOU (a root process
  modifying a root-owned set between checks) is outside the threat model and
  documented; unprivileged swap is blocked by ownership/mode checks and the
  immediate pre-install re-verification.
- Only the allowlisted unsigned 10.2 old set may use `rpm_verify_set_legacy`
  during an explicit upgrade (`UPGRADE_MODE=1`, exact old identity, listed in
  `UPGRADE_ALLOWED_TRANSITIONS`); the target set always uses strict checks.
- Repository config: own `hagistack-gazpacho` repo writes `gpgcheck=1` plus a
  concatenated approved-key bundle at
  `/etc/pki/rpm-gpg/hagistack-rpm-signing-keys.asc` when enforcement is on;
  `repo_gpgcheck` stays 0 for our local repo (repodata is not signed yet). NFV
  repo uses `gpgcheck=1` + `repo_gpgcheck=1` with pinned NFV key (`a0d392…`);
  the pinned RDO local repo stays unsigned (`gpgcheck=0`, SHA-256 lock) and is
  managed as a separate supply-chain risk, never conflated with Hagistack's own
  RPM signature guarantee.
- Tests: `tests/test_rpm_signature.py` mock tests (28 as of P3-B; fake
  gpg/rpm) and `tests/test_external_deps.py` static tests pass locally. In P3-B,
  `tests/run-all.sh` passed on a disposable Rocky Linux 10.3 x86_64 VM,
  including 79 upgrade tests and 11 real gpg/rpm signature tests (signed,
  unsigned, tampered, unapproved, expired, duplicate/unlisted/missing/symlink,
  replacement-during-verification, isolated rpmdb) using only temporary keys.
  The real test still requires a Linux host with rpm-build/rpm-sign/gpg/
  createrepo_c; no production key or signed release exists.

## 7. Real-OS acceptance plan (P2-R1-E; NOT RUN)

Any real run needs Owner approval for a dedicated local KVM verification host
(first candidate, after checking its capacity and locks) or GCE (alternative),
including resources, duration, budget, stop/delete/restore conditions. No shared host or cloud was touched in this step. Plan:
1. Build all target RPMs from pinned sources in a disposable Rocky 10.3
   builder/container; record build logs, dependency lock, RPM/SRPM mapping,
   digests, signature/key fingerprint (synthetic test key allowed), `%check`
   results or explicit not-run, reproducibility comparison; verify upgrade
   metadata/manifest/license notices.
2. Fresh 10.3 all-in-one + controller/compute nodes: VM create/stop/restart,
   network tenant/provider + Geneve, floating IP, security group, Glance image
   create/upload/use, Horizon login/basic UI, libvirt 12.5/QEMU, OVS/OVN, MariaDB
   migration/fresh schema, reboot recovery.
3. Existing 10.2 deployment migration: install 10.2 release + create guest,
   network, image; OS 10.2→10.3 update; run explicit `hagistack upgrade` with
   approved pair; verify data/VM/network preservation; interrupt/fail at stop,
   backup, dnf, pre-DB, post-DB points; verify `--resume` only pre-DB and manual
   backup restore; controller-first then compute with regenerated
   compute-secrets; reboot after upgrade.
4. Signature tests on real gpg/rpm: signed RPM accepts with approved key;
   unsigned, tampered, unapproved key, revoked/expired key rejected; old
   unsigned 10.2 set legacy path only.
5. SELinux enforcing/firewalld: separate workstream, no unplanned config
   changes during other tests. Inventory required policy/ports (5000, 9292,
   8778, 9696, 8775, 5672, 6642, 6081/udp Geneve, 6640 loopback, 11211) and
   evaluate before changing; current permissive/no-firewall remains an
   explicitly unverified limitation.
6. macOS bash 3.2 shell suites (`tests/run-all.sh`) are locally unrun; run them
   unchanged on the isolated Rocky builder. Do not report them as passed from
   syntax checks alone.

## 8. Manual recovery after failed upgrade (no automatic rollback)

1. Read `<state>/upgrade/state.env` (`PHASE`, `DB_STARTED`, `BACKUP_DIR`,
   `FAILED_*`, `WAS_ACTIVE`) and the backup directory with `SHA256SUMS`.
2. If `DB_STARTED=0` and the failure was before packages (stop/backup/repos),
   the failed run restarts originally active units; fix cause and use
   `upgrade --resume` (pre-config phases only) or restore backup if needed.
3. If failure happened during/after packages, services remain stopped by
   design; inspect dnf/NEVRA state, fix cause and retry `upgrade --resume` with
   the same sets while `DB_STARTED=0`, or restore old RPM set + backup.
4. If `DB_STARTED=1`, do not assume RPM downgrade recovers the database. Keep
   the old RPM set directory and backup; stop controlled services; restore
   `/etc` from config.tar and the database with `mariadb < backup/openstack-databases.sql`
   (dump uses `--databases`), reinstall old packages from the old verified set
   directory, start units, and run `hagistack status`. Never hand-edit
   `deployment.env` to bypass checks.
