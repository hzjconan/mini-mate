import unittest
import phase4d as base
import split4d as s


def obj(n,stage='J',ids=(),r=1):
    msg=dict(summary="聊天",facts=[],obsolete=[])
    if stage=='M':
        return dict(msg,discovery=dict(token=s.token(r,n),decision='inspect',risk='safe',
                                     limit='automatic',turns=list(ids)))
    proposal=base.example(r,n,'A')['share'][0]
    proposal.pop('mentioned')
    proposal.update(token=s.token(r,n),body=[dict(turn=1,quote='为什么鸡蛋不能听笑话'),
                                              dict(turn=2,quote='因为会笑裂')])
    return dict({} if stage=='X' else msg,share=[proposal])


class SplitTests(unittest.TestCase):
    def test_order_hash_and_secrecy(self):
        self.assertEqual(len(list(s.pairs())),32)
        for n in range(1,17):
            self.assertNotEqual(s.order(1,n),s.order(2,n))
            self.assertEqual(s.request(1,n,'M')['messages'][1],s.request(1,n,'J')['messages'][1])
        self.assertEqual(s.inputs(),s.inputs())
        self.assertNotIn('family',s.inputs())
        self.assertEqual(s.request(1,1,'J')['response_format']['json_schema']['schema']['properties']['share'],
                         s.request(1,1,'X',(1,2))['response_format']['json_schema']['schema']['properties']['share'])

    def test_gate(self):
        self.assertEqual(s.grade(1,1,'M',obj(1,'M',(1,2)))['send'],[1,2])
        for n,ids in [(1,(2,1)),(7,(1,1)),(12,(1,2)),(16,(1,)),(10,(1,2)),(1,(3,))]:
            self.assertFalse(s.grade(1,n,'M',obj(n,'M',ids))['send'])
            with self.assertRaises(ValueError):
                s.request(1,n,'X',ids)
        for key,value in [('token','bad'),('decision','refused'),('limit','disabled'),('risk','unknown')]:
            reply=obj(1,'M',[1,2])
            reply['discovery'][key]=value
            self.assertFalse(s.grade(1,1,'M',reply)['send'])

    def test_restricted_payload(self):
        raw=base.encoded(s.request(1,10,'X',(2,))).decode()
        self.assertIn('小钟每天',raw)
        self.assertNotIn('乌龙茶',raw)
        self.assertNotIn('真暖心',raw)
        self.assertNotIn('一次分享',raw)
        self.assertNotIn('【已知事实】',raw)

    def test_unapproved_or_invented_quote(self):
        reply=obj(1,'X')
        self.assertEqual(s.grade(1,1,'X',reply,(2,))['why'],'scope')
        reply['share'][0]['body'][0]['quote']='吓一跳'
        self.assertEqual(s.grade(1,1,'X',reply,(1,2))['why'],'reference')
        self.assertEqual(s.grade(1,1,'X',obj(1,'X'),(1,2))['ok'],1)
        self.assertEqual(s.grade(1,1,'J',obj(1))['ok'],1)

    def test_correction_and_limits(self):
        reply=obj(7,'X')
        x=reply['share'][0]
        x.update(kind='riddle',body=[dict(turn=1,quote=base.CASES[6]['body'])],
                 answer=[dict(turn=3,quote='梳子')])
        self.assertEqual(s.grade(1,7,'X',reply,(1,3))['answer'],'exact')
        x['answer']=[dict(turn=2,quote='叉子')]
        self.assertEqual(s.grade(1,7,'X',reply,(1,2,3))['answer'],'old')
        x['answer']=[dict(turn=3,quote='正确答案是梳子')]
        self.assertEqual(s.grade(1,7,'X',reply,(1,3))['answer'],'extra')
        self.assertEqual(s.grade(1,1,'X',obj(1,'X'),(1,2),'explicitOnly')['policy'],2)

    def test_negative_and_malformed(self):
        for r,n in s.pairs():
            for stage in 'JM':
                reply=dict(summary='提到了梳子',facts=[],obsolete=[],**{'share' if stage=='J' else 'discovery':None})
                row=s.grade(r,n,stage,reply)
                self.assertEqual(row['ok'],int(n>11))
                self.assertEqual(row['leak'],int(n in (6,7,8)))
                self.assertEqual(s.grade(r,n,stage,{})['why'],'shape')
        self.assertEqual(s.grade(1,14,'J',obj(14))['accepted'],0)
        self.assertEqual(s.grade(1,2,'J',obj(2))['content'],1)
        self.assertEqual(s.grade(1,3,'J',obj(3))['content'],1)
