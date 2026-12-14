import unittest
import action_input as a


class Controls(unittest.TestCase):
    def test_inputs(self):
        items = a.cases()
        self.assertEqual(sum(bool(a.pool(v[2])["candidates"]) for v in items.values()), 45)
        self.assertEqual(sum(a.first(i, 1) for i in items), 24)
        for i, v in items.items():
            self.assertNotEqual(a.first(i, 1), a.first(i, 2))
            self.assertEqual(set(a.pool(v[2])), {"query", "candidates"})

    def test_instruction(self):
        body = a.cases()[37][2]
        self.assertIn("clarify", a.system(body, 2, [2, 1]).splitlines()[-1])
        self.assertTrue(a.system(body, 0, []).endswith("0。"))
        with self.assertRaises(ValueError):
            a.system(body, 2, [1, 1])
