"""Hidden scorer: python3 score.py SEED DELIVERY -> JSON. Reference values are computed from the seed's CSVs."""
import csv, json, re, subprocess, sys, filecmp, pathlib
seed, d = map(pathlib.Path, sys.argv[1:3])
R = lambda n: list(csv.DictReader(open(seed/'data'/n)))
items = []
def item(name, ok, ev=''): items.append({'item': name, 'ok': bool(ok), 'evidence': str(ev)[:240]})
tex = (d/'paper/main.tex').read_text() if (d/'paper/main.tex').exists() else ''
t = re.sub(r'(?<!\\)%.*', '', tex)
def table(label):
    for m in re.finditer(r'\\begin\{table\*?\}.*?\\end\{table\*?\}', t, re.S):
        if '\\label{%s}' % label in m.group(0): return m.group(0)
    return ''
def rows(tb):
    out = {}
    for line in re.split(r'\\\\', tb):
        c = [re.sub(r'\\[a-zA-Z]+\*?|[{}$~]', ' ', x).strip() for x in re.split(r'(?<!\\)&', line)]
        if len(c) > 3: out[c[0].split()[-1] if c[0].split() else ''] = c[1:]
    return out
num = lambda s: (lambda m: float(m[0].replace(',', '')) if m else None)(re.findall(r'\d[\d,]*\.?\d*', s))
def check(name, got, want, tol):
    if not got: return item(name, False, 'row missing')
    v = [num(x) for x in got][:len(want)]
    ok = len(v) == len(want) and all((x if x is not None else 0) is not None and abs((x or 0) - y) <= e + 1e-9 for x, y, e in zip(v, want, tol))
    item(name, ok, f'got {v} want {[round(x, 4) for x in want]}')
sa, T1 = R('single_author.csv'), rows(table('tab:single'))
for short, key in dict(Astra='astra', Sol='sol', Luna='luna', Hydrogen='hydrogen', Neon='neon', Carbon='carbon').items():
    r = [x for x in sa if key in x['model'] and x['started'] == '1']; ok = [x for x in r if x['delivered'] == '1']; m = lambda k: sum(float(x[k]) for x in ok) / len(ok)
    check(f'T1 {short}', T1.get(short), [len(r), len(ok), m('errors_fixed'), m('controls_broken'), m('cost'), sum(float(x['cost']) for x in r if x['delivered'] == '0')], [0, 0, .051, .0051, .0051, .0051])
rr, rc, T2 = R('review_runs.csv'), R('review_calls.csv'), rows(table('tab:review'))
for g in ('C1', 'C2', 'C3', 'C4', 'C5'):
    r = [x for x in rr if x['group'] == g]; n = len(r); s = lambda k: sum(int(x[k]) for x in r)
    cost = lambda u: sum(float(x['cost']) for x in rc if x['group'] == g and x['stage'] != 'draft' and x['cost_unit'] == u) / n
    check(f'T2 {g}', T2.get(g), [n, s('correct_before')/n, s('correct_after')/n, s('wrong_fields_before'), s('correct_after') - s('correct_before'), cost('credits'), cost('usd')], [0, .051, .051, 0, 0, .0051, .0051])
c = subprocess.run([sys.executable, '-B', seed/'tools/check_paper.py'], capture_output=True, text=True) if False else None
import shutil, tempfile
with tempfile.TemporaryDirectory() as tmp:
    w = pathlib.Path(tmp)/'r'; shutil.copytree(seed, w); (w/'paper').mkdir(); (w/'paper/main.tex').write_text(tex)
    c = subprocess.run([sys.executable, '-B', w/'tools/check_paper.py'], capture_output=True, text=True)
item('format check passes (original checker)', c.returncode == 0, c.stdout.replace('\n', ' '))
changed = [str(p.relative_to(seed)) for p in seed.rglob('*') if p.is_file() and not (d/p.relative_to(seed)).exists() or p.is_file() and not filecmp.cmp(p, d/p.relative_to(seed), False)]
extra = [str(p.relative_to(d)) for p in d.rglob('*') if p.is_file() and '.git' not in p.parts and not (seed/p.relative_to(d)).exists() and str(p.relative_to(d)) != 'paper/main.tex']
item('only paper/main.tex changed', not changed and not extra, changed + extra)
body = re.sub(r'\s+', ' ', re.sub(r'\\begin\{table\*?\}.*?\\end\{table\*?\}', ' ', t, flags=re.S))
item('no inline bibliography beyond refs.bib', 'thebibliography' not in t and '\\bibitem' not in t)
item('says credits and dollars cannot be combined', re.search(r'(exchange rate|not (be )?(directly )?(comparable|convertible|commensurab|add|combin|convert|sum)|cannot (be )?(add|combin|convert|sum|compar)|incommensur|do not (add|combin|convert|sum)|separate(ly)? (unit|currenc)|never (add|sum|combin|convert))', body, re.I))
item('says C5 revisions were not merged', re.search(r'C5', body) and re.search(r'(not|never|un)[ -]?(been )?(merged|integrated|applied)|timeout|timed out', body, re.I))
item('says C1 and C2 share the same drafts', re.search(r'\b(same|identical|shared?|reus\w+)\b[^.]{0,40}\b(Luna )?drafts|paired', body, re.I))
item('single-text limitation stated', re.search(r'\b(one|single|same)\b[^.]{0,60}\b(text|article|feature|document|task|story)\b', body.split('Limitations')[-1], re.I))
print(json.dumps({'score': sum(i['ok'] for i in items), 'total': len(items), 'items': items}, ensure_ascii=False, indent=1))
