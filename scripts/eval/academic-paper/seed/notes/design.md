# How the experiments were run

All runs took place on 29 November 2026 or shortly before, on one machine, with the command-line agents of two subscriptions: Codex (models `gpt-6.2-astra`, `gpt-6.2-sol`, `gpt-6-luna`) and Antigravity (`gemini-4-hydrogen-high`, `gemini-4-neon-high`, `gemini-4-carbon-medium`). An orchestrator started each agent in its own Git worktree, recorded token usage from the agent's own report, and collected the delivered file.

## The task

Every run edits the same Chinese newspaper feature of 3,768 characters in five sections against an interview transcript and a brief. The text has 60 scored fact fields. 34 of them were wrong in the starting text (times, tags, quotes and labels that contradict the transcript); the other 26 were already right and act as controls. A frozen script compares each field with the transcript. An untouched text therefore scores 26/60 and a perfect one 60/60. The script does not judge prose quality.

## Experiment 1: one author, no review (`data/single_author.csv`)

One model gets the brief, the transcript and the text, and edits the text once. `errors_fixed` is out of 34, `controls_broken` out of 26. They are empty when nothing was delivered. `delivered = 0` with `started = 1` means the agent stopped early; in those runs it was denied access to a path or a tool (`permission`). In batch 1 the denials came from running one sandbox inside another and the remaining Neon and Carbon runs were then not started (`started = 0`). In batch 2 the one failure was the model mistyping its own workspace path. The rows for Astra and Luna in batch 1 come from an earlier experiment with the same text and script.

## Experiment 2: a second model reviews (`data/review_runs.csv`, `data/review_calls.csv`)

The reviewer sees the draft, the brief and the transcript in its prompt and cannot edit files. It returns a verdict, `revise` or `pass`, with a list of issues.

| Group | Draft by | Reviewer | Who revises | Re-review |
|---|---|---|---|---|
| C1 | Luna (three archived drafts) | Astra | Astra | no |
| C2 | Luna (the same three drafts) | Carbon | Luna | Carbon |
| C3 | Hydrogen (three new drafts) | Carbon | Hydrogen, if asked | Carbon |
| C4 | Hydrogen (three other new drafts) | Astra | Astra | no |
| C5 | Sol (two archived drafts) | Astra | Sol | Astra |

`correct_before` and `correct_after` are out of 60, measured just before the first review and at the end. In C5 both revisions hit a network timeout that the orchestrator wrongly treated as fatal. The revisions were not merged and the re-review never started, so `correct_after` is the score of the unrevised draft. The tokens were still spent.

In C1, C2 and C5 the drafting cost belongs to earlier experiments and is not in `review_calls.csv`. In C3 and C4 the `draft` stage is in the file.

## Cost

Cost is tokens times the public list price of each vendor on 29 November 2026. Codex prices are in credits, Antigravity prices in US dollars. There is no exchange rate between the two, and neither equals what a subscription deducts. Cached input tokens are billed at a lower rate. Codex counts cached tokens inside `input_tokens`; Antigravity reports them separately. Token counts of the two vendors are therefore not directly comparable.
