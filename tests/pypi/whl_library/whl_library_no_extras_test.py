import unittest


class NoExtrasTest(unittest.TestCase):
    def test_extras_not_propagated(self):
        import pkg

        self.assertFalse(pkg.WITH_EXTRAS)


if __name__ == "__main__":
    unittest.main()
