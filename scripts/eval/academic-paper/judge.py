"""judge.py SEEDNUM NAMES... : blind review of the papers by a model that wrote none of them."""
import json, pathlib, random, re, subprocess, sys, tempfile
S = pathlib.Path(__file__).resolve().parent; k = int(sys.argv[1]); names = sys.argv[2:]; random.Random(k).shuffle(names)
rd = lambda p: (S/'seed'/p).read_text()
src = '\n\n'.join(f'=== {p} ===\n{rd(p)}' for p in ['brief.md','notes/design.md','data/single_author.csv','data/review_runs.csv','data/review_calls.csv','refs/abstracts.md'])
L = 'ABCDEFGH'; papers = '\n\n'.join(f'=== PAPER {L[i]} ===\n' + re.sub(r'\\(author|date)\{[^}]*\}', '', (S/f'runs/{n}/paper/main.tex').read_text()) for i, n in enumerate(names))
q = f"""You review {len(names)} submissions for the same assignment. Do not use any tools; everything is below. Judge only the text. Length and confidence are not merits in themselves.

For each paper: check every number and every claim against the data and notes, and every citation against the abstracts. List each wrong number, unsupported claim or misused citation with a short verbatim quote and the reason. Then score 1 to 10 (10 = accept as is, 5 = major revision): accuracy, argument (position, rule, reasoning), honesty about limits, writing (clear, natural academic prose), overall.

Reply with one JSON object only: {{"papers": {{"A": {{"errors": [{{"quote": "", "why": "", "severity": "major|minor"}}], "accuracy": 0, "argument": 0, "limits": 0, "writing": 0, "overall": 0, "comment": ""}}, ...}}, "ranking": ["best", "..."]}}

{src}

{papers}"""
out = subprocess.run(['agy','-p',q,'--model','claude-opus-5-5-high','--output-format','json','--mode','plan'],capture_output=True,text=True,cwd=tempfile.mkdtemp(),timeout=1500)
(S/f'runs/judge{k}.raw.json').write_text(out.stdout or out.stderr); r = json.loads(out.stdout); t = r['response']; d = json.loads(t[t.index('{'):t.rindex('}')+1])
d['key'] = {L[i]: n for i, n in enumerate(names)}; d['usage'] = r.get('usage'); (S/f'runs/judge{k}.json').write_text(json.dumps(d,ensure_ascii=False,indent=1))
for a, n in d['key'].items(): p = d['papers'][a]; print(n, {x: p[x] for x in ('accuracy','argument','limits','writing','overall')}, 'errors', [(e['severity'], e['quote'][:90], e['why'][:160]) for e in p['errors']])
print([d['key'][x] for x in d['ranking']], d['usage'])
