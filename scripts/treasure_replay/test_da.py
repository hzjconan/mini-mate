import unittest
import da


class DA(unittest.TestCase):
    def test_decisions(self):
        self.assertEqual(da.decision(dict(action=2, slots=[2, 1])), (2, [1, 2]))
        self.assertNotEqual(da.decision(dict(action=1, slots=[2, 1])),
                            da.decision(dict(action=1, slots=[1, 2])))

    def test_archive(self):
        report = da.report()
        for batch, old in da.d.report().items():
            self.assertEqual(report["v3"]["batches"][batch], old["pair"])
        for name in ("v3", "da"):
            arm = report[name]
            self.assertEqual(arm["requests"], 253)
            self.assertLessEqual(arm["same_decision"], arm["valid_both"])
            for pair in arm["batches"].values():
                self.assertEqual(pair["trial"]["total"] - pair["baseline"]["total"],
                                 len(pair["gain"]) - len(pair["loss"]))
