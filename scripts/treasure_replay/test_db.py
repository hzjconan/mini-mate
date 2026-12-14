import unittest
import db


class DB(unittest.TestCase):
    def test_prompt(self):
        a = (db.da.ROOT / "prompt.txt").read_text()
        b = (db.ROOT / "prompt.txt").read_text()
        db.check_prompt(a, b)
        for changed in (a, b + "x", "x" + b):
            with self.assertRaises(ValueError):
                db.check_prompt(a, changed)

    def test_matched(self):
        report = db.report()
        self.assertEqual(report["da"]["batches"], db.da.report()["da"]["batches"])
        for name in ("da", "db"):
            arm = report[name]
            self.assertEqual(arm["requests"], 253)
            self.assertLessEqual(arm["same_shared"], report["shared"])
            for b, pair in arm["batches"].items():
                for i, label in enumerate(("baseline", "trial")):
                    self.assertEqual(pair[label], report["paired"][i][b][
                        "baseline" if name == "da" else "trial"])
