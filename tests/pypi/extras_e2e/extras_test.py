"""Check that the targets of a package bring the dependencies of its extras."""

import importlib.util
import os
import unittest


class ExtrasTest(unittest.TestCase):
    def test_extras(self):
        import requests

        self.assertTrue(requests.__version__)
        want = os.environ["WANT_SOCKS"] == "1"
        self.assertEqual(importlib.util.find_spec("socks") is not None, want)


if __name__ == "__main__":
    unittest.main()
