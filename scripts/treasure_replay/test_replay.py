import unittest
from copy import deepcopy
from hashlib import sha256

import replay as r


class ReplayTests(unittest.TestCase):
    def test_frozen_results(self):
        for batch, expected in (
            ("old", (120, 22, 30, 17, 113096, [1947, 2545])),
            ("new", (125, 19, 29, 20, 116347, [1880, 2219])),
        ):
            result = r.replay(r.load(batch))
            self.assertEqual(result["clean"]["model"], 18)
            self.assertEqual(result["ambiguous"]["model"], 8)
            self.assertEqual(result["ambiguous"]["raw"], 10)
            self.assertEqual(result["outside"]["raw"], 0 if batch == "old" else 3)
            self.assertEqual(result["context"]["ranking"]["raw"]["first"], 25)
            self.assertEqual(result["context"]["ranking"]["model"]["first"],
                             24 if batch == "old" else 28)
            self.assertEqual(result["all_tokens"], 125210 if batch == "old" else 128591)
            self.assertEqual((result["model"], result["clean"]["n"],
                              result["named"]["raw"], result["named"]["reverse"],
                              result["online_tokens"], result["serial_ms"]), expected)

    def test_candidate_validation(self):
        for action, slots in [(0, [1]), (1, []), (1, [1, 1]), (1, [0]), (1, [3]),
                              (1, [True]), (1, [1.0]), (2, [1]), (3, [1]), (True, [1])]:
            with self.subTest(action=action, slots=slots), self.assertRaises(ValueError):
                r.decode([10, 12], action, slots)
        self.assertEqual(r.decode([10, 12], 2, [2, 1]), [12, 10])

    def test_corrupt_archive(self):
        data = r.load("old")
        for key, value in [("case", 2), ("pool", [1]), ("overlap", True),
                           ("judge", None), ("rewrite", [-1, 0]), ("text", "")]:
            copy = deepcopy(data)
            copy["questions"][0][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                r.replay(copy)
        data["edits"]["2"] = data["documents"][0]["body"]
        with self.assertRaises(ValueError):
            r.replay(data)

    def test_controls(self):
        data = r.load("old")
        first = r.prepare(data, 14)
        self.assertEqual(first, r.prepare(data, 14))
        self.assertNotEqual(first, r.prepare(data, 15))
        self.assertEqual(sorted(first["ids"]), list(range(1, 51)))
        self.assertEqual(len(first["queries"]), 130)
        for item in first["queries"]:
            self.assertEqual(set(item), {"case", "text", "order"})
            self.assertEqual(sorted(item["order"]), [1, 2, 3, 4, 5])

    def test_control_mapping(self):
        ids = list(range(50, 0, -1))
        # The tie for first moves doc 2 ahead of doc 1, then we present
        # rank 2 before rank 1. Positions 4, 3 and 5 are unavailable.
        shown = r.present({1: 1, 2: 1}, ids, [4, 2, 3, 5, 1])
        self.assertEqual(shown, [50, 49])
        self.assertEqual(r.restore(shown, ids, 2, [2, 1]), [2, 1])
        with self.assertRaises(ValueError):
            r.present({1: 1}, ids, [1, 1, 2, 3, 4])
        with self.assertRaises(ValueError):
            r.restore([12, 12], ids, 1, [2])

    def test_integrity(self):
        with self.assertRaises(ValueError):
            r.checked(b"tamper", sha256(b"original").hexdigest())
        self.assertEqual(r.grams("Ａ ，b？"), {"ab"})


if __name__ == "__main__":
    unittest.main()
