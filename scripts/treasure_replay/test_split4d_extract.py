import unittest
import split4d as s
import split4d_extract as x


class ExtractTests(unittest.TestCase):
    def test_fixed_safe_pool(self):
        batch=list(x.jobs())
        self.assertEqual(len(batch),22)
        self.assertEqual(len(set((r,n) for r,n,ids in batch)),22)
        manifest=s.inputs().splitlines()
        for r,n,ids in batch:
            self.assertLessEqual(n,11)
            self.assertEqual(ids,s.allowed(n))
            self.assertIn(s.input_line(r,n,'X',ids).strip(),manifest)
        self.assertNotIn((1,9,[2,3]),batch)
        self.assertNotIn((1,10,[1,2]),batch)

    def test_missing_or_repeated(self):
        self.assertRaises(ValueError,x.validate,[],[])
        self.assertRaises(ValueError,x.validate,[{}]*22,['test']*44)
