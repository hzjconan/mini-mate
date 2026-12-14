import unittest
import deepseek_judge as d


class FlashComparison(unittest.TestCase):
    def test_controls(self):
        plan = dict(d.m.PLAN, model="deepseek-flash", schema="json_object",
                    input_sha256=d.m.INPUT_HASH)
        d.check_plan(plan)
        for change in ({"thinking": True}, {"model": "other"}, {"input_sha256": ""}):
            with self.assertRaises(ValueError):
                d.check_plan(dict(plan, **change))

    def test_invalid_never_counts_as_empty(self):
        rows = d.m.load()
        key = next(k for k, row in rows.items() if k[1] % 5 == 4 and row["action"] == 0)
        row = rows[key]
        rows[key] = dict(batch=key[0], case=key[1], shown=row["shown"], metric=row["metric"],
                         invalid=True)
        trial = d.m.compare(key[0], rows)["trial"]
        self.assertIn(key[1], trial["misses"])
        self.assertEqual(trial["invalid"], [key[1]])

    def test_pairs(self):
        previous = d.x.report()
        for batch, pairs in d.report().items():
            self.assertEqual(pairs["max"]["baseline"], previous[batch]["flash"]["trial"])
            self.assertEqual(pairs["flash"]["trial"], pairs["a3b"]["trial"])
            for pair in pairs.values():
                self.assertEqual(pair["trial"]["calls"], pair["baseline"]["calls"])
                self.assertEqual(pair["trial"]["total"] - pair["baseline"]["total"],
                                 len(pair["gain"]) - len(pair["loss"]))
