#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Static integrity tests for the OVS own-RPM candidate (P2-R1-B).

No OVS binary/RPM is built here. These tests pin the manifest values, patch
files, and optionally apply the patches with a supplied pinned tarball.
"""
import hashlib
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
OVS = HERE.parent / "ovs"
MANIFEST = OVS / "ovs-candidate.manifest"


def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()


def fields():
    d = {"PATCH": []}
    for line in MANIFEST.read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("PATCH "):
            f = line.split()
            d["PATCH"].append((f[1], f[2], f[3:]))
        else:
            k, v = line.split("=", 1)
            d[k] = v
    return d


class OvsCandidateTests(unittest.TestCase):
    def test_manifest_pins(self):
        d = fields()
        self.assertEqual(d["OVS_VERSION"], "3.5.5")
        self.assertRegex(d["OVS_TARBALL_SHA256"], r"^[0-9a-f]{64}$")
        self.assertTrue(d["OVS_TARBALL_URL"].startswith("https://www.openvswitch.org/releases/"))
        self.assertIn("verified=true", d["OVS_TAG_VERIFICATION"])
        self.assertRegex(d["OVS_BASE_SPEC_SHA256"], r"^[0-9a-f]{64}$")
        self.assertEqual(len(d["PATCH"]), 3)
        for name, digest, rest in d["PATCH"]:
            p = OVS / "patches" / name
            self.assertTrue(p.is_file(), name)
            self.assertEqual(sha(p), digest, name)
            self.assertRegex(digest, r"^[0-9a-f]{64}$")

    def test_candidate_is_wired_into_product_build_and_selects_own_ovs(self):
        hs = (HERE.parent / "hagistack").read_text(encoding="utf-8")
        # The role package sets require the versioned own OVS name, and the NFV
        # repo excludes OVS so the vulnerable 3.5.3-5 cannot be selected.
        self.assertIn("openvswitch3.5 openvswitch3.5-selinux-policy", hs)
        self.assertIn("exclude=openvswitch3.5* python3-openvswitch3.5*", hs)
        bic = (HERE.parent / "build-in-container.sh").read_text(encoding="utf-8")
        self.assertIn("build_ovs()", bic)
        self.assertIn("build-ovs-candidate.sh", bic)
        self.assertIn("--install-builddeps --with-check", bic)
        # Shipped production signing key allowlist stays empty until Owner approval.
        keys = (HERE.parent / "rpm-signing-keys").read_text(encoding="utf-8")
        active = [l for l in keys.splitlines() if l.strip() and not l.strip().startswith("#")]
        self.assertEqual(active, [])

    def test_manifest_and_helpers_documented(self):
        readme = (OVS / "README.md").read_text(encoding="utf-8")
        for needle in ("CVE-2026-34956", "CVE-2026-46433", "CVE-2026-132049",
                       "CVE-2026-36499", "P3-E1", "NOT VERIFIED",
                       "ovn26.03-26.03.3-109.el10s"):
            self.assertIn(needle, readme)
        manifest = MANIFEST.read_text(encoding="utf-8")
        self.assertNotIn("Status: CANDIDATE ONLY", manifest)
        self.assertIn("Status (P3-E)", manifest)
        self.assertTrue((OVS / "LICENSE-lldpd.txt").is_file())
        self.assertIn("ISC License", (OVS / "LICENSE-lldpd.txt").read_text(encoding="utf-8"))

    def test_optional_patch_application_with_supplied_tarball(self):
        import os
        tarball = None
        env = os.environ.get("HSTACK_OVS_TARBALL")
        if env and Path(env).is_file():
            tarball = Path(env)
        if not tarball:
            self.skipTest("set HSTACK_OVS_TARBALL=/path/to/openvswitch-3.5.5.tar.gz to apply patches in a temp tree")
        d = fields()
        self.assertEqual(sha(tarball), d["OVS_TARBALL_SHA256"])
        with tempfile.TemporaryDirectory(prefix="hs-ovs-static.") as td:
            src = Path(td) / "src"
            src.mkdir()
            subprocess.run(["tar", "-xzf", str(tarball), "-C", str(src), "--strip-components=1"], check=True)
            for name, digest, _ in d["PATCH"]:
                subprocess.run(["patch", "-d", str(src), "-p1", "--fuzz=0", "-i", str(OVS / "patches" / name)],
                               check=True, capture_output=True, text=True)
            self.assertIn("s - 2 * ETH_ADDR_LEN - 4);", (src / "lib/lldp/lldpd.c").read_text(encoding="utf-8"))
            upcall = (src / "ofproto/ofproto-dpif-upcall.c").read_text(encoding="utf-8")
            self.assertIn("max_threads", upcall)
            self.assertIn("uint32_t max_threads = MAX(count_cpu_cores() * 4, 16);", upcall)
            self.assertIn("n_handlers_ = MIN(n_handlers_, max_threads);", upcall)
            self.assertIn("n_revalidators_ = MIN(n_revalidators_, max_threads);", upcall)
            self.assertIn("n_handlers_requested = MIN(n_handlers_requested, max_threads);", upcall)
            self.assertIn("n_revalidators_requested = MIN(n_revalidators_requested, max_threads);", upcall)
            spec = (src / "rhel/openvswitch-fedora.spec").read_text(encoding="utf-8")
            self.assertRegex(spec, r"(?m)^Name: openvswitch3\.5$")
            self.assertRegex(spec, r"(?m)^%setup -q -n openvswitch-%\{version\}$")
            self.assertNotIn("%{name}.service", spec)


if __name__ == "__main__":
    unittest.main()
