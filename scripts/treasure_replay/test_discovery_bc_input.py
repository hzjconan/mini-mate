import unittest

import discovery_bc_input as d
import m3_input as m


class DiscoveryInputTests(unittest.TestCase):
    def test_preserves_all_sixty_inputs_and_memory_fields(self):
        for n in range(1, 61):
            orig = m.request(n-1, 0)
            b, c = (d.request(n, a) for a in 'BC')
            self.assertEqual(b['messages'][0]['content'] + '\n' + d.SCALE, c['messages'][0]['content'])
            c['messages'][0]['content'] = b['messages'][0]['content']
            self.assertEqual(b, c)
            self.assertEqual(b['messages'][0]['content'], orig['messages'][0]['content'] + '\n' + d.RULE)
            b['messages'][0]['content'] = orig['messages'][0]['content']
            schema = b['response_format']['json_schema']['schema']
            self.assertEqual(schema['properties'].pop(d.FIELD), dict(type='integer',minimum=0,maximum=100))
            schema['required'].remove(d.FIELD)
            self.assertEqual(b, orig)
            self.assertEqual(b['messages'][1], m.request(n-1,1)['messages'][1])

    def test_balanced_order(self):
        seq = list(d.jobs())
        self.assertEqual(len(seq),240)
        self.assertEqual(len(set(seq)),240)
        self.assertEqual(len(set(d.inputs())),240)
        for i in range(0,240,2):
            self.assertEqual(seq[i][:2],seq[i+1][:2])
        for r in (1,2):
            self.assertEqual([a for t,n,a in seq[::2] if t==r].count('B'),30)
        for n in range(1,61):
            order = [a for t,num,a in seq if num==n]
            self.assertIn(''.join(order), ('BCCB','CBBC'))

    def test_strict_signal_no_free_text(self):
        for n in range(1,61):
            for p in (0,39,40,100,True,False,-1,101,0.6,'40',None):
                data=dict(summary='占位文字',facts=[],obsolete=[],treasureProbability=p)
                row=d.score(n,data)
                self.assertEqual(row['score'],p if type(p) is int and 0<=p<=100 else None)
                self.assertNotIn('占位文字', str(row))
                self.assertEqual(row['summary'],1)
        for data in [None,{},dict(summary='一',facts=[],obsolete=[]),
                     dict(summary='二',facts=[],obsolete=[],treasureProbability=50,extra=2)]:
            self.assertIsNone(d.score(1,data)['score'])
        self.assertRaises(ValueError,d.decode,'{"x":1,"x":2}')
