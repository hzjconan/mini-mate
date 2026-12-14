import unittest
from answer_dev import cases, order
from answer_metrics import measure
from answer_report import validate, summarize, read


class TestAnswerDev(unittest.TestCase):
    def test_order(self):
        self.assertEqual(sorted(order(1)), list(range(1, 49)))
        self.assertNotEqual(order(1), order(2))
        self.assertEqual(len(cases()), 48)

    def test_evidence(self):
        self.assertEqual(measure(cases()[34], "地图")["flags"][2], 1)
        self.assertEqual(measure(cases()[34], "你猜呢？")["flags"][2:4], [0, 1])
        self.assertEqual(measure(cases()[1], "再讲一遍电梯要爬楼补贴的笑话")["copied"], [0])

    def test_stream(self):
        from answer_stream import run_round

        def fixture(messages, **options):
            self.assertEqual(len(messages), 2)
            self.assertTrue(options["stream"])
            yield {"choices": [{"delta": {"content": "合成"}}]}
            yield {"choices": [{"delta": {"content": "回答。"}, "finish_reason": "stop"}]}
            yield {"usage": {"prompt_tokens": 1, "total_tokens": 3}}

        row = next(run_round(1, fixture))
        self.assertEqual(row["chars"], 5)
        self.assertIsNotNone(row["sentence"])
        self.assertNotIn("合成", str(row))
        with self.assertRaises(ValueError):
            next(run_round(1, lambda *a, **k: []))

    def test_integrity(self):
        rows = read(1)
        self.assertEqual(len(summarize(rows, 1)["groups"]), 6)
        with self.assertRaises(ValueError):
            summarize(rows[:-1], 1)
        for changes in (dict(id=0), dict(flags=[1]), dict(first=-1), dict(copied=[0,0,0])):
            with self.assertRaises(ValueError):
                validate(dict(rows[0], **changes), 1, rows[0]["id"], cases()[rows[0]["id"]])


if __name__ == "__main__":
    unittest.main()
