#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Fail-closed RPM signature verification for Hagistack RPM sets.

This is the verification half of Phase P2-R1-D. It is deliberately small and
stdlib-only so it can run on a bare Rocky Linux node.

A set is accepted only when *all* of these hold:

* the approved-key file has at least one trusted primary-key entry;
* every entry names a regular file inside this tree, its SHA-256 matches the
  pinned SHA-256, and its OpenPGP primary fingerprint (read with gpg
  --show-keys) matches the pinned fingerprint; revoked or expired keys are
  refused;
* RPM internal digests are verified separately with
  `rpm -K --nosignature` (this is NOT treated as a signature check);
* the package carries a real OpenPGP signature tag and `rpm -Kv` against an
  isolated temporary rpmdb that contains ONLY the approved keys reports every
  signature and digest OK, including a key ID belonging to an approved key;
* when `--repomd-repo` is given, repodata/repomd.xml.asc is a valid SHA-256
  OpenPGP detached signature of the exact repodata/repomd.xml bytes, made by
  one of the same approved keys.

`rpm -K` armed with `--nosignature` (and even plain `rpm -K`) exits 0 for an
unsigned package: its exit status alone is never accepted. The signature lines
and the explicit digest check are parsed.

The file format of the approved-key file is one entry per non-comment line:

    FPR SHA256 KEYFILE

FPR is the 40-hex primary fingerprint (case-insensitive), SHA256 is the
lower-case SHA-256 of KEYFILE, and KEYFILE is relative to the keys file's
directory (no absolute path, no '..').

