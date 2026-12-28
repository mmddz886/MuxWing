"""Integration test with a disposable CODEX_HOME and a loopback Responses server.
Usage: python3 test/compact_loopback.py <compiled helper> <stock CLI>
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

requests = []
repeat = '--repeat' in sys.argv
tools = repeat or '--tools' in sys.argv
blocked = []
calls = []
class Fake(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers.get('content-length', 0))))
        requests.append(self.path)
        number = len(requests)
        print('mock', number, self.path, flush=True)
        self.send_response(200)
        if self.path.endswith('/compact'):
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(b'{"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"summary"}]}]}')
            return
        self.send_header('Content-Type', 'text/event-stream')
        self.end_headers()
        item = dict(id=f'msg_{number}',type='message',role='assistant',status='completed',
                    content=[dict(type='output_text',text='OK',annotations=[])])
        if tools and number == 4:
            items = payload['input']
            assert all(item.get('call_id') for item in items if item.get('type')=='function_call_output')
            assert any(item.get('role')=='user' and 'dynamicToolCall, dynamicToolCall' in str(item) for item in items)
        if (tools and number<=2) or (repeat and number==4):
            args = json.dumps({'step': 1 if number==4 else number})
            item=dict(type='function_call',id=f'fc_{number}',call_id=f'call_{number}',name='probe_step',arguments=args,status='completed')
        result = dict(id=f'resp_{number}',model='gpt-5.4',status='completed',output=[item],
                      usage=dict(input_tokens=12,output_tokens=2,total_tokens=14))
        for event in [dict(type='response.created',response=dict(id=result['id'])),
                      dict(type='response.output_item.done',item=item,output_index=0),
                      dict(type='response.completed',response=result)]:
            self.wfile.write(('data: '+json.dumps(event)+'\n\n').encode())

def run(root):
    server = ThreadingHTTPServer(('127.0.0.1', 0), Fake)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    (root/'config.toml').write_text(f'''model="gpt-5.4"
model_provider="OpenAI"
[model_providers.OpenAI]
name="OpenAI"
base_url="http://127.0.0.1:{server.server_port}/v1"
wire_api="responses"
supports_websockets=false
requires_openai_auth=false
''')
    env = {key:os.environ[key] for key in ('PATH','LANG','TMPDIR','SYSTEMROOT','TEMP','TMP') if key in os.environ}
    env.update(HOME=str(root),USERPROFILE=str(root),CODEX_HOME=str(root),
               SWITCHER_STOCK_CLI=str(Path(sys.argv[2]).resolve()),SWITCHER_COMPACT_LIMIT='2',
               SWITCHER_COMPACT_RUN='isolated',SWITCHER_COMPACT_RESUME='1' if tools else '0',
               HTTPS_PROXY='http://127.0.0.1:1',NO_PROXY='127.0.0.1,localhost')
    official = '--official' in sys.argv
    if official:
        # Simulate inherited flags against the official directory in a fresh fake home.
        (root/'.codex').mkdir()
        env['CODEX_HOME']=str(root/'.codex')
    p=subprocess.Popen([str(Path(sys.argv[1]).resolve()),'app-server'],env=env,cwd=root,
                       stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True,encoding='utf-8')
    timer=threading.Timer(32,p.terminate)
    timer.start()
    def send(method,params,i=None):
        msg=dict(method=method,params=params)
        if i: msg['id']=i
        print(json.dumps(msg),file=p.stdin,flush=True)
    def wait(match):
        for line in p.stdout:
            obj=json.loads(line)
            if 'error' in obj: raise RuntimeError(obj['error'])
            method=obj.get('method')
            params=obj.get('params',{})
            if method=='item/tool/call':
                calls.append(params['callId'])
                result=dict(success=True,contentItems=[dict(type='inputText',text='done_'+str(len(calls)))])
                print(json.dumps(dict(id=obj['id'],result=result)),file=p.stdin,flush=True)
            if method=='hook/completed':
                print(params['run']['eventName'],params['run']['status'],flush=True)
                if params['run']['eventName']=='preToolUse' and params['run']['status']=='blocked':
                    blocked.append(True)
            if method in ('error','warning'): print(str(params)[:240],flush=True)
            if method=='turn/completed': print('completed',params['turn']['status'],flush=True)
            if match(obj):return obj
        raise RuntimeError('CLI exited or timed out')
    try:
        send('initialize',{'clientInfo':{'name':'switcher_probe','version':'1'}},1)
        wait(lambda o:o.get('id')==1)
        send('initialized',{})
        if official:
            assert not (root/'.codex'/'switcher-compact').exists()
            assert not requests
            print('PASS: unwrapped CLI in mock official home')
            return
        options={'cwd':str(root)}
        if tools:
            options['dynamicTools']=[dict(type='function',name='probe_step',description='Local test',inputSchema=dict(type='object',properties={'step':{'type':'integer'}}))]
        send('thread/start',options,2)
        t=wait(lambda o:o.get('id')==2)['result']['thread']['id']
        if tools:
            send('turn/start',{'threadId':t,'input':[{'type':'text','text':'test'}]},3)
            wait(lambda o:o.get('id')==3)
            for expected in ['interrupted','completed','completed']:
                assert wait(lambda o:o.get('method')=='turn/completed')['params']['turn']['status']==expected
            assert calls==['call_1','call_2'],calls
        for i in range(0 if tools else 3):
            send('turn/start',{'threadId':t,'input':[{'type':'text','text':'test'}]},i+3)
            wait(lambda o:o.get('id')==i+3)
            assert wait(lambda o:o.get('method')=='turn/completed')['params']['turn']['status']=='completed'
        state=json.loads((root/'switcher-compact'/(t+'.json')).read_text())
        print('count',state['count'],'compactions',state['compactions'])
        assert len(blocked)==int(repeat)
        assert state['count']==1+int(repeat) and state['compactions']==1 and len(requests)==4+int(repeat)
    finally:
        p.stdin.close()
        timer.cancel()
        p.wait(timeout=10)
        server.shutdown()
with tempfile.TemporaryDirectory() as d:
    run(Path(d).resolve())
