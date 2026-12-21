# Hagistack RPM release for Rocky Linux 10.3 (OpenStack 2026.1)

This file ships with every release candidate made by `make-rpm-release.sh`.
The release holds the OpenStack 2026.1 RPMs that the `hagistack` installer
installs on Rocky Linux 10.3. It is not an OpenStack Foundation release (see
"Trademarks" in `THIRD_PARTY_NOTICES.md`).

## What the release holds

| File | Content |
|---|---|
| `hagistack-rpms-<TAG>-el10-x86_64.tar` | the binary RPMs (`repo/`, with repository metadata) and `RPM-SHA256SUMS`; the file `hagistack` downloads. The RPMs are not GPG-signed (see "Integrity") |
| `hagistack-srpms-<TAG>.tar` | the source RPM of every binary RPM: spec, upstream source archive, patches, licence texts |
| `PACKAGE_MANIFEST.tsv` | one line per RPM: name, epoch, version, release, architecture, licence tag, source RPM, sha256 |
| `SHA256SUMS` | the sha256 of every other file in the release |
| `rpm-release.lock.candidate` | the lock that pins this release; committed as `rocky10.3/rpm-release.lock` when the release is published |
| `LICENSE` | the MIT License of Hagistack's own work |
| `THIRD_PARTY_NOTICES.md` | which licence covers what, changes made to upstream sources, trademarks |
| `third-party/` | files from other projects that Hagistack redistributes, with their licences |
| `gazpacho.manifest`, `build-env.lock` | the pinned build inputs and the build environment |
| `RELEASE-README.md` | this file |

The release page also carries the software bill of materials (`SBOM.spdx.json`)
and `BUILD-PROVENANCE.txt`, written by `gen_sbom.py` from the same set.

## Supported systems

- **Operating system:** Rocky Linux 10.3. Other EL10 distributions are not
  verified.
- **Architecture:** x86_64 only.
- **Other repositories needed:** Rocky Linux BaseOS, AppStream and CRB, EPEL 10,
  the signed CentOS NFV SIG OVN repository (OVS comes from this release's own
  `openvswitch3.5` 3.5.5 RPMs; the NFV repository excludes OVS), and one local
  repository built by the installer from the upstream-signed RabbitMQ 4.4.2 and
  Erlang/OTP 29.2 RPMs pinned in `rocky10.3/external-deps.lock` (pinned
  upstream keys in `rocky10.3/external-deps-keys/`). The former unsigned RDO
  Python dependencies are replaced by 45 own packages with the same binary
  names (26 Python modules and 19 unified XStatic libraries, epoch 1), which
  obsoletes 22 old split XStatic/font packages, and `dibbler-client` was
  removed; upgrade also removes any retired old package that remains. No RDO
  runtime repository is used and the mutable remote
  RDO repositories are not enabled on nodes. A staged upgrade from the old 10.2
  stack uses the pinned upstream-signed intermediate RabbitMQ 4.2.8 and
  Erlang 27.3.4.21 RPMs in `rocky10.3/rabbitmq-staged-upgrade.lock` (see
  `THIRD_PARTY_NOTICES.md`).

## Installing

Use the `hagistack` installer from the Git tag of this release. The release is
published in this order: `rpm-release.lock.candidate` is committed as
`rocky10.3/rpm-release.lock`, that commit is tagged `<TAG>`, and the release is
created from the tag. So the tag holds the lock, which pins this release's asset
by sha256, size and RPM-set identity:

```sh
git clone --branch <TAG> https://github.com/hagix9/hagistack.git
cd hagistack/rocky10.3
sudo ./hagistack all-in-one            # plus your settings; see README.md
```

The installer downloads the asset and verifies it against the lock. It checks
every RPM against `RPM-SHA256SUMS` (including duplicate, missing, extra,
symlink/non-regular and ownership/mode refusal), the identity of that listing,
the repository metadata and the RPM internal digests. The trust anchor is the
lock in the Git checkout, not `SHA256SUMS` next to the download.

## Integrity

Hagistack's own RPMs in this release are **not GPG-signed**, as in the
Rocky Linux 10.2 release. Their integrity rests on SHA-256 digests pinned in
the committed lock `rocky10.3/rpm-release.lock` at the release tag
(`LOCK_STATUS=published`, `RPM_SIGNATURE_POLICY=digest-pinned`): the asset's
SHA-256 and size, the RPM-set identity (the SHA-256 of `RPM-SHA256SUMS`) and
the SHA-256 of the source-RPM asset (`SRPM_ASSET_SHA256`).
With that lock the installer accepts exactly one RPM set, the pinned one, from
any RPM source (`github`, `bundle` or `build`); a different set, a changed,
missing or extra RPM, or a failed check stops it before anything is installed,
and `--repo-url` is refused. Only the verified local copy of this release is
configured with `gpgcheck=0`; the Rocky Linux, EPEL, CentOS NFV SIG and
upstream RabbitMQ/Erlang repositories keep their GPG signature checks.

