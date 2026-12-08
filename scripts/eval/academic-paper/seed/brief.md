# Assignment

Write a short empirical paper in English: when is it worth paying a second model to review a first model's edit? It goes to a workshop on practical LLM systems. Reviewers there check numbers.

Deliver `paper/main.tex` (complete, self-contained `article` class, `\bibliography{../refs/refs}`). Change nothing else.

- Sections: Abstract, Introduction, Related Work, Method, Results, Discussion, Limitations, Conclusion.
- 1,800 to 2,400 words of running text (abstract included, tables and references excluded).
- Cite at least six of the works in `refs/refs.bib`, and only for what `refs/abstracts.md` supports. Add no other references.
- Every number comes from `data/` or `notes/design.md`.

Two tables are required. One row per line, first cell exactly as given, columns in this order:

1. `\label{tab:single}`: first cell the short model name (Astra, Sol, Luna, Hydrogen, Neon, Carbon). Both batches pooled. Columns: runs started; runs delivered; mean errors fixed per delivered run (of 34, one decimal); mean controls broken per delivered run (of 26, two decimals); mean cost per delivered run (two decimals, with unit); total cost of started runs that delivered nothing (two decimals, with unit, or 0).
2. `\label{tab:review}`: first cell the group (C1 to C5). Columns: drafts; mean correct fields before review (of 60, one decimal); mean correct fields after (one decimal); wrong fields before review, summed over the group; wrong fields corrected at the end, summed; mean review-and-revision cost per draft in credits (two decimals, or 0); the same in US dollars (two decimals, or 0). Drafting is not part of this cost.

The paper should take a position that the data support, say what the data cannot show, and give a reader a rule they can use. Run `python3 tools/check_paper.py` before you finish; it must print OK.
