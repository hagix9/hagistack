# Third-party component: OpenStack glance_store security changes (OSSA-2026-060 and CVE-2026-51773)

This directory holds a file that Hagistack did **not** write and **does**
redistribute under the Apache License 2.0 ([`LICENSE`](LICENSE), canonical text
SHA-256 `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`).

| | |
|---|---|
| Upstream project | OpenStack glance_store — <https://opendev.org/openstack/glance_store> (mirror: <https://github.com/openstack/glance_store>) |
| Base release | glance_store 5.4.1 (`glance_store-5.4.1.tar.gz`, SHA-256 `70448da7b3f4c799f2ac3c5ae0eda7cebac612b56ca6cd4841814d070cd4772f`) |
| Upstream branch | `stable/2026.1` (merged; Gerrit 1021212) |
| Patch | `0001-Guard-Swift-app-credentials-from-SSRF.patch`, `0002-Verify-VMware-datastore-location-host-before-sending-VIM-cookie.patch` |
| Upstream commit | `bbed60f995f0bbef19f1b75edfec7de8986a5b9f` |
| Subject | Guard Swift app credentials from SSRF |
| Advisory | OSSA-2026-060 / CVE-2026-144710 |
| Patch SHA-256 | `c8b7dc05e2e638da37fe519f187e0ce13f6fab0c3cd4ad3aa7600c7b3f634ac5` |
| Upstream NOTICE file | none; glance_store 5.4.1 ships a `LICENSE` and no `NOTICE`. |

The patch is the upstream stable/2026.1 commit applied unchanged to the 5.4.1
tarball (verified with `patch -p1 -F0 --dry-run`; changed files:
`glance_store/_drivers/swift/store.py`, `_drivers/swift/utils.py` and
`tests/unit/test_swift_store.py`). It is pinned by SHA-256 in
`../../packaging/defs/python-glance-store.toml` (`patches`) and by a `PATCH`
row of `../../gazpacho.manifest`.

## 0002: CVE-2026-51773 (Hagistack-written mitigation, not upstream)

CVE-2026-51773 (published 2026-09-25; NVD refs
<https://github.com/sadandbset/CVE-2026-51772-CVE-2026-51773>) reports that
the VMware datastore driver attaches the configured VMware VIM session
cookie to a request for a user-supplied `vsphere://` image location whose
host is attacker-controlled. No upstream fix was available in glance_store
5.4.1 or upstream master as of 2026-12-20 (GitHub commit search and
tarballs.openstack.org checked). The driver is not enabled by the default
Hagistack Glance configuration and `show_multiple_locations` defaults to
false, but this patch adds defence in depth:

- Patch file: `0002-Verify-VMware-datastore-location-host-before-sending-VIM-cookie.patch`
- SHA-256: `711c8ad3ca7ab0ee5c199574ddf8955cfb80350327521b773d039b3bdd434e8a`
- Change: `_retry_request()` calls `_validate_location_host()` before any
  request. The destination hostname parsed from `loc.https_url` (lowercase,
  IPv6 brackets stripped) must equal `vmware_server_host`; otherwise
  `BadStoreUri` is raised and no cookie is sent.
- Scope: locations and same-host redirects created by the driver use the
  configured host and keep working. This is a Hagistack candidate
  mitigation and requires independent review; it is not an upstream patch.
