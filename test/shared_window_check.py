"""Run with the compiled MuxWingCompact path and stock Codex CLI path.
Temporary home, synthetic prompts, no external keys, loopback test servers only.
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

model = "gpt-6.3-astra"
routes = {}
calls = []
tiers = []
histories = []
prompts = []
tool_calls = []
tool_mode = False
long_mode = False
long_start = 0
ready = threading.Event()
consent = False
desktop = '--desktop' in sys.argv
speed = '--speed' in sys.argv
switch_modes = desktop and '--api-only' in sys.argv
official = switch_modes or '--api-only' not in sys.argv
handoff = '--handoff' in sys.argv
refreshing = '--refresh' in sys.argv
drafts = []
draft_ready = threading.Event()
stall_summary = False


class Mock(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        auth = self.headers.get('Authorization')
        if self.path == '/v1/responses':
            expected = (dict(token='local-offline') if self.server.provider=='openai'
                        else routes[self.server.provider])
            assert auth == 'Bearer ' + expected['token']
            assert body['model'] == model
            calls.append((self.server.provider, body['model']))
            tiers.append(body.get('service_tier'))
            histories.append(str(body['input']))
            if stall_summary:
                time.sleep(18)
                return
            rid = 'resp_mock_'+str(len(calls))
            events = [
                {'type': 'response.created', 'response': {'id': rid}},
                {'type': 'response.output_item.done', 'item': {
                    'type': 'message', 'id': 'msg_'+rid, 'role': 'assistant',
                    'content': [{'type': 'output_text', 'text': 'OK'}]}},
                {'type': 'response.completed', 'response': {'id': rid, 'status': 'completed', 'usage': {'input_tokens': 12, 'output_tokens': 2, 'total_tokens': 14}}}
            ]
            if tool_mode and not tool_calls:
                events[1]['item'] = dict(type='function_call', id='fc_probe', name='probe_step',
                                         call_id='probe_call', arguments='{}', status='completed')
            step = len(calls)-long_start
            if long_mode and step in (1, 2):
                events[1]['item'] = dict(type='function_call', id='fc_'+str(step), name='probe_step',
                                         call_id='call_'+str(step), arguments=json.dumps({'step':step}), status='completed')
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for event in events:
                self.wfile.write(('event: '+event['type']+'\ndata: '+json.dumps(event)+'\n\n').encode())
            return
        assert auth == 'Bearer local-test'
        if self.path == '/confirm':
            prompts.append(body)
        if self.path == '/ready':
            ready.set()
        if self.path == '/draft':
            drafts.append(body)
            draft_ready.set()
        manifest = {'routes': routes, 'official': official, 'handoff': handoff,
                    'speedPicker': speed,
                    'suggestApiOnly': switch_modes and official}
        if self.path == '/routes' and refreshing:
            a, b = routes
            manifest.update(refreshing=True, routes={
                a: dict(routes[a], ids=[model, 'cache-only']),
                b: dict(routes[b], ids=[], preferred=''),
            })
        data = json.dumps(manifest if self.path == '/routes'
                          else {'ok': False, 'handoff': body['ticket']} if self.path == '/confirm' and handoff and consent and 'ticket' in body
                          else {'ok': self.path == '/ready' or consent}).encode()
        self.send_response(200)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def serve(provider):
    server = ThreadingHTTPServer(('127.0.0.1', 0), Mock)
    server.provider = provider
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server.server_port


for n in ['a', 'b']:
    key = 'mw_' + n * 24
    routes[key] = dict(ids=[model], preferred=model, port=serve(key), token=n+'-key', name='日常' if n=='a' else 'Demo API', fastMode=False)
if '--compact' in sys.argv:
    next(iter(routes.values()))['compact'] = dict(threshold=2, resume=True)
elif handoff and '--no-compression' not in sys.argv:
    # Real aggregate launches enable hooks even below the threshold.
    for route in routes.values():
        route['compact'] = dict(threshold=90, resume=False)
port = serve('control')
with tempfile.TemporaryDirectory() as tmp:
    (Path(tmp)/'config.toml').write_text('''cli_auth_credentials_store = "file"
model_provider = "muxwing_offline"
[model_providers.muxwing_offline]
name = "MuxWing offline"
base_url = "http://127.0.0.1:1/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
''')
    env = {k: os.environ[k] for k in ('PATH','SystemRoot','WINDIR') if k in os.environ}
    env.update(OPENAI_API_KEY="", OPENAI_BASE_URL="", CODEX_API_KEY="", HOME=tmp, USERPROFILE=tmp, CODEX_HOME=tmp, MUXWING_TOKEN='local-test',
               MUXWING_PORT=str(port), MUXWING_STOCK_CLI=str(Path(sys.argv[2]).resolve()),
               MUXWING_COMPACT_RUN='mock', MUXWING_COMPACT_LIMIT='90',
               HTTP_PROXY='http://127.0.0.1:1', HTTPS_PROXY='http://127.0.0.1:1', NO_PROXY='127.0.0.1')
    if (handoff and desktop) or switch_modes:
        # Exercise the official -> API direction without an account or an external endpoint.
        loopback = f"http://127.0.0.1:{serve('openai')}/v1"
        if handoff:
            env.update(OPENAI_BASE_URL=loopback, OPENAI_API_KEY='local-offline')
        config = Path(tmp)/'config.toml'
        config.write_text(f'openai_base_url = "{loopback}"\n'+config.read_text())
        (Path(tmp)/'auth.json').write_text(json.dumps({'OPENAI_API_KEY':'local-offline'}))
    p = subprocess.Popen([str(Path(sys.argv[1]).resolve()), 'app-server'], cwd=tmp, env=env,
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    timer = threading.Timer(40, p.kill)
    timer.start()

    settings_events = {}
    def receive(line):
        packet = json.loads(line)
        if packet.get('method') == 'thread/settings/updated':
            params = packet['params']
            settings_events[params['threadId']] = params['threadSettings']
        return packet

    def rpc(i, method, **params):
        packet = dict(method=method, params=params)
        if i:
            packet['id'] = i
        print(json.dumps(packet), file=p.stdin, flush=True)
        if i:
            for line in p.stdout:
                reply = receive(line)
                if reply.get('id') == i:
                    return reply
            raise RuntimeError('Unexpected end at '+method)

    def result(*args, **kwargs):
        reply = rpc(*args, **kwargs)
        assert 'error' not in reply, str(reply.get('error'))[:200]
        return reply['result']

    def picker_restore(thread, previous):
        # Validate the source after navigation or cancellation.
        while thread not in settings_events:
            receive(p.stdout.readline())
        restored = settings_events[thread]
        assert restored['effort'] == previous['reasoningEffort']
        assert restored['collaborationMode']['settings']['reasoning_effort'] == previous['collaborationMode']['settings']['reasoning_effort']
        return restored

    def check_speed_menu(choices):
        if not speed:
            return
        assert not any(r['model'].startswith('mw_fast/') for r in choices)
        for provider in routes:
            rows = [r for r in choices if r['model'] == provider+'/'+model]
            assert len(rows) == 1
            assert '⚡' not in rows[0]['displayName']
            assert not rows[0].get('serviceTiers')
            assert not rows[0].get('additionalSpeedTiers')
            assert rows[0].get('defaultServiceTier') is None

    def restart(i, early_model=None):
        global p, timer
        timer.cancel()
        p.stdin.close()
        p.wait(timeout=8)
        ready.clear()
        p = subprocess.Popen([str(Path(sys.argv[1]).resolve()), 'app-server'], cwd=tmp, env=env,
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        timer = threading.Timer(40, p.kill)
        timer.start()
        result(i,'initialize',clientInfo={'name':'muxwing_test','version':'1'})
        assert ready.wait(6)
        if early_model is not None:
            assert result('early-read', 'config/read')['config']['model'] == early_model
        check_speed_menu(result(i+1,'model/list')['data'])

    try:
        result('__codex_initialize__' if desktop else 1, 'initialize',
               capabilities=dict(experimentalApi=desktop), clientInfo={'name': 'muxwing_test', 'version': '1'})
        if desktop:
            # Desktop can request models and create a thread without an
            # initialized notification. No turn is sent to the official API.
            picker = result('model/list:first', 'model/list')['data']
            assert any(row['model'].endswith(model) for row in picker)
            if refreshing:
                a, b = routes
                cached = {row['model'] for row in picker}
                assert a+'/cache-only' in cached and b+'/'+model not in cached
                refreshing = False
                refreshed = {row['model'] for row in result('model/list:fresh', 'model/list')['data']}
                assert a+'/cache-only' not in refreshed and b+'/'+model in refreshed and not calls
                print('PASS: cached choices replaced and slow provider added without restart.', flush=True)
            if official:
                first = result('thread/start:first', 'thread/start', model=model,
                               cwd=tmp, approvalPolicy='never', sandbox='read-only')
                assert first['modelProvider'] == 'openai' and not calls
            if switch_modes:
                # Start as mixed with a saved login and official default. A
                # provider-only launch must never adopt this account or chat.
                original = first['thread']['id']
                result('name', 'thread/name/set', threadId=original, name='mock official')
                result('select-official', 'config/batchWrite', edits=[
                    dict(keyPath='model', value=model, mergeStrategy='replace')])
                login = result('mixed-account', 'account/read', refreshToken=False)
                assert login['requiresOpenaiAuth'] and login['account']['type'] == 'apiKey'
                saved_login = (Path(tmp)/'auth.json').read_bytes()
                official = False
                restart(200)
                account = result('api-account', 'account/read', refreshToken=False)
                assert account['account'] is None and not account['requiresOpenaiAuth']
                config = result('api-config', 'config/read')['config']
                assert config['cli_auth_credentials_store'] == 'ephemeral'
                assert config['model_provider'] in routes
                assert config['model'] is None
                assert original not in {t['id'] for t in result('api-list', 'thread/list')['data']}
                assert 'error' in rpc('no-official', 'thread/resume', threadId=original)
                assert 'error' in rpc('no-official-start', 'thread/start', model=model, modelProvider='openai')
                assert not calls
                print('PASS: API-only startup isolated the saved account and official chat.', flush=True)
        else:
            rpc(None, 'initialized')
        assert ready.wait(6), 'Multi-provider handshake missing'
        visible = result(3, 'modelProvider/list')['data']
        assert {p['id'] for p in visible} == set(routes) | ({'openai'} if official else set())
        choices = result(2, 'model/list')['data']
        selected = [r for r in choices if r['model'].endswith(model)]
        print('Picker:', [r['displayName'] for r in selected],flush=True)
        assert len(selected) == int(official) + 2
        check_speed_menu(choices)
        originals = []
        for i, key in enumerate(routes):
            alias = key + '/' + model
            thread = result(10+i, 'thread/start', model=alias, cwd=tmp, approvalPolicy='never', sandbox='read-only')
            assert thread['modelProvider'] == key and thread['model'] == alias
            tid = thread['thread']['id']
            originals.append(tid)
            user = [{'type': 'text', 'text': 'Reply OK only.'}]
            result(20+i, 'turn/start', threadId=tid, model=alias,
                   input=[dict(type='text', text='marker-'+str(i))])
            for line in p.stdout:
                packet = json.loads(line)
                if packet.get('method') == 'turn/completed':
                    assert packet['params']['turn']['status']=='completed',str(packet)[:240]
                    break
            assert calls == [(k, model) for k in list(routes)[:i+1]], calls
        other = list(routes)[0]+'/'+model
        assert 'error' in rpc(31,'turn/start',threadId=tid,model='mw_missing/unknown',input=user)
        consent = True
        a, b = routes
        def send(i, t, target, message=user, **args):
            start = len(calls)
            result(i, 'turn/start', threadId=t, input=message, **args)
            for line in p.stdout:
                packet = json.loads(line)
                if packet.get('method') == 'item/tool/call':
                    tool_calls.append(packet['params']['callId'])
                    print(json.dumps(dict(id=packet['id'], result=dict(success=True,
                        contentItems=[dict(type='inputText', text='tool-marker')]))), file=p.stdin, flush=True)
                if packet.get('method') == 'turn/completed' and packet['params']['threadId']==t:
                    assert packet['params']['turn']['status']=='completed', str(packet)[:300]
                    break
            assert calls[start:] and all(k == target for k, _ in calls[start:]), calls

        # The picker changes settings before sending a message. A fresh
        # turn may omit the model. Neither operation should fork the thread.
        settings_events.clear()
        picker = dict(mode='default', settings=dict(model=other, reasoning_effort='medium',
                                                    developer_instructions=None))
        result(32, 'thread/settings/update', threadId=tid, model=other,
               **({'collaborationMode': picker} if desktop else {}))
        next_turn = {}
        if desktop:
            # Desktop prefers collaborationMode over the top-level model.
            # The settings event can arrive before or after the RPC reply.
            while tid not in settings_events:
                receive(p.stdout.readline())
            changed = settings_events[tid]
            mode = changed['collaborationMode']
            assert changed['model'] == mode['settings']['model'] == other, (
                changed['model'], mode['settings']['model'], other)
            next_turn['collaborationMode'] = mode
        assert len(calls)==2
        assert not prompts, prompts
        send(33, tid, a, **next_turn)
        assert calls[2:] == [(a, model)], calls
        assert 'marker-1' in histories[-1] and 'marker-0' not in histories[-1]
        assert result(34,'thread/read',threadId=tid,includeTurns=False)['thread']['model']==other
        send(35, tid, b, model=alias)
        assert not prompts, prompts
        result(36, 'thread/settings/update', threadId=tid, model=other)
        assert not prompts
        assert len(calls)==4
        recent = result(37,'thread/list')['data']
        assert {t['id'] for t in recent if t['modelProvider'] in routes}==set(originals)
        selected_thread = next(t for t in recent if t['id']==tid)
        assert selected_thread['model']==other
        rollout = selected_thread['path']
        assert rollout
        print('PASS: picker update, A/B/A, history, no prompt, fork or replay.',flush=True)

        if '--compact' in sys.argv:
            for i in range(2):
                send(60+i, originals[0], a, model=other)
            counts=json.loads((Path(tmp)/'muxwing-compact'/(originals[0]+'.json')).read_text())
            assert counts['compactions']==1 and counts['count']==1, counts
            assert len(calls)==7 and all(k==a for k,m in calls[4:]),calls
            print('PASS: threshold 2, one compaction and one follow-up.', flush=True)

        # Reproduce the desktop saving B globally, then opening both an
        # official conversation and a B conversation that had switched to A.
        if desktop and official:
            original = first['thread']['id']
            result('name','thread/name/set',threadId=original,name='mock official')
            result('picker-default','config/batchWrite',edits=[
                dict(keyPath='model',value=alias,mergeStrategy='replace'),
                dict(keyPath='model_reasoning_effort',value='medium',mergeStrategy='replace')])
        restart(70)
        if desktop and official:
            before = len(calls)
            labels = {row['model']:row['displayName'] for row in result('desktop-menu','model/list')['data']}
            saved = result('global','config/read')['config']['model']
            assert saved == alias
            restored = result('old-official','thread/resume',threadId=original,model=saved)
            assert restored['modelProvider'] == 'openai'
            assert restored['model'] == restored['collaborationMode']['settings']['model'] == model, restored['model']
            assert restored['thread']['model'] == model
            assert labels[restored['model']].endswith(' · 官方')
            if not handoff:
                rejected = rpc('select-api','thread/settings/update',threadId=original,model=other)
                assert '新建聊天' in rejected['error']['message']
                assert (prompts[-1]['from'],prompts[-1]['to']) == ('openai',a)
                assert result('unchanged','thread/read',threadId=original,includeTurns=False)['thread']['model']==model
                assert len(prompts)==1
            fresh = result('new-default','thread/start',cwd=tmp)
            assert fresh['modelProvider'] == b and fresh['model'] == alias
            assert labels[fresh['model']].endswith(' · Demo API')
            assert len(calls)==before
            print('PASS: global B stayed on new chat only, official resumed as official.', flush=True)
        before = len(calls)
        prompt_count = len(prompts)
        resumed=result(72,'thread/resume',threadId=tid,path=rollout,model=alias)
        assert resumed['thread']['id']==tid and resumed['model']==other, resumed['model']
        rejoined=result('rejoin','thread/resume',threadId=tid,path=rollout,model=alias)
        assert rejoined['thread']['id']==tid and rejoined['model']==other
        by_id=result('by-id','thread/resume',threadId=tid)
        assert by_id['thread']['id']==tid and by_id['model']==other
        assert len(calls)==before
        for reply in (resumed, rejoined, by_id):
            assert reply['collaborationMode']['settings']['model'] == other
        send(73,tid,a,message=[dict(type='text',text='after-restart-marker')],
             collaborationMode=by_id['collaborationMode'])
        # The history scan must restore the prior turns before submission,
        # triggering a compression before the queued message at threshold 2.
        compacted = 0
        if '--compact' in sys.argv:
            counter = Path(tmp)/'muxwing-compact'/(tid+'.json')
            compacted = json.loads(counter.read_text())['compactions']
            assert compacted == 1, counter.read_text()
        assert calls[before:] == [(a, model)] * (1 + compacted), calls
        assert ['after-restart-marker' in h for h in histories[before:]] == [False]*compacted+[True]
        assert 'marker-1' in histories[before] and 'marker-0' not in histories[before]
        assert len(prompts)==prompt_count
        if desktop and official:
            assert labels[by_id['collaborationMode']['settings']['model']].endswith(' · 日常')
        print('PASS: restart, path and ID resume retained selection and history without replay.',flush=True)
        test = result(74, 'thread/start',model=other,cwd=tmp,approvalPolicy='never',sandbox='read-only',
                   dynamicTools=[dict(type='function',name='probe_step',description='Local test',
                                      inputSchema=dict(type='object',properties={}))])['thread']['id']
        result(75,'thread/settings/update',threadId=test,model=alias)
        tool_mode=True
        send(76,test,b)
        assert tool_calls==['probe_call'] and 'tool-marker' in histories[-1],tool_calls
        print('PASS: tool executed once and returned to the selected API.',flush=True)
        tool_mode = False
        if '--compact' in sys.argv:
            long_mode = True
            long_start = len(calls)
            long_tid = result(77,'thread/start',model=alias,cwd=tmp,approvalPolicy='never',sandbox='read-only',
                         dynamicTools=[dict(type='function',name='probe_step',description='Local test',
                                          inputSchema=dict(type='object',properties={'step':{'type':'integer'}}))])['thread']['id']
            result(78,'thread/settings/update',threadId=long_tid,model=other)
            result(79,'turn/start',threadId=long_tid,input=user)
            statuses = []
            for line in p.stdout:
                packet=json.loads(line)
                if packet.get('method')=='item/tool/call':
                    tool_calls.append(packet['params']['callId'])
                    print(json.dumps(dict(id=packet['id'], result=dict(success=True,
                        contentItems=[dict(type='inputText',text='done_'+str(len(tool_calls)))]))),file=p.stdin,flush=True)
                if packet.get('method')=='turn/completed' and packet['params']['threadId']==long_tid:
                    statuses.append(packet['params']['turn']['status'])
                    if len(statuses)==3:
                        break
            assert statuses==['interrupted','completed','completed'],statuses
            assert tool_calls==['probe_call','call_1','call_2'],tool_calls
            assert calls[long_start:]==[(a,model)]*4,calls
            assert 'dynamicToolCall, dynamicToolCall' in histories[-1]
            print('PASS: selected API handled tools, mid-turn compaction and continuation once.',flush=True)
        if official and not handoff:
            # The mock answers yes to every request. The router must still
            # reject both directions without forwarding a turn or creating a fork.
            before = len(calls)
            original = result(84, 'thread/start', model=model, cwd=tmp,
                              approvalPolicy='never', sandbox='read-only')['thread']['id']
            previous = {t['id'] for t in result(85, 'thread/list')['data']}
            for i, source, target in [(86, test, model), (92, original, alias)]:
                for j, method in enumerate(['thread/settings/update', 'thread/settings/update',
                                             'turn/start', 'thread/fork']):
                    extra = {'input':user} if method == 'turn/start' else {}
                    reply = rpc(i+j, method, threadId=source, model=target, **extra)
                    assert '新建聊天' in reply['error']['message'], reply
                assert {t['id'] for t in result(i+4,'thread/list')['data']} == previous
                assert len(calls) == before
            assert result(97, 'thread/read', threadId=test, includeTurns=False)['thread']['model']==alias
            assert result(98, 'thread/read', threadId=original, includeTurns=False)['thread']['modelProvider']=='openai'
            print('PASS: both official/API directions blocked without switch, fork or replay.',flush=True)
        if handoff:
            assert official
            before = len(calls)
            settings_events.clear()
            started = time.monotonic()
            # Override the global medium default for the new thread only.
            mode = dict(mode='default', settings=dict(model=model, reasoning_effort='high',
                                                      developer_instructions=None))
            assert result(99, 'thread/settings/update', threadId=tid, model=model, effort='high', collaborationMode=mode) == {}
            assert draft_ready.wait(20), 'Missing draft callback'
            print('Picker to draft on loopback: %.3fs' % (time.monotonic()-started), flush=True)
            assert len(drafts)==1 and 'thread' in drafts[0], drafts[0].get('failure')
            assert drafts[0]['ticket']==prompts[-1]['ticket']
            doc=drafts[0]['draft']
            if sys.platform == 'darwin':
                record = drafts[0]['document']
                assert (record['from'],record['to']) == ('日常','官方订阅')
                assert record['pending']=='' and 'marker-1' in record['body']
            assert 'marker-1' in doc and 'marker-0' not in doc and 'OK' in doc
            assert len(calls)==before
            new=drafts[0]['thread']
            assert new!=tid
            # Drain stdout through a separate round trip before opening the
            # draft. An immediate restore races the renderer even after flush.
            time.sleep(0.45)  # Simulate a renderer slower than the cancel grace period.
            result('drain', 'thread/read', threadId=tid, includeTurns=False)
            assert tid not in settings_events, 'Source restored before Desktop opened the draft'
            fresh=result(100,'thread/resume',threadId=new)
            restored=picker_restore(tid, by_id)
            assert restored['model']==restored['collaborationMode']['settings']['model']==other
            assert restored['modelProvider']==b and restored['cwd']==tmp
            assert fresh['modelProvider']=='openai' and fresh['model']==model and fresh['thread']['turns']==[]
            assert fresh['reasoningEffort'] == fresh['collaborationMode']['settings']['reasoning_effort'] == 'high', fresh['reasoningEffort']
            assert result(101,'thread/read',threadId=tid,includeTurns=False)['thread']['model']==other
            assert len(calls)==before
            print('PASS: picker reply before API restore, local draft, empty official thread with high effort.',flush=True)
            if desktop:
                # Now switch back, starting from a real, completed mock official turn.
                send(102,new,'openai',message=[dict(type='text',text='official-history-only')],model=model)
                restart(110)
                original=result(112,'thread/resume',threadId=new,model=alias)
                assert original['model']==original['collaborationMode']['settings']['model']==model
                assert original['modelProvider']=='openai'
                before=len(calls)
                draft_ready.clear()
                mode=dict(mode='default',settings=dict(model=other,reasoning_effort='low',
                                                       developer_instructions=None))
                for consent in (False,True):
                    settings_events.clear()
                    reply=rpc('to-star','thread/settings/update',threadId=new,model=other,collaborationMode=mode)
                    assert reply['result']=={} and (prompts[-1]['from'],prompts[-1]['to'])==('openai',a)
                    if not consent:
                        assert new not in settings_events
                        restored=picker_restore(new, original)
                        assert restored['model']==restored['collaborationMode']['settings']['model']==model
                        assert len(drafts)==1 and len(calls)==before
                        assert result(113,'thread/read',threadId=new,includeTurns=False)['thread']['model']==model
                assert draft_ready.wait(35) and len(drafts)==2
                draft=drafts[-1]
                assert draft['ticket']==prompts[-1]['ticket'] and 'OK' in draft['draft']
                assert len(calls)==before and 'official-history-only' in draft['draft']
                star=draft['thread']
                assert star not in (tid,new)
                result('drain-star', 'thread/read', threadId=new, includeTurns=False)
                assert new not in settings_events
                target=result(114,'thread/resume',threadId=star,model=alias)
                restored=picker_restore(new, original)
                assert restored['model']==restored['collaborationMode']['settings']['model']==model
                assert target['modelProvider']==a and target['thread']['turns']==[]
                assert target['reasoningEffort'] == target['collaborationMode']['settings']['reasoning_effort'] == 'low', target['reasoningEffort']
                assert target['model']==target['collaborationMode']['settings']['model']==other
                assert len(calls)==before
                # Edit the draft before pressing send. No previous content should be replayed.
                send(115,star,a,message=[dict(type='text',text='MW-STAR-01')],
                     collaborationMode=target['collaborationMode'])
                assert calls[before:]==[(a,model)]
                assert 'MW-STAR-01' in histories[-1] and 'official-history-only' not in histories[-1]
                assert result(116,'thread/read',threadId=new,includeTurns=False)['thread']['model']==model
                print('PASS: official -> 日常, cancel, low effort, no autosend, one manual turn to 日常.',flush=True)
            # Exercise long-history summarization and a blocked send separately.
            assert result('long-resume','thread/resume',threadId=tid)['model']==other
            send(117,tid,a,message=[dict(type='text',text='long-history-'+'x'*1400)],model=other)
            before=len(calls)
            draft_ready.clear()
            reply=rpc(118,'turn/start',threadId=tid,model=model,
                      input=[dict(type='text',text='pending only'),dict(type='image',url='ignored')])
            assert 'error' in reply and draft_ready.wait(20)
            doc=drafts[-1]['draft']
            assert '## 对话摘要' in doc and doc.endswith('pending only') and 'ignored' not in doc
            if sys.platform == 'darwin':
                record = drafts[-1]['document']
                assert record['pending']=='pending only' and 'pending only' not in record['body']
                assert 'ignored' not in str(record)
            assert calls[before:]==[(a,model)] and 'long-history-' in histories[-1]
            assert 'pending only' not in histories[-1] and 'marker-0' not in histories[-1]
            print('PASS: long history summarized by selected API, pending text only in draft.',flush=True)
            if '--slow-summary' in sys.argv:
                before = len(calls)
                draft_ready.clear()
                settings_events.clear()
                stall_summary = True
                started = time.monotonic()
                assert result(119,'thread/settings/update',threadId=tid,model=model)=={}
                assert draft_ready.wait(15), 'No local excerpt after source timeout'
                elapsed = time.monotonic() - started
                assert calls[before:]==[(a,model)]
                doc = drafts[-1]['draft']
                assert '未生成摘要' in doc and 'marker-1' in doc and 'pending only' not in doc
                assert drafts[-1]['thread'] != tid
                print('PASS: stalled source -> local excerpt in %.2fs, no retry or autosend.' % elapsed,flush=True)
                stall_summary = False
                # No resume event (cached view or ignored link) must not
                # permanently lock the original conversation.
                restored = picker_restore(tid, by_id)
                assert restored['model']==other
                assert result('reopen-source','thread/resume',threadId=tid)['model']==other
                print('PASS: no draft resume -> source restored and unlocked.',flush=True)
        if switch_modes:
            before = len(calls)
            official = True
            restart(210)
            assert (Path(tmp)/'auth.json').read_bytes() == saved_login
            assert result('mixed-again', 'account/read', refreshToken=False) == login
            assert result('mixed-config', 'config/read')['config']['model'] == model
            assert result('official-again', 'thread/resume', threadId=original)['modelProvider'] == 'openai'
            assert result('api-again', 'thread/resume', threadId=tid)['model'] == other
            assert len(calls) == before and all(site in routes for site, _ in calls)
            print('PASS: mixed mode restored login, model preference and both histories without sending.', flush=True)

            # Same model on two sites. Select the second one in mixed mode,
            # then reopen API-only and omit both model and provider, as the
            # new-chat composer may do. Only B should receive this message.
            result('select-b', 'config/batchWrite', edits=[
                dict(keyPath='model', value=alias, mergeStrategy='replace')])
            official = False
            restart(220)
            assert result('saved-b', 'config/read')['config']['model'] == b+'/'+model
            fresh = result('api-new', 'thread/start', cwd=tmp, approvalPolicy='never', sandbox='read-only')
            assert fresh['modelProvider'] == b and fresh['model'] == alias
            assert len(calls) == before
            send('api-send', fresh['thread']['id'], b, message=[dict(type='text', text='api-only-new-chat')])
            assert calls[before:] == [(b, model)]
            assert 'api-only-new-chat' in histories[-1] and 'marker-1' not in histories[-1]
            assert (Path(tmp)/'auth.json').read_bytes() == saved_login
            print('PASS: API-only new chat retained B, sent once only to B and preserved the login.', flush=True)
        if speed:
            assert not any(tiers), tiers
            # The editor saves one policy per profile. Reopening the window
            # loads A as Fast and B as Standard, with one row per model.
            routes[a]['fastMode'] = True
            result('pick-model', 'config/batchWrite', edits=[
                dict(keyPath='model', value=other, mergeStrategy='replace'),
                dict(keyPath='service_tier', value='priority', mergeStrategy='replace')])
            restart(225, early_model=other)
            assert result('read-model', 'config/read')['config']['model'] == other
            config_text = (Path(tmp)/'config.toml').read_text()
            assert 'mw_fast/' not in config_text and 'service_tier' not in config_text
            quick = result('fresh-fast', 'thread/start', cwd=tmp, sandbox='read-only')
            assert quick['model'] == other and quick['modelProvider'] == a
            target = quick['thread']['id']
            count = len(calls)
            title = rpc('title', 'thread/start', threadSource='thread_title',
                        ephemeral=True, model=alias, cwd=tmp)
            assert '自动标题' in title['error']['message']
            assert 'error' in rpc('title-turn', 'turn/start', threadId=target,
                                  turnTrigger='thread_title', input=user)
            assert len(calls) == count
            send('send-fast', target, a, serviceTier=None)
            assert tiers[-1] == 'priority', tiers
            # A model change may echo both speed fields from the old provider.
            send('change-to-b', target, b, model=alias, serviceTier='priority',
                 serviceTierForTurn='priority')
            assert tiers[-1] is None, tiers
            settings_events.clear()
            result('change-to-a', 'thread/settings/update', threadId=target, model=other)
            while target not in settings_events:
                receive(p.stdout.readline())
            mode = settings_events[target]['collaborationMode']
            assert mode['settings']['model'] == settings_events[target]['model'] == other
            send('back-fast', target, a, collaborationMode=mode)
            assert tiers[-1] == 'priority', tiers
            restart(230, early_model=other)
            restored = result('resume-fast', 'thread/resume', threadId=target, model=alias)
            assert restored['model'] == restored['collaborationMode']['settings']['model'] == other
            send('restored-fast', target, a, collaborationMode=restored['collaborationMode'])
            assert tiers[-1] == 'priority', tiers
            routes[a]['fastMode'] = False
            restart(235, early_model=other)
            result('resume-standard', 'thread/resume', threadId=target)
            send('send-standard', target, a, serviceTier='priority', serviceTierForTurn='priority')
            assert tiers[-1] is None, tiers
            assert not (Path(tmp)/'muxwing-compact'/'fast-models.json').exists()
            assert all('mw_fast/' not in f.read_text() for f in (Path(tmp)/'sessions').rglob('*.jsonl'))
            print('PASS: profile Fast/Standard, one model row, same-name routing, resume and stale speed overrides.', flush=True)
        saved = routes.pop(a)
        restart(80)
        assert 'error' in rpc(82,'thread/resume',threadId=tid,path=rollout,model=alias)
        assert 'error' in rpc(83,'turn/start',threadId=tid,model=alias,input=user)
        print('PASS: unavailable destination blocked without fallback.')
        if speed and not official:
            # With B as the only possible destination a title is safe, but
            # must use Standard while the profile's normal chat uses Fast.
            routes[b]['fastMode'] = True
            restart(240)
            result('only-b', 'config/batchWrite', edits=[
                dict(keyPath='model', value=alias, mergeStrategy='replace')])
            count = len(calls)
            title = result('single-title', 'thread/start', threadSource='thread_title',
                           ephemeral=True, model=alias, cwd=tmp)
            assert title['model'] == alias and title['thread']['model'] == alias
            send('single-title-turn', title['thread']['id'], b, model=alias,
                 serviceTier='priority', serviceTierForTurn='priority')
            assert calls[count:] == [(b, model)] and tiers[-1] is None
            assert result('after-title', 'config/read')['config']['model'] == alias
            chat = result('single-chat', 'thread/start', cwd=tmp)
            send('single-chat-turn', chat['thread']['id'], b)
            assert tiers[count:] == [None, 'priority']
            print('PASS: single-site title on Standard, normal chat uses profile Fast.')
    finally:
        timer.cancel()
        p.stdin.close()
        p.wait(timeout=5)
