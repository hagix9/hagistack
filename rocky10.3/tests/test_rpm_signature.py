#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Local mock tests for rocky10.3/rpm_sigcheck.py.

These tests run on macOS/Linux with only Python 3.11+ and use synthetic fake
`gpg` and `rpm` executables in a temporary directory. They test Hagistack's
fail-closed decision logic (unsigned RPM accepted by exit code 0 must still be
refused, invalid/unapproved/revoked keys, digest failures, SHA mismatch, ...).
They do NOT prove Real gpg/RPM cryptographic verification; that needs a Rocky
Linux 10.3 environment with real keys and RPMs and is recorded separately.

Run:  python3 -I rocky10.3/tests/test_rpm_signature.py
"""
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE.parent / "rpm_sigcheck.py"

GPG_FAKE = r"""#!/bin/sh
# Verify that key parsing uses a private --homedir (never the caller's ~/.gnupg).
seen_homedir=0
for a in "$@"; do [ "$a" = "--homedir" ] && seen_homedir=1; done
[ "$seen_homedir" = 1 ] || { echo "fake gpg: missing --homedir" >&2; exit 2; }
case "${FAKE_GPG_MODE:-ok}" in
  fail) echo "gpg: cannot open key" >&2; exit 2 ;;
  multi) printf 'pub:u:255:22:1111111111111111:1700000000:2000000000::u:::scSC::::::23::0:\n'
         printf 'fpr:::::::::AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:\n'
         printf 'pub:u:255:22:2222222222222222:1700000000:2000000000::u:::scSC::::::23::0:\n'
         printf 'fpr:::::::::BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB:\n' ;;
  revoked) printf 'pub:r:255:22:1111111111111111:1700000000:2000000000::r:::scSC::::::23::0:\n'
           printf 'fpr:::::::::AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:\n' ;;
  expired) printf 'pub:u:255:22:1111111111111111:1700000000:1000000000::u:::scSC::::::23::0:\n'
           printf 'fpr:::::::::AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:\n' ;;
  expiredsub) printf 'pub:u:255:22:1111111111111111:1700000000:2000000000::u:::scSC::::::23::0:\n'
              printf 'fpr:::::::::AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:\n'
              printf 'sub:u:255:18:2222222222222222:1700000000:1000000000::::::e::::::23:\n'
              printf 'fpr:::::::::BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB:\n' ;;
  badfpr) printf 'pub:u:255:22:1111111111111111:1700000000:2000000000::u:::scSC::::::23::0:\n'
          printf 'fpr:::::::::CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC:\n' ;;
  *) printf 'pub:u:255:22:1111111111111111:1700000000:2000000000::u:::scSC::::::23::0:\n'
     printf 'fpr:::::::::AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA:\n'
     printf 'sub:u:255:18:2222222222222222:1700000000:2000000000::::::e::::::23:\n'
     printf 'fpr:::::::::BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB:\n' ;;
esac
exit 0
"""

RPM_FAKE = r"""#!/usr/bin/env python3
import json, os, sys
args = sys.argv[1:]
mode_map = {}
if os.environ.get("FAKE_RPM_MODES"):
    mode_map = json.load(open(os.environ["FAKE_RPM_MODES"]))
def mode_for(path):
    return mode_map.get(os.path.basename(path), os.environ.get("FAKE_RPM_MODE", "ok"))
if "--initdb" in args:
    if os.environ.get("FAKE_RPM_INITFAIL") == "1":
        sys.exit(1)
    # dbpath is the argument after --dbpath
    if "--dbpath" in args:
        db = args[args.index("--dbpath") + 1]
        os.makedirs(db, exist_ok=True)
    sys.exit(0)
if "--import" in args:
    if os.environ.get("FAKE_RPM_IMPORTFAIL") == "1":
        sys.exit(1)
    log = os.environ.get("FAKE_RPM_IMPORT_LOG")
    if log:
        with open(log, "a", encoding="utf-8") as fh:
            fh.write(args[args.index("--import") + 1] + "\n")
    sys.exit(0)
