import json
import unittest
from ds_detail import detail


class Detail(unittest.TestCase):
    def test_shapes(self):
        for ids, shape in [(0, 1), (2, 2), ([], 3), ([1], 4), (None, 5), (False, 6),
                           ({}, 7), ("", 8), ("1, 2", 9), ("other", 10)]:
            choice = {"message": {"content": json.dumps(dict(action="empty", ids=ids))}}
            self.assertEqual(detail(choice, 6 if isinstance(ids, str) else 4), [0, shape])
        self.assertEqual(detail({}, 2), [-1, 0])
