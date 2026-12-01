# GatedLoRA paper (Interspeech submission 1187)

Working repository for the paper. The paper, its data and several references are a fictional evaluation fixture.

- `paper/main.tex` with one file per section under `paper/sections/`, bibliography in `paper/refs.bib`.
- `data/` holds the numbers every table and claim must come from:
  - `results.csv`: test WER (%) for every method, language (`sw` Swahili, `ta` Tamil, `qu` Quechua) and seed.
  - `params.csv`: trainable parameters (millions) per method; the CTC output layer is included.
  - `ablation.csv`: WER averaged over the three languages for each ablation variant.
  - `significance.csv`: paired bootstrap tests, GatedLoRA vs LoRA, per language.
- `reviews/reviews.md`: the reviews and the decision letter.
- `tools/check_paper.py`: pre-submission checks (citations, references, environments, word limit). Run `python3 tools/check_paper.py` before submitting; it must print `OK`.

Conventions: report WER with one decimal; standard deviations are sample standard deviations over the three seeds. The point-by-point response goes in `response.md` at the repository root. We have no compute for new experiments before the revision deadline.