rpm = args[-1]
mode = mode_for(rpm)
if "-K" in args and "--nosignature" in args:
    if mode == "digestfail":
        print(rpm + ": digests NOT OK")
        sys.exit(1)
    print(rpm + ": digests OK")
    sys.exit(0)
if "-Kv" in args:
    if mode == "unsigned":
        # Real rpm exits 0 here even though there is no signature line.
        print("Header SHA256 digest: OK")
        print("Payload SHA256 digest: OK")
        sys.exit(0)
    if mode == "invalid":
        print("Header V4 RSA/SHA256 Signature, key ID 2222222222222222: NOT OK")
        print("Header SHA256 digest: OK")
        sys.exit(1)
    if mode == "nokey":
        print("Header V4 RSA/SHA256 Signature, key ID deadbeef: NOKEY")
        print("Header SHA256 digest: OK")
        sys.exit(1)
    if mode == "badkeyok":
        print("Header V4 RSA/SHA256 Signature, key ID 99999999: OK")
        print("Header SHA256 digest: OK")
        sys.exit(0)
    if mode == "ok0x":
        print("Header V4 RSA/SHA256 Signature, key ID 0x2222222222222222: OK")
        print("Header SHA256 digest: OK")
        print("Payload SHA256 digest: OK")
        sys.exit(0)
    if mode == "nosigexit0":
        print("Header SHA256 digest: OK")
        print("Payload SHA256 digest: OK")
        print("Signature, key ID 2222222222222222: NOT OK")
        sys.exit(0)
    print("Header V4 RSA/SHA256 Signature, key ID 2222222222222222: OK")
    print("Header SHA256 digest: OK")
    print("Payload SHA256 digest: OK")
    sys.exit(0)
