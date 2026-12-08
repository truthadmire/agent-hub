"""hub.py NAME APP : fresh repo, isolated data dir, dispatch through AgentHubMCP with no preset, wait, export."""
import json, os, pathlib, shutil, sqlite3, subprocess, sys, time, tempfile
S = pathlib.Path(__file__).resolve().parent; name, app = sys.argv[1:3]
work = pathlib.Path(tempfile.mkdtemp(prefix=f'agenthub-acad.{name}.')); data = work/'data'; data.mkdir(mode=0o700); repo = work/'second-model-paper'
shutil.copytree(S/'seed', repo)
for c in (['init','-q','-b','main'],['add','-A'],['-c','user.name=qa','-c','user.email=qa@example.invalid','commit','-qm','seed']): subprocess.run(['git','-C',repo,*c],check=True)
env = dict(os.environ, AGENTHUB_DATA_DIR=str(data)); log = open(S/f'runs/{name}.app.log','w')
p = subprocess.Popen([app+'/Contents/MacOS/AgentHub','-ApplePersistenceIgnoreState','YES'],env=env,stdout=log,stderr=log)
print('work',work,flush=True)
def call(tool, timeout=150, **a):
    m = subprocess.run([S/'mcp','--data-dir',data,'--client','evaluation'],input=json.dumps({'jsonrpc':'2.0','id':1,'method':'initialize','params':{}})+'\n'+json.dumps({'jsonrpc':'2.0','id':2,'method':'tools/call','params':{'name':tool,'arguments':a}})+'\n',capture_output=True,text=True,timeout=timeout)
    r = [json.loads(l) for l in m.stdout.splitlines()]; r = next(x for x in r if x.get('id')==2)['result']; t = r['content'][0]['text']
    if r.get('isError'): raise RuntimeError(t)
    return json.loads(t[t.index('{'):])
try:
    for _ in range(60):
        if list(data.rglob('*.sock')): break
        time.sleep(1)
    time.sleep(8); goal = (S/'goal.txt').read_text().strip()
    pv = call('agenthub_preview_task',project=str(repo),goal=goal); (S/f'runs/{name}.preview.json').write_text(json.dumps(pv,ensure_ascii=False,indent=1))
    t0 = time.time(); t = call('agenthub_dispatch_task',project=str(repo),goal=goal,request_key=name); tid = t['taskID']; print('task',tid,flush=True)
    while time.time()-t0 < 3600:
        t = call('agenthub_wait_task',task_id=tid,timeout_seconds=100)
        if t.get('finished') or t.get('blocked') or t['state'] in ('completed','needs_user','cancelled','failed'): break
    print('state',t['state'],t.get('blockedCode'),t.get('blockedReason'),'seconds',round(time.time()-t0),flush=True)
    (S/f'runs/{name}.status.json').write_text(json.dumps(t,ensure_ascii=False,indent=1))
    payload = next(json.loads(x[0]) for x in sqlite3.connect(next(data.glob('*.sqlite3'))).execute('select payload from tasks') if json.loads(x[0])['id']==tid)
    (S/f'runs/{name}.task.json').write_text(json.dumps(payload,ensure_ascii=False,indent=1))
    print('strategy',json.dumps(payload.get('strategy'),ensure_ascii=False)[:1500])
    snap = t.get('snapshot') or t.get('branch'); out = S/f'runs/{name}'; shutil.rmtree(out,ignore_errors=True); out.mkdir()
    if snap:
        a = subprocess.run(['git','-C',repo,'archive',snap],capture_output=True,check=True).stdout; subprocess.run(['tar','x','-C',out],input=a,check=True)
        s = subprocess.run([sys.executable,S/'score.py',S/'seed',out],capture_output=True,text=True); (S/f'runs/{name}.score.json').write_text(s.stdout); d = json.loads(s.stdout); print(d['score'],d['total'],[(i['item'],i['evidence']) for i in d['items'] if not i['ok']])
    for a in payload.get('attempts',[]): print('attempt',a.get('role'),a.get('provider'),a.get('model'),a.get('state'),json.dumps(a.get('usage')),json.dumps(a.get('quota'))[:300])
finally:
    p.terminate(); p.wait(20)
