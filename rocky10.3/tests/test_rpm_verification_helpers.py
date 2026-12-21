#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Static/local tests for the Python verification helpers embedded in hagistack.

These tests extract RPM_SET_TREE_CHECK_PY, REPODATA_CHECK_PY, TAR_CHECK_PY and
EXTERNAL_DEPS_CHECK_PY from rocky10.3/hagistack and run them against synthetic
directories/tar/lock fixtures. They complement the real-gpg/rpm tests that must
run on Linux (tests/test-rpm-signature-real.sh and test-rpm-source.sh).
"""
import gzip
import hashlib
import io
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
HS = HERE.parent / "hagistack"


def extract(name):
    text = HS.read_text(encoding="utf-8")
    m = re.search(r"^" + re.escape(name) + r"='\n(.*?)\n'$", text, re.M | re.S)
    if not m:
        raise AssertionError("helper %s not found in hagistack" % name)
    return m.group(1)


def run_helper(src, *args):
    return subprocess.run([sys.executable, "-I", "-c", src, *map(str, args)],
                          capture_output=True, text=True, timeout=30)


class VerificationHelperTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tree = extract("RPM_SET_TREE_CHECK_PY")
        cls.repomd = extract("REPODATA_CHECK_PY")
        cls.tar = extract("TAR_CHECK_PY")
        cls.extdeps = extract("EXTERNAL_DEPS_CHECK_PY")

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="hs-verify-helpers.")
        self.d = Path(self.tmp.name)
        self.base = self.d / "set"
        self.repo = self.base / "repo"
        self.rd = self.repo / "repodata"
        self.rd.mkdir(parents=True)
        self.rpms = [("a-1-1.noarch.rpm", b"rpm-a"), ("b-1-1.noarch.rpm", b"rpm-b")]
        sums = []
        for name, data in self.rpms:
            (self.repo / name).write_bytes(data)
            sums.append("%s  %s" % (hashlib.sha256(data).hexdigest(), name))
        (self.base / "RPM-SHA256SUMS").write_text("\n".join(sorted(sums)) + "\n")
        self.primary_body()
        self.write_repomd()

    def tearDown(self):
        self.tmp.cleanup()

    def primary_body(self, extra_pkg=False):
        parts = []
        for name, data in self.rpms:
            parts.append(
                '<package><location href="%s"/><checksum type="sha256">%s</checksum></package>'
                % (name, hashlib.sha256(data).hexdigest()))
        if extra_pkg:
            parts.append('<package><location href="extra-1-1.noarch.rpm"/>'
                         '<checksum type="sha256">%s</checksum></package>'
                         % ("0" * 64))
        xml = ('<?xml version="1.0"?><metadata xmlns="http://linux.duke.edu/metadata/common" '
               'packages="%d">%s</metadata>' % (len(parts), "".join(parts))).encode()
        (self.rd / "primary.xml.gz").write_bytes(gzip.compress(xml))

    def write_repomd(self, extra_data=False):
        md = ('<?xml version="1.0"?><repomd xmlns="http://linux.duke.edu/metadata/repo">'
              '<data type="primary"><checksum type="sha256">%s</checksum>'
              '<location href="repodata/primary.xml.gz"/></data>%s</repomd>'
              % (hashlib.sha256((self.rd / "primary.xml.gz").read_bytes()).hexdigest(),
                 '<data type="other"><checksum type="sha256">%s</checksum>'
                 '<location href="repodata/other.xml.gz"/></data>'
                 % ("0" * 64) if extra_data else "")).encode()
        (self.rd / "repomd.xml").write_bytes(md)

    def test_valid_set_and_repodata_pass(self):
        p = run_helper(self.tree, self.base)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout.strip(), "2")
        p = run_helper(self.repomd, self.repo)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout.strip(), "2")

    def test_duplicate_manifest_file_name_is_refused(self):
        line = (self.base / "RPM-SHA256SUMS").read_text().splitlines()[0]
        (self.base / "RPM-SHA256SUMS").write_text(
            (self.base / "RPM-SHA256SUMS").read_text() + line + "\n")
        p = run_helper(self.tree, self.base)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("duplicate", p.stderr.lower())

    def test_unlisted_extra_rpm_is_refused(self):
        (self.repo / "extra-1-1.noarch.rpm").write_bytes(b"extra")
        p = run_helper(self.tree, self.base)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("do not match RPM-SHA256SUMS", p.stderr)

    def test_missing_listed_rpm_is_refused(self):
        (self.repo / "b-1-1.noarch.rpm").unlink()
        p = run_helper(self.tree, self.base)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("do not match RPM-SHA256SUMS", p.stderr)

    def test_symlink_rpm_and_repodata_are_refused(self):
        (self.repo / "link.rpm").symlink_to(self.repo / "a-1-1.noarch.rpm")
        p = run_helper(self.tree, self.base)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("symbolic link", p.stderr)
        (self.repo / "link.rpm").unlink()
        (self.repo / "repodata-link").symlink_to(self.rd)
        p = run_helper(self.repomd, self.repo)
        self.assertNotEqual(p.returncode, 0)

    def test_nonregular_listed_rpm_is_refused(self):
        (self.repo / "b-1-1.noarch.rpm").unlink()
        (self.repo / "b-1-1.noarch.rpm").mkdir()
        p = run_helper(self.tree, self.base)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("not a regular file", p.stderr)

    def test_group_writable_set_file_is_refused(self):
        os.chmod(self.repo / "a-1-1.noarch.rpm", 0o664)
        p = run_helper(self.tree, self.base)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("group/other writable", p.stderr)

    def test_repodata_extra_file_and_extra_listing_are_refused(self):
        (self.rd / "extra.xml.gz").write_bytes(b"x")
        p = run_helper(self.repomd, self.repo)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("does not name", p.stderr)
        (self.rd / "extra.xml.gz").unlink()
        # primary lists a package not present in repo -> metadata check refuses
        self.write_repomd()
        self.primary_body(extra_pkg=False)
        self.write_repomd()
        # add an unlisted repo entry
        (self.repo / "c-1-1.noarch.rpm").write_bytes(b"x")
        p = run_helper(self.repomd, self.repo)
        self.assertNotEqual(p.returncode, 0)

    def test_repomd_asc_is_allowed_but_must_be_regular(self):
        sig = self.rd / "repomd.xml.asc"
        sig.write_text("-----BEGIN PGP SIGNATURE-----\n")
        p = run_helper(self.repomd, self.repo)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout.strip(), "2")
        sig.unlink()
        sig.symlink_to(self.repo / "a-1-1.noarch.rpm")
        p = run_helper(self.repomd, self.repo)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("symbolic link", p.stderr)

    def test_tar_helper_accepts_directories_and_rejects_links_duplicates(self):
        tar = self.d / "set.tar"
        with tarfile.open(tar, "w") as t:
            for dn in ("repo", "repo/repodata"):
                ti = tarfile.TarInfo(dn)
                ti.type = tarfile.DIRTYPE
                t.addfile(ti)
            for name, data in self.rpms:
                ti = tarfile.TarInfo("repo/" + name)
                ti.size = len(data)
                t.addfile(ti, io.BytesIO(data))
            data = (self.base / "RPM-SHA256SUMS").read_bytes()
            ti = tarfile.TarInfo("RPM-SHA256SUMS")
            ti.size = len(data)
            t.addfile(ti, io.BytesIO(data))
            for fn in ("repomd.xml", "primary.xml.gz"):
                data = (self.rd / fn).read_bytes()
                ti = tarfile.TarInfo("repo/repodata/" + fn)
                ti.size = len(data)
                t.addfile(ti, io.BytesIO(data))
        p = run_helper(self.tar, tar)
        self.assertEqual(p.returncode, 0, p.stderr)
        # duplicate member
        with tarfile.open(tar, "w") as t:
            data = (self.base / "RPM-SHA256SUMS").read_bytes()
            for _ in range(2):
                ti = tarfile.TarInfo("RPM-SHA256SUMS")
                ti.size = len(data)
                t.addfile(ti, io.BytesIO(data))
        p = run_helper(self.tar, tar)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("duplicate", p.stderr)
        # symlink member
        with tarfile.open(tar, "w") as t:
            ti = tarfile.TarInfo("repo/evil.rpm")
            ti.type = tarfile.SYMTYPE
            ti.linkname = "/etc/passwd"
            t.addfile(ti)
        p = run_helper(self.tar, tar)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("not a regular file", p.stderr)

    def test_external_deps_helper_verifies_signed_only_hashes_inventory_and_types(self):
        root = self.d / "ext"
        signed = root / "signed"
        signed.mkdir(parents=True)
        r_good = b"rabbitmq-pinned"
        e_good = b"erlang-pinned"
        (signed / "rabbitmq-server-4.4.2-1.el8.noarch.rpm").write_bytes(r_good)
        (signed / "erlang-29.2-1.el10.x86_64.rpm").write_bytes(e_good)
        (signed / "repodata").mkdir()
        (signed / "repodata" / "repomd.xml").write_text("x")
        rsha = hashlib.sha256(r_good).hexdigest()
        esha = hashlib.sha256(e_good).hexdigest()
        lock = self.d / "external-deps.lock"
        lock.write_text(
            "RPM rabbitmq-official rabbitmq-server 0:4.4.2-1.el8 noarch %s %d "
            "https://github.com/rabbitmq/rabbitmq-server/releases/download/v4.4.2/rabbitmq-server-4.4.2-1.el8.noarch.rpm "
            "signed:0A9AF2115F4687BD29803A206B73A36E6026DFCA\n"
            "RPM erlang-official erlang 0:29.2-1.el10 x86_64 %s %d "
            "https://dl.cloudsmith.io/public/rabbitmq-dev/rabbitmq-erlang/rpm/el/10/x86_64/erlang-29.2-1.el10.x86_64.rpm "
            "signed:A16A42516F6A691BC1FF5621E495BB49CC4BBE5B\n"
            % (rsha, len(r_good), esha, len(e_good)))
        p = run_helper(self.extdeps, root, lock)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout.strip(), "signed=2")
        # an unexpected root entry (for example a stale unsigned directory) is refused
        (root / "unsigned").mkdir()
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("unexpected entries", p.stderr)
        (root / "unsigned").rmdir()
        # the runtime's signed-RPM-SHA256SUMS manifest is accepted when it
        # matches the pinned lock exactly and refused when it does not
        sums_file = root / "signed-RPM-SHA256SUMS"
        want_sums = sorted([
            "%s  %s" % (rsha, "rabbitmq-server-4.4.2-1.el8.noarch.rpm"),
            "%s  %s" % (esha, "erlang-29.2-1.el10.x86_64.rpm"),
        ])
        sums_file.write_text("\n".join(want_sums) + "\n")
        p = run_helper(self.extdeps, root, lock)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(p.stdout.strip(), "signed=2")
        sums_file.write_text("\n".join(want_sums[:-1]) + "\n")
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("signed-RPM-SHA256SUMS does not match", p.stderr)
        sums_file.unlink()
        # extra unpinned RPM refused in signed
        (signed / "evil.rpm").write_bytes(b"evil")
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("unpinned", p.stderr)
        (signed / "evil.rpm").unlink()
        # tampered pinned RPM refused
        (signed / "erlang-29.2-1.el10.x86_64.rpm").write_bytes(b"tamperedxx")
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("size mismatch", p.stderr)
        # same size, different bytes -> SHA-256 mismatch
        (signed / "erlang-29.2-1.el10.x86_64.rpm").write_bytes(b"X" * len(e_good))
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("SHA-256 mismatch", p.stderr)
        # symlink refused
        (signed / "erlang-29.2-1.el10.x86_64.rpm").unlink()
        outside = self.d / "outside.rpm"
        outside.write_bytes(e_good)
        (signed / "erlang-29.2-1.el10.x86_64.rpm").symlink_to(outside)
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("symbolic link", p.stderr)
        # a group/other-writable lock is refused
        (signed / "erlang-29.2-1.el10.x86_64.rpm").unlink()
        (signed / "erlang-29.2-1.el10.x86_64.rpm").write_bytes(e_good)
        lock.chmod(0o666)
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("group/other writable", p.stderr)

    def test_external_deps_helper_rejects_unsigned_rdo_and_retired_rabbitmq(self):
        def make_lock(name, extra_line):
            root = self.d / name
            signed = root / "signed"
            signed.mkdir(parents=True)
            (signed / "repodata").mkdir()
            data = b"x"
            sha = hashlib.sha256(data).hexdigest()
            (signed / "rabbitmq-server-1.rpm").write_bytes(data)
            (signed / "erlang-1.rpm").write_bytes(data)
            lock = self.d / (name + ".lock")
            lock.write_text(
                extra_line % (sha, len(data)) +
                "RPM rabbitmq-official rabbitmq-server 0:4.4.2-1.el8 noarch %s %d "
                "https://github.com/rabbitmq/rabbitmq-server/releases/download/v4.4.2/rabbitmq-server-4.4.2-1.el8.noarch.rpm "
                "signed:0A9AF2115F4687BD29803A206B73A36E6026DFCA\n"
                "RPM erlang-official erlang 0:29.2-1.el10 x86_64 %s %d "
                "https://dl.cloudsmith.io/public/rabbitmq-dev/rabbitmq-erlang/rpm/el/10/x86_64/erlang-29.2-1.el10.x86_64.rpm "
                "signed:A16A42516F6A691BC1FF5621E495BB49CC4BBE5B\n"
                % (sha, len(data), sha, len(data)))
            return root, lock
        root, lock = make_lock("rdo-deps", "RPM rdo-deps x 1:1-1 x86_64 %s %d "
                                "https://trunk.rdoproject.org/centos10-master/deps/latest/x.rpm unsigned\n")
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("unsupported or unsigned source", p.stderr)
        root, lock = make_lock("rdo-rabbitmq", "RPM rdo-rabbitmq rabbitmq-server 0:3.13.7-1.el10 x86_64 %s %d "
                               "https://trunk.rdoproject.org/centos10-master/rabbitmq/rabbitmq-server.rpm unsigned\n")
        p = run_helper(self.extdeps, root, lock)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("unsupported or unsigned source", p.stderr)


if __name__ == "__main__":
    unittest.main()
