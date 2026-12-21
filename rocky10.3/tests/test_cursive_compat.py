#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""M-13 static checks for python-cursive cryptography 49 compatibility.

The fix must be the minimal removal of four ECC curve entries that do not
exist in cryptography 49. It must not remove any other verification path or
disable signature checking.
"""
import re
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
DEF = ROOT / "packaging" / "defs" / "python-cursive.toml"
NOTICE = ROOT / "THIRD_PARTY_NOTICES.md"


class CursiveCompatDefinitionTests(unittest.TestCase):
    def setUp(self):
        self.text = DEF.read_text(encoding="utf-8")

    def test_release_and_version_are_bumped_for_the_compatibility_change(self):
        self.assertRegex(self.text, r'(?m)^version = "0\.2\.3"$')
        self.assertRegex(self.text, r'(?m)^release = "4"$')

    def test_only_the_four_removed_binary_sect_curves_are_deleted(self):
        m = re.search(r'(?m)^prep_extra = \[(.*)\]$', self.text)
        self.assertIsNotNone(m, "prep_extra missing")
        line = m.group(1)
        curves = ["SECT571K1", "SECT409K1", "SECT571R1", "SECT409R1"]
        for curve in curves:
            self.assertIn(r"ec\.%s()," % curve, line)
        self.assertEqual(line.count("-e "), 4)
        # NIST curves, RSA, DSA and hash methods are not deleted or weakened.
        for forbidden in ("SECP521R1", "SECP384R1", "RSA", "DSA", "SHA-256",
                          "HASH_METHODS", "return True", "except", "disable"):
            self.assertNotIn(forbidden, line)
        # No wildcard or broad sed pattern.
        self.assertNotIn("*", line)
        self.assertNotIn("d;", line.replace(r'$/d"', ""))

    def test_change_notice_names_the_exact_curve_entries(self):
        self.assertIn("cryptography 49", self.text)
        for curve in ("SECT571K1", "SECT409K1", "SECT571R1", "SECT409R1"):
            self.assertIn(curve, self.text)

    def test_third_party_notice_preserves_nist_rsa_dsa_scope(self):
        text = NOTICE.read_text(encoding="utf-8")
        self.assertIn("four binary SECT ECC curve entries", text)
        for curve in ("SECT571K1", "SECT409K1", "SECT571R1", "SECT409R1"):
            self.assertIn(curve, text)
        self.assertIn("NIST P-384/P-521 curve checks, RSA and DSA paths are unchanged", text)


if __name__ == "__main__":
    unittest.main()
