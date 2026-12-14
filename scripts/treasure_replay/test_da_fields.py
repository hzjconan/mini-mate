import unittest
from da_fields import field_code


class Fields(unittest.TestCase):
    def test_codes(self):
        for s, n in [('[]', 1), ('null', 1), ('{}', 2), ('{"action":"empty"}', 3),
                     ('{"ids":"0"}', 4), ('{"action":"empty","ids":"0","x":1}', 5),
                     ('{"action":"empty","id":"0"}', 6)]:
            self.assertEqual(field_code(s), n)
