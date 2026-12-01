"""Pre-submission checks for the paper: citations, cross-references, environments and the word limit.

Run from the repository root: python3 tools/check_paper.py
"""
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PAPER = ROOT / "paper"
MAIN_TEXT = ["abstract", "introduction", "related", "method", "experiments", "discussion"]
WORD_LIMIT = 1750


def strip_comments(text):
    return re.sub(r"(?<!\\)%.*", "", text)


def tex_files():
    return sorted((PAPER / "sections").glob("*.tex")) + [PAPER / "main.tex"]


def words(text):
    text = strip_comments(text)
    text = re.sub(r"\\begin\{(table|equation|tabular)\*?\}.*?\\end\{\1\*?\}", " ", text, flags=re.S)
    text = re.sub(r"\$[^$]*\$", " ", text)
    text = re.sub(r"\\(cite|ref|label|eqref)\{[^}]*\}", " ", text)
    text = re.sub(r"\\[a-zA-Z]+\*?", " ", text)
    text = re.sub(r"[{}\[\]~]", " ", text)
    return len(re.findall(r"[A-Za-z0-9][A-Za-z0-9'\-\.%]*", text))


def main():
    problems = []
    bib = (PAPER / "refs.bib").read_text()
    keys = re.findall(r"@\w+\{([^,\s]+),", bib)
    for key in {k for k in keys if keys.count(k) > 1}:
        problems.append(f"refs.bib: duplicate key {key}")
    labels, refs = set(), []
    for path in tex_files():
        text = strip_comments(path.read_text())
        for group in re.findall(r"\\cite[pt]?\{([^}]*)\}", text):
            for key in (k.strip() for k in group.split(",")):
                if key not in keys:
                    problems.append(f"{path.relative_to(ROOT)}: undefined citation {key}")
        labels.update(re.findall(r"\\label\{([^}]*)\}", text))
        refs += [(path, r) for r in re.findall(r"\\(?:eq)?ref\{([^}]*)\}", text)]
        begins = re.findall(r"\\begin\{([^}]*)\}", text)
        ends = re.findall(r"\\end\{([^}]*)\}", text)
        if sorted(begins) != sorted(ends):
            problems.append(f"{path.relative_to(ROOT)}: unbalanced \\begin/\\end")
        if text.count("{") != text.count("}"):
            problems.append(f"{path.relative_to(ROOT)}: unbalanced braces")
    for path, ref in refs:
        if ref not in labels:
            problems.append(f"{path.relative_to(ROOT)}: undefined reference {ref}")
    count = sum(words((PAPER / "sections" / f"{name}.tex").read_text()) for name in MAIN_TEXT)
    print(f"main-text words: {count} / {WORD_LIMIT}")
    if count > WORD_LIMIT:
        problems.append(f"main text has {count} words, over the {WORD_LIMIT}-word limit")
    for problem in problems:
        print("FAIL", problem)
    print("OK" if not problems else f"{len(problems)} problem(s)")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
