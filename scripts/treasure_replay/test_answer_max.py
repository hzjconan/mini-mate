import unittest
import answer_max as x


class MaxAnswers(unittest.TestCase):
    def test_controls(self):
        plan = dict(x.c.expected_plan(), model="qwen4-max")
        x.validate_plan(plan)
        for change in ({"model": "other"}, {"input_sha256": ""}, {"max_tokens": 256}):
            with self.assertRaises(ValueError):
                x.validate_plan(dict(plan, **change))

    def test_matched(self):
        previous = x.c.report()
        result = x.report()
        self.assertEqual(len(result), 2)
        for pair, triple in zip(previous, result):
            self.assertEqual(triple["flash"], pair["baseline"])
            self.assertEqual(triple["a3b"], pair["trial"])
            self.assertEqual(triple["max"]["human"], "pending")
            for name, group in triple["flash"]["groups"].items():
                self.assertEqual(triple["max"]["groups"][name]["n"], group["n"])