Exit status: 0 every RPM passed; 1 verification refused or failed; 2 usage or
internal setup error.
"""
import argparse
import hashlib
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

SHA_RE = re.compile(r"^[0-9a-f]{64}$")
FPR_RE = re.compile(r"^[0-9A-Fa-f]{40}$")
SUMS_RE = re.compile(r"^([0-9a-f]{64})  ([A-Za-z0-9_][A-Za-z0-9_.+~^%-]*\.rpm)$")


def lstat_regular(path, what):
    """Require a regular, non-symlink file that is not group/other writable."""
    try:
        st = os.lstat(str(path))
    except OSError as e:
        raise ValueError("%s: %s" % (what, e))
    if stat.S_ISLNK(st.st_mode):
        raise ValueError("%s is a symbolic link" % what)
    if not stat.S_ISREG(st.st_mode):
        raise ValueError("%s is not a regular file" % what)
    if st.st_mode & 0o022:
        raise ValueError("%s is group/other writable" % what)
    return st


def lstat_dir(path, what):
    try:
        st = os.lstat(str(path))
    except OSError as e:
        raise ValueError("%s: %s" % (what, e))
    if stat.S_ISLNK(st.st_mode):
        raise ValueError("%s is a symbolic link" % what)
    if not stat.S_ISDIR(st.st_mode):
        raise ValueError("%s is not a directory" % what)
    if st.st_mode & 0o022:
        raise ValueError("%s is group/other writable" % what)
    return st


def read_regular_bytes(path, what):
    """Read one regular, non-symlink file from one opened descriptor.

    The lstat/open/fstat identity check and the no-follow flag ensure the
    bytes read are those of the checked file, not a link or a replaced inode.
    """
    st = lstat_regular(path, what)
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
    try:
        fd = os.open(str(path), flags)
    except OSError as e:
        raise ValueError("cannot open %s: %s" % (what, e))
    try:
        st2 = os.fstat(fd)
        if not stat.S_ISREG(st2.st_mode):
            raise ValueError("%s is not a regular file" % what)
        if (st.st_dev, st.st_ino) != (st2.st_dev, st2.st_ino):
            raise ValueError("%s changed while opening" % what)
        with os.fdopen(fd, "rb", closefd=False) as f:
            data = f.read()
    except OSError as e:
        raise ValueError("cannot read %s: %s" % (what, e))
    finally:
        os.close(fd)
    return data


def sha256_file(path, limit=None):
    """SHA-256 of a regular file, opened without following a symlink."""
    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0)
    try:
        fd = os.open(str(path), flags)
    except OSError as e:
        raise ValueError("cannot open regular file %s: %s" % (path, e))
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise ValueError("%s is not a regular file" % path)
        h = hashlib.sha256()
        left = limit
        with os.fdopen(fd, "rb", closefd=False) as f:
            while True:
                if left is not None and left <= 0:
                    break
                chunk = f.read(1 << 20 if left is None else min(1 << 20, left))
                if not chunk:
                    break
                h.update(chunk)
                if left is not None:
                    left -= len(chunk)
        return h.hexdigest()
    finally:
        os.close(fd)


def read_keys_file(path):
    """Return parsed entries; raises ValueError on any malformed line."""
    entries = []
    raw = read_regular_bytes(path, "approved-key file %s" % path)
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as e:
        raise ValueError("approved-key file %s is not UTF-8: %s" % (path, e))
    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        fields = line.split()
        if len(fields) != 3:
            raise ValueError("%s:%d: expected 'FPR SHA256 KEYFILE'" % (path, n))
        fpr, digest, rel = fields
        if not FPR_RE.match(fpr):
            raise ValueError("%s:%d: fingerprint is not 40 hex digits" % (path, n))
        if not SHA_RE.match(digest):
            raise ValueError("%s:%d: key file SHA-256 is not 64 lower-case hex" % (path, n))
        if not rel or rel.startswith("/") or ".." in rel.split("/") or "\\" in rel:
            raise ValueError("%s:%d: unsafe key file path" % (path, n))
        entries.append((n, fpr.upper(), digest, rel))
    if not entries:
        raise ValueError("%s: no approved signing keys are configured" % path)
    return entries


def gpg_key_info(gpg_cmd, keyfile):
    """Return (primary_fpr, [key ids], problem-or-None) using gpg colons.

    Use an isolated throwaway GNUPGHOME so key parsing never depends on a
    user's keyring, a missing ~/.gnupg, or writes into the caller's HOME.
    """
    gpg_home = tempfile.mkdtemp(prefix="hagistack-gpghome.")
    try:
        os.chmod(gpg_home, 0o700)
        try:
            p = subprocess.run(
                [gpg_cmd, "--homedir", gpg_home, "--batch", "--no-tty", "--no-options",
                 "--with-colons", "--show-keys", "--", str(keyfile)],
                capture_output=True, text=True, timeout=30,
            )
        except FileNotFoundError:
            return None, [], "gpg is not installed; cannot verify approved key fingerprints"
        except Exception as e:
            return None, [], "gpg failed: %s" % e
    finally:
        shutil.rmtree(gpg_home, ignore_errors=True)
    if p.returncode != 0:
        return None, [], "gpg could not read the key file (exit %d)" % p.returncode
    primary = None
    ids = []
    pub_count = 0
    expect_fpr = False
    now = int(time.time())
    for line in p.stdout.splitlines():
        fields = line.split(":")
        if not fields:
            continue
        typ = fields[0]
        if typ == "pub":
            pub_count += 1
            if pub_count > 1:
                return None, [], "key file contains more than one primary key"
            validity = fields[1] if len(fields) > 1 else ""
            if any(c in validity for c in ("r", "e", "i", "d")):
                return None, [], "approved signing key is revoked, expired, invalid or disabled"
            expires = fields[6] if len(fields) > 6 else ""
            if expires and expires.isdigit() and int(expires) <= now:
                return None, [], "approved signing key is expired"
            if len(fields) > 4 and fields[4]:
                ids.append(fields[4].upper())
            expect_fpr = True
        elif typ == "sub":
            validity = fields[1] if len(fields) > 1 else ""
            if any(c in validity for c in ("r", "e", "i", "d")):
                return None, [], "approved signing subkey is revoked, expired, invalid or disabled"
            expires = fields[6] if len(fields) > 6 else ""
            if expires and expires.isdigit() and int(expires) <= now:
                return None, [], "approved signing subkey is expired"
            if len(fields) > 4 and fields[4]:
                ids.append(fields[4].upper())
        elif typ == "fpr":
            if expect_fpr and primary is None:
                primary = (fields[9] if len(fields) > 9 else "").upper()
                expect_fpr = False
    if pub_count != 1 or not primary:
        return None, [], "key file does not contain exactly one OpenPGP primary key"
    if not ids:
        return None, [], "gpg did not report any key id"
    return primary, ids, None


def load_and_verify_keys(keys_file, key_dir, gpg_cmd, verified_dir):
    entries = read_keys_file(keys_file)
    keys = []
    approved_ids = []
    seen_fpr = set()
    seen_rel = set()
    lstat_dir(key_dir, "key directory")
    lstat_dir(verified_dir, "verified-key directory")
    for lineno, want_fpr, want_sha, rel in entries:
        if want_fpr in seen_fpr:
            raise ValueError("duplicate approved fingerprint for %s (entry %d)" % (rel, lineno))
        if rel in seen_rel:
            raise ValueError("duplicate approved key file %s (entry %d)" % (rel, lineno))
        seen_fpr.add(want_fpr); seen_rel.add(rel)
        kp = (Path(key_dir) / rel)
        # Reject a symlink or group/other-writable component below key_dir.
        cur = Path(key_dir)
        parts = Path(rel).parts
        for idx, part in enumerate(parts):
            cur = cur / part
            try:
                cst = os.lstat(cur)
            except OSError:
                raise ValueError("approved key file is missing: %s (entry %d)" % (rel, lineno))
            if stat.S_ISLNK(cst.st_mode):
                raise ValueError("approved key path contains a symbolic link: %s" % rel)
            if idx < len(parts) - 1:
                if not stat.S_ISDIR(cst.st_mode):
                    raise ValueError("approved key path component is not a directory: %s" % rel)
            else:
                if not stat.S_ISREG(cst.st_mode):
                    raise ValueError("approved key file is not a regular file inside the tree: %s" % rel)
            if cst.st_mode & 0o022:
                raise ValueError("approved key path is group/other writable: %s" % rel)
        # Read one verified byte image, then import only our private copy.
        data = read_regular_bytes(kp, "approved key file %s" % rel)
        got_sha = hashlib.sha256(data).hexdigest()
        if got_sha != want_sha:
            raise ValueError("approved key file SHA-256 mismatch: %s" % rel)
        copy_path = Path(verified_dir) / ("key-%d.asc" % lineno)
        cfd = os.open(str(copy_path), os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                      getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0), 0o600)
        try:
            with os.fdopen(cfd, "wb", closefd=False) as cf:
                cf.write(data)
        finally:
            os.close(cfd)
        if hashlib.sha256(read_regular_bytes(copy_path, "verified key copy")).hexdigest() != want_sha:
            raise ValueError("verified key copy SHA-256 mismatch for %s" % rel)
        fpr, ids, problem = gpg_key_info(gpg_cmd, copy_path)
        if problem:
            raise ValueError("%s: %s" % (rel, problem))
        if fpr != want_fpr:
            raise ValueError("approved key fingerprint mismatch for %s" % rel)
        keys.append((fpr, copy_path))
        approved_ids.extend(ids)
    if not keys:
        raise ValueError("no approved signing keys are configured")
    # Deduplicate key ids, keep full 16-hex ids for suffix comparison.
    ids = []
    for i in approved_ids:
        i = i.upper()
        if i not in ids:
            ids.append(i)
    return keys, ids


def key_id_approved(reported, approved_ids):
    """rpm prints a 8- or 16-hex key id; accept a suffix of an approved id."""
    r = re.sub(r"^0x", "", reported.strip()).upper()
    if not re.match(r"^[0-9A-F]{8,16}$", r):
        return False
    for i in approved_ids:
        i = i.upper()
        if len(i) >= len(r) and i.endswith(r):
            return True
    return False


def verify_rpm(rpm_cmd, db_dir, rpm_path, approved_ids, expected_sha):
    """Return None on success, or a reason string on refusal."""
    rpm_path = str(rpm_path)
    try:
        lstat_regular(rpm_path, "RPM file %s" % Path(rpm_path).name)
        if sha256_file(rpm_path) != expected_sha:
            return "RPM file changed before verification"
    except ValueError as e:
        return str(e)
    # 1. Internal digests, explicitly without signature handling.
    try:
        p = subprocess.run(
            [rpm_cmd, "-K", "--nosignature", "--", rpm_path],
            capture_output=True, text=True, timeout=120,
        )
    except Exception as e:
        return "rpm digest check could not run: %s" % e
    out = (p.stdout or "") + (p.stderr or "")
    if p.returncode != 0 or not re.search(r"(?i)\bdigests\s+OK\b", out) or re.search(r"(?i)NOT\s+OK", out):
        return "RPM internal digest verification failed"
    # 2. Cryptographic signature check against the isolated approved-key rpmdb.
    try:
        p = subprocess.run(
            [rpm_cmd, "--dbpath", str(db_dir), "-Kv", "--", rpm_path],
            capture_output=True, text=True, timeout=120,
        )
    except Exception as e:
        return "rpm signature check could not run: %s" % e
    out = (p.stdout or "") + (p.stderr or "")
    # The output repeats the RPM path; a directory name containing a word such
    # as "missing" or "bad" must not be mistaken for an rpm verification error.
    out = out.replace(rpm_path, "<rpm>")
    bad_re = re.compile(r"(?i)(NOT\s+OK|\bNOKEY\b|\bNOTTRUSTED\b|\bMISSING\b|\bBAD\b|\bNOTFOUND\b)")
    if p.returncode != 0:
        return "rpm signature check failed (exit %d)%s" % (
            p.returncode, (": " + out.strip().splitlines()[-1]) if out.strip() else "")
    if bad_re.search(out):
        return "rpm signature verification reported an invalid or unapproved signature"
    sig_ok = False
    sig_re = re.compile(r"(?i)Signature.*key ID\s+(?:0x)?([0-9A-Fa-f]{8,16})\s*:\s*OK\s*$")
    digest_ok = False
    for line in out.splitlines():
        m = sig_re.search(line.strip())
        if m:
            if not key_id_approved(m.group(1), approved_ids):
                return "RPM is signed by an unapproved key ID"
            sig_ok = True
        if re.search(r"(?i)\bdigest:\s*OK\s*$", line.strip()):
            digest_ok = True
    if not sig_ok:
        return "RPM has no valid OpenPGP signature (unsigned RPMs are refused)"
    if not digest_ok:
        return "rpm signature output did not confirm package digests"
    try:
        lstat_regular(rpm_path, "RPM file %s" % Path(rpm_path).name)
        if sha256_file(rpm_path) != expected_sha:
            return "RPM file changed during verification"
    except ValueError as e:
        return str(e)
    return None


def prepare_isolated_rpmdb_dir(db_dir):
    """On SELinux-enforcing hosts give the isolated rpmdb directory the rpm
    database type so the rpm domain may create its lock and sqlite files.

    /tmp inherits user_tmp_t, which rpm_t may not write on Rocky 10. When
    SELinux is not present or is permissive this is a no-op; if SELinux is
    enforcing and the label cannot be set, verification fails closed.
    """
    enforce = Path("/sys/fs/selinux/enforce")
    if not enforce.exists():
        return None
    try:
        enforcing = enforce.read_text(encoding="ascii").strip() == "1"
    except OSError as e:
        return "cannot read SELinux enforcing state: %s" % e
    if not enforcing:
        return None
    chcon = shutil.which("chcon")
    if not chcon:
        return "SELinux is enforcing but chcon is not installed; cannot label the isolated rpmdb directory"
    try:
        p = subprocess.run([chcon, "-t", "rpm_var_lib_t", str(db_dir)],
                           capture_output=True, text=True, timeout=30)
    except Exception as e:
        return "could not run chcon for the isolated rpmdb directory: %s" % e
    if p.returncode != 0:
        return "could not label the isolated rpmdb directory for SELinux: %s" % (
            (p.stderr or p.stdout).strip() or ("chcon exit %d" % p.returncode))
    return None


def import_keys(rpm_cmd, db_dir, keys):
    p = subprocess.run([rpm_cmd, "--dbpath", str(db_dir), "--initdb"], capture_output=True, text=True, timeout=120)
    # --initdb may return 0 even if the empty db exists; a non-zero here is fatal.
    if p.returncode != 0:
        return "could not initialise isolated rpm keyring: %s" % (p.stderr or p.stdout).strip()
    for _fpr, kp in keys:
        p = subprocess.run([rpm_cmd, "--dbpath", str(db_dir), "--import", str(kp)],
                           capture_output=True, text=True, timeout=120)
        if p.returncode != 0:
            return "could not import approved key %s: %s" % (kp.name, (p.stderr or p.stdout).strip())
    return None


def read_sums(path, rpm_dir):
    items = []
    lstat_regular(path, "RPM-SHA256SUMS %s" % path)
    lstat_dir(rpm_dir, "RPM directory %s" % rpm_dir)
    try:
        lines = Path(path).read_text(encoding="utf-8").splitlines()
    except OSError as e:
        raise ValueError("cannot read %s: %s" % (path, e))
    seen = set()
    for n, line in enumerate(lines, 1):
        if not line:
            raise ValueError("%s:%d: empty RPM-SHA256SUMS line" % (path, n))
        m = SUMS_RE.match(line)
        if not m:
            raise ValueError("%s:%d: malformed RPM-SHA256SUMS line" % (path, n))
        digest, name = m.groups()
        if name in seen:
            raise ValueError("%s:%d: duplicate RPM file name: %s" % (path, n, name))
        seen.add(name)
        p = Path(rpm_dir) / name
        if not os.path.lexists(p):
            raise ValueError("listed RPM is missing: %s" % name)
        lstat_regular(p, "listed RPM %s" % name)
        got = sha256_file(p)
        if got != digest:
            raise ValueError("RPM file does not match RPM-SHA256SUMS: %s" % name)
        items.append((name, p, digest))
    if not items:
        raise ValueError("%s lists no RPMs" % path)
    entries = set(os.listdir(rpm_dir))
    allowed_extra = set()
    if "repodata" in entries:
        lstat_dir(Path(rpm_dir) / "repodata", "repo/repodata")
        allowed_extra.add("repodata")
    extra_rpms = sorted(x for x in entries - seen - allowed_extra if x.endswith(".rpm"))
    if extra_rpms:
        raise ValueError("RPMs not listed in RPM-SHA256SUMS: %s" % ", ".join(extra_rpms[:8]))
    other = sorted(entries - seen - allowed_extra - set(extra_rpms))
    if other:
        raise ValueError("unexpected entries in RPM directory: %s" % ", ".join(other[:8]))
    missing = sorted(seen - entries)
    if missing:
        raise ValueError("listed RPMs missing from directory: %s" % ", ".join(missing[:8]))
    return items



def verify_repomd_signature(repo_dir, keys, approved_ids, gpg_cmd):
    """Verify repodata/repomd.xml.asc with the isolated approved keyring."""
    repo = Path(repo_dir)
    lstat_dir(repo, "repo directory %s" % repo)
    rd = repo / "repodata"
    lstat_dir(rd, "repodata directory")
    try:
        data = read_regular_bytes(rd / "repomd.xml", "repodata/repomd.xml")
        sig = read_regular_bytes(rd / "repomd.xml.asc", "repodata/repomd.xml.asc")
    except ValueError as e:
        return str(e)
    # Require exactly one armored OpenPGP signature block and no trailing
    # garbage: gpg ignores data after the armor END line, so a tampered or
    # appended file must not pass as if unmodified.
    try:
        sig_text = sig.decode("ascii")
    except UnicodeDecodeError:
        return "repodata/repomd.xml.asc is not ASCII-armored OpenPGP"
    stripped = sig_text.rstrip()
    if (not stripped.startswith("-----BEGIN PGP SIGNATURE-----")
            or not stripped.endswith("-----END PGP SIGNATURE-----")
            or stripped.count("-----BEGIN PGP SIGNATURE-----") != 1
            or stripped.count("-----END PGP SIGNATURE-----") != 1):
        return "repodata/repomd.xml.asc is not a single armored OpenPGP signature block"
    gpg_home = tempfile.mkdtemp(prefix="hagistack-repomd-gpg.")
    tmp = tempfile.mkdtemp(prefix="hagistack-repomd.")
    try:
        os.chmod(gpg_home, 0o700)
        os.chmod(tmp, 0o700)
        data_file = os.path.join(tmp, "repomd.xml")
        sig_file = os.path.join(tmp, "repomd.xml.asc")
        for path, content in ((data_file, data), (sig_file, sig)):
            fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL |
                         getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_CLOEXEC", 0), 0o600)
            try:
                with os.fdopen(fd, "wb", closefd=False) as f:
                    f.write(content)
            finally:
                os.close(fd)
        for _fpr, kp in keys:
            p = subprocess.run(
                [gpg_cmd, "--homedir", gpg_home, "--batch", "--no-tty", "--import", str(kp)],
                capture_output=True, text=True, timeout=60,
            )
            if p.returncode != 0:
                return "could not import an approved key into the repomd check keyring: %s" % (
                    (p.stderr or p.stdout).strip())
        p = subprocess.run(
            [gpg_cmd, "--homedir", gpg_home, "--batch", "--no-tty", "--status-fd=1",
             "--verify", sig_file, data_file],
            capture_output=True, text=True, timeout=60,
        )
        status = p.stdout or ""
        bad = ("BADSIG", "NO_PUBKEY", "ERRSIG", "EXPKEYSIG", "REVKEYSIG",
               "KEYEXPIRED", "SIGEXPIRED")
        if p.returncode != 0 or any(("[GNUPG:] " + b) in status for b in bad):
            return "repomd.xml signature is invalid, expired or by an unapproved key"
        valid = []
        goods = []
        hashes = []
        for line in status.splitlines():
            if line.startswith("[GNUPG:] VALIDSIG "):
                parts = line.split()
                if len(parts) >= 12:
                    fpr = parts[2].upper()
                    hash_algo = parts[9]
                    primary = parts[11].upper()
                    valid.append((fpr, primary))
                    hashes.append(hash_algo)
            elif line.startswith("[GNUPG:] GOODSIG "):
                parts = line.split()
                if len(parts) >= 3:
                    goods.append(parts[2])
        if not valid or not goods:
            return "repomd.xml signature has no valid signature packet"
        if not any(key_id_approved(g, approved_ids) for g in goods):
            return "repomd.xml is signed by an unapproved key ID"
        approved_primaries = {fpr.upper() for fpr, _kp in keys}
        if not any((primary in approved_primaries) or (fpr in approved_primaries)
                   for fpr, primary in valid):
            return "repomd.xml is signed by an unapproved key"
        if any(h != "8" for h in hashes):
            return "repomd.xml signature is not SHA-256"
        return None
    except Exception as e:
        return "repomd.xml signature verification could not run: %s" % e
    finally:
        shutil.rmtree(gpg_home, ignore_errors=True)
        shutil.rmtree(tmp, ignore_errors=True)

def main(argv=None):
    ap = argparse.ArgumentParser(description="Fail-closed RPM signature verifier")
    ap.add_argument("--keys-file", required=True)
    ap.add_argument("--key-dir", default=None)
    ap.add_argument("--rpm-dir", required=True)
    ap.add_argument("--sums", required=True)
    ap.add_argument("--gpg-cmd", default="gpg")
    ap.add_argument("--rpm-cmd", default="rpm")
    ap.add_argument("--repomd-repo", default=None,
                    help="also verify repodata/repomd.xml.asc in this repo directory")
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args(argv)
    key_dir = args.key_dir or str(Path(args.keys_file).resolve().parent)
    try:
        items = read_sums(args.sums, args.rpm_dir)
    except ValueError as e:
        print("rpm signature check refused: %s" % e, file=sys.stderr)
        return 1
    tmp = None
    key_tmp = None
    try:
        tmp = tempfile.mkdtemp(prefix="hagistack-rpmkeys.")
        key_tmp = tempfile.mkdtemp(prefix="hagistack-keycopies.")
        os.chmod(tmp, 0o700)
        os.chmod(key_tmp, 0o700)
        problem = prepare_isolated_rpmdb_dir(tmp)
        if problem:
            print("rpm signature check refused: %s" % problem, file=sys.stderr)
            return 1
        keys, approved_ids = load_and_verify_keys(args.keys_file, key_dir, args.gpg_cmd, key_tmp)
        problem = import_keys(args.rpm_cmd, tmp, keys)
        if problem:
            print("rpm signature check refused: %s" % problem, file=sys.stderr)
            return 1
        failures = []
        for name, p, digest in items:
            problem = verify_rpm(args.rpm_cmd, tmp, p, approved_ids, digest)
            if problem:
                failures.append("%s: %s" % (name, problem))
        if failures:
            for f in failures[:20]:
                print("rpm signature check FAILED: %s" % f, file=sys.stderr)
            if len(failures) > 20:
                print("... and %d more" % (len(failures) - 20), file=sys.stderr)
            return 1
        if args.repomd_repo is not None:
            problem = verify_repomd_signature(args.repomd_repo, keys, approved_ids, args.gpg_cmd)
            if problem:
                print("repomd signature check refused: %s" % problem, file=sys.stderr)
                return 1
        if not args.quiet:
            extra = ", repomd.xml.asc signature verified" if args.repomd_repo is not None else ""
            print("RPM signature check passed: %d RPMs, %d approved key(s)%s" % (len(items), len(keys), extra))
        return 0
    except ValueError as e:
        print("rpm signature check refused: %s" % e, file=sys.stderr)
        return 1
    finally:
        if tmp:
            shutil.rmtree(tmp, ignore_errors=True)
        if key_tmp:
            shutil.rmtree(key_tmp, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
