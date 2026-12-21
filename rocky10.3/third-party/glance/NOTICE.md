# Third-party component: OpenStack Glance, six upstream stable/2026.1 security changes

This directory holds files that Hagistack did **not** write and **does**
redistribute. Everything else under `rocky10.3/` is either Hagistack's own work or
is fetched at build time from a pinned external source and never stored here (see
`../../spec-adapt/RATIONALE.md`).

| | |
|---|---|
| Upstream project | OpenStack Glance — <https://opendev.org/openstack/glance> (mirror: <https://github.com/openstack/glance>) |
| Licence | Apache License, Version 2.0 — full text in [`LICENSE`](LICENSE) |
| Base release | glance 32.0.0 (`glance-32.0.0.tar.gz`, SHA-256 `e92cce22edf09f573c7083cecb783f19b526a3be9bc34c4018e658962b9d98e5`) |
| Upstream branch | `stable/2026.1` (merged upstream) |
| Upstream NOTICE file | none; Glance 32.0.0 ships a `LICENSE` and no `NOTICE`, so there is nothing to reproduce. |

## The files

| File | Upstream commit | Gerrit | Subject | CVE / advisory | SHA-256 |
|---|---|---|---|---|---|
| `0001-Apply-import-URI-filtering-to-legacy-import-tasks.patch` | `8d5c791e58ca51ed345c689566d43b563aff89a3` | 994466 | Apply import URI filtering to legacy import tasks | OSSN-0105 (no CVE) | `8da860059739923846a1655873db949d361a3049901e673dc54fe69171b5100d` |
| `0002-Properly-limit-web-download-image-fetch-size.patch` | `7e45f7a3a037844a7800eb72e4669d62ddbbaeec` | 1003812 | Properly limit web-download image fetch size | OSSA-2026-038 | `7501d9706715727d909160a90768049fc90f272b4ee99d59c7d4bbccea7e9f29` |
| `0003-Block-restricted-addresses-in-web-download-import-UR.patch` | `0524e49452251b0ee8c9057e4687c40658bbf31a` | 1003813 | Block restricted addresses in web-download import URIs | OSSA-2026-038 (CVE-2026-71196/71197/71198) | `062d8ed42a2f49f09020aa4fe4629930c79030068f5b53c503609fca14d228de` |
| `0004-Pin-import-downloads-to-validated-destination-addres.patch` | `62339d1a271b09069c866351b61f617a3ec13fb7` | 1003814 | Pin import downloads to validated destination addresses | OSSA-2026-038 | `8faa330ddfc4f948a702c95b90ecedd45b44ed1f6f602522efa076ec8bf30dfe` |
| `0005-Block-restricted-hosts-when-adding-HTTP-image-locati.patch` | `fa75db8b669d7f9816ab1b1cfb168d9a09007d2f` | 1003815 | Block restricted hosts when adding HTTP image locations | OSSA-2026-038 | `952056830f8255ae633834b9d44f29e61806dec5784efd2732cac71507d4d10c` |
| `0006-Guard-image-owner-changes-through-the-add-patch-oper.patch` | `68257a8a5f3b1fbd0ee77fa032bbc8b88f359597` | 1021208 | Guard image owner changes through the 'add' patch operation | OSSA-2026-061 / CVE-2026-145740 | `509a71d966233ae9312f668c4eded764fe64acebbcfb7039832a76e2e4402a52` |

All six commits are merged on `stable/2026.1`; no 32.0.1 release exists (as of
2026-12-18). They are carried together and in the listed order. They are pinned
by SHA-256 in `../../packaging/defs/openstack-glance.toml` (`patches`) and by
`PATCH` rows of `../../gazpacho.manifest`; `../../packaging/build-own.sh` stops
before building if a file is missing, is a symlink, or differs.

## Changes made to the upstream commits (Apache-2.0 §4(b))

The patches were cherry-picked onto the 32.0.0 tag and exported with
`git format-patch`, in the order above; the cherry-pick records
`(cherry picked from commit ...)` trailers. The only conflict was in
`0003` for `glance/tests/unit/common/test_utils.py`: 32.0.0 predates upstream
commit `9b7334f6da49` ("No DNS resolution in test"), which added
`mock_getaddrinfo` to two tests. The resolved file uses that upstream
`glance.common.utils.socket.getaddrinfo` mock so the tests remain
network-independent; no production-code line differs from the upstream commit.
The changed files are listed in each patch's diff.

## About `LICENSE`

`LICENSE` is the canonical Apache-2.0 text from
<https://www.apache.org/licenses/LICENSE-2.0.txt> (SHA-256
`cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`).

## What this notice does not say

It covers only the six patch files in this directory, which stay under the Apache
License 2.0. The rest of Hagistack is under the MIT License in the repository root
(`../../../LICENSE`); that licence does not apply to these patch files or to the
`LICENSE` in this directory.
