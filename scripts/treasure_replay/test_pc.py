import unittest
from pc_decision import decide


class Mapping(unittest.TestCase):
    def test_actions(self):
        self.assertEqual(decide("recall", "many", [2, 1], [4, 7]), 2)
        self.assertEqual(decide("open", "many", [2, 1], [4, 7]), 1)
        for intent in ("recall", "open"):
            self.assertEqual(decide(intent, "none", [], [4]), 0)
            self.assertEqual(decide(intent, "one", [1], [4]), 1)

    def test_invalid(self):
        for slots in ([], [1], [1, 1], [1, 4], [1, 2, 3]):
            with self.assertRaises(ValueError):
                decide("recall", "many", slots, [4, 7, 8])