sys.exit(2)
"""


class SignatureTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix="hs-sig-test.")
        self.d = Path(self.tmp.name)
        self.bin = self.d / "bin"
        self.bin.mkdir()
        for name, text in (("gpg", GPG_FAKE), ("rpm", RPM_FAKE)):
            p = self.bin / name
            p.write_text(text, encoding="utf-8")
            p.chmod(0o755)
        self.key = self.d / "test-key.asc"
        self.key.write_text("synthetic test key material; never a real private key\n", encoding="utf-8")
        self.key_sha = hashlib.sha256(self.key.read_bytes()).hexdigest()
        self.fpr = "A" * 40
        self.keys = self.d / "approved-keys"
        self.write_keys()
        self.rpmdir = self.d / "repo"
        self.rpmdir.mkdir()
        self.rpm = self.rpmdir / "hs-test-1.0-1.noarch.rpm"
        self.rpm.write_bytes(b"synthetic rpm fixture")
        self.sums = self.d / "RPM-SHA256SUMS"
        self.sums.write_text("%s  %s\n" % (hashlib.sha256(self.rpm.read_bytes()).hexdigest(), self.rpm.name))
        self.modes = self.d / "modes.json"
        self.modes.write_text("{}")

    def tearDown(self):
        self.tmp.cleanup()

    def write_keys(self, fpr=None, sha=None, rel="test-key.asc", extra=""):
        self.keys.write_text("# test\n%s %s %s\n%s" % (fpr or self.fpr, sha or self.key_sha, rel, extra))

    def run_sig(self, env_extra=None):
        env = {
            "PATH": str(self.bin) + os.pathsep + os.environ.get("PATH", ""),
            "HOME": str(self.d),
            "FAKE_RPM_MODES": str(self.modes),
        }
        if env_extra:
            env.update(env_extra)
        return subprocess.run(
            [sys.executable, "-I", str(SCRIPT), "--keys-file", str(self.keys),
             "--key-dir", str(self.d), "--rpm-dir", str(self.rpmdir), "--sums", str(self.sums),
             "--gpg-cmd", str(self.bin / "gpg"), "--rpm-cmd", str(self.bin / "rpm")],
            env=env, capture_output=True, text=True, timeout=30)

    def set_mode(self, mode):
        self.modes.write_text(json.dumps({self.rpm.name: mode}))

    def test_signed_rpm_with_approved_key_passes(self):
        self.set_mode("ok")
        p = self.run_sig()
        self.assertEqual(p.returncode, 0, p.stderr + p.stdout)
        self.assertIn("passed", p.stdout)

    def test_unsigned_rpm_is_refused_even_when_rpm_exit_is_zero(self):
        self.set_mode("unsigned")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("no valid OpenPGP signature", p.stderr)

    def test_invalid_signature_is_refused(self):
        self.set_mode("invalid")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("signature", p.stderr.lower())

    def test_nokey_unapproved_signature_is_refused(self):
        self.set_mode("nokey")
        self.assertEqual(self.run_sig().returncode, 1)

    def test_successful_exit_with_unapproved_key_id_is_refused(self):
        self.set_mode("badkeyok")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("unapproved key ID", p.stderr)

    def test_not_ok_line_with_exit_zero_is_refused(self):
        self.set_mode("nosigexit0")
        self.assertEqual(self.run_sig().returncode, 1)

    def test_digest_failure_is_refused(self):
        self.set_mode("digestfail")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("digest", p.stderr.lower())

    def test_key_sha_mismatch_is_refused(self):
        self.write_keys(sha="0" * 64)
        self.set_mode("ok")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("SHA-256 mismatch", p.stderr)

    def test_unapproved_fingerprint_is_refused(self):
        self.write_keys()
        self.set_mode("ok")
        p = self.run_sig({"FAKE_GPG_MODE": "badfpr"})
        self.assertEqual(p.returncode, 1)
        self.assertIn("fingerprint mismatch", p.stderr)

    def test_revoked_and_expired_keys_are_refused(self):
        for mode in ("revoked", "expired", "expiredsub", "multi", "fail"):
            p = self.run_sig({"FAKE_GPG_MODE": mode})
            self.assertEqual(p.returncode, 1, mode)
            self.assertIn("refused", p.stderr, mode)

    def test_0x_prefixed_key_id_is_accepted_when_approved(self):
        self.set_mode("ok0x")
        p = self.run_sig()
        self.assertEqual(p.returncode, 0, p.stderr + p.stdout)

    def test_empty_key_file_fails_closed(self):
        self.keys.write_text("# no approved key yet\n")
        self.set_mode("ok")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("no approved signing keys", p.stderr)

    def test_shipped_key_file_is_empty_and_fails_closed(self):
        shipped = HERE.parent / "rpm-signing-keys"
        self.assertTrue(shipped.is_file(), shipped)
        p = subprocess.run(
            [sys.executable, "-I", str(SCRIPT), "--keys-file", str(shipped),
             "--rpm-dir", str(self.rpmdir), "--sums", str(self.sums),
             "--gpg-cmd", str(self.bin / "gpg"), "--rpm-cmd", str(self.bin / "rpm")],
            capture_output=True, text=True, timeout=30)
        self.assertEqual(p.returncode, 1)
        self.assertIn("no approved signing keys", p.stderr)

    def test_key_path_traversal_and_symlink_escape_are_refused(self):
        self.write_keys(rel="../test-key.asc")
        self.assertEqual(self.run_sig().returncode, 1)
        outside = self.d.parent / "hs-sig-outside.asc"
        outside.write_text("outside")
        link = self.d / "link.asc"
        try:
            link.symlink_to(outside)
        except OSError:
            self.skipTest("symlink unavailable")
        self.write_keys(sha=hashlib.sha256(outside.read_bytes()).hexdigest(), rel="link.asc")
        self.assertEqual(self.run_sig().returncode, 1)
        outside.unlink(missing_ok=True)

    def test_rpm_file_sha_mismatch_is_refused_before_rpm(self):
        self.set_mode("ok")
        self.rpm.write_bytes(b"tampered")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("does not match RPM-SHA256SUMS", p.stderr)

    def test_two_rpms_one_failure_fails_whole_set(self):
        rpm2 = self.rpmdir / "hs-test2-1.0-1.noarch.rpm"
        rpm2.write_bytes(b"synthetic rpm fixture 2")
        lines = sorted(
            "%s  %s" % (hashlib.sha256(p.read_bytes()).hexdigest(), p.name)
            for p in (self.rpm, rpm2))
        self.sums.write_text("\n".join(lines) + "\n")
        self.modes.write_text(json.dumps({self.rpm.name: "ok", rpm2.name: "unsigned"}))
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn(rpm2.name, p.stderr)
        self.assertNotIn(self.rpm.name + ": ", p.stderr)

    def test_key_import_failure_fails_closed(self):
        self.set_mode("ok")
        p = self.run_sig({"FAKE_RPM_IMPORTFAIL": "1"})
        self.assertEqual(p.returncode, 1)
        self.assertIn("could not import approved key", p.stderr)

    def test_duplicate_manifest_entry_is_refused(self):
        self.set_mode("ok")
        line = self.sums.read_text().strip()
        self.sums.write_text(line + "\n" + line + "\n")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("duplicate", p.stderr.lower())

    def test_unlisted_rpm_is_refused(self):
        self.set_mode("ok")
        extra = self.rpmdir / "extra-1.0-1.noarch.rpm"
        extra.write_bytes(b"synthetic extra rpm")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("not listed", p.stderr.lower())

    def test_missing_listed_rpm_is_refused(self):
        self.set_mode("ok")
        self.rpm.unlink()
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("missing", p.stderr.lower())

    def test_symlink_rpm_is_refused(self):
        self.set_mode("ok")
        target = self.d / "outside.rpm"
        target.write_bytes(self.rpm.read_bytes())
        self.rpm.unlink()
        try:
            self.rpm.symlink_to(target)
        except OSError:
            self.skipTest("symlink unavailable")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("symbolic link", p.stderr.lower())

    def test_nonregular_rpm_path_is_refused(self):
        self.set_mode("ok")
        self.rpm.unlink()
        self.rpm.mkdir()
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)

    def test_symlink_manifest_is_refused(self):
        self.set_mode("ok")
        real = self.d / "real-sums"
        real.write_bytes(self.sums.read_bytes())
        self.sums.unlink()
        try:
            self.sums.symlink_to(real)
        except OSError:
            self.skipTest("symlink unavailable")
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("symbolic link", p.stderr.lower())

    def test_duplicate_approved_key_entry_is_refused(self):
        self.set_mode("ok")
        self.write_keys(extra="%s %s %s\n" % (self.fpr, self.key_sha, "test-key.asc"))
        p = self.run_sig()
        self.assertEqual(p.returncode, 1)
        self.assertIn("duplicate", p.stderr.lower())

    def test_group_writable_key_file_is_refused(self):
        self.set_mode("ok")
        old = self.key.stat().st_mode
        self.key.chmod(0o664)
        try:
            p = self.run_sig()
        finally:
            self.key.chmod(old & 0o777)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("group/other writable", p.stderr)

    def test_group_writable_key_directory_is_refused(self):
        self.set_mode("ok")
        old = self.d.stat().st_mode
        self.d.chmod(0o775)
        try:
            p = self.run_sig()
        finally:
            self.d.chmod(old & 0o777)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("key directory is group/other writable", p.stderr)

    def test_group_writable_manifest_is_refused(self):
        self.set_mode("ok")
        old = self.sums.stat().st_mode
        self.sums.chmod(0o664)
        try:
            p = self.run_sig()
        finally:
            self.sums.chmod(old & 0o777)
        self.assertNotEqual(p.returncode, 0)
        self.assertIn("group/other writable", p.stderr)


    def test_key_import_uses_private_verified_copy(self):
        self.set_mode("ok")
        log = self.d / "import.log"
        p = self.run_sig({"FAKE_RPM_IMPORT_LOG": str(log)})
        self.assertEqual(p.returncode, 0, p.stderr + p.stdout)
        imported = Path(log.read_text().strip())
        self.assertNotEqual(imported, self.key)
        self.assertNotIn(str(self.d), str(imported.parent))
        self.assertFalse(imported.exists())

if __name__ == "__main__":
    unittest.main()
