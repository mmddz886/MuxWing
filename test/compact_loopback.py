"""Integration test with a disposable CODEX_HOME and a loopback Responses server.
Usage: python3 test/compact_loopback.py <compiled helper> <stock CLI>
--mid-task-pause verifies independent compaction without automatic continuation.
--mid-task-goal-pause verifies the same behavior with an active native goal.
--turn-limit verifies a provider's structured session limit without replay.
--turn-limit-summary checks the same rejection during a queued summary.
--adaptive-context checks context-priority mode and its recorded trigger.
--native checks generic native compaction with MuxWing enabled.
--native-direct checks direct CLI remote compaction v2 with a synthetic item.
--native-incompatible checks remote v2 rejection of an ordinary summary.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

requests = []
hybrid_context = '--hybrid-context' in sys.argv
hybrid_count = '--hybrid-count' in sys.argv
adaptive_context = '--adaptive-context' in sys.argv
context_mode = '--context' in sys.argv or hybrid_context or adaptive_context
manual = '--manual' in sys.argv
late = '--late' in sys.argv
cancel_summary = '--cancel-summary' in sys.argv
overlap = '--queue' in sys.argv or late or manual or cancel_summary
fail_summary = '--failure' in sys.argv
retry_summary = '--summary-retry' in sys.argv
recover = '--recover' in sys.argv
summary_started = threading.Event()
release_summary = threading.Event()
markers = []
speed = '--speed' in sys.argv
tiers = []
warnings = []
multi_cycle = '--repeat-two-cycles' in sys.argv
repeat = '--repeat' in sys.argv or multi_cycle
mid_task_goal_pause = '--mid-task-goal-pause' in sys.argv
mid_task_pause = '--mid-task-pause' in sys.argv or mid_task_goal_pause
turn_limit = '--turn-limit' in sys.argv
turn_limit_summary = '--turn-limit-summary' in sys.argv
native_incompatible = '--native-incompatible' in sys.argv
native_direct = '--native-direct' in sys.argv or native_incompatible
native = '--native' in sys.argv or native_direct
native_triggers = []
tools = repeat or '--tools' in sys.argv or mid_task_pause
unexpected_request = threading.Event()
unexpected_goal_resume = threading.Event()
blocked = []
calls = []
class Fake(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        payload = json.loads(self.rfile.read(int(self.headers.get('content-length', 0))))
        requests.append(self.path)
        number = len(requests)
        remote_compaction = any(item.get('type') == 'compaction_trigger'
                                for item in payload.get('input', []) if isinstance(item, dict))
        native_triggers.append(remote_compaction)
        if ((mid_task_pause or turn_limit_summary) and number == 4) or (turn_limit and number == 2):
            unexpected_request.set()
        if mid_task_goal_pause and number >= 5:
            unexpected_goal_resume.set()
        if overlap or fail_summary or retry_summary or recover or context_mode or hybrid_count or turn_limit_summary:
            last = str(payload['input'][-1])
            markers.append(next((i for i in range(4) if f'input-{i}-end' in last), None))
        if turn_limit or (turn_limit_summary and number == 3):
            self.send_response(400)
            self.send_header('Content-Type', 'application/json')
            self.end_headers()
            self.wfile.write(json.dumps({'error': {
                'code': 'session_turn_limit_exceeded',
                'type': 'invalid_request_error',
                'message': 'This conversation has reached 100 model turns. Run /compact to continue.'
            }}).encode())
            return
        if overlap or fail_summary:
            if number == (4 if late else 3):
                summary_started.set()
                assert release_summary.wait(8)
                if fail_summary:
                    self.send_response(400)
                    self.send_header('Content-Type', 'application/json')
                    self.end_headers()
                    self.wfile.write(b'{"error":{"message":"summary unavailable"}}')
                    return
        if retry_summary and number == 3:
            # Start a valid stream and close it before response.completed.
            self.send_response(200)
            self.send_header('Content-Type', 'text/event-stream')
            self.end_headers()
            self.wfile.write(b'data: {"type":"response.created","response":{"id":"retry"}}\n\n')
            return
        if speed:
            assert payload['model'] == selected
            assert self.headers.get('Authorization') == 'Bearer local-speed-test'
            tiers.append(payload.get('service_tier'))
            if number == 3:
                self.send_response(400)
                self.send_header('Content-Type', 'application/json')
                self.end_headers()
                self.wfile.write(b'{"error":{"param":"service_tier","code":"unsupported_parameter","message":"service_tier is not supported"}}')
                return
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
        if native_direct and remote_compaction and not native_incompatible:
            # The CLI keeps this opaque value. The mock never decrypts it.
            item = dict(id=f'cmp_{number}', type='compaction',
                        encrypted_content='local_mock_encrypted_content')
        if tools and number == 4 and not mid_task_pause:
            items = payload['input']
            assert all(item.get('call_id') for item in items if item.get('type')=='function_call_output')
            assert any(item.get('role')=='user' and 'dynamicToolCall, dynamicToolCall' in str(item) for item in items)
        tool_step = None
        if tools and number <= 2:
            tool_step = number
        elif multi_cycle:
            tool_step = {4: 3, 5: 4, 7: 1}.get(number)
        elif repeat and number == 4:
            tool_step = 1
        if tool_step is not None:
            step = tool_step
            args = json.dumps({'step': step})
            item=dict(type='function_call',id=f'fc_{number}',call_id=f'call_{number}',name='probe_step',arguments=args,status='completed')
        result = dict(id=f'resp_{number}',model=payload['model'],status='completed',output=[item],
                      usage=dict(input_tokens=12,output_tokens=2,total_tokens=14))
        if context_mode and number == 2:
            result['usage'] = dict(input_tokens=21998, output_tokens=2, total_tokens=22000)
        if native and number == 1:
            result['usage'] = dict(input_tokens=36000, output_tokens=2, total_tokens=36002)
        for event in [dict(type='response.created',response=dict(id=result['id'])),
                      dict(type='response.output_item.done',item=item,output_index=0),
                      dict(type='response.completed',response=result)]:
            try:
                self.wfile.write(('data: '+json.dumps(event)+'\n\n').encode())
            except (BrokenPipeError, ConnectionResetError):
                if not (cancel_summary and number == 3):
                    raise
                return

def run(root):
    global selected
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
               MUXWING_STOCK_CLI=str(Path(sys.argv[2]).resolve()),MUXWING_COMPACT_LIMIT='2',
               MUXWING_COMPACT_RUN='isolated',MUXWING_COMPACT_RESUME='1' if tools and not mid_task_pause else '0',
               HTTPS_PROXY='http://127.0.0.1:1',NO_PROXY='127.0.0.1,localhost')
    if mid_task_pause:
        env['MUXWING_COMPACT_MID_TASK'] = '1'
    if native:
        config = root/'config.toml'
        config.write_text('model_auto_compact_token_limit=24000\n'+config.read_text())
        env['MUXWING_COMPACT_LIMIT'] = '90'
    if context_mode:
        config = root/'config.toml'
        config.write_text('model_context_window=100000\n'+config.read_text())
        env.update(MUXWING_COMPACT_MODE='adaptive' if adaptive_context else 'hybrid' if hybrid_context else 'context', MUXWING_COMPACT_PERCENT='20',
                   MUXWING_COMPACT_LIMIT='90')
    if hybrid_count:
        env.update(MUXWING_COMPACT_MODE='hybrid', MUXWING_COMPACT_PERCENT='95')
    if speed:
        # Exercise the real single-window model catalog, with no compact flags.
        cli = env['MUXWING_STOCK_CLI']
        bundled = json.loads(subprocess.check_output(
            [cli, 'debug', 'models', '--bundled'], env=env, cwd=root))
        row = next(row for row in bundled['models'] if row['visibility'] == 'list'
                   and any(t['id'] == 'priority' for t in row.get('service_tiers', [])))
        selected = row['slug']
        row.update(supported_in_api=True, priority=0)
        for key in ['upgrade', 'availability_nux', 'default_service_tier']:
            row.pop(key, None)
        catalog = root/'muxwing-models.json'
        catalog.write_text(json.dumps({'models': [row]}))
        config = root/'config.toml'
        text = config.read_text().replace('model="gpt-5.4"', 'model='+json.dumps(selected))
        config.write_text('model_catalog_json='+json.dumps(str(catalog))+'\n'+text+
                          'env_key="MUXWING_PROVIDER_API_KEY"\n')
        for key in ['MUXWING_COMPACT_RUN', 'MUXWING_COMPACT_LIMIT', 'MUXWING_COMPACT_RESUME']:
            del env[key]
        env.update(MUXWING_SPEED_PROVIDER='mw_'+'a'*24, MUXWING_SPEED_FAST='0',
                   MUXWING_PROVIDER_API_KEY='local-speed-test')
    official = '--official' in sys.argv
    if official:
        # Simulate inherited flags against the official directory in a fresh fake home.
        (root/'.codex').mkdir()
        env['CODEX_HOME']=str(root/'.codex')
    def app_server(program, process_env):
        return subprocess.Popen([program, 'app-server'], env=process_env, cwd=root,
                                stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                text=True, encoding='utf-8')
    helper = str(Path(sys.argv[1]).resolve())
    p = app_server(env['MUXWING_STOCK_CLI'] if recover or native_direct else helper, env)
    timer=threading.Timer(32,p.terminate)
    timer.start()
    errors = []
    def send(method,params,i=None):
        msg=dict(method=method,params=params)
        if i: msg['id']=i
        print(json.dumps(msg),file=p.stdin,flush=True)
    def wait(match):
        for line in p.stdout:
            obj=json.loads(line)
            if 'error' in obj and not ((cancel_summary or turn_limit_summary) and obj.get('id') == 5):
                raise RuntimeError(obj['error'])
            if late and obj.get('id')==6 and not first_finished:
                raise AssertionError('next turn accepted before preceding completion')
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
            if method=='error': errors.append(params)
            if method=='warning': warnings.append(params)
            if method=='turn/completed': print('completed',params['turn']['status'],flush=True)
            if match(obj):return obj
        raise RuntimeError('CLI exited or timed out')
    try:
        send('initialize',{'clientInfo':{'name':'muxwing_probe','version':'1'}},1)
        wait(lambda o:o.get('id')==1)
        send('initialized',{})
        if official:
            assert not (root/'.codex'/'muxwing-compact').exists()
            assert not requests
            print('PASS: unwrapped CLI in mock official home')
            return
        if speed:
            def rpc(i, method, **params):
                send(method, params, i)
                return wait(lambda o: o.get('id') == i)['result']
            def check_menu():
                rows = rpc('models', 'model/list')['data']
                assert [r['model'] for r in rows] == [selected]
                assert rows[0]['isDefault']
                assert not rows[0].get('serviceTiers')
                assert not rows[0].get('additionalSpeedTiers')
                assert rows[0].get('defaultServiceTier') is None
            def restart(fast):
                nonlocal p, timer
                timer.cancel()
                p.stdin.close()
                p.wait(timeout=8)
                env['MUXWING_SPEED_FAST'] = '1' if fast else '0'
                p = subprocess.Popen([str(Path(sys.argv[1]).resolve()), 'app-server'],
                                     env=env, cwd=root, stdin=subprocess.PIPE,
                                     stdout=subprocess.PIPE, text=True, encoding='utf-8')
                timer = threading.Timer(32, p.terminate)
                timer.start()
                rpc('initialize', 'initialize', clientInfo={'name':'muxwing_probe','version':'1'})
                send('initialized', {})
                check_menu()
                # Read the configuration before resuming, as Desktop does.
                assert rpc('config', 'config/read')['config']['model'] == selected
                rpc('resume', 'thread/resume', threadId=thread, model=selected,
                    serviceTier='priority')
            assert rpc('account', 'account/read', refreshToken=False)['account'] is None
            check_menu()
            thread = rpc('open', 'thread/start', cwd=str(root), model=selected)['thread']['id']
            for i in range(4):
                if i in (1, 3):
                    restart(i == 1)
                # A stale composer selection cannot override the profile.
                rpc('pick'+str(i), 'thread/settings/update', threadId=thread,
                    model=selected, serviceTier='priority' if i in (0, 3) else None)
                rpc('turn'+str(i), 'turn/start', threadId=thread,
                    serviceTier=None, serviceTierForTurn='priority' if i in (0, 3) else None,
                    input=[dict(type='text', text='test')])
                result = wait(lambda o: o.get('method') == 'turn/completed')['params']['turn']
                assert result['status'] == ('failed' if i == 2 else 'completed')
                assert len(requests) == i+1, 'unexpected retry'
            assert tiers == [None, 'priority', 'priority', None], tiers
            assert any(w.get('threadId') == thread and '快速模式' in w['message'] for w in warnings)
            assert not (root/'muxwing-compact'/'status.json').exists()
            assert not (root/'muxwing-compact'/'status').exists()
            assert not (root/'muxwing-compact'/'fast-models.json').exists()
            assert 'mw_fast/' not in config.read_text()
            assert all('mw_fast/' not in f.read_text() for f in (root/'sessions').rglob('*.jsonl'))
            print('PASS: profile Fast switch without compression, one model row, manual standard retry.')
            return
        options={'cwd':str(root)}
        if tools:
            options['dynamicTools']=[dict(type='function',name='probe_step',description='Local test',inputSchema=dict(type='object',properties={'step':{'type':'integer'}}))]
        send('thread/start',options,2)
        t=wait(lambda o:o.get('id')==2)['result']['thread']['id']
        if mid_task_goal_pause:
            objective = 'Complete the local synthetic task and return OK'
            goal_budget = 100000
            send('thread/goal/set', dict(threadId=t, objective=objective, tokenBudget=goal_budget,
                                         status='active', origin='user'), 'goal-start')
            goal = wait(lambda o: o.get('id') == 'goal-start')['result']['goal']
            assert (goal['status'], goal['objective'], goal['tokenBudget']) == ('active', objective, goal_budget), goal
        def thread_state(phase):
            # Status writes are debounced independently from protocol output.
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                for status in (root/'muxwing-compact'/'status'/'isolated').glob('*.json'):
                    value = json.loads(status.read_text()).get('threads', {}).get(t, {})
                    if value.get('phase') == phase:
                        return value
                time.sleep(.02)
            raise AssertionError('No compact status phase '+phase)
        if native:
            for i in range(2):
                send('turn/start', {'threadId': t, 'input': [{'type': 'text', 'text': f'input-{i}-end'}]}, i+3)
                wait(lambda o: o.get('id') == i+3)
                result = wait(lambda o: o.get('method') == 'turn/completed')['params']['turn']
                expected = 'failed' if native_incompatible and i == 1 else 'completed'
                assert result['status'] == expected, result
            if native_direct:
                assert native_triggers == ([False, True] if native_incompatible else [False, True, False]), native_triggers
                assert not (root/'muxwing-compact').exists()
                if native_incompatible:
                    assert any('expected exactly one compaction output item' in str(e) for e in errors), errors
            else:
                assert native_triggers == [False, False, False], native_triggers
                state = json.loads((root/'muxwing-compact'/(t+'.json')).read_text())
                assert (state['count'], state['compactions'], state['source']) == (1, 1, 'external'), state
            print('PASS: native compaction path and payload contract', sys.argv[3:])
            return
        if turn_limit:
            send('turn/start', {'threadId': t, 'input': [{'type': 'text', 'text': 'test'}]}, 3)
            wait(lambda o: o.get('id') == 3)
            result = wait(lambda o: o.get('method') == 'turn/completed')['params']['turn']
            assert result['status'] == 'failed', result
            assert not unexpected_request.wait(.4), 'provider limit was retried automatically'
            state = thread_state('limit')
            assert state['count'] == 0 and state['compactions'] == 0, state
            assert '/compact' in state['reason'], state
            assert len(requests) == 1 and not calls, (requests, calls)
            print('PASS: exact provider turn limit exposed without replay or automatic compaction')
            return
        if turn_limit_summary:
            for i in range(2):
                send('turn/start', {'threadId': t, 'input': [{'type': 'text', 'text': f'input-{i}-end'}]}, i+3)
                wait(lambda o: o.get('id') == i+3)
                result = wait(lambda o: o.get('method') == 'turn/completed')['params']['turn']
                assert result['status'] == 'completed', result
            send('turn/start', {'threadId': t, 'input': [{'type': 'text', 'text': 'input-2-end'}]}, 5)
            rejected = wait(lambda o: o.get('id') == 5)
            assert rejected.get('error'), rejected
            assert not unexpected_request.wait(.4), 'summary limit replayed its queued input'
            state = thread_state('limit')
            assert state['count'] == 2 and state['compactions'] == 0, state
            assert len(requests) == 3 and markers == [0, 1, None], (requests, markers)
            print('PASS: summary turn limit rejects queued input without submitting it')
            return
        if tools:
            send('turn/start',{'threadId':t,'input':[{'type':'text','text':'test'}]},3)
            wait(lambda o:o.get('id')==3)
            if mid_task_pause:
                for expected in ['interrupted', 'completed']:
                    result = wait(lambda o: o.get('method') == 'turn/completed')['params']['turn']
                    assert result['status'] == expected, result
                assert calls == ['call_1', 'call_2'], calls
                assert not unexpected_request.wait(.4), 'compaction started an automatic continuation'
                state = thread_state('paused')
                assert state['midTask'] is True and state['resume'] is False, state
                assert state['count'] == 0 and state['compactions'] == 1, state
                assert len(requests) == 3, requests
                if mid_task_goal_pause:
                    send('thread/goal/get', {'threadId': t}, 'goal-after')
                    goal = wait(lambda o: o.get('id') == 'goal-after')['result']['goal']
                    assert (goal['status'], goal['objective'], goal['tokenBudget']) == ('paused', objective, goal_budget), goal
                    assert not unexpected_request.wait(.4), 'native goal continued after pause-mode compaction'
                send('turn/start', {'threadId': t, 'input': [{'type': 'text', 'text': 'continue unfinished work'}]}, 4)
                wait(lambda o: o.get('id') == 4)
                result = wait(lambda o: o.get('method') == 'turn/completed')['params']['turn']
                assert result['status'] == 'completed', result
                state = json.loads((root/'muxwing-compact'/(t+'.json')).read_text())
                assert (state['count'], state['compactions']) == (1, 1), state
                if mid_task_goal_pause:
                    send('thread/goal/get', {'threadId': t}, 'goal-final')
                    goal = wait(lambda o: o.get('id') == 'goal-final')['result']['goal']
                    assert (goal['status'], goal['objective'], goal['tokenBudget']) == ('paused', objective, goal_budget), goal
                    assert not unexpected_goal_resume.wait(.4), 'explicit input unexpectedly reactivated native goal'
                assert len(requests) == 4 and calls == ['call_1', 'call_2'], (requests, calls)
                print('PASS: mid-task compaction pauses, no continuation, explicit user input sends once',
                      'with native goal preserved and paused' if mid_task_goal_pause else '')
                return
            expected_turns = (['interrupted', 'completed'] * 2 + ['completed']
                              if multi_cycle else ['interrupted', 'completed', 'completed'])
            for expected in expected_turns:
                assert wait(lambda o:o.get('method')=='turn/completed')['params']['turn']['status']==expected
            expected_calls = ['call_1', 'call_2'] + (['call_4', 'call_5'] if multi_cycle else [])
            assert calls == expected_calls, calls
        if overlap or fail_summary:
            def submit(i):
                send('turn/start',dict(threadId=t,input=[dict(type='text',text=f'input-{i}-end')]),i+3)
            def completed(i):
                turn = wait(lambda o:o.get('id')==i+3)['result']['turn']['id']
                reply = wait(lambda o:o.get('method')=='turn/completed' and o['params']['turn']['id']==turn)
                assert reply['params']['turn']['status']=='completed'
            for i in range(2):
                submit(i)
                completed(i)
            first_finished=False
            if cancel_summary:
                submit(2)
                assert summary_started.wait(8)
                turn = wait(lambda o: o.get('method') == 'turn/started')['params']['turn']['id']
                send('turn/interrupt', dict(threadId=t, turnId=turn), 7)
                submit(3)
                assert wait(lambda o: o.get('id') == 5)['error']['code'] == -32800
                release_summary.set()
                completed(3)
                assert markers == [0, 1, None, None, 3], markers
                state = json.loads((root/'muxwing-compact'/(t+'.json')).read_text())
                assert (state['count'], state['compactions']) == (1, 1), state
                print('PASS: cancelled summary did not send its original input')
                return
            if manual:
                send('thread/compact/start',dict(threadId=t),7)
                wait(lambda o:o.get('id')==7)
                assert summary_started.wait(8)
                submit(2)
            else:
                submit(2)
                assert summary_started.wait(8)
            submit(3)
            if late:
                # Keep the first post-summary response in flight while the
                # second submission reaches the helper.
                threading.Timer(.4,release_summary.set).start()
            else:
                release_summary.set()
            completed(2)
            first_finished=True
            completed(3)
            assert markers == [0,1,None,2,3],markers
            if manual:
                state=json.loads((root/'muxwing-compact'/(t+'.json')).read_text())
                assert state['source']=='manual' and state['compactions']==1,state
            if fail_summary:
                submit(0)
                completed(0)
                assert markers == [0,1,None,2,3,0],markers
                assert any('已暂停' in w['message'] for w in warnings)
            print('PASS: ordered delivery, single summary',sys.argv[3:])
            return
        for i in range(0 if tools else 3):
            if recover and i == 2:
                timer.cancel()
                p.stdin.close()
                assert p.wait(timeout=10) == 0
                p.stdout.close()
                assert not (root/'muxwing-compact').exists()
                p = app_server(helper, env)
                timer = threading.Timer(32, p.terminate)
                timer.start()
                send('initialize', {'clientInfo': {'name': 'muxwing_probe', 'version': '1'}}, 10)
                wait(lambda o: o.get('id') == 10)
                send('initialized', {})
                send('thread/resume', {'threadId': t}, 11)
                assert wait(lambda o: o.get('id') == 11)['result']['thread']['id'] == t
            send('turn/start',{'threadId':t,'input':[{'type':'text','text':f'input-{i}-end'}]},i+3)
            wait(lambda o:o.get('id')==i+3)
            assert wait(lambda o:o.get('method')=='turn/completed')['params']['turn']['status']=='completed'
        state=json.loads((root/'muxwing-compact'/(t+'.json')).read_text())
        if context_mode or hybrid_count or recover or retry_summary:
            assert state['source']=='muxwing',state
            expected_markers = [0, 1, None, None, 2] if retry_summary else [0, 1, None, 2]
            assert markers == expected_markers, markers
        if adaptive_context:
            assert state['trigger'] == 'context', state
            deadline = time.monotonic() + 4
            while time.monotonic() < deadline:
                snapshots = [json.loads(file.read_text()) for file in
                             (root/'muxwing-compact'/'status'/'isolated').glob('*.json')]
                row = next((snapshot['threads'][t] for snapshot in snapshots
                            if t in snapshot.get('threads', {})), {})
                if row.get('trigger') == 'context' and row.get('phase') == 'idle':
                    assert row['mode'] == 'adaptive', row
                    assert row.get('pendingTrigger') is None, row
                    break
                time.sleep(.02)
            else:
                raise AssertionError('Missing adaptive context trigger in snapshot: '+str(row))
            print('PASS: adaptive mode context trigger persisted and published', flush=True)
        print('count',state['count'],'compactions',state['compactions'])
        assert len(blocked)==int(repeat)
        assert state['count'] == 1 + int(repeat), state
        assert state['compactions'] == 1 + int(multi_cycle), state
        assert len(requests) == 4 + int(repeat) + 3 * int(multi_cycle) + int(retry_summary), requests
        if retry_summary:
            assert any(e.get('willRetry') is True for e in errors), errors
    finally:
        p.stdin.close()
        timer.cancel()
        p.wait(timeout=10)
        server.shutdown()
with tempfile.TemporaryDirectory() as d:
    run(Path(d).resolve())