A SHA-256 digest proves that the files are the ones the lock names. It does not
by itself prove who published them: that rests on obtaining the lock from the
genuine repository (`https://github.com/hagix9/hagistack`, the release tag).

The installer still supports GPG-signed releases (`RPM_SIGNATURE_POLICY=signed`
with approved keys in `rocky10.3/rpm-signing-keys`, made with
`sign-rpm-set.sh`); this release does not use it.

To use the RPMs without the installer, unpack the asset. `repo/` is then a DNF
repository with complete metadata. The packages also need the other
repositories listed above.

## Checking a download by hand

```sh
sha256sum -c SHA256SUMS
tar -xf hagistack-rpms-<TAG>-el10-x86_64.tar
( cd repo && sha256sum -c ../RPM-SHA256SUMS )
sha256sum RPM-SHA256SUMS      # must equal RPM_SET_SHA256 in rocky10.3/rpm-release.lock at <TAG>
sha256sum hagistack-rpms-<TAG>-el10-x86_64.tar    # must equal ASSET_SHA256 in that lock
sha256sum hagistack-srpms-<TAG>.tar               # must equal SRPM_ASSET_SHA256 in that lock
```

## Known limitations

These are listed in full under "Known limitations" in `rocky10.3/README.md`:

- Hagistack's own RPMs are not GPG-signed; integrity is pinned by SHA-256 in
  the committed lock (see "Integrity"). The NFV repository uses `gpgcheck=1`
  and `repo_gpgcheck=1`; the upstream-signed RabbitMQ/Erlang repository uses
  `gpgcheck=1` with the pinned upstream keys. No unsigned RDO runtime
  repository remains.
- UPGRADE from a published Rocky Linux 10.2 deployment and restoration from the
  verified upgrade backup are described in `rocky10.3/README.md` ("Upgrade from
  an existing deployment", "Existing Rocky Linux 10.2 users: cursive/
  cryptography compatibility" and "Restoring from a verified upgrade backup").
  A plain RPM downgrade is not a complete restore.
- SELinux runs in Enforcing mode with the bundled narrow `openstack-selinux`
  policy (`selinux/`). It includes the narrow dac_override/nsfs_t and
  OVN-metadata haproxy_t rules observed on real Enforcing guest/metadata/proxy
  paths; RabbitMQ's only extra grant is BEAM's process execmem. Nova compute
  runs in the stock-policy `virtd_t` domain (conductor/scheduler in `nova_t`);
  the Neutron rootwrap/privsep helper uses the private typed cache
  `/var/lib/neutron/.cache`, not `/root/.cache`. Permissive is only a loud
  fallback when that policy is absent or fails to load, and is not a supported
  production configuration.
- No host firewall is configured. Keep the nodes on a trusted network.
- Cinder, Swift, the noVNC console proxy and other services are not installed.
- The provider NIC is not attached to `br-ex`.
- The set has 119 own source packages / 257 binary RPMs from 117 own package
  definitions, set identity `95fdfe6b…`. Against the earlier P3-E set, only
  `openstack-selinux` (1.0.0-5, narrow policy updates)
  and `python3-XStatic-Bootstrap-SCSS` (3.4.1.1) were rebuilt. The own
  Open vSwitch 3.5.5 rebuild ran its full test suite with test 1154 failing
  once and passing on the automatic targeted rerun.
- OVN southbound access uses TLS with per-node certificates from a local CA
  and the standard OVN role-based access control. That control limits what a
  compute node can change, but every node can read the whole southbound
  database and a malicious compute node is not isolated. There is no
  certificate revocation list: after a key leak, rotate the CA (a maintenance
  that affects every node) and restart the southbound server.
- Upgrade from Rocky Linux 10.2 needs a maintenance window: zero-downtime
  upgrade is not provided. Only the published `rocky10.2-rpms-2026.1` set
  (`0b61c809…`) is an accepted upgrade source.
- Horizon uses AngularJS (end of life) and Bootstrap/jQuery UI versions with
  known CVEs (CVE-2024-6485, CVE-2025-1647, CVE-2022-31160); its Content
  Security Policy is report-only. See `rocky10.3/README.md`.
- These are not verified: live
  migration, three or more nodes (one controller and one compute were
  verified), floating IPs reached from outside the host, hosts with an active
  firewall, `qemu` software emulation, automatic or in-place rollback after
  database migration, a real TLS reverse proxy in front of Horizon and browser
  tests, and backup on separate media.

## Source code and licences

Every binary RPM's source RPM is in `hagistack-srpms-<TAG>.tar`. The release
generator refuses a release where they do not correspond.

Licences: the RPM `License:` tags (also in `PACKAGE_MANIFEST.tsv`) summarise the
licence of each package. The licence texts are installed with the packages and
are in the source RPMs. Hagistack's own packaging is under the MIT License
(`LICENSE`). See `THIRD_PARTY_NOTICES.md`.
