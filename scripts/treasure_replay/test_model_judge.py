import unittest
import model_judge_dev as m


class Comparison(unittest.TestCase):
    def test_inputs(self):
        self.assertEqual(len(m.inputs()), 253)

    def test_archive(self):
        rows = m.load()
        for b, total in zip(["old","new"], [116,123]):
            report = m.compare(b, rows)
            self.assertEqual(sum(report["baseline"]["scores"]), total)
            self.assertEqual(sum(report["trial"]["scores"])-total,
                             len(report["gain"])-len(report["loss"]))
        for change in ({"shown":[]}, {"slots":[0]}, {"metric":[-1,1]}):
            altered = rows.copy()
            k = next(iter(rows))
            altered[k] = dict(rows[k], **change)
            with self.assertRaises(ValueError):
                m.compare(k[0], altered)


if __name__ == "__main__":
    unittest.main()
