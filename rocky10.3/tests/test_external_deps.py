#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Static checks for rocky10.3/external-deps.lock (P2-R1-C / P3-C / P3-D2).

P3-D2 removed the 68 unsigned RDO EL10 Python dependency RPMs: 67 are now
built by Hagistack itself from pinned upstream sources in packaging/defs/ and
the unused dibbler-client dependency was removed. The lock now pins only the
upstream-signed RabbitMQ 4.4.2 and Erlang/OTP 29.2 RPMs (OpenPGP-signed and
SHA-256-pinned, with their public keys pinned in
external-deps-keys/SIGNING-KEYS). The old EOL RDO RabbitMQ/Erlang closure and
all unsigned rdo-deps entries are deliberately absent and refused.
"""
import hashlib
import re
import tomllib
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
LOCK = ROOT / "external-deps.lock"
KEYS_FILE = ROOT / "external-deps-keys" / "SIGNING-KEYS"
KEYS_DIR = ROOT / "external-deps-keys"
DEFS = ROOT / "packaging" / "defs"


def rows():
    out = []
    for line in LOCK.read_text(encoding="utf-8").splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        f = s.split()
        if f[0] == "RPM":
            out.append(f[1:])
    return out


class ExternalDepsLockTests(unittest.TestCase):
    def test_every_entry_is_fully_pinned_and_https(self):
        rs = rows()
        self.assertGreater(len(rs), 0)
        seen = set()
        for r in rs:
            self.assertEqual(len(r), 8, r)
            src, name, evr, arch, sha, size, url, sig = r
            self.assertIn(src, ("rabbitmq-official", "erlang-official"))
            self.assertIsNone(re.search(r"[^A-Za-z0-9._+-]", name), name)
            self.assertRegex(evr, r"^[0-9]+:[A-Za-z0-9._+~-]+-[A-Za-z0-9._+~-]+$")
            self.assertIn(arch, ("x86_64", "noarch"))
            self.assertRegex(sha, r"^[0-9a-f]{64}$")
            self.assertTrue(size.isdigit() and int(size) > 0)
            self.assertTrue(url.startswith("https://"), url)
            if src == "rabbitmq-official":
                self.assertTrue(url.startswith(
                    "https://github.com/rabbitmq/rabbitmq-server/releases/download/v4.4.2/"))
                self.assertEqual(
                    sig, "signed:0A9AF2115F4687BD29803A206B73A36E6026DFCA")
            else:
                self.assertTrue(url.startswith(
                    "https://dl.cloudsmith.io/public/rabbitmq-dev/rabbitmq-erlang/rpm/el/10/x86_64/"))
                self.assertEqual(
                    sig, "signed:A16A42516F6A691BC1FF5621E495BB49CC4BBE5B")
            key = (src, name)
            self.assertNotIn(key, seen)
            seen.add(key)

    def test_supply_chain_has_no_unsigned_rdo_and_no_old_rabbitmq(self):
        rs = rows()
        srcs = {r[0] for r in rs}
        self.assertEqual(srcs, {"rabbitmq-official", "erlang-official"})
        self.assertFalse(any(r[0] in ("rdo-deps", "rdo-rabbitmq") for r in rs))
        names = {r[1] for r in rs}
        self.assertEqual(names, {"rabbitmq-server", "erlang"})
        for old_erlang in (
            "erlang-asn1", "erlang-erts", "erlang-kernel", "erlang-stdlib",
            "erlang-ssl", "erlang-xmerl",
        ):
            self.assertNotIn(old_erlang, names)
        self.assertNotIn("dibbler-client", names)
        by_name = {r[1]: r for r in rs}
        self.assertEqual(by_name["rabbitmq-server"][2], "0:4.4.2-1.el8")
        self.assertEqual(by_name["rabbitmq-server"][3], "noarch")
        self.assertEqual(by_name["erlang"][2], "0:29.2-1.el10")
        self.assertEqual(by_name["erlang"][3], "x86_64")

    def test_former_rdo_dependency_names_are_not_in_the_external_lock(self):
        # The unsigned RDO names must not silently remain in the runtime lock.
        names = {r[1] for r in rows()}
        for former in (
            "python3-eventlet", "python3-kombu", "python3-amqp",
            "python3-django", "python3-pysaml2", "python3-typing-extensions",
            "python3-httplib2", "python3-yappi",
            "python3-XStatic-Angular-Bootstrap", "xstatic-d3-common",
            "bootswatch-common", "mdi-common", "roboto-fontface-common",
            "dibbler-client",
        ):
            self.assertNotIn(former, names, former)

    def test_replacement_packaging_definitions_exist(self):
        # P3-D2: 67 former RDO binary packages are rebuilt from pinned upstream
        # sources as Hagistack definitions; dibbler-client was removed as unused.
        for defname in (
            "python3-XStatic-Angular-Bootstrap", "python3-XStatic-Angular-FileUpload",
            "python3-XStatic-Angular-Gettext", "python3-XStatic-Angular-Schema-Form",
            "python3-XStatic-Angular-lrdragndrop", "python3-XStatic-Bootstrap-Datepicker",
            "python3-XStatic-Bootstrap-SCSS", "python3-XStatic-D3",
            "python3-XStatic-Hogan", "python3-XStatic-JSEncrypt",
            "python3-XStatic-Jasmine", "python3-XStatic-Rickshaw",
            "python3-XStatic-Spin", "python3-XStatic-bootswatch",
            "python3-XStatic-mdi", "python3-XStatic-objectpath",
            "python3-XStatic-roboto-fontface", "python3-XStatic-smart-table",
            "python3-XStatic-tv4", "python-amqp", "python-aniso8601",
            "python-binary-memcached", "python-cotyledon", "python-django",
            "python-django-appconf", "python-django-compressor",
            "python-django-debreach", "python-elementpath", "python-etcd3gw",
            "python-eventlet", "python-flask-restful", "python-httplib2",
            "python-kombu", "python-ldappool", "python-pysaml2",
            "python-retrying", "python-rjsmin", "python-simplegeneric",
            "python-sqlparse", "python-statsd", "python-typing-extensions",
            "python-uhashring", "python-vine", "python-xmlschema", "python-yappi",
        ):
            self.assertTrue((DEFS / f"{defname}.toml").is_file(), defname)
        neutron = (DEFS / "openstack-neutron.toml").read_text(encoding="utf-8")
        self.assertNotIn('"dibbler-client"', neutron)
        rows = [l for l in LOCK.read_text(encoding="utf-8").splitlines()
                if l.startswith("RPM ")]
        self.assertEqual(len(rows), 2)
        self.assertFalse(any("dibbler" in r for r in rows))

    def test_replacements_match_former_rdo_names_and_supersede_them(self):
        # The 45 main RDO binary packages keep their exact names; epoch 1 makes
        # the Hagistack rebuild supersede the unsigned RDO build on upgrade
        # (kombu also needs release 2 because RDO used epoch 1, release 1).
        former = [
            "python3-amqp", "python3-aniso8601", "python3-binary-memcached",
            "python3-cotyledon", "python3-django-appconf",
            "python3-django-compressor", "python3-django-debreach",
            "python3-django", "python3-elementpath", "python3-etcd3gw",
            "python3-eventlet", "python3-flask-restful", "python3-httplib2",
            "python3-kombu", "python3-ldappool", "python3-pysaml2",
            "python3-retrying", "python3-rjsmin", "python3-simplegeneric",
            "python3-sqlparse", "python3-statsd", "python3-typing-extensions",
            "python3-uhashring", "python3-vine", "python3-xmlschema",
            "python3-yappi",
            "python3-XStatic-Angular-Bootstrap",
            "python3-XStatic-Angular-FileUpload",
            "python3-XStatic-Angular-Gettext",
            "python3-XStatic-Angular-lrdragndrop",
            "python3-XStatic-Angular-Schema-Form",
            "python3-XStatic-Bootstrap-Datepicker",
            "python3-XStatic-Bootstrap-SCSS", "python3-XStatic-D3",
            "python3-XStatic-Hogan", "python3-XStatic-JSEncrypt",
            "python3-XStatic-Jasmine", "python3-XStatic-Rickshaw",
            "python3-XStatic-Spin", "python3-XStatic-bootswatch",
            "python3-XStatic-mdi", "python3-XStatic-objectpath",
            "python3-XStatic-roboto-fontface",
            "python3-XStatic-smart-table", "python3-XStatic-tv4",
        ]
        self.assertEqual(len(former), 45)
        seen = set()
        for defpath in sorted(DEFS.glob("*.toml")):
            d = tomllib.loads(defpath.read_text(encoding="utf-8"))
            for pkg in d["package"]:
                if pkg["name"] in former:
                    seen.add(pkg["name"])
                    self.assertEqual(d["source"].get("epoch"), 1, pkg["name"])
                    # kombu needs release 2 because RDO used epoch 1, release 1.
                    # sqlparse 0.6.1 release 1 supersedes the 0.5.3-2 candidate
                    # by version (and no longer needs the P3-D shebang edit).
                    self.assertEqual(d["source"]["release"],
                                     "2" if pkg["name"] == "python3-kombu" else "1",
                                     pkg["name"])
        self.assertEqual(seen, set(former))

    def test_split_rdo_packages_are_obsoleted_and_removed_on_upgrade(self):
        split = {
            "python3-XStatic-Angular-Bootstrap": ["xstatic-angular-bootstrap-common"],
            "python3-XStatic-Angular-FileUpload": ["xstatic-angular-fileupload-common"],
            "python3-XStatic-Angular-Gettext": ["xstatic-angular-gettext-common"],
            "python3-XStatic-Angular-lrdragndrop": ["xstatic-angular-lrdragndrop-common"],
            "python3-XStatic-Angular-Schema-Form": ["xstatic-angular-schema-form-common"],
            "python3-XStatic-Bootstrap-Datepicker": ["xstatic-bootstrap-datepicker-common"],
            "python3-XStatic-Bootstrap-SCSS": ["xstatic-bootstrap-scss-common"],
            "python3-XStatic-bootswatch": ["bootswatch-common", "bootswatch-fonts"],
            "python3-XStatic-D3": ["xstatic-d3-common"],
            "python3-XStatic-Hogan": ["xstatic-hogan-common"],
            "python3-XStatic-Jasmine": ["xstatic-jasmine-common"],
            "python3-XStatic-JSEncrypt": ["xstatic-jsencrypt-common"],
            "python3-XStatic-mdi": ["mdi-common", "mdi-fonts"],
            "python3-XStatic-objectpath": ["xstatic-objectpath-common"],
            "python3-XStatic-Rickshaw": ["xstatic-rickshaw-common"],
            "python3-XStatic-roboto-fontface": ["roboto-fontface-common", "roboto-fontface-fonts"],
            "python3-XStatic-smart-table": ["xstatic-smart-table-common"],
            "python3-XStatic-Spin": ["xstatic-spin-common"],
            "python3-XStatic-tv4": ["xstatic-tv4-common"],
        }
        got = {}
        for defpath in sorted(DEFS.glob("*.toml")):
            d = tomllib.loads(defpath.read_text(encoding="utf-8"))
            for pkg in d["package"]:
                if pkg.get("obsoletes"):
                    got[pkg["name"]] = pkg["obsoletes"]
        self.assertEqual(got, split)
        retired = {"dibbler-client"}
        for names in split.values():
            retired.update(names)
        self.assertEqual(len(retired), 23)
        script = (ROOT / "hagistack").read_text(encoding="utf-8")
        m = re.search(r"UPGRADE_RETIRED_RDO_PACKAGES=\((.*?)\)", script, re.S)
        self.assertIsNotNone(m)
        listed = set(re.findall(r'"([^"]+)"', m.group(1)))
        self.assertEqual(listed, retired)
        self.assertIn("upgrade_remove_retired_rdo_packages", script)

    def test_legacy_unsigned_remnants_are_cleaned_without_touching_targets(self):
        script = (ROOT / "hagistack").read_text(encoding="utf-8")
        self.assertIn("upgrade_cleanup_legacy_unsigned_remnants", script)
        self.assertIn("upgrade_cleanup_legacy_unsigned_remnants \"$newdir\"", script)
        target_names = set()
        for defpath in sorted(DEFS.glob("*.toml")):
            d = tomllib.loads(defpath.read_text(encoding="utf-8"))
            target_names.update(p["name"] for p in d["package"])
        import re as _re
        for var in ("UPGRADE_LEGACY_REMNANT_PACKAGES", "UPGRADE_LEGACY_EPEL_OVERLAPS"):
            m = _re.search(var + r"=\((.*?)\)", script, _re.S)
            self.assertIsNotNone(m, var)
            names = set(_re.findall(r'"([^"]+)"', m.group(1)))
            self.assertTrue(names, var)
            self.assertFalse(names & target_names, var)
        for pkg in ("openstack-network-scripts", "openvswitch-selinux-extra-policy",
                    "python3-pillow", "python3-zipp"):
            self.assertIn('"' + pkg + '"', script)

    def test_header_records_signed_hashes_and_scope(self):
        text = LOCK.read_text(encoding="utf-8")
        self.assertIn("2960ad9bc02e23d8bca432f8ffc3c37520e3bc7e9a6e04cffb54bf0803b0aba7", text)
        self.assertIn("ee59eaafac08a70b47bb5188d0aeaafae4fa8adf46d920455cb694cafcf2bd4f", text)
        self.assertIn("signed:", text)
        self.assertIn("P3-D2", text)
        self.assertNotIn("RPM rdo-deps", text)
        self.assertNotIn("RPM rdo-rabbitmq", text)

    def test_entries_are_unique_and_count_is_expected(self):
        lines = [l for l in LOCK.read_text(encoding="utf-8").splitlines() if l.startswith("RPM ")]
        self.assertEqual(len(lines), len(set(lines)))
        self.assertEqual(len(lines), 2)
        srcs = [l.split()[1] for l in lines]
        self.assertEqual(srcs.count("rabbitmq-official"), 1)
        self.assertEqual(srcs.count("erlang-official"), 1)

    def test_staged_rabbitmq_upgrade_lock_is_pinned(self):
        staged = ROOT / "rabbitmq-staged-upgrade.lock"
        text = staged.read_text(encoding="utf-8")
        self.assertIn("3.13.7", text)
        self.assertIn("4.2.8", text)
        self.assertIn("27.3.4.21", text)
        self.assertIn("4.4.2", text)
        rows = []
        for line in text.splitlines():
            s = line.strip()
            if s and not s.startswith("#"):
                rows.append(s.split())
        self.assertEqual(len(rows), 2)
        by_src = {r[1]: r for r in rows}
        self.assertEqual(set(by_src), {"rabbitmq-staged", "erlang-staged"})
        rmq = by_src["rabbitmq-staged"]
        erl = by_src["erlang-staged"]
        self.assertEqual(rmq[0], "RPM")
        self.assertEqual(rmq[2], "rabbitmq-server")
        self.assertEqual(rmq[3], "0:4.2.8-1.el8")
        self.assertEqual(rmq[4], "noarch")
        self.assertTrue(rmq[7].startswith(
            "https://github.com/rabbitmq/rabbitmq-server/releases/download/v4.2.8/"))
        self.assertEqual(rmq[8], "signed:0A9AF2115F4687BD29803A206B73A36E6026DFCA")
        self.assertEqual(erl[2], "erlang")
        self.assertEqual(erl[3], "0:27.3.4.21-1.el10")
        self.assertEqual(erl[4], "x86_64")
        self.assertTrue(erl[7].startswith(
            "https://dl.cloudsmith.io/public/rabbitmq-dev/rabbitmq-erlang/rpm/el/10/x86_64/"))
        self.assertEqual(erl[8], "signed:A16A42516F6A691BC1FF5621E495BB49CC4BBE5B")
        for r in rows:
            self.assertRegex(r[5], r"^[0-9a-f]{64}$")
            self.assertTrue(r[6].isdigit() and int(r[6]) > 0)

    def test_upstream_signing_keys_are_pinned_and_hash_matches(self):
        entries = []
        for line in KEYS_FILE.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            fpr, sha, name = line.split()
            self.assertRegex(fpr, r"^[0-9A-F]{40}$")
            self.assertRegex(sha, r"^[0-9a-f]{64}$")
            key = KEYS_DIR / name
            self.assertTrue(key.is_file(), name)
            self.assertEqual(hashlib.sha256(key.read_bytes()).hexdigest(), sha)
            entries.append(fpr)
        self.assertEqual(set(entries), {
            "0A9AF2115F4687BD29803A206B73A36E6026DFCA",
            "A16A42516F6A691BC1FF5621E495BB49CC4BBE5B",
        })


if __name__ == "__main__":
    unittest.main()
