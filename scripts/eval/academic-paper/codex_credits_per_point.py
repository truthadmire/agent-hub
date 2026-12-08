import json,glob,os,collections,datetime as dt
R={'gpt-6.2-astra':(200,10,1000),'gpt-6.2-sol':(50,2.5,250),'gpt-6-luna':(2.5,.25,12.5)}
pts=[];inc=[];unk=collections.Counter()
for f in glob.glob(os.path.expanduser('~/.codex/sessions/2026/12/*/*.jsonl'))+glob.glob(os.path.expanduser('~/.codex/sessions/2026/11/30/*.jsonl')):
    model=None;prev=None
    for l in open(f,errors='replace'):
        if '"turn_context"' in l:
            try: model=json.loads(l)['payload'].get('model') or model
            except Exception: pass
        elif '"token_count"' in l:
            try: j=json.loads(l);p=j['payload']
            except Exception: continue
            if p.get('type')!='token_count': continue
            t=j['timestamp'];r=(p.get('rate_limits') or {}).get('primary')
            if r and (p['rate_limits'].get('limit_id')=='codex') : pts.append((t,r['used_percent'],r['resets_at']))
            i=p.get('info')
            if i:
                u=i['total_token_usage'];c=(u['input_tokens'],u['cached_input_tokens'],u['output_tokens'])
                d=c if prev is None else tuple(a-b for a,b in zip(c,prev)); prev=c
                if min(d)<0: d=c
                if any(d):
                    if model in R: a=R[model];inc.append((t,((d[0]-d[1])*a[0]+d[1]*a[1]+d[2]*a[2])/1e6,model))
                    else: unk[model]+=sum(d)
pts.sort();inc.sort();print('unknown models',unk)
cur=pts[-1][2]; w=[p for p in pts if abs(p[2]-cur)<7200]; print('window first reading',w[0],'last',w[-1])
by=collections.Counter()
for t,c,m in inc:
    if t>=w[0][0]: by[m]+=c
print('credits since first reading',dict(by),sum(by.values()),'per point',sum(by.values())/max(1,w[-1][1]-w[0][1]))
last=None
for t,u,_ in w:
    if u!=last:
        print(t,u,'credits since previous step',round(sum(c for a,c,m in inc if (lt if last is not None else '')<a<=t),1) if last is not None else ''); last=u;lt=t
