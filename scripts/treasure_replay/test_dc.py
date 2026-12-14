import unittest
import dc


class DC(unittest.TestCase):
    def test_mapping_replay(self):
        row = dict(intent="recall", slots=[1, 2], shown=[5, 6], action=2)
        dc.verify(row)
        for change in ({"action": 1}, {"intent": "open"}, {"slots": [2, 2]}):
            with self.assertRaises(ValueError):
                dc.verify(dict(row, **change))

    def test_controls(self):
        r = dc.report()
        self.assertEqual(r["da"]["batches"], dc.da.report()["da"]["batches"])
        self.assertLessEqual(r["dc"]["same_shared"], r["shared"])
        for i, label in enumerate(("baseline", "trial")):
            for b, pair in r["paired"][i].items():
                self.assertEqual(pair["baseline"], r["da"]["batches"][b][label])
                self.assertEqual(pair["trial"], r["dc"]["batches"][b][label])
                self.assertEqual(len(pair["gain"]) - len(pair["loss"]),
                                 pair["trial"]["total"] - pair["baseline"]["total"])
