import unittest
import ds_diagnostic as d


class Diagnostic(unittest.TestCase):
    def test_paired_failures(self):
        previous = d.f.report()
        for b, data in d.report().items():
            pair = data["pair"]
            self.assertEqual(previous[b]["flash"]["trial"], pair["baseline"])
            self.assertEqual(set(pair["baseline"].get("invalid", [])),
                             set(data["repeat"] + data["recovered"]))
            self.assertEqual(set(pair["trial"].get("invalid", [])), set(data["errors"]))
            self.assertEqual(set(data["errors"]), set(data["repeat"] + data["new"]))
            self.assertEqual(pair["baseline"]["calls"], pair["trial"]["calls"])
            self.assertEqual(pair["trial"]["total"] - pair["baseline"]["total"],
                             len(pair["gain"]) - len(pair["loss"]))
