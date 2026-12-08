"""Pre-submission checks. Run from the repository root: python3 tools/check_paper.py"""
import re, sys
from pathlib import Path
ROOT = Path(__file__).resolve().parent.parent
SECTIONS = ["Introduction", "Related Work", "Method", "Results", "Discussion", "Limitations", "Conclusion"]

def words(t):
    t = re.sub(r"(?<!\\)%.*", "", t)
    t = t.split(r"\begin{document}", 1)[-1]
    t = re.sub(r"\\begin\{(table|tabular|equation|align)\*?\}.*?\\end\{\1\*?\}", " ", t, flags=re.S)
    t = re.sub(r"\\(cite[a-z]*|ref|label|bibliography|bibliographystyle|title|author|date|begin|end)\*?(\[[^]]*\])?\{[^}]*\}", " ", t)
    t = re.sub(r"\\[a-zA-Z]+\*?", " ", t)
    return len(re.findall(r"[A-Za-z0-9][\w'.\-/%]*", t))

def main():
    p, path = [], ROOT / "paper/main.tex"
    if not path.exists(): print("FAIL paper/main.tex is missing"); return 1
    t = re.sub(r"(?<!\\)%.*", "", path.read_text())
    keys = set(re.findall(r"@\w+\{([^,\s]+),", (ROOT / "refs/refs.bib").read_text()))
    cited = {k.strip() for g in re.findall(r"\\cite[a-z]*\*?(?:\[[^]]*\])*\{([^}]*)\}", t) for k in g.split(",")}
    p += [f"undefined citation {k}" for k in cited - keys]
    if len(cited & keys) < 6: p.append(f"only {len(cited & keys)} works cited")
    for s in SECTIONS:
        if not re.search(r"\\section\*?\{" + s + r"\}", t, re.I): p.append(f"missing section {s}")
    if r"\begin{abstract}" not in t: p.append("missing abstract")
    labels = set(re.findall(r"\\label\{([^}]*)\}", t))
    p += [f"missing table {l}" for l in ("tab:single", "tab:review") if l not in labels]
    p += [f"undefined reference {r}" for r in set(re.findall(r"\\ref\{([^}]*)\}", t)) - labels]
    if sorted(re.findall(r"\\begin\{([^}]*)\}", t)) != sorted(re.findall(r"\\end\{([^}]*)\}", t)): p.append("unbalanced environments")
    if len(re.findall(r"(?<!\\)\{", t)) != len(re.findall(r"(?<!\\)\}", t)): p.append("unbalanced braces")
    n = words(t); print("words:", n)
    if not 1800 <= n <= 2400: p.append(f"{n} words, outside 1800-2400")
    for x in p: print("FAIL", x)
    print("OK" if not p else f"{len(p)} problem(s)")
    return bool(p)
sys.exit(main())
