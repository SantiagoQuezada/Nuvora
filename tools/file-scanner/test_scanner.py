"""Synthetic fixtures only. EICAR is the standard harmless antivirus test string."""
import base64
import hashlib
import io
import unittest
import os
from unittest.mock import patch

from PIL import Image
import pikepdf
from scanner import inspect, validate_structure, clamav


def image():
    result = io.BytesIO()
    Image.new("RGB", (384, 384), "navy").save(result, format="PNG")
    return result.getvalue()


def pdf(active=False):
    result = io.BytesIO()
    target = pikepdf.Pdf.new()
    target.add_blank_page(page_size=(200, 200))
    if active:
        target.Root.OpenAction = pikepdf.Dictionary(S=pikepdf.Name("/JavaScript"), JS="app.alert('test')")
    target.save(result)
    return result.getvalue()


class StructureTests(unittest.TestCase):
    def test_valid_files(self):
        self.assertTrue(validate_structure(image(), "image/png"))
        self.assertTrue(validate_structure(pdf(), "application/pdf"))

    def test_bad_or_active_file(self):
        self.assertFalse(validate_structure(image(), "image/jpeg"))
        self.assertFalse(validate_structure(pdf(active=True), "application/pdf"))
        with self.assertRaises(Exception):
            validate_structure(image()[:20], "image/png")

    def test_missing_engine_and_wrong_fingerprint(self):
        data = image()
        with patch("scanner.clamav", side_effect=OSError):
            self.assertEqual(inspect(data, "image/png", hashlib.sha256(data).hexdigest())[0], "unavailable")
        self.assertEqual(inspect(data, "image/png", "0" * 64)[0], "rejected")


@unittest.skipUnless(os.getenv("RUN_CLAMAV_TESTS") == "1", "Requires isolated real ClamAV daemon")
class RealScannerTests(unittest.TestCase):
    def test_real_clamav(self):
        eicar = base64.b64decode(
            "WDVPIVAlQEFQWzRcUFpYNTQoUF4pN0NDKTd9JEVJQ0FSLVNUQU5EQVJELUFOVElW"
            "SVJVUy1URVNULUZJTEUhJEgrSCo="
        )
        self.assertEqual(clamav(eicar), "infected")
        self.assertEqual(inspect(eicar, "application/pdf", hashlib.sha256(eicar).hexdigest())[0], "infected")
        for data, mime in ((image(), "image/png"), (pdf(), "application/pdf")):
            self.assertEqual(inspect(data, mime, hashlib.sha256(data).hexdigest())[0], "clean")
        active = pdf(active=True)
        self.assertEqual(inspect(active, "application/pdf", hashlib.sha256(active).hexdigest())[0], "rejected")


if __name__ == "__main__":
    unittest.main()
