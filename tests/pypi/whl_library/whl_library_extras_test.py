import unittest


class NamespacePackagesTest(unittest.TestCase):
    def test_extras_propagated(self):
        import pkg

        self.assertTrue(pkg.WITH_EXTRAS)


if __name__ == "__main__":
    unittest.main()
