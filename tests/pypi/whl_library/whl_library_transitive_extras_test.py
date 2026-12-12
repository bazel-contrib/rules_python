import unittest


class TransitiveExtrasTest(unittest.TestCase):
    def test_extras_from_requirement_propagated(self):
        # Without a hub the dependency on `pkg[optional]` uses the `pkg`
        # target, which includes the extras of the `pkg` requirement.
        import consumer

        self.assertEqual(consumer.WITH_EXTRAS, True)


if __name__ == "__main__":
    unittest.main()
