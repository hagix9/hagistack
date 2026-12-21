# Hagistack for Rocky Linux 10.3

English | [日本語](README.ja.md)

[← Hagistack overview](../README.md)

> **Where the OpenStack RPMs come from.**
> Rocky Linux does not ship OpenStack, and nobody publishes OpenStack 2026.1 for
> EL10. `hagistack` therefore gets the 2026.1 RPMs itself, in one of four ways
> chosen with `--rpm-source` (see [RPM sources](#rpm-sources)):
> download a published, pinned release (`github`, the default), **build them
> from source on this host** (`build`), reuse a controller's set (`bundle`), or
> use a repository you already run (`--repo-url`). You do not need to build RPMs
> or create a DNF repository by hand.
>
> **Status:** this directory is **Rocky Linux 10.3** support with OpenStack 2026.1
> (Gazpacho), release `rocky10.3-rpms-2026.1`: 117 own package definitions, 257
> binary RPMs / 119 SRPMs, RPM-set identity `95fdfe6b…`. `rpm-release.lock` pins
> that release by SHA-256 (see [Release integrity](#release-integrity-not-gpg-signed)):
> Hagistack's own RPMs are **not GPG-signed**, as in the 10.2 release. Published
> Rocky Linux 10.2 deployments (`rocky10.2-rpms-2026.1`) can move to it with the
> explicit `upgrade` command during a maintenance window (no zero-downtime
> upgrade). The previous release stays in `rocky10.2/` and is unchanged; `rocky10.3`
> adds security remediation (upstream point releases and backports). The
> acceptance on disposable Rocky Linux 10.3 KVM VMs is recorded in the non-public
> review packs.

## Overview

`hagistack` is a single Bash script. It installs OpenStack 2026.1 (Gazpacho) on
Rocky Linux 10.3 from RPMs built from the released 2026.1 tarballs. It supports
four configurations:

- **`all-in-one`** puts the whole control plane and a compute service on one host.
- **`controller`** installs the control plane only, with no hypervisor.
- **`compute-add --local`** later adds the hypervisor to that controller, which
  makes it equivalent to an all-in-one host. Nothing on the controller is
  reconfigured.
- **`compute-add --controller-ip IP`**, run on another host, adds a remote
  compute node. Repeat it for each additional node.

What gets installed:

- **Services:** Keystone, Glance, Placement, Nova (cells v2), and Neutron with
  ML2/OVN.
- **Infrastructure:** Open vSwitch and OVN, MariaDB, RabbitMQ and memcached.
- **Dashboard:** Horizon.
- **Initial resources:** a small set a first guest can use.

## Requirements

**Host**

- **Operating system:** Rocky Linux 10.3.
  - Rocky Linux 10.2 and other Rocky 10 minors are refused by this tree; use
    `rocky10.2/` for the preserved previous release, or upgrade the OS to 10.3 first.
  - Other EL10 distributions (RHEL, AlmaLinux, CentOS 10) at 10.3 continue with a
    warning and have **not been verified**.
  - Anything else is refused.
- **Architecture:** x86_64 only. Other architectures are refused.
- **Privileges:** root through `sudo`.
- **Init system:** systemd.
- **Memory:** 8 GB or more for all-in-one. Preflight warns below about 7 GB.
- **Disk:** 20 GB or more free on `/`. The verified all-in-one node had 60 GB.
- **Virtualisation:** a readable `/dev/kvm` gives `virt_type=kvm`. Without it,
  Hagistack falls back to `qemu` software emulation, which is 10–50× slower.
- **SELinux: Enforcing, using the bundled narrow `openstack-selinux` policy.**
  - The RPM set includes Hagistack's own MIT-licensed
    `openstack-selinux` package (CIL module `os-hagistack`, sources in
    `selinux/`). It is installed before the OpenStack services start.
  - `phase_selinux` keeps the broad `httpd_can_network_connect` boolean off
    (`setsebool -P httpd_can_network_connect off`, verified) and uses explicit
    per-port rules in `os-hagistack` instead. It relabels existing private
    WSGI caches (`/var/lib/<service>/.cache`) to `hagistack_wsgi_cache_t`,
    relabels OVS/OVN/Neutron files, verifies that `os-hagistack` is loaded,
    records the Enforcing start marker (`/var/lib/hagistack/state/
    selinux-enforcing-since`) and ensures Enforcing (`setenforce 1` when
    needed, verified with `getenforce`). It writes `SELINUX=enforcing` to
    `/etc/selinux/config` for reboot persistence. RabbitMQ runs in `rabbitmq_t`
    via a systemd drop-in pointing at the versioned `rabbitmq_exec_t` script;
    OVN runs in `openvswitch_t` and the four Neutron 2026.1 entrypoints run in
    `neutron_t`.
  - If SELinux is `Disabled`, it is reported and left alone. `Disabled` is not
    the verified configuration.
  - If the `openstack-selinux` package is genuinely absent or its module does
    not load, Hagistack logs loud warnings and falls back to Permissive. The
    fallback is not a supported production configuration; Enforcing with the
    bundled policy is the verified and supported mode.
- **The 2026.1 RPMs**: nothing to prepare. `hagistack` downloads, builds or
  unpacks them (see [RPM sources](#rpm-sources)). `--rpm-source build` needs
  about 30 GB of extra disk, internet access to the build inputs, and hours.
- **Internet access to GitHub** for the default `github` source: the release
  asset (about 108 MB) is downloaded from
  `https://github.com/hagix9/hagistack/releases/download/`. Each node that uses
  `github` downloads it once and reuses it on re-runs.
- **Internet access for dependency repositories.** Hagistack adds the following:
  - EPEL 10, and it enables CRB;
  - the CentOS Stream 10 NFV SIG mirror for Open vSwitch/OVN (gpgcheck=1,
    repo_gpgcheck=1, SHA-256-pinned NFV GPG key);
  - a local pinned third-party runtime repository built from
    `external-deps.lock`: only the two upstream-published, OpenPGP-signed RPMs
    — RabbitMQ 4.4.2 and Erlang/OTP 29.2 (SHA-256 and pinned-key verified,
    `gpgcheck=1`) — downloaded from their pinned URLs and verified before dnf
    uses them. The former 68 unsigned RDO Python dependencies are no longer
    used: 45 own packages (26 Python modules and 19 XStatic libraries) keep
    the former RDO package names and supersede them (epoch 1; Kombu release 2),
    the 19 unified XStatic packages obsolete 22 old split XStatic/font
    packages, and `dibbler-client` was removed as unused; the upgrade removes
    any retired old package that remains. The mutable remote RDO
    repositories (`deps/latest`, `build-deps`, `rabbitmq`) are **not enabled**
    on nodes, and the retired EOL RabbitMQ 3.13.7 / Erlang 26.2.5 closure is
    refused. During an upgrade from the old 10.2 stack, the pinned
    upstream-signed intermediate RabbitMQ 4.2.8 / Erlang 27.3.4.21 RPMs in
    `rabbitmq-staged-upgrade.lock` are verified and used for the staged
    migration;
  - `download.cirros-cloud.net` for the first guest image, unless you pass
    `--image-file`.
  RDO build-deps are used only inside the disposable build container, never on
  an installed node.

**Network**

- **Management IP.** This is the address the services and the other nodes use.
  By default it is the source address of the route to `8.8.8.8`. Override it with
  `--mgmt-ip`.
- **A provider NIC (`--ext-nic`).** It must exist on the host. Hagistack **does not
  attach it to the provider bridge** (see [Known limitations](#known-limitations)).
- **Provider network values:** a CIDR, a gateway inside it, and a floating-IP
  range inside it.
- **Hostnames.** Each node needs a **distinct short hostname**. Nova's host name
  and the OVN chassis name are both set to the short hostname, and they have to
  match for ports to bind.

**For a second node**

- Rocky Linux 10.3 x86_64. It must run the **same RPM set** as the controller;
  `compute-add` checks this and stops otherwise.
- The ability to reach the controller's management IP on these TCP ports:
  - 5000 (Keystone)
  - 9292 (Glance)
  - 8778 (Placement)
  - 9696 (Neutron API)
  - 8775 (Nova metadata, for the node's metadata agent)
  - 5672 (RabbitMQ)
  - 6642 (OVN southbound)
  - 11211 (memcached)
- Geneve tunnels between the nodes use **UDP 6081**, in both directions. This
  port is not checked.
- Hagistack configures no host firewall. If `firewalld` is active (it is on the
  Rocky Linux images of some clouds), open the ports yourself, for example:

  ```sh
  # on the controller
  sudo firewall-cmd --permanent --add-port={5000,9292,8778,9696,8775,5672,6642,11211}/tcp --add-port=6081/udp
  # on each compute node
  sudo firewall-cmd --permanent --add-port=6081/udp
  # on both
  sudo firewall-cmd --reload
  ```

  Limit the sources to the management network where you can.
- **The same MTU on every node's management interface.** Neutron sizes tenant
  networks from the controller's (`global_physnet_mtu`, set by Hagistack); a
  node with a smaller MTU drops full-size guest packets in the tunnel. A
  network keeps the MTU it was created with; a later change applies to new
  networks only.
- **Synchronised clocks** (chronyd or another NTP client) on every node.

## Installation model

```text
                         hagistack (one script, on each node)
                         ─────────────────────────────────────
 --rpm-source github ─┐
 --rpm-source build  ─┼─▶ verified RPM set in /var/lib/hagistack ─▶ file:// repository
 --rpm-source bundle ─┤                                              (priority=1)
 --repo-url URL      ─┘─────────────────────────────────────────▶ your repository
                                                                       │
                     all-in-one │ controller │ compute-add ◀── dnf install
```

**Every OpenStack package comes from the 2026.1 RPM set.** Its repository is
configured with `priority=1`. RDO's OpenStack component repositories
(`delorean-component-*`) carry trunk snapshots, so Hagistack does not add them
to a node, and it warns if one is enabled.

The former 68 unsigned RDO third-party Python dependencies are gone (P3-D2):
`dibbler-client` was removed as unused, the 22 old split XStatic/font packages
are obsoleted and removed on upgrade, and the 45 main packages (26 Python
modules and 19 XStatic libraries) are built by Hagistack itself from pinned
upstream/PyPI sources with the same binary names, epoch 1 (Kombu release 2) and
included in the 2026.1 RPM set; the list and licences are in
`THIRD_PARTY_NOTICES.md`. Only RabbitMQ
4.4.2 and Erlang/OTP 29.2 remain in `external-deps.lock` (`rabbitmq-official`
and `erlang-official`), served from one local file:// repository with
`gpgcheck=1` after OpenPGP and SHA-256 verification against the pinned keys in
`external-deps-keys/SIGNING-KEYS`; no mutable RDO remote repository is enabled.
The old stack (RabbitMQ 3.13.7 / Erlang 26.2.5) is refused except as the input
to the staged migration (10.2 -> 4.2.8/OTP 27.3.4.21 -> 4.4.2/OTP 29.2) whose
two intermediate signed RPMs are pinned in `rabbitmq-staged-upgrade.lock`.

Open vSwitch 3.5.5 is now built here as `openvswitch3.5` from the pinned
upstream tarball and the three patches in `ovs/ovs-candidate.manifest`, part of
the same verified RPM set; the NFV repository excludes `openvswitch3.5*` and is
used only for the signed OVN `ovn26.03-26.03.3-109.el10s` packages (which
include the 26.03.1 security fixes). The OpenStack services use
oslo.messaging quorum queues with stream fanout
(`rabbit_quorum_queue`, `rabbit_transient_quorum_queue`,
`rabbit_stream_fanout`, stable queue names) so RabbitMQ 4.4 runs without the
deprecated `transient_nonexcl_queues` opt-in. Drift in a pinned artifact or an
unverified signed upstream package fails closed.

## RPM sources

| `--rpm-source` | For | What happens |
|---|---|---|
| `github` (default) | normal installs | Downloads the release asset named in `rpm-release.lock` and verifies it against the SHA-256, size and RPM-set identity pinned in that file |
| `build` | building from source | Builds the RPMs from Hagistack's own package definitions (`packaging/`) in a disposable Rocky 10.3 container on this host, then verifies the result |
| `bundle` | compute nodes of a controller that built from source | Verifies a tarball made by `hagistack rpm-bundle` against the controller's RPM-set identity |
| `repo-url` | a repository you already run | Uses `--repo-url` as before. Hagistack verifies nothing in this mode |

Rules common to all of them:

- **No silent fallback.** A failed download never starts a build, a failed build
  never downloads, and nothing falls back to "latest".
- **Verified before use.** An RPM set is used only if every RPM matches its
  listing (`RPM-SHA256SUMS`), the set identity (the SHA-256 of that listing)
  is the expected one, the repository metadata matches the files, and
  `rpm -K` passes for each RPM.
- **Re-runs reuse the set.** A verified set is re-checked and reused; nothing is
  downloaded or built twice. A cached set that no longer verifies is moved aside
  (never deleted) and, for `github`, fetched again.
- **One set per cloud.** Each node records its set. A later run with a
  different set stops before installing anything, and a compute node stops if
  its set differs from the controller's.

**`github`: what you trust.** A checksum file published next to a download
proves nothing, because whoever can replace the download can replace the
checksum. The trust anchor is `rpm-release.lock` **in this Git checkout**. It
pins the asset's SHA-256 and size, the identity of the RPM set inside it, and
the `gazpacho.manifest` it was built from. The RPMs are not GPG-signed; with the
published lock the installer accepts only the pinned set (see
[Release integrity](#release-integrity-not-gpg-signed)).

**`build`: building from source.**

```sh
sudo ./hagistack all-in-one --rpm-source build   # plus your settings
# or prepare the RPMs ahead of time, then install later without rebuilding:
sudo ./hagistack rpm-prepare --rpm-source build
```

- No second machine is needed. The build runs in a container
  (`quay.io/rockylinux/rockylinux:10.3`, pinned by digest), so build
  dependencies and RDO's trunk repositories never reach the host. Hagistack
  installs `podman` if it is missing.
- It takes hours. Progress:
  `/var/lib/hagistack/rpm-build/<id>/out/logs/pass1.log`.
- `packaging/build-own.sh` builds a definition again once the packages it
  needs have been built. A second pass runs only for build-dependency failures
  left after that.
- The result is kept in `/var/lib/hagistack/rpm-build/<id>/`, where `<id>`
  identifies the build inputs. The same inputs are never rebuilt.

**`bundle`: reusing a controller's set on compute nodes.**

```sh
# on the controller
sudo ./hagistack rpm-bundle --output /root/hagistack-rpms.tar
# copy the file to the node, then on the node
sudo ./hagistack compute-add --controller-ip 10.0.0.10 \
    --rpm-source bundle --rpm-bundle /root/hagistack-rpms.tar
```

The expected identity is read from the controller's `compute-secrets` file, so a
bundle that is not the controller's set is refused.

## Build the RPM repository

You normally do not run this yourself: `--rpm-source build` builds the RPMs
for you in a container.

**Current method: Hagistack's own package definitions.** By default the build
uses `packaging/`: `packaging/genspec.py` writes each spec from a definition in
`packaging/defs/`, and `packaging/build-own.sh` builds it (117 definitions:
the 69 OpenStack 2026.1 sources, 45 P3-D2 rebuilds of the former RDO
dependencies, and the P3-E python-cffi 2.0.0 / python-cryptography 50.0.1 /
python-pyOpenSSL 26.5.1 security rebuilds). P3-E adds python-pyOpenSSL 26.5.1
because EPEL's 26.3.0 requires cryptography<50 and conflicts with 50.0.1;
disables the cffi debuginfo/debugsource subpackages (the cffi definition's
`changes` declaration cannot be represented in auto-generated debug subpackage
notices); pins the glance_store 5.4.1-3 mitigation patch 0002 (CVE-2026-51773
host check); and uses the Neutron package units' private
`XDG_CACHE_HOME=/var/lib/neutron/.cache` for the rootwrap/privsep helper. No RDO
spec file or other RDO packaging file is used.
`build-in-container.sh` also builds the own Open vSwitch 3.5.5 RPM from the
pinned upstream tarball and patches, and the own narrow `openstack-selinux`
policy RPM from `selinux/`. See `packaging/README.md`, `ovs/README.md` and
`selinux/README.md`.

**Older method: RDO distgit (`build-rpms.sh`).** The rest of this section
describes `build-rpms.sh`, which builds from RDO distgit packaging. It is the
older method; release candidates up to rc4 were built with it. It is kept until
the set built from the own definitions has been accepted. `hagistack
--rpm-source build` does not use it; `build-in-container.sh` uses it only when
`HAGISTACK_PACKAGING=rdo` is set in its environment. The description is for
maintainers and for building on a separate machine.

`build-rpms.sh` builds the packages listed in `gazpacho.manifest`:

- keystone 29.1.0, glance 32.0.0, placement 15.0.0, neutron 28.0.2, nova 33.0.2
  and horizon 25.7.3;
- the OpenStack libraries and clients they need, at their 2026.1 versions;
- ten static-asset and utility packages that Horizon needs and EL10 lacks.

**Where to run it by hand.** On a **disposable Rocky Linux 10.3 x86_64 VM or
container**, never directly on an OpenStack node. It does the following as root:

- installs build dependencies (`sudo dnf builddep`);
- writes `/etc/yum.repos.d/hagistack-gazpacho.repo`;
- adds `exclude=` lines to RDO repository files, if present.

The recorded build ran on a GCE `n2-standard-4` running the stock Rocky Linux
10.3 image.

**Prepare the builder:**

- a user with `sudo`;
- `git`, `curl`, `python3`, `rpm-build`, `rpmdevtools` and `createrepo_c`;
- repositories from which `dnf builddep` can resolve the build dependencies.

`build-rpms.sh` does **not** configure the builder's repositories. The recorded
builds used Rocky BaseOS/AppStream/CRB, EPEL 10 and RDO's EL10 repository files
(`delorean.repo`, `delorean-deps.repo`) for build dependencies.

**Run it:**

```sh
git clone https://github.com/hagix9/hagistack.git
cd hagistack/rocky10.3
./build-rpms.sh --nocheck                 # everything in gazpacho.manifest
./build-rpms.sh --nocheck keystone        # or: only the named packages
```

**What it verifies before building.** Any mismatch **stops the build**. Nothing
falls back to "latest".

- Each distgit is checked out at the exact commit in the manifest, and the
  commit is compared after checkout.
- Each OpenStack tarball must match its SHA-256 digest.
- The spec's `%prep` checks the tarball's GPG signature against the OpenStack
  release key named in the manifest.
- The ten PyPI inputs for Horizon have **no signature**. They are pinned by
  SHA-256 only.
- RDO's packaging text is **not stored in the current tree of this repository**
  (older commits still contain it). It is fetched from the pinned distgit
  commit. Where RDO's master specs do not match the released tarballs,
  `spec-adapt/` applies Hagistack-written rules to it. The SHA-256 of every
  file that is adapted, and of every result, is pinned in the manifest (`SPEC`
  rows) and checked on each build; the rest of a distgit is pinned by its
  commit. An input that is not the reviewed one, an input
  that is already adapted, or a rule that does not fit stops the build; nothing
  is skipped. See `spec-adapt/RATIONALE.md`. `spec-templates/` holds the one
  template used for the PyPI packages.
- Neutron is the one exception to "the released tarball, unchanged". It also
  applies two upstream Neutron commits that are not in any 2026.1 release:
  `83f1d830` and `91abb5e7`. They fix a race in which the OVN maintenance worker
  could run indefinitely without its database lock. These two patch files are
  the only third-party source files in the current tree. They are
  Apache-2.0, kept in `third-party/neutron/` with the licence text and a notice,
  and pinned by SHA-256 (`PATCH` rows). The Neutron RPMs are therefore release
  `2` (`28.0.2-2`). `tests-neutron-maintenance-lock.py` checks the fix.
- Five of the PyPI sdists (jQuery, jQuery Migrate, quicksearch, TableSorter,
  jQuery UI) carry no licence file. Their upstream licence texts are kept in
  `third-party/licenses/` (see its `NOTICE.md`), pinned by SHA-256 (`LICENSE`
  rows) and installed in those RPMs as `%license` documents.
- `openstack-dashboard` does not ship the copies of the XStatic libraries that
  the build-time `collectstatic` makes, nor the compressed bundles made from
  them (spec-adapt rule `horizon`). Its httpd drop-in rebuilds both from the
  installed XStatic packages before httpd starts, as it always did. The
  release-candidate script checks both points on the built RPMs, and copies
  `THIRD_PARTY_NOTICES.md` into the candidate.

**Outputs.**

| What | Where |
|---|---|
| RPMs and repository metadata (`createrepo_c`) | `~/rpmbuild/RPMS/`. Set `REPO_PUBLISH_DIR` to publish into another directory, for example an existing repository you are adding packages to |
| Build logs | `~/epoxy-build/logs/`. Override the base directory with `WORK` |
| Build-environment lock: every RPM on the builder | `~/epoxy-build/build-env.lock` |

The script exits non-zero if any package failed. `--publish` re-runs only the
repository step. `--lock` rewrites only the lock file.

**`%check` status.**

- `--nocheck` skips the packages' test suites. **The x86_64 RPMs that were
  verified were built with `--nocheck`, so no `%check` was run for them.**
- Without `--nocheck` the suites run. Some are very large: about 121,000 tests
  for os-ken and 21,000 for neutron.

`epoxy.manifest` and `build-keystone-epoxy.sh` are records of an earlier 2025.1
build and are not used. `build-rpms.sh --manifest epoxy.manifest` stops for the
packages that have 2026.1 rules in `spec-adapt/`, because those rules are not
valid for 2025.1 specs. `probe-repos.sh` re-runs the read-only check for
published EL10 OpenStack repositories. Its messages refer to sections of an
earlier version of this README, which is available in the Git history.

## Use your own repository (`--repo-url`)

`--repo-url` becomes the `baseurl` of `/etc/yum.repos.d/hagistack-gazpacho.repo`
on each node. The node must be able to resolve `openstack-keystone` from it,
and the installer checks that before continuing. Two forms work:

- **A local directory.** Copy the whole published directory, including
  `repodata/`, to every node. Then pass it as a file URL:

  ```sh
  # on the builder
  rsync -a ~/rpmbuild/RPMS/ NODE:/opt/hagistack-repo/
  # on the node
  --repo-url file:///opt/hagistack-repo
  ```

- **An HTTP(S) server.** Serve the directory and pass its URL:
  `--repo-url https://repo.example.internal/hagistack-gazpacho/`

The self-built repository (`hagistack-gazpacho`, the verified local copy of the
pinned set) uses `gpgcheck=0`, because Hagistack's own RPMs are not GPG-signed;
it is verified by SHA-256 before use (see
[Release integrity](#release-integrity-not-gpg-signed)). Only this repository
has `gpgcheck=0`. The pinned local third-party repository containing the
upstream-signed RabbitMQ 4.4.2 / Erlang 29.2 RPMs uses `gpgcheck=1` and the
pinned upstream key (its local repodata is generated on the node, so
`repo_gpgcheck=0`; RPM signatures, pinned SHA-256 and the signed key
fingerprints are enforced). The NFV SIG repository uses `gpgcheck=1` and
`repo_gpgcheck=1`; Rocky Linux and EPEL keep their own signature checks. The
integrity of a `--repo-url` repository depends on how you copy or serve it
(and is refused in the published channel).

## Release integrity (not GPG-signed)

**Owner decision (2026-12-21):** the `rocky10.3-rpms-2026.1` release, like the
10.2 release, does not use a Hagistack GPG signature. Integrity is verified with
SHA-256 digests that the committed lock pins:

- `rpm-release.lock` (`LOCK_STATUS=published`, `RPM_SIGNATURE_POLICY=digest-pinned`)
  pins the asset's SHA-256 and size, the RPM-set identity (`RPM_SET_SHA256`, the
  SHA-256 of `RPM-SHA256SUMS`) and the `gazpacho.manifest` it was built from;
  `SRPM_ASSET_SHA256` pins the source-RPM asset (check it by hand with
  `sha256sum`; the installer does not download source RPMs).
- With that lock the installer accepts **only the pinned set**, whatever the RPM
  source (`github`, `bundle`, `build`); every RPM must match `RPM-SHA256SUMS`
  (missing, extra, altered, duplicate or symlinked files are refused), the
  repository metadata must match the files, and `rpm -K --nosignature` must pass
  for each RPM. Any failure stops before installation. `--repo-url` is refused.
- During `upgrade`, the only other set accepted is the published 10.2 set named
  as an upgrade source in `UPGRADE_ALLOWED_TRANSITIONS` (`0b61c809…` →
  `95fdfe6b…`).
- `SHA256SUMS` next to the download is informational. A digest proves the files
  are the ones the lock names; it does not prove who published them. That rests
  on taking the lock from the genuine repository at the release tag.
- Upstream signatures are unchanged: Rocky Linux, EPEL, the CentOS NFV SIG and the
  upstream RabbitMQ/Erlang RPMs are still verified with their GPG keys; only the
  verified local `hagistack-gazpacho` repository has `gpgcheck=0`.

`make-rpm-release.sh --digest-pinned` writes such a lock: it requires every RPM
to pass its header digests, to carry no signature, and the repodata to carry no
`repomd.xml.asc`.

**Optional signing (not used by this release).** The tools for a GPG-signed
release stay: `sign-rpm-set.sh` signs a copy of an unsigned set (RPMs, SRPMs and
`repomd.xml.asc`), `rpm_sigcheck.py` checks it against the approved keys in
`rpm-signing-keys` (empty: no production key exists), and `make-rpm-release.sh`
without `--digest-pinned` accepts only such a signed set and writes
`RPM_SIGNATURE_POLICY=signed` (or, for older locks, no policy). In that channel
signatures and `repo_gpgcheck=1` are enforced and
`HAGISTACK_REQUIRE_RPM_SIGNATURES=0` is refused. Signing changes every RPM file
and therefore the set identity; a signed release would need its own upgrade
pair. The tests (`tests/test-rpm-signature-real.sh`) use only temporary keys.

## Configuration

Settings come from the **command line** or a **config file**. The command line
wins.

- **Config file.** Hagistack uses the file named by `--env-file`. Without that
  option, it takes the first of these that exists:
  1. `./hagistack.env`
  2. `hagistack.env` next to the script
  3. `/etc/hagistack/hagistack.env`
- **The file format** is the same as on Ubuntu. It is parsed and never executed.
  Only blank lines, `#` comments and `KEY=VALUE` lines for the keys below are
  allowed. Values may contain only letters, digits and `. _ - : / @ + =`.
- **Do not put passwords in the config file.**
- **Environment variables are not read** by the Rocky script. Use options or the
  file.

| Option | Key | Required | Default |
|---|---|---|---|
| `--rpm-source SRC` | `RPM_SOURCE` | | `github`; `repo-url` if `--repo-url` is given; on a deployed host, the recorded source |
| `--repo-url URL` | `REPO_URL` | with `--rpm-source repo-url` | — (`http(s)://…` or `file:///…`) |
| `--rpm-bundle PATH` | `RPM_BUNDLE` | with `--rpm-source bundle` | — |
| `--rpm-set-sha256 HEX` | `RPM_SET_EXPECTED` | | read from compute-secrets on `compute-add` |
| `--rpm-lock-file PATH` | `RPM_LOCK_FILE` | | `rocky10.3/rpm-release.lock` (the published release lock; another lock is for testing a mirror) |
| `--build-image REF@sha256:…` | `BUILD_IMAGE` | | the pinned Rocky 10.3 image |
| `--ext-nic NAME` | `EXT_NIC` | all-in-one, controller | — |
| `--provider-cidr CIDR` | `PROVIDER_CIDR` | all-in-one, controller | — |
| `--provider-gateway IP` | `PROVIDER_GATEWAY` | all-in-one, controller | — |
| `--floating-start IP` | `FLOATING_START` | all-in-one, controller | — |
| `--floating-end IP` | `FLOATING_END` | all-in-one, controller | — |
| `--tenant-cidr CIDR` | `TENANT_CIDR` | | `10.10.10.0/24` |
| `--dns-server IP` | `DNS_SERVER` | | the provider gateway |
| `--provider-physnet NAME` | `PROVIDER_PHYSNET` | | `physnet1` |
| `--provider-bridge NAME` | `PROVIDER_BRIDGE` | | `br-ex` |
| `--image-name NAME` | `IMAGE_NAME` | | `cirros-0.6.3-x86_64` |
| `--image-url URL` | `IMAGE_URL` | | the CirrOS 0.6.3 download URL |
| `--image-sha256 HEX` | `IMAGE_SHA256` | set it whenever you change the URL | the published CirrOS digest |
| `--image-file PATH` | `IMAGE_FILE` | | — (use a local file instead of downloading) |
| `--controller-ip IP` | `CONTROLLER_IP` | remote compute-add | — |
| `--local` | — | | add the hypervisor to this controller (compute-add only) |
| `--mgmt-ip IP` | `MGMT_IP` | | autodetected |
| `--virt-type kvm\|qemu` | `VIRT_TYPE` | | autodetected from `/dev/kvm` |
| `--region-name NAME` | `REGION_NAME` | | `RegionOne` |
| `--horizon-allowed-hosts LIST` | `HORIZON_ALLOWED_HOSTS` | | management IP, short host name, localhost, loopback |
| `--horizon-https yes\|no` | `HORIZON_HTTPS` | | `no` (use `yes` behind an HTTPS reverse proxy) |

`--provider-physnet` and `--provider-bridge` work, even though `--help` does not
list them.

An example `hagistack.env` (the values are placeholders):

```sh
# RPM_SOURCE=github is the default (the published release); build, bundle or repo-url otherwise
EXT_NIC=eth1
PROVIDER_CIDR=192.0.2.0/24
PROVIDER_GATEWAY=192.0.2.1
FLOATING_START=192.0.2.100
FLOATING_END=192.0.2.200
```

## Preflight check

```sh
cd hagistack/rocky10.3
sudo ./hagistack all-in-one --check \
    --ext-nic eth1 --provider-cidr 192.0.2.0/24 --provider-gateway 192.0.2.1 \
    --floating-start 192.0.2.100 --floating-end 192.0.2.200
```

`--check` runs preflight only and **changes nothing**. It checks the following:

- the OS and architecture;
- the management IP;
- that the provider NIC exists;
- the provider addresses (the gateway and the floating range inside the CIDR);
- the tenant CIDR, the DNS server and the region;
- `virt_type`;
- the RPM source settings, and whether this command is allowed on this host's
  recorded role;
- disk and memory.

It then prints every resolved setting and its source.

`--check` does **not** check the following, which are checked later when the
installer reaches them:

- whether the RPM set can be downloaded, built or unpacked: done in the RPM
  source phase;
- whether `--repo-url` works: checked in the repository phase;
- for `compute-add`, whether the controller's ports are reachable: checked in
  the compute preflight.

## All-in-one installation

```sh
sudo ./hagistack all-in-one                      # plus your settings; RPMs from the published release
# or build the RPMs on this host instead (hours):
sudo ./hagistack all-in-one --rpm-source build   # plus your settings
```

The phases run in this order:

1. preflight
2. RPM source (download, build or unpack, then verify)
3. repositories
4. SELinux
5. secrets
6. packages
7. MariaDB
8. RabbitMQ
9. memcached
10. Keystone
11. Glance
12. Placement
13. OVS/OVN
14. Neutron
15. Nova
16. nova-compute
17. initial resources
18. Horizon

Where the APIs run:

- **Web server (`httpd`, mod_wsgi):** Keystone, Placement, Neutron's API, and
  Nova's compute and metadata APIs.
- **Its own unit:** Glance.
- **Disabled:** the packaged units that name binaries 2026.1 no longer ships
  (`neutron-server` and Nova's API units).

The closing banner shows where the admin credentials are, the dashboard URL,
and the exact commands for adding a compute node.

**What all-in-one creates.** Each resource is show-or-create by name.

| Resource | Details |
|---|---|
| Flavor | `m1.tiny`: 1 vCPU, 256 MiB RAM, 1 GiB disk |
| Image | `cirros-0.6.3-x86_64`. It is verified against its SHA-256 digest before upload, and tagged with that digest |
| External network | `hagistack-provider`: flat, external, on `physnet1`. Its subnet holds the floating range and has no DHCP |
| Tenant network | `hagistack-tenant`, with subnet `hagistack-tenant-subnet` |
| Router | `hagistack-router`: gateway on the provider network, plus an interface on the tenant subnet |
| Security group rules | SSH and ICMP on the admin project's `default` group |
| Keypair | `hagistack-key`, generated by Nova. The private key is `/etc/hagistack/hagistack-key`, mode `0600` |

## Controller-only installation, then a local hypervisor

```sh
sudo ./hagistack controller                      # plus the same settings as all-in-one
```

`controller` runs every all-in-one phase except nova-compute: Keystone, Glance,
Placement, Nova API/scheduler/conductor, Neutron with OVN (the controller is
the gateway chassis), Horizon and the initial resources. It does not install
`openstack-nova-compute`, `libvirt` or `qemu-kvm`. **Guests cannot boot until a
compute node exists**; that is expected.

To add the hypervisor to the same host later:

```sh
sudo ./hagistack compute-add --local
```

It uses the RPM set, management IP and region recorded on the controller, runs
no controller phase again (credentials, configuration and data are untouched),
installs the hypervisor packages, starts libvirt and nova-compute, waits for
this host to be `up` and maps it into the cell. The host is then recorded as
`all-in-one`.

What may run on a host that is already deployed:

| Recorded role | `all-in-one` | `controller` | `compute-add --local` | remote `compute-add` |
|---|---|---|---|---|
| controller | yes (adds the hypervisor) | yes (re-run) | yes | refused |
| all-in-one | yes (re-run) | refused | yes (re-run) | refused |
| compute | refused | refused | refused | yes (re-run) |

The role is recorded in `/etc/hagistack/deployment.env`. Hagistack never
removes a service.

## Add a compute node

Run each step on the machine shown. Repeat steps 1–5 for every node.

**1. On the controller:** write the credentials a compute node needs to a file.
The command refuses to write to a terminal.

```sh
(umask 077; sudo ./hagistack compute-secrets --node NODE > compute-secrets.env)
```

`NODE` is the new node's short host name (`hostname -s` on that node); it is
the node's OVN chassis name. Run the command once for every node.

Your shell, not `hagistack`, creates `compute-secrets.env`, so its mode comes
from your umask. The `umask 077` above makes it readable by you only.

The file holds the controller's RPM-set identity (`RPM_SET_SHA256`, not a
secret), a new OVN southbound client certificate for `NODE`
(`OVN_SB_CHASSIS`, `OVN_SB_CA_CERT_B64`, `OVN_SB_CLIENT_CERT_B64`, and
`OVN_SB_CLIENT_KEY_B64`, its private key, which is a secret; see
"OVN southbound TLS" below), and exactly these five credentials:

- `RABBIT_PASS`
- `NOVA_SERVICE_PASS`
- `PLACEMENT_SERVICE_PASS`
- `NEUTRON_SERVICE_PASS`
- `METADATA_PROXY_SECRET`

It holds no database password and no admin password.

**2. Copy the file to the new node over a secure channel,** then delete the
controller's copy:

```sh
scp compute-secrets.env NODE:/tmp/
shred -u compute-secrets.env
```

**3. On the new node:** install the credentials.

```sh
sudo install -d -m 0700 /etc/hagistack
sudo install -o root -g root -m 0600 /tmp/compute-secrets.env /etc/hagistack/secrets.env
shred -u /tmp/compute-secrets.env
```

**4. On the new node:** run `compute-add`.

```sh
cd hagistack/rocky10.3
# controller installed from the published release (github):
sudo ./hagistack compute-add --controller-ip CONTROLLER_MGMT_IP
# controller built from source: reuse its RPMs instead of building again
#   (on the controller: sudo ./hagistack rpm-bundle --output /root/hagistack-rpms.tar)
sudo ./hagistack compute-add --controller-ip CONTROLLER_MGMT_IP \
    --rpm-source bundle --rpm-bundle /root/hagistack-rpms.tar
# controller installed with --repo-url:
sudo ./hagistack compute-add --controller-ip CONTROLLER_MGMT_IP --repo-url URL
```

`compute-add` never generates secrets. It stops if `/etc/hagistack/secrets.env`
is missing, if it lacks a valid `RPM_SET_SHA256`, or if it has no valid OVN
certificate for this node's name (regenerate it on the controller with this
version and `--node`). It checks that the controller's ports are
reachable **before** it changes anything else, and it stops before installing
packages if this node's RPM set is not the controller's. It also stops, without
starting nova-compute, if any Nova database connection is still in effect on
the node (in `nova.conf` or any other file nova-compute reads).

The node gets no database access: the database connection keys in `nova.conf`
are commented out. It gets no admin credential and no provider bridge mapping.

**5. Back on the controller:** map the new host into the cell.

```sh
sudo ./hagistack discover-hosts
```

### OVN southbound TLS (R3-R2)

The OVN southbound database accepts three kinds of client, each on its own path:

| Client | Path | Access |
|---|---|---|
| Neutron on the controller (ML2, metadata agent) | Unix socket `/run/ovn/ovnsb-neutron.sock` (root:neutron 0660) | full, local only |
| `ovn-controller` on the controller | ovn-ctl's socket `/run/ovn/ovnsb_db.sock` | full, local only |
| `ovn-controller` and the metadata agent on a compute node | TLS `MGMT_IP:6642` (`pssl`) with a client certificate | OVN RBAC role `ovn-controller` |

There is no plain TCP listener. A client without a certificate from the
deployment's CA cannot complete the TLS handshake. With the RBAC role, a compute
node can change only what OVN's standard RBAC grants a chassis (for example its
own `Chassis`, `Chassis_Private` and `Encap` rows, identified by the certificate
CN), and it cannot use the database as a management API.

**Files.** The controller keeps a small CA made with `openssl` in
`/etc/hagistack/ovn-pki/` (root, 0700): `ca.key`, `ca.crt`, and in `issued/`
a copy of every certificate it issued (never a private key). The southbound
server uses `/etc/ovn/hagistack-sb/` (`sb-server.key` root:openvswitch 0640,
`sb-server.crt`, `ca.crt`). A compute node keeps its certificate in
`/etc/ovn/hagistack-sb/` for `ovn-controller` (`ovs-vsctl get-ssl` shows it) and
a copy in `/etc/neutron/ovn-sb/` (key root:neutron 0640) for the metadata agent.
`ovn-ctl` runs `chown -R openvswitch:openvswitch /etc/ovn` whenever it starts
OVN, so after a restart the files in `/etc/ovn/hagistack-sb/` belong to
`openvswitch` (mode 0640 and group `openvswitch` stay; that user runs the OVN
databases and `ovn-controller`, which read the key anyway). The CA key never
leaves `/etc/hagistack/ovn-pki/`.
The CA signs only the server certificate (`extendedKeyUsage=serverAuth`, with
`MGMT_IP` as subjectAltName) and the chassis certificates (`clientAuth`, CN =
the node's short host name). A chassis certificate therefore cannot act as the
server, and the reverse. OVS does not check the server's name or IP; the trust
is this deployment's own CA.

**Validity.** The CA is valid for 10 years. Server and chassis certificates
are valid for 730 days. A re-run of the controller's command (or `upgrade`)
issues a new server certificate when it expires within 30 days, no longer
verifies, or is not for `MGMT_IP`. Runs warn when a certificate expires within
30 days. To check by hand:

```sh
sudo openssl x509 -in /etc/ovn/hagistack-sb/chassis.crt -noout -subject -enddate   # compute
sudo ovn-appctl -t ovn-controller connection-status                                 # connected
```

**Renew a compute node's certificate.** Run step 1 of "Add a compute node"
again for that node (`compute-secrets --node NODE`), install the file (steps 2-3),
then re-run that node's `compute-add` with the same options. It replaces the
certificate files and restarts the metadata agent; `ovn-controller` reloads the
files itself.

**What renewal and removal do not do (no revocation).** Hagistack's CA has
no certificate revocation list (CRL), and OVS/OVN TLS checks none: a chassis
certificate stays valid for its name until it expires or the CA is replaced.
- Re-issuing a certificate with the same CA (renewal above) does **not**
  invalidate the old one; the old certificate and key still open a new TLS
  session.
- `ovn-sbctl chassis-del NODE` removes only the database row. It does not
  revoke the certificate, and a node whose `ovn-controller` still runs
  registers its chassis again within seconds.
- Only a CA rotation (below) or the certificate's expiry makes a certificate
  unusable.

**Remove a node.** Stop the node's services first (at least `ovn-controller`
and `nova-compute`), then on the controller run `openstack compute service
delete` and `ovn-sbctl chassis-del NODE`. Its certificate stays valid; delete
`/etc/hagistack/secrets.env`, `/etc/ovn/hagistack-sb/` and `/etc/neutron/ovn-sb/`
on the removed node, and rotate the CA if that node, its disks or a copy of its
secrets file is not under your control any more.

**A chassis key that may have leaked: rotate the CA.** Move
`/etc/hagistack/ovn-pki` aside (keep it root-only), re-run the controller's own
command (`all-in-one` or `controller`), then give every compute node a new
`compute-secrets --node` file and re-run its `compute-add`. The re-run creates a
new CA and server certificate; new TLS sessions with a certificate from the old
CA are refused at once. Connections that were already open stay up until they
reconnect, so restart the southbound database on the controller
(`systemctl restart ovn-northd`) to drop them. Plan this as maintenance: from
then on, every compute node is cut off from the southbound database until its
own `compute-add` has been re-run with the new file. Its `ovn-controller`
cannot reconnect; guests already running there keep the OVS flows that were
installed, but no instance or port on that node can be created or changed, and
its metadata agent cannot reach the database. A node re-run with the new file
reconnects without a restart.

**What RBAC does not cover.** Every authenticated chassis can read the whole
southbound database, and OVN's RBAC lets any chassis update some columns of
`Port_Binding` (for example to claim a port). The certificate keeps
unauthenticated hosts and local users out; it does not make a compromised
compute node harmless. Keep the management network isolated.

**Existing multi-node deployments.** Upgrade (or re-run) the controller first.
From then on, compute nodes still on the old configuration use plain TCP and
are refused by the southbound database, and their `nova-compute` is reported
down (it cannot use the upgraded RabbitMQ). Guests already running there keep
the OVS flows that were installed (OVS keeps them; acceptance did not exercise
this, because the OS upgrade had stopped the guests), but no instance or port
on such a node can be created or changed, and a node rebooted in this window
gets no metadata service until it is upgraded. Keep the window short. Then, for each compute node: create its file with
`compute-secrets --node NODE`, install it, and run `upgrade` (or `compute-add`)
there. A compute node refuses to start that run, before changing anything, when
its secrets file has no valid certificate for its own name. There is no switch
back to plain TCP.

## Verify the deployment

```sh
sudo ./hagistack status
```

`status` shows the following:

- the phase markers;
- the SELinux mode now and at boot, and what Hagistack did to it;
- the state of every service unit.

Its `stage` and `unverified` lines are out of date (see
[Troubleshooting](#troubleshooting)).

On the controller, as root:

```sh
sudo -i
. /etc/hagistack/admin-openrc
openstack compute service list
openstack hypervisor list
openstack network agent list
openstack server create --flavor m1.tiny --image cirros-0.6.3-x86_64 \
    --network hagistack-tenant --key-name hagistack-key demo1
openstack server show demo1 -c status
openstack console log show demo1        # cloud-init output
```

**Horizon sign-in test.** `tests-horizon-login.sh` checks a real admin sign-in.
It passes only if all of the following hold:

- the login POST redirects;
- a session cookie is issued;
- the protected pages render for `admin`;
- two negative cases fail as they should.

The password is read from `/etc/hagistack/admin-openrc` and never appears on a
command line.

```sh
sudo ./tests-horizon-login.sh
# another address:
sudo HZ_URL=http://MGMT_IP/dashboard ./tests-horizon-login.sh
```

Exit status `0` means PASS, `1` means FAIL, and `2` means the script could not
run.

## Horizon

- **URL:** `http://MGMT_IP/dashboard/`, served by `httpd` on port 80.
- **User:** `admin`. The password is `OS_PASSWORD` in `/etc/hagistack/admin-openrc`.
- **Settings:** Hagistack appends a marked block to
  `/etc/openstack-dashboard/local_settings`. The static assets are rebuilt only
  when that block changes.
- **httpd drop-in:** Hagistack adds one that allows writes to
  `/usr/share/openstack-dashboard`. The dashboard package's start-up steps need
  it under `ProtectSystem`.
- **`ALLOWED_HOSTS`:** defaults to the management IP, the short host name,
  `localhost`, `127.0.0.1` and `[::1]`; `*` is not used. Set
  `HORIZON_ALLOWED_HOSTS=host1.example.com,host2.example.com` (or
  `--horizon-allowed-hosts`) to allow other names; values are comma-separated
  hostnames/IPv4 addresses without wildcards, spaces or quotes.
- **Production HTTPS:** the default installation serves HTTP for a
  management-network test deployment. For production, terminate TLS at a
  reverse proxy that sends `X-Forwarded-Proto: https` and set
  `HORIZON_HTTPS=yes` (or `--horizon-https yes`); Hagistack then writes
  `SECURE_PROXY_SSL_HEADER`, `SESSION_COOKIE_SECURE = True`,
  `CSRF_COOKIE_SECURE = True` and `CSRF_TRUSTED_ORIGINS` for the configured
  hosts. Keep the dashboard on the management network or restrict it at the
  reverse proxy. Do not set `HORIZON_HTTPS=yes` on a plain HTTP test host.
- **Security headers:** a managed httpd drop-in sets `X-Content-Type-Options`,
  `X-Frame-Options`, `Referrer-Policy` and a `Content-Security-Policy-Report-Only`
  header scoped to `/dashboard` (`default-src 'self'; script-src 'self';
  style-src 'self'; img-src 'self' data:; font-src 'self'; connect-src 'self';
  frame-ancestors 'none'; object-src 'none'; base-uri 'self'; form-action
  'self'`). The CSP is report-only (it does not break existing Horizon
  JavaScript/inline styles); do not treat it as enforced until browser testing
  and a stricter policy are approved. Neither `unsafe-inline` nor `unsafe-eval`
  is allowed.
- **Console tab:** does not work. The noVNC proxy is not installed.
- **Production trust boundary (R3-R1).** With `HORIZON_HTTPS=yes`, Django trusts
  `X-Forwarded-Proto: https` from whoever reaches httpd. Therefore:
  - the reverse proxy must **remove any client-supplied `X-Forwarded-Proto`**
    and set its own value; a proxy that passes the client header through lets a
    plain-HTTP client claim HTTPS;
  - only that reverse proxy (or proxies you operate) is trusted; restrict direct
    access to the backend httpd (port 80 on `MGMT_IP`) to the proxy's address
    with your network controls, since Hagistack does not configure firewalld;
  - `SESSION_COOKIE_SECURE`/`CSRF_COOKIE_SECURE` make browsers send the cookies
    only over HTTPS, which is why they are set only when TLS terminates at the
    proxy; on a plain-HTTP host they would break sign-in;
  - set `HORIZON_ALLOWED_HOSTS` to exactly the names the proxy forwards
    (no wildcards); other `Host` values get HTTP 400;
  - the default HTTP installation is a management-network test setup; the
    recommended production setup is TLS at a reverse proxy +
    `HORIZON_HTTPS=yes` + backend reachable only from the proxy;
  - CSP is **Report-Only**: it reports violations and blocks nothing.
  
  Verification so far is HTTP-response based (status codes, headers, cookies,
  15 dashboard pages, the served Bootstrap 3.4.1). No real TLS reverse proxy
  acceptance and no in-browser JavaScript test (modals, dropdowns, forms) has
  been run. AngularJS (end of life), Bootstrap 3.4.1 (CVE-2024-6485,
  CVE-2025-1647) and jQuery UI (CVE-2022-31160) remain known risks.

**Verified** on GCE on 2026-09-29, with these results:

- the login page returned 200;
- the POST returned 302;
- a session cookie was issued;
- four protected pages returned 200 for `admin`, without the login form;
- re-running `all-in-one` rebuilt nothing and restarted nothing, and the
  sign-in still worked.

That result came from the first version of `tests-horizon-login.sh`. The current,
stricter version passed against a real Horizon on GCE on 2026-11-15 (run s66r5c,
with the RPMs of the release), before and after a restart of the services.

## Re-running Hagistack

`all-in-one` and `compute-add` are designed to be run again.

- On the verified all-in-one node, two consecutive runs exited 0. They skipped
  no phase, restarted no unit, and did not rebuild the dashboard assets.
- A second `compute-add` also exited 0 and restarted nothing.

On a re-run:

- **Secrets:** existing secrets are reused, never rotated.
- **Databases:** never dropped.
- **Configuration:** files are edited key by key, and a service restarts only
  when its configuration is newer than its running process.
- **Initial resources:** show-or-create by name.
- **Repository files:** rewritten only when they differ.

Hagistack does **not** roll back. Fix the cause of a failure and run the same
command again.

A re-run is not a reconfiguration tool. Resources and endpoints that already
exist are left in place.

## Command reference

```text
sudo ./hagistack all-in-one  [rpm options] [options]
sudo ./hagistack controller  [rpm options] [options]   no hypervisor
sudo ./hagistack all-in-one  --check [options]         preflight only; changes nothing
sudo ./hagistack compute-add --local                   on a controller: add the hypervisor
sudo ./hagistack compute-add --controller-ip IP [rpm options] [options]
sudo ./hagistack compute-secrets --node NODE > FILE    controller; one per node; refuses a terminal
sudo ./hagistack rpm-bundle --output FILE              controller; its RPM set as a tarball
sudo ./hagistack rpm-prepare [rpm options]             prepare and verify the RPMs only
sudo ./hagistack discover-hosts                        controller; map new compute hosts
sudo ./hagistack status                                role, RPM set, phases, SELinux, services
./hagistack --help | --version

rpm options: --rpm-source github|build|bundle|repo-url, --repo-url URL,
             --rpm-bundle FILE, --rpm-set-sha256 HEX, --rpm-lock-file PATH,
             --build-image REF@sha256:...
```

Options for both modes:

- `--mgmt-ip`
- `--virt-type`
- `--region-name`
- `--env-file`
- `--check`

The options for `all-in-one` and `compute-add` are listed under
[Configuration](#configuration).

| Exit status | Meaning |
|---|---|
| 0 | Success |
| 1 | Configuration or preflight error, or a check that stopped the run |
| 2 | Usage error: unknown command or option |
| other non-zero | A command failed and the run stopped at that point |
| 4 | The run reached the end, but a phase was skipped because a service it needs was unreachable. The deployment is **incomplete**. Fix the cause and re-run |

## Sensitive and generated files

| Path | Contents | Mode |
|---|---|---|
| `/etc/hagistack/` | Hagistack's configuration directory | `0700` |
| `/etc/hagistack/secrets.env` | Every generated credential, including the Horizon secret key. On a compute node, only the five delivered keys | `0600` |
| `/etc/hagistack/admin-openrc` | Admin credentials for the `openstack` CLI | `0600` |
| `/etc/hagistack/hagistack-key` | Private key of the `hagistack-key` keypair | `0600` |
| `/etc/hagistack/deployment.env` | This host's role, addresses and RPM-set identity. No secrets | `0600` |
| `/var/lib/hagistack/state/` | Phase markers, plus the record of what was done to SELinux | — |
| `/var/lib/hagistack/rpms/` | Verified RPM sets from `github` and `bundle` | — |
| `/var/lib/hagistack/rpm-build/` | Source builds: work area and verified result per build-input id | — |
| `/etc/yum.repos.d/hagistack-*.repo` | The repositories Hagistack added | — |
| `/etc/selinux/config` | Set to `SELINUX=enforcing` when the bundled policy is installed (Permissive fallback otherwise) | — |
| `./hagistack.env` | Your settings. It must not contain passwords | — |

## Troubleshooting

- **"the published release accepts only the RPM set pinned in its lock".** The
  RPM set you gave (a `bundle`, a `build` result or another lock) is not the
  release set `rocky10.3/rpm-release.lock` pins. Use `--rpm-source github`, or a
  bundle of exactly that set. The preserved `rocky10.2-rpms-2026.1` release is
  pinned only in `rocky10.2/`.
- **The download or a verification fails.** Nothing was installed. Hagistack
  does not fall back to building; fix the network or the mirror and re-run, or
  choose `--rpm-source build` yourself.
- **"Switching the package set of a running cloud is an upgrade".** Normal commands
  refuse an implicit package-set change. Use the explicit
  `hagistack upgrade` command (see [Upgrade](#upgrade-from-an-existing-deployment));
  it verifies both sets, backs up the database and configuration, and keeps the
  refusal for any unapproved transition.
- **The repository "does not offer openstack-keystone"** (`--repo-url`). The URL
  must point at a directory that has `repodata/`, meaning `createrepo_c` has
  run over it. It must also be readable from this node.
- **A warning that `delorean-component-*` repositories are enabled.** Disable
  them:

  ```sh
  dnf config-manager --set-disabled 'delorean-component-*'
  ```

  With them enabled, the install is no longer a single OpenStack release.
- **Guests fail with "Refusing to bind port … no OVN chassis for host".** The
  node's Nova host name and its OVN chassis name disagree. Hagistack sets both
  to the short hostname. Check that every node has a distinct, stable short
  hostname, then re-run.
- **A run stops without an `error:` line.** The Rocky script does not always
  print the line where it stopped. The last `==>` step in the output is the
  phase that failed.
- **`compute-add` stops: "the controller is not reachable on every port".**
  No packages were installed. Check the listed ports on the controller, and
  check any firewall between the two nodes.

## Upgrade from an existing deployment

`rocky10.3` is intended to replace the previous generation explicitly, not silently.
Normal commands keep `rpm_guard_consistency`; `upgrade` is the one explicit path,
hardened for P2-R1-A (M-06..M-09):

```sh
# dry-run: validates record/old set/options, changes nothing and takes no lock
sudo ./hagistack upgrade --rpm-source build --check

# actual upgrade: requires an exact approved OLD:NEW pair in
# UPGRADE_ALLOWED_TRANSITIONS (candidate pair: published 10.2 set -> final 10.3 candidate)
sudo ./hagistack upgrade --rpm-source build --from-rpm-set <old-set-sha256>
```

- **Supported migration path.** Only the published Rocky Linux 10.2 release
  (`rocky10.2-rpms-2026.1`) → the final Rocky Linux 10.3 set is supported.
  Unpublished candidates (P3-E and other internal builds) are not a supported
  source. The migration, with its OS update from 10.2 to 10.3, needs a
  maintenance window: control-plane services, RabbitMQ and (during the OS
  update and reboot) the guests stop. Zero-downtime migration and
  uninterrupted guest traffic are not provided or guaranteed.
- Rocky Linux 10.3, an existing deployment record and a verifiable old RPM set
  are required. The old set alone is not enough: **both** old and prepared
  target identities must be listed as an exact `OLD_SHA256:NEW_SHA256` pair in
  `UPGRADE_ALLOWED_TRANSITIONS`. This release lists one pair: the published
  10.2 release → this release's set (`0b61c809…:95fdfe6b…`, the supported
  path). Unpublished internal builds are not listed. This release is not
  GPG-signed; a future signed set would have a different identity and would
  need its own approved pair.
- **R3-R2 upgrade side effects.** The upgrade (and any re-run) replaces the
  plain TCP southbound listener `ptcp:6642` with TLS (`pssl:6642`, RBAC role
  `ovn-controller`) and a Neutron Unix socket, and creates the OVN CA and
  server certificate. Compute nodes still on the old configuration are refused
  until they are upgraded with a new `compute-secrets --node` file; see "OVN
  southbound TLS" for the order and what keeps working meanwhile. An
  all-in-one node now also keeps RabbitMQ on loopback during the RabbitMQ
  migration, as a controller already did, so that remote compute nodes added
  with `compute-add` cannot create the transient queues that RabbitMQ 4.4
  refuses to start with. A single-node all-in-one gets one extra RabbitMQ
  restart.
- **R3-R1 upgrade side effects.** The upgrade (and any re-run) moves the OVN
  northbound database from TCP 127.0.0.1:6641 to the Unix socket
  `/run/ovn/ovnnb-neutron.sock` (root:neutron 0660), gives nova-api its own lock
  directory, and stops any OVN metadata proxy (haproxy) still running outside
  `haproxy_t` from before the policy update; the metadata agent respawns it in
  `haproxy_t`. Guest metadata is unavailable for those few seconds. If a proxy
  is not respawned confined, the run fails instead of continuing.
- **Legacy RabbitMQ queues that hold messages (R3-R1).** The upgrade recreates
  queues as quorum/stream queues and deletes the old classic queues of vhost
  `/`; it never deletes one that still holds messages. That is now checked
  before the backup, with nothing changed: the upgrade stops with the queue
  names and counts. Drain or migrate those queues, then re-run with
  `--resume`. (Before R3-R1 this was found only after the database phase had
  started, where `--resume` is refused.) Quorum and stream queues are kept
  with their messages. A RabbitMQ that is already 4.x (an earlier staged
  migration) is no longer refused for having `khepri_db` enabled.
  `--from-rpm-set`/`--to-rpm-set` are optional strict matches. `--repo-url`
  deployments are refused.
- **P3-D upgrade hardening.** After `dnf upgrade` the updater reconciles installed
  packages to the exact target NEVRA/arch (explicit local downgrade when an
  OS/EPEL rebuild is newer), installs new role-required target packages (for
  example `openvswitch3.5-selinux-policy`), removes retired RDO remnants/EPEL
  overlaps and verifies the whole set. The staged RabbitMQ migration removes the
  old split Erlang/RabbitMQ closure before installing the monolithic upstream
  Erlang package, always removes legacy non-durable user exchanges
  (`rabbit_exchange:delete/3`; RabbitMQ 4.4 has no `delete_exchange` CLI) and
  runs 3.13.7/26.2.5 → 4.2.8/27.3.4.21 → 4.4.2/29.2. WSGI caches and OVS files
  are relabeled for Enforcing mode before services use them.
- Every mutating command and upgrade takes one host-wide operation lock BEFORE
  any state/cache change, then re-reads `deployment.env` and upgrade state
  under the lock. Live owners are refused; stale locks are recovered only when
  dead PID / boot id / `/proc` starttime (PID reuse) proves the owner gone.
  Normal commands refuse an existing unfinished upgrade state.
- Upgrade first prepares/verifies the target set (while services still run),
  then checks disk space **before** stopping anything, then stops the role's
  control-plane units and, on controller/all-in-one, RabbitMQ (so its mnesia
  data can be archived consistently). OVS/OVN data plane, libvirt and running
  QEMU guests, MariaDB and memcached stay running.
- Before RabbitMQ is stopped, all stable feature flags are enabled (a host
  with 3.13 `khepri_db` already enabled is refused as unsupported for in-place
  upgrade) and RabbitMQ definitions are exported. With services stopped it
  writes a consistent backup under `/var/lib/hagistack/upgrade/backup-<UTC>/`:
  a database dump (`--single-transaction --routines --events --triggers
  --databases`), `config.tar` with the fixed role paths including
  `/etc/rabbitmq`, `/var/lib/rabbitmq`, `/etc/openvswitch` and
  `/var/lib/openvswitch`, `rabbitmq-definitions.json`, online
  `ovsdb-client backup` snapshots of OVSDB (and OVN NB/SB when present), and
  `SHA256SUMS`. It verifies SHA256SUMS, content and DB dump before any dnf
  step. A backup failure restarts only the originally active units and never
  runs dnf. The configuration path list is a fixed product constant, not an
  environment override: required role paths must exist (and not be symlinks),
  every one must appear in the tar listing, and empty/malformed legacy
  environment values cannot omit configuration (M-12).
- dnf updates only installed packages present in the verified target set
  while controlled units are stopped; installed NEVRAs are verified. A
  RabbitMQ/Erlang runtime is migrated only along the supported staged path:
  the old 10.2 stack (3.13.7 + RDO split Erlang 26.2.5) is upgraded to the
  pinned upstream-signed RabbitMQ 4.2.8 + Erlang/OTP 27.3.4.21 intermediate
  (feature flags enabled, all data kept), then to RabbitMQ 4.4.2 + Erlang/OTP
  29.2 from `external-deps.lock`; the intermediate RPMs are verified from
  `rabbitmq-staged-upgrade.lock` before removal of the old closure. A host
  already at 4.2.8/27.3.4.21 runs only the final step; an unknown runtime
  fails closed. Any controlled unit found active after dnf (RPM scriptlet) is
  stopped and the upgrade fails closed before DB/config phases.
- After RabbitMQ is up with the final stack, the upgrade removes only empty
  legacy classic queues and old non-durable user exchanges before new-config
  services start (recreating them as quorum/stream queues). If any legacy
  queue still holds messages it refuses to delete queue data and stops with
  the verified backup intact.
- Only then `DB_STARTED=1` is persisted and idempotent config/service phases
  run (including DB migrations and starting services). Health checks and
  Keystone token issue run before `deployment.env` is updated; the old RPM set
  and backup are retained. State lives in
  `/var/lib/hagistack/upgrade/state.env` (atomic 0600), validated strictly.
- `--resume` is allowed only while `DB_STARTED=0`, with matching old/new/role,
  a valid state phase and a re-verified backup. An interrupted staged RabbitMQ
  migration is resumed from whichever verified runtime stage is installed
  (old, intermediate, or missing packages during the interrupted swap). After
  `DB_STARTED=1` automatic resume and RPM-only rollback are refused; restore
  the backup and old set using the recovery procedure
  ([design record, section 8](../docs/ROCKY_10_3_UPGRADE_DESIGN.md)). The backup includes RabbitMQ
  config/data/definitions and OVSDB snapshots so recovery does not depend on a
  VM snapshot.
- Remote compute: upgrade controller first, regenerate `compute-secrets --node NODE` there
  (it carries the new `RPM_SET_SHA256`), install it on compute, then run
  `upgrade`; the compute refuses a target different from the controller's set.
- RPM set verification is fail-closed (M-10/M-11: duplicate/missing/extra/
  symlink/non-regular/set-permission refusal, full directory inventory,
  post-verification re-check, immediate pre-install re-verification, local-file
  DNF installs and installed NEVRA+arch check). The release channel comes only
  from the default `rpm-release.lock`. This release's lock is
  `LOCK_STATUS=published` with `RPM_SIGNATURE_POLICY=digest-pinned`: the target
  must be exactly the pinned set `95fdfe6b…`, and the only other set accepted is
  the allowlisted published 10.2 source set during the upgrade (see
  [Release integrity](#release-integrity-not-gpg-signed)); `--repo-url` is
  refused. A `signed` published lock would make signatures mandatory with the
  approved keys in `rpm-signing-keys` (empty; not used by this release).
  `LOCK_STATUS=candidate` is a development candidate where digests are checked
  with a warning.
- Tests (`tests/test-upgrade.sh`, `tests/test_rpm_signature.py`,
  `tests/test_rpm_verification_helpers.py`, `tests/test_external_deps.py`,
  `tests/test_ovs_candidate.py`, `tests/test-rpm-signature-real.sh`) cover
  mocks, static pins, tree/repodata/tar helpers and real gpg/rpm verification.
  On macOS the unit/mock tests pass; shell suites need bash>=4/Rocky. In P3-E
  the candidate identity `153c0f0a…` passed `tests/run-all.sh` on a disposable
  Rocky Linux 10.3 x86_64 KVM VM at commit `585a571` (upgrade 156/0; all
  suites passed, including the mock/real gpg/rpm signature tests with temporary
  keys only). The seven changed Python definitions passed `%check`; the own
  OVS 3.5.5 RPM was rebuilt and its full suite ran 2729 tests with test 1154
  failing once and passing on the automatic targeted rerun (4 skipped). The
  later controller-first upgrade hardening and OVN idempotency fix were tested
  on the final tree with `tests/test-upgrade.sh` (172/0) and real
  controller+compute acceptance. Release checks passed on the 257-RPM/119-SRPM
  candidate set (repo/repodata consistency, notices, branding and
  `HAGISTACK-LICENSE` in all 119 SRPMs).
- **P3-D implementer real-OS acceptance (independent audit pending):** on
  disposable Rocky Linux 10.3 x86_64 KVM VMs, fresh `all-in-one` from the exact
  bundle completed every phase with SELinux Enforcing and 0 AVCs; node checks,
  two guests (SSH, metadata, ping, floating IP), Horizon admin login and the
  signed-image E2E (6/6: valid RSA-PSS and ECDSA-P384 boot; tampered,
  wrong-signature, untrusted-certificate and missing-property cases rejected)
  passed; after a reboot services re-registered, SELinux stayed Enforcing with
  0 AVCs, the guests were SHUTOFF (no libvirt-guests autostart), were started
  through Nova and kept their IPs/FIP with SSH/ping/metadata, and `all-in-one`
  re-run exited 0. A real 10.2 deployment was OS-upgraded to 10.3, legacy guests
  were recovered, and the final `hagistack upgrade` from set `0b61c809…` to
  `d6f3c4ff…` completed (staged RabbitMQ migration, old RDO/OVS/EPEL cleanup,
  package reconciliation, SELinux Enforcing) with legacy guests still ACTIVE and
  reachable and 0 enforcing AVCs (244 historical permissive-mode AVC entries from
  the pre-upgrade Permissive legacy deployment remain in that host's audit log).
  A `controller` + remote `compute-add` pair passed deployment, discover-hosts,
  two scheduled guests (SSH/ping/metadata, floating IP), compute reboot with
  re-registration and guest recovery, idempotent `compute-add`/`controller`
  reruns, and had 0 AVCs on both nodes in Enforcing mode. Details are in the
  non-public P3-D review pack. These P3-D results are for an earlier candidate
  set; the released set `95fdfe6b…` is described under "Release integrity".

### Existing Rocky Linux 10.2 users: cursive/cryptography compatibility (P3-E M-21)

The published `rocky10.2-rpms-2026.1` bundle (`0b61c809…`) contains
`python3-cursive-0.2.3-3`. Rocky Linux 10.2/10.3 ships `python3-cryptography`
49, which removed four binary SECT ECC curve classes (`SECT571K1`, `SECT409K1`,
`SECT571R1`, `SECT409R1`). Importing cursive 0.2.3-3 with cryptography 49 fails
while building its verification method list; services or config generators that
import cursive (Glance/Nova, `nova-manage api_db sync`) can then fail to start.

- **Affected condition:** a 10.2/deployed host running `python3-cursive-0.2.3-3`
  together with `python3-cryptography` 49 or later. Existing users whose 10.2
  environment is still healthy and uses cryptography below 49 are not broken
  today, but the OS 10.2→10.3 upgrade brings cryptography 49 and can break them.
- **Safe fix:** install `python3-cursive-0.2.3-4.el10` (the rpm in the final
  10.3 release/bundle; built from the same upstream 0.2.3 source with only the
  four unavailable curve entries removed from `cursive/signature_utils.py`).
  NIST P-384/P-521, RSA, DSA and hash verification paths are unchanged. No
  fresh host or reinstall is required; existing guests and data stay in place.
- **Before upgrading an existing 10.2 host (recommended):** fetch the 10.3
  bundle, install just `python3-cursive-0.2.3-4.el10.rpm` with `dnf` on the
  10.2 host while services are healthy, confirm `python3 -c "import
  cursive.signature_utils"` succeeds, then perform the Rocky 10.2→10.3 OS
  upgrade, reboot, confirm the existing guests/services, and run the explicit
  `hagistack upgrade` with the final 10.3 release/bundle and approved
  `OLD:NEW` transition pair. This installs cryptography 50.0.1, cffi 2.0.0 and
  the rest of the 10.3 set without rebuilding the host.
- **If a 10.2 host is already broken by cryptography 49:** install the same
  `python3-cursive-0.2.3-4.el10.rpm` from the 10.3 bundle before restarting
  OpenStack services. If `nova-manage api_db sync` or another data migration
  already failed midway, restore the pre-change backup first, then apply the
  cursive fix, then re-run the migration.
- **Unsupported:** staying on cursive 0.2.3-3 with cryptography 49+, replacing
  the fix with a different/disabling signature check, a fresh reinstall as a
  prerequisite for migration, or skipping the staged RabbitMQ path below.

### Restoring from a verified upgrade backup (P3-E M-23)

A simple RPM downgrade is **not** a complete restore: the database, `/etc`,
RabbitMQ data/definitions/Erlang cookie and OVSDB snapshots must match the old
RPM set. The verified backup (`/var/lib/hagistack/upgrade/backup-<UTC>/`) is
created after all OpenStack/RabbitMQ services are stopped and **before**
RabbitMQ feature flags are enabled; it contains `SHA256SUMS`, `config.tar`
(fixed role configuration paths), `openstack-databases.sql`,
`rabbitmq-definitions.json`, `rabbitmq-config.tar`, `rabbitmq-data.tar`
(including `.erlang.cookie`), `rabbitmq-pre-upgrade-state.txt`, the old RPM set
(`old-rpms.tar` when an old set directory exists), and OVSDB/OVN online
snapshots (`ovsdb-*.db`). `hagistack upgrade` verifies it before any package
change and again before resume. To restore:

1. Stop the controlled services (`httpd`, Glance API, Nova compute/conductor/
   scheduler, the four Neutron units, `rabbitmq-server`); leave OVS/OVN and
   guests stopped only if the old set's services require it. Do not run a new
   install or `upgrade` over the broken state.
2. Optionally restore the saved old `hagistack` and `rocky10.3` (or 10.2)
   checkout matching the old set; verify `SHA256SUMS`, then remove
   `/var/lib/hagistack/upgrade/state.env` only after recording the failed state.
3. Restore the old RPM set from the old set directory (or `old-rpms.tar`) with
   the old set's verified identities while services are stopped; do not use an
   unrelated repository. On a host migrated from 10.2 the old Hagistack set is
   not enough: the retired RDO RabbitMQ 3.13.7 and split Erlang/OTP 26.2.5
   19 RPMs are also required. Their exact NEVRAs are recorded in the backup's
   `rabbitmq-pre-upgrade-state.txt` (`rabbitmq_rpms=` / `erlang_rpms=`); provide
   those 19 RPMs from a retained copy (or a retained copy of the pinned old
   deployment URLs). Base OS dependencies such as `lksctp-tools` come from the
   signed Rocky/EPEL repositories, not from the retired RDO repository. Do not
   rely on the retired mutable RDO repository at restore time. Restore `/etc`
   with `tar -xf config.tar -C /`, then restore
   RabbitMQ configuration/data (`rabbitmq-config.tar`, `rabbitmq-data.tar`;
   preserve ownership `rabbitmq:rabbitmq` and the cookie mode, typically 0400). After
   tar extraction, relabel the restored trees (`restorecon -RF /etc/rabbitmq
   /var/lib/rabbitmq`, and any other restored `/etc` config) before starting a
   confined service: tar archives carry no SELinux context and a `var_lib_t`
   cookie is denied under Enforcing. Never start
   `rabbitmq-server` on the pre-feature-flag data directory with a different
   runtime version. Restore MariaDB with `mariadb < openstack-databases.sql`
   and OVSDB snapshots if needed. The definitions state is already in
   `rabbitmq-data.tar`; if `rabbitmqctl import_definitions` is used, run it
   only after the old broker starts and only against the same runtime/version
   (never over data from another runtime/version).
4. Start the old RabbitMQ, MariaDB, OVS/OVN and OpenStack units, verify the old
   runtime, queues, existing guests, Horizon and API, and re-run the old node
   checks. If the failure happened before `DB_STARTED=1`, documented `--resume`
   is the alternative when the cause is fixed and the verified backup still
   matches; after `DB_STARTED=1` automatic resume and RPM-only rollback are
   refused by design.
5. Keep the old backup and evidence until the host is accepted. The old 10.2
   published bundle, tag and Release are never modified by this procedure.

## Verified environment

> **Historical record (Rocky Linux 10.2):** the GCE verification below was performed
> on Rocky Linux 10.2 with the previous release. It is kept as history. The
> Rocky Linux 10.3 acceptance (fresh `all-in-one`, a published 10.2 deployment
> upgraded to 10.3, `controller` + remote `compute-add`, reboot, SELinux
> Enforcing) ran on disposable Rocky Linux 10.3 KVM VMs between 2026-12-19 and
> 2026-12-21 and is recorded in the non-public review packs.

Google Compute Engine, 2026-09-29:

- **Image:** stock `rocky-linux-10` (Rocky 10.2).
- **Virtualisation:** nested virtualisation, `virt_type=kvm`.
- **Builder:** an n2-standard-4, deleted afterwards.
- **node1:** `all-in-one` on an n2-standard-4 with 60 GB of disk.
- **node2:** `compute-add` on an n2-standard-2 with 40 GB of disk.
- **SELinux:** permissive.

Verified:

- the real `dnf install` completed;
- every phase completed with none skipped;
- token-authenticated calls to Keystone, Glance, Placement, Neutron and Nova;
- two OVN chassis;
- both nodes `up` in the compute service and hypervisor lists;
- a guest ACTIVE on node1 (18 s) and on node2 (12 s);
- cloud-init completed on node1;
- two guests on different nodes pinged each other, and the packets were
  captured on the Geneve tunnel;
- Horizon admin sign-in;
- re-runs on both nodes exited 0 and restarted nothing.

Horizon was added last. After it was added, node1 was re-checked: the other
services still answered, and a guest still reached ACTIVE.

**2026-11-09 (0.2.0-rocky, implementer's acceptance, not yet independently
audited):** on four Rocky 10.2 GCE VMs — `--rpm-source build` (195 RPMs built in
a container on the host), `controller` followed by `compute-add --local`,
`all-in-one --repo-url`, and two remote `compute-add` nodes (one with
`--rpm-source bundle`, one with `--rpm-source github` against a mock release
server). Guests booted on every hypervisor and pinged each other across nodes;
re-runs exited 0 and restarted nothing. A real GitHub Release has not been
published or tested. Details are in a non-public acceptance record.

**2026-11-15/16 (stage 6-6-R5, `rocky10.2-rpms-2026.1`):** on GCE, `all-in-one` was
accepted with exactly the RPM set this release publishes (run s66r5c, set
`0b61c809…`). `controller` plus a remote `compute-add` node was accepted in run
s66r5d: compute reboot, re-registration, a `compute-add` re-run that changed
nothing, guests with SSH, metadata and cross-node traffic. s66r5d ran on a
rebuild from the same sources (the same 195 package versions); the builds are
not byte-identical, so it is not the exact published binaries. The download from
the real GitHub Release has not been tested. Details are in a non-public acceptance record.

## Known limitations

- **OVN southbound access (R3-R2).** The northbound database is reachable only
  through `/run/ovn/ovnnb-neutron.sock` (root:neutron 0660; no TCP). The
  southbound database accepts Neutron on its own Unix socket and compute nodes
  only over TLS with a per-chassis certificate and the OVN RBAC role
  `ovn-controller` (see "OVN southbound TLS"). Limits that remain: OVS/OVN TLS
  has no revocation list (remove the chassis, or rotate the CA); every
  authenticated chassis can read the whole southbound database and update some
  `Port_Binding` columns (OVN's RBAC design); OVS does not check the server's
  name, so the trust is the deployment's own CA. Keep the management network
  isolated.
- **nova-api RPC calls (fixed in R3-R1).** With RabbitMQ queue manager enabled,
  nova-api (in httpd) took an oslo.concurrency lock in `/var/lib/nova/tmp`,
  which SELinux does not let httpd write: console output and other RPC calls
  from the API returned HTTP 500. nova-api now uses `/var/lib/nova/api-lock`
  (`nova_api_lock_t`) through `/etc/nova/nova-api-lock.conf`.

**Not included**

- **Provider NIC attachment.** The provider NIC is **never attached** to
  `br-ex`. Provider networks and floating IPs reach no physical LAN until you
  attach a NIC yourself.
- **Other services.** Cinder (volumes), Swift and other OpenStack services are
  not installed.
- **noVNC.** The console proxy is not installed.
  If you install `openstack-nova-novncproxy` yourself, note that it only
  *recommends* `novnc` (a weak dependency). A plain `dnf install` may install
  `novnc` with it, but with `install_weak_deps=False` it does not. The proxy
  serves `/usr/share/novnc` by default and exits if that directory is missing,
  so install `novnc` as well in that case. If you point the proxy at another
  directory instead (for example `OPTIONS="--web <dir>"` in
  `/etc/sysconfig/openstack-nova-novncproxy`), that directory's content is
  served.
- **SELinux policy.** Enforcing uses Hagistack's own narrow `openstack-selinux`
  policy (`selinux/`), not RDO's EL6/EL7 policy. It covers only the services and
  topology deployed by this tree; the loud Permissive fallback when the policy
  cannot be installed or loaded is unsupported for production. The policy was
  verified under Enforcing on fresh Rocky Linux 10.3 nodes and on the
  10.2-to-10.3 upgrade path; see the P3-D review pack for the exact scope.
- **Firewall.** No host firewall is configured. The APIs, RabbitMQ, the OVN
  southbound database and memcached listen on the management network, so keep
  the nodes on a trusted network.
- **Package signatures.** Hagistack's own RPMs are not GPG-signed; the published
  lock pins them by SHA-256 (`RPM_SIGNATURE_POLICY=digest-pinned`, see
  [Release integrity](#release-integrity-not-gpg-signed)). A digest does not by
  itself prove the publisher. The NFV repo uses gpgcheck=1/repo_gpgcheck=1 (OVS
  excluded; OVN only). P3-D2 removed the 68
  unsigned RDO runtime RPMs: 67 are built here from pinned upstream/PyPI
  sources and one unused requirement was removed. RabbitMQ 4.4.2 and
  Erlang/OTP 29.2 come from upstream-signed RPMs verified against pinned
  public keys and are served from a `gpgcheck=1` local repo; the retired
  unsigned EOL RabbitMQ 3.13.7/Erlang 26.2.5 closure is refused except as the
  input of the staged migration. Services use oslo.messaging quorum queues and
  stream fanout, so `/etc/rabbitmq/rabbitmq.conf` does not need the deprecated
  `deprecated_features.permit.transient_nonexcl_queues` opt-in.
- **RabbitMQ advisories (checked 2026-12-22).** The final RabbitMQ 4.4.2 is
  outside the vulnerable range of every advisory published for
  `rabbitmq/rabbitmq-server` on GitHub. For three advisories that do not name
  4.4 (incomplete AMQP 0-9-1 messages, AMQP message conversion, predictable
  direct reply-to keys), 4.4.2 contains the likely upstream fix commits, but no
  advisory confirms it: not verified. The intermediate RabbitMQ 4.2.8 that the
  10.2 -> 10.3 upgrade runs briefly falls in the range of many advisories. Most
  of them are in plugins and features Hagistack does not enable (management,
  MQTT, STOMP, Web MQTT/STOMP, LDAP, OAuth 2, federation, shovel, stream
  protocol and others). The rest concern the AMQP core. 4.2.8 runs only during
  the upgrade, with the OpenStack services stopped and the listener restricted
  to 127.0.0.1, so in that window only local processes on the controller can
  reach it. The fixed 4.2.x releases (4.2.10 and later) are not published as
  open-source packages; 4.2.9 fixes two of these core advisories. 4.2.8 stays
  the pinned intermediate, and this residual risk is accepted.
- **Open vSwitch / OVN supply.** P3-D wires the own `openvswitch3.5` 3.5.5 RPM
  (pinned upstream tarball + patches 0001/0002/0003, including
  `python3dist(ovs)`/`python3.12dist(ovs)` provides) into the verified set and
  excludes OVS from the NFV repo; OVN stays on the signed NFV
  `ovn26.03-26.03.3-109.el10s`. Fresh install, upgrade and reboot were verified
  on KVM VMs. Patch 0002 is Hagistack's own mitigation, not an upstream fix, and
  OVS test 1154 is a known flake (it passed on the automatic rerun).
- **Write-time status.** Unit/state behaviour has mock tests and (for the P3-D
  scope) real Rocky Linux 10.3 KVM VM acceptance as recorded in the non-public
  P3-D review pack. A host firewall (`firewalld`) was not tested with the
  deployment; hosts with an active firewall remain NOT VERIFIED.

**Not verified**

- **Download from the real GitHub Release.** The asset download was tested
  against a local server standing in for GitHub; the download from the published
  release is checked after publication.
- **Backup on separate media.** Archives under the external SSD are not backups;
  an Owner-made copy on a separate medium and restore from it were not verified.
- **Networking beyond the tenant network:** a physical-LAN path, or reaching
  floating IPs from outside the host. (Floating IP association/preservation was
  verified; external traffic was not.)
- **Live migration.**
- **Three or more nodes** (one controller + one compute was verified).
- **Other EL10 distributions.**
- **Hosts with an active firewall.**
- **`qemu` software emulation** (only `virt_type=kvm` on nested KVM was used).
- **Automatic rollback or in-place rollback after database migration** (not
  supported; manual backup restore procedure only).
- **A real TLS reverse proxy in front of Horizon, and browser tests.**

**Not supported**

- architectures other than x86_64.
