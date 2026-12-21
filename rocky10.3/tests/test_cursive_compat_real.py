#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""M-13 real cryptographic regression tests for patched python-cursive.

Run on Rocky Linux 10.3 after installing the built python3-cursive RPM
(cryptography 49). If cursive is not installed the script prints SKIP and
returns 0 so a plain checkout can run tests; on the acceptance VM the package
is installed and all checks must run.
"""
import base64
import importlib.util
import sys
import unittest
from unittest import mock

if importlib.util.find_spec("cursive") is None:
    print("SKIP: python3-cursive is not installed on this host")
    sys.exit(0)

# Import must succeed on cryptography 49; failure is a real test failure.
from cryptography.hazmat.primitives import hashes  # noqa: E402
from cryptography.hazmat.primitives.asymmetric import ec, padding, rsa  # noqa: E402
from cursive import exception as cursive_exception  # noqa: E402
from cursive import signature_utils  # noqa: E402


class FakeCertificate:
    def __init__(self, public_key):
        self._public_key = public_key

    def public_key(self):
        return self._public_key


class CursiveCompatRealTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.rsa_private = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        cls.rsa_public = cls.rsa_private.public_key()
        cls.ec_private = ec.generate_private_key(ec.SECP384R1())
        cls.ec_public = cls.ec_private.public_key()

    def _verifier(self, cert, hash_name, signature_b64, key_type):
        with mock.patch.object(signature_utils, "get_certificate", return_value=cert):
            return signature_utils.get_verifier(
                None, "synthetic-cert-uuid", hash_name, signature_b64, key_type)

    def test_cryptography_49_import_works_and_only_supported_curves_remain(self):
        names = {curve.name for curve in signature_utils.ECC_CURVES}
        self.assertEqual(names, {"secp521r1", "secp384r1"})
        registered = set(signature_utils.SignatureKeyType.REGISTERED_TYPES)
        for removed in ("ECC_SECT571K1", "ECC_SECT409K1", "ECC_SECT571R1", "ECC_SECT409R1"):
            self.assertNotIn(removed, registered)
        for kept in ("RSA-PSS", "DSA", "ECC_SECP384R1", "ECC_SECP521R1"):
            self.assertIn(kept, registered)

    def test_rsa_pss_valid_signature_verifies(self):
        data = b"synthetic image payload"
        sig = self.rsa_private.sign(
            data,
            padding.PSS(mgf=padding.MGF1(hashes.SHA256()), salt_length=padding.PSS.MAX_LENGTH),
            hashes.SHA256())
        b64 = base64.b64encode(sig).decode("ascii")
        cert = FakeCertificate(self.rsa_public)
        verifier = self._verifier(cert, "SHA-256", b64, "RSA-PSS")
        verifier.update(data)
        verifier.verify()  # must not raise

    def test_rsa_pss_tampered_payload_and_invalid_signature_fail(self):
        data = b"synthetic image payload"
        sig = self.rsa_private.sign(
            data,
            padding.PSS(mgf=padding.MGF1(hashes.SHA256()), salt_length=padding.PSS.MAX_LENGTH),
            hashes.SHA256())
        b64 = base64.b64encode(sig).decode("ascii")
        cert = FakeCertificate(self.rsa_public)
        verifier = self._verifier(cert, "SHA-256", b64, "RSA-PSS")
        verifier.update(b"synthetic image payload tampered")
        with self.assertRaises(Exception):
            verifier.verify()
        bad_sig = bytearray(sig)
        bad_sig[-1] ^= 0x01
        verifier = self._verifier(
            cert, "SHA-256", base64.b64encode(bytes(bad_sig)).decode("ascii"), "RSA-PSS")
        verifier.update(data)
        with self.assertRaises(Exception):
            verifier.verify()

    def test_ecdsa_p384_valid_and_tampered_signature(self):
        data = b"synthetic ecc image payload"
        sig = self.ec_private.sign(data, ec.ECDSA(hashes.SHA384()))
        b64 = base64.b64encode(sig).decode("ascii")
        cert = FakeCertificate(self.ec_public)
        verifier = self._verifier(cert, "SHA-384", b64, "ECC_SECP384R1")
        verifier.update(data)
        verifier.verify()  # must not raise
        verifier = self._verifier(cert, "SHA-384", b64, "ECC_SECP384R1")
        verifier.update(b"tampered")
        with self.assertRaises(Exception):
            verifier.verify()

    def test_removed_sect_curve_type_is_explicitly_rejected(self):
        cert = FakeCertificate(self.ec_public)
        with self.assertRaises(cursive_exception.SignatureVerificationError) as ctx:
            self._verifier(cert, "SHA-384", base64.b64encode(b"x").decode("ascii"),
                           "ECC_SECT571K1")
        self.assertIn("Invalid signature key type", str(ctx.exception))

    def test_unsupported_hash_method_is_explicitly_rejected(self):
        cert = FakeCertificate(self.rsa_public)
        with self.assertRaises(cursive_exception.SignatureVerificationError) as ctx:
            self._verifier(cert, "MD5", base64.b64encode(b"x").decode("ascii"), "RSA-PSS")
        self.assertIn("Invalid signature hash method", str(ctx.exception))

    def test_invalid_base64_signature_is_explicitly_rejected(self):
        cert = FakeCertificate(self.rsa_public)
        with self.assertRaises(cursive_exception.SignatureVerificationError):
            self._verifier(cert, "SHA-256", "not-base64!!!", "RSA-PSS")

    def test_mismatched_key_type_against_certificate_is_rejected(self):
        cert = FakeCertificate(self.rsa_public)
        with self.assertRaises(cursive_exception.SignatureVerificationError):
            self._verifier(cert, "SHA-256", base64.b64encode(b"x").decode("ascii"),
                           "ECC_SECP384R1")

    def test_should_create_verifier_requires_all_signature_properties(self):
        props = {
            "img_signature_certificate_uuid": "u",
            "img_signature_hash_method": "SHA-256",
            "img_signature": "c2ln",
            "img_signature_key_type": "RSA-PSS",
        }
        self.assertTrue(signature_utils.should_create_verifier(props))
        for key in list(props):
            missing = dict(props)
            missing.pop(key)
            self.assertFalse(signature_utils.should_create_verifier(missing))


if __name__ == "__main__":
    unittest.main()
