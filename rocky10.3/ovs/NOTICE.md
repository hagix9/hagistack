Third-party / provenance notice for the Open vSwitch own-RPM candidate
====================================================================

Status: candidate only, not built, not installed, not used by hagistack.

- Open vSwitch 3.5.5 source tarball (not stored in this repository):
  URL https://www.openvswitch.org/releases/openvswitch-3.5.5.tar.gz
  SHA-256 be21d92adeb348df18c8b889ac6f450c4a3c2c7deb97d3f5a9289221d5f2b305
  License: upstream Apache-2.0 with LGPLv2+ and SISSL portions as stated in
  the tarball's LICENSE/NOTICE; upstream NOTICE/README/NEWS are installed by
  the spec.
  Signed git tag v3.5.5 (GitHub API reports verified=true, reason=valid;
  local gpg verification NOT VERIFIED).

- Patch 0001 is derived from lldpd upstream commit
  ca931be63a9cae0fcd8e9b6ae4e916d49f141cd6 (CVE-2026-46433 / GHSA-2g8p-2h3j-63m3),
  license ISC (see LICENSE-lldpd.txt).

- Patch 0002 (CVE-2026-36499 candidate mitigation) and patch 0003 (EL10
  versioned package-name port of the upstream spec) are Hagistack candidate
  changes. They have not been accepted by an independent audit nor built into
  RPMs.

- Existing NFV SIG `openvswitch-selinux-extra-policy` is not replaced or
  redistributed by this directory.
