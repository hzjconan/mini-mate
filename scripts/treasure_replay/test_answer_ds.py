import unittest
import answer_ds as ds


class FlashAnswers(unittest.TestCase):
    def test_controls(self):
        plan = dict(ds.c.expected_plan(), model="deepseek-flash")
        ds.validate_plan(plan)
        for change in ({"model": "other"}, {"input_sha256": ""}, {"thinking": True}):
            with self.assertRaises(ValueError):
                ds.validate_plan(dict(plan, **change))

    def test_matched(self):
        results = ds.report()
        self.assertEqual(len(results), 2)
        for prior, current in zip(ds.x.report(), results):
            trial = current.pop("deepseek")
            self.assertEqual(current, prior)
            self.assertEqual(trial["human"], "pending")
            for name, group in trial["groups"].items():
                self.assertEqual(group["n"], prior["flash"]["groups"][name]["n"])
