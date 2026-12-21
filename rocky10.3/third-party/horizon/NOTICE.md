# Third-party component: OpenStack Horizon, OSSN-0097 security change

This directory holds a file that Hagistack did **not** write and **does**
redistribute under the Apache License 2.0 ([`LICENSE`](LICENSE), canonical text
SHA-256 `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`).

| | |
|---|---|
| Upstream project | OpenStack Horizon — <https://opendev.org/openstack/horizon> (mirror: <https://github.com/openstack/horizon>) |
| Base release | horizon 25.7.3 (`horizon-25.7.3.tar.gz`, SHA-256 `0a9a1d90475bc290d4af934ff53b9ed4c2cbe063150ca48a17c64c03447c5117`) |
| Upstream branch | `stable/2026.1` (merged; Gerrit 991038) |
| Patch | `0001-Escape-shellfilter-characters-and-use-it-consistently.patch` |
| Upstream commit | `4acf34f1a3326aa1c3a5b60c132b3fbf5c354092` |
| Subject | Escape shellfilter special characters and use them consistently |
| Bug / advisory | Launchpad 2152240; OSSN-0097 / CVE-2026-55748 |
| Patch SHA-256 | `df4cd8b9d80b324bc7f5f45fea16b0525b0b8eccab5008442d0fa8c7344d30aa` |
| Upstream NOTICE file | none; Horizon 25.7.3 ships a `LICENSE` and no `NOTICE`. |

The patch is the upstream stable/2026.1 commit applied unchanged to the 25.7.3
tarball (verified with `patch -p1 -F0 --dry-run`; changed files:
`horizon/templatetags/shellfilter.py` and two `openrc.sh.template` templates).
25.7.4 has not been released (as of 2026-12-18). It is pinned by SHA-256 in
`../../packaging/defs/python-django-horizon.toml` (`patches`) and by a `PATCH`
row of `../../gazpacho.manifest`.
