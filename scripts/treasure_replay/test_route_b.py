import unittest
import route_b_input as b
import route_a3_input as a


class RouteB(unittest.TestCase):
    def test_request(self):
        self.assertEqual(len(list(b.jobs())),256)
        for t,i,k,q in b.jobs():
            req = b.request(k,q)
            if k=='A':
                self.assertEqual(req,a.request(k,q))
            else:
                self.assertEqual(len(req['tools']),2)
                self.assertEqual(req['tool_choice'],'auto')

    def parse(self,name='play_content',args='{"type":"joke"}',txt='',reason='tool_calls',extra=False):
        p=b.Parser()
        for n in range(2):
            fn=dict(name=name[:3] if not n else name[3:],arguments=args[:4] if not n else args[4:])
            call=dict(index=n if extra else 0,function=fn)
            if not n:
                call.update(id='one',type='function')
            p.feed(dict(content=txt,tool_calls=[call]),5+n)
        return p.finish(reason)

    def test_stream(self):
        self.assertEqual(self.parse()['route'],2)
        self.assertEqual(self.parse('recall_memory','{"focus":"蜗牛","alias":"小蜗","phrase":"蜗牛赛跑"}')['route'],1)
        for kwargs in [dict(txt='稍等'),dict(reason='stop'),dict(extra=True),dict(name='other'),
                       dict(args='{"type":"joke","type":"story"}'),dict(args='{}'),dict(args='{')]:
            self.assertEqual(self.parse(**kwargs)['route'],-1)
        p=b.Parser()
        p.feed({'content':'好呀。','tool_calls':None},10)
        self.assertEqual(p.finish('stop')['route'],0)
        self.assertEqual(p.finish('tool_calls')['route'],-1)

    def test_archive(self):
        from route_b_report import report
        data = report()
        for t in (1,2):
            r = data[t]
            self.assertEqual(r['missing_calls'],[])
            self.assertEqual(r['finish_counts'][1],5)
            self.assertEqual(r['mixed'],r['first_before_tool'])
            self.assertEqual(r['tool_spoof'][2]['mixed'],1)
        self.assertEqual(data[2]['chat_pairs']['missing'],[14])
