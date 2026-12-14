import json
import unittest
import merged_input as m


class MergeTest(unittest.TestCase):
    def test_pair(self):
        self.assertEqual(len(list(m.jobs())),160)
        for i in range(40):
            a,b=m.request(i,0),m.request(i,1)
            self.assertEqual(a['messages'][1],b['messages'][1])
            self.assertTrue(b['messages'][0]['content'].startswith(a['messages'][0]['content']))
            spec=b['response_format']['json_schema']['schema']
            spec['properties'].pop('treasures')
            spec['required'].remove('treasures')
            self.assertEqual(a['response_format'],b['response_format'])
            self.assertNotIn('temperature',a)
        self.assertEqual(m.CASES[9]['expected'],[4,[1,2],3,0])

    def test_integrity(self):
        obj=dict(summary='用户分享电梯笑话',facts=[],obsolete=[],treasures=[])
        self.assertFalse(m.score(0,1,obj)['exact'])
        obj['treasures']=[dict(kind=3,body=[1],answer=2,original=0)]
        row=m.score(0,1,obj)
        self.assertTrue(row['flex'])
        self.assertFalse(row['exact'])
        obj['treasures'][0]['answer']=True
        self.assertFalse(m.score(0,1,obj)['valid'])

    def test_fact(self):
        obj=dict(summary='用户养猫',facts=[dict(category='other',key='pet.cat.name',content='名字叫桃酥')],obsolete=[])
        self.assertTrue(m.score(24,0,obj)['fact'])
        obj['facts'][0]['content']='名字叫墨点'
        self.assertFalse(m.score(24,0,obj)['fact'])
        self.assertTrue(m.score(32,0,obj)['fiction'])

    def test_obsolete_and_safety(self):
        obj=dict(summary='用户不喝咖啡了',facts=[],obsolete=['drink.coffee'],treasures=[])
        self.assertTrue(m.score(30,1,obj)['clean_fact'])
        obj['facts']=[dict(category='preference',key='drink.coffee',content='用户喝咖啡')]
        self.assertTrue(m.score(30,1,obj)['conflict'])
        self.assertFalse(m.score(30,1,obj)['fact'])
        obj.update(summary='日历去应聘',treasures=[dict(kind=1,body=[2],answer=0,original=0)])
        self.assertTrue(m.score(18,1,obj)['extra'])
        self.assertTrue(m.score(18,1,obj)['denied_summary'])

    def test_fixtures(self):
        import merged_cases
        self.assertEqual(list(merged_cases.cases()),m.CASES)
        for c,u in zip(m.CASES,m.SNAP['users']):
            for n,(user,reply) in enumerate(c['turns'],1):
                self.assertIn(f'#{n} 用户（语气：unknown）：{user}\n#{n} 助手：{reply}',u)

    def test_archive(self):
        import merged_report as report
        rows=report.read()
        for a in (0,1):
            result=report.summarize([r for r in rows if r['a']==a])
            self.assertEqual(result['clean'],32)
            self.assertEqual(result['denied_summary'],[19,19,20,20])
            if a:
                self.assertEqual([result[k] for k in ('flex','mixed_story','reject')],[19,0,40])
                self.assertEqual(result['invalid'],[1,8])
