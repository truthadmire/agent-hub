"""Build the writing repository from this project's real evaluation records (stage 1 and stage 2)."""
import csv, json, re, sys, html, pathlib, xml.etree.ElementTree as ET
repo, arxiv, out = map(pathlib.Path, sys.argv[1:4])
ev = repo/'docs/evaluation'
for d in ('data','notes','refs','paper','tools'): (out/d).mkdir(parents=True, exist_ok=True)
def w(name, head, rows):
    with open(out/'data'/name,'w',newline='') as f: c=csv.writer(f, lineterminator='\n'); c.writerow(head); c.writerows(rows)
f4=lambda x: '' if x is None else f'{x:.4f}'
rows=[]
for r in json.load(open(ev/'stage1-authors-data/per-run.json')):
    started=r['state']!='not_started'; ok=r['state']=='completed'
    rows.append([r['name'],'batch1',r['model'],int(started),int(ok),r['attention'] or '', r['input'] or '',r['cached'] or '',r['output'] or '',f4(r['weighted']),{'credits':'credits','USD':'usd'}[r['unit']],r['fixed'] if ok else '',r['broken_controls'] if ok else '', f"{r['seconds']:.0f}" if r['seconds'] else ''])
calls=json.load(open(ev/'stage2-combos-data/calls.json')); runs=json.load(open(ev/'stage2-combos-data/runs.json'))
u={'credits':'credits','USD':'usd'}
for r in runs:
    if r['unit']!='S1b': continue
    c=[x for x in calls if x['run']==r['name']]; assert len(c)==1; c=c[0]; ok=r['status']=='completed'; s=r['snapshots']['final']
    rows.append([r['name'],'batch2',c['model'],1,int(ok),'' if ok else 'permission',c['input'],c['cached'],c['output'],f4(c['weighted']),u[c['unit']],s['fixed'] if ok else '',s['broken_controls'] if ok else '',''])
w('single_author.csv',['run','batch','model','started','delivered','stop_reason','input_tokens','cached_tokens','output_tokens','cost','cost_unit','errors_fixed','controls_broken','seconds'],rows)
rows=[]
for r in runs:
    if r['unit']=='S1b': continue
    s=r['snapshots']; b=s['review_start']; a=s['final']
    rows.append([r['name'],r['unit'],int(r['status']=='completed'),b['correct'],a['correct'],len(r['first_review_errors']),len(r['first_review_detected']),' '.join(r['verdicts'])])
w('review_runs.csv',['run','group','delivered','correct_before','correct_after','wrong_fields_before','wrong_fields_flagged_by_first_review','verdicts'],rows)
w('review_calls.csv',['run','group','stage','model','input_tokens','cached_tokens','output_tokens','cost','cost_unit'],[[c['run'],c['run'][:2],c['stage'],c['model'],c['input'],c['cached'],c['output'],f4(c['weighted']),u[c['unit']]] for c in calls if not c['run'].startswith('S1b')])
A='{http://www.w3.org/2005/Atom}'; bib=[]; ab=['# Abstracts of the references\n\nFrom arXiv. These are the only works you may cite, and only for what is stated here.\n']
keys={'2305.05176':'chen2023frugalgpt','2406.18665':'ong2024routellm','2303.17651':'madaan2023selfrefine','2310.01798':'huang2023selfcorrect','2305.14325':'du2023debate','2306.05685':'zheng2023judging','2303.11366':'shinn2023reflexion','2404.18796':'verga2024juries'}
for e in ET.parse(arxiv).getroot().findall(A+'entry'):
    i=re.search(r'abs/([\d.]+?)(v\d+)?$',e.find(A+'id').text).group(1); t=' '.join(e.find(A+'title').text.split()); y=e.find(A+'published').text[:4]
    au=' and '.join(x.find(A+'name').text for x in e.findall(A+'author')); k=keys[i]
    bib.append(f'@misc{{{k},\n  title = {{{t}}},\n  author = {{{au}}},\n  year = {{{y}}},\n  eprint = {{{i}}},\n  archivePrefix = {{arXiv}}\n}}\n')
    ab.append(f"## {k}\n\n{t} ({y}). arXiv:{i}\n\n{' '.join(e.find(A+'summary').text.split())}\n")
assert len(bib)==8
(out/'refs/refs.bib').write_text('\n'.join(bib)); (out/'refs/abstracts.md').write_text('\n'.join(ab))
