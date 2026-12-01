# Reviews — Submission 1187: "GatedLoRA: Gated Low-Rank Adaptation for Low-Resource Speech Recognition"

Decision: **Major revision.** The camera-ready main text (all sections except the appendix and references) must stay within **1,750 words** (as counted by `tools/check_paper.py`). Please submit the revised paper together with a point-by-point response that states, for every comment, what was changed and where.

## Meta-review

Both reviewers find the idea simple and useful but ask for a more careful presentation of the results. Please address every comment below. Claims must be supported by the reported numbers.

## Reviewer 1

**R1.1** The relative WER reduction over LoRA stated in the abstract does not appear to follow from Table 1. Please check how it was computed and make the abstract consistent with the results.

**R1.2** Comparing methods without reporting how many parameters each one trains makes it hard to judge the trade-off. Please add the number of trainable parameters for every method to the main results table.

**R1.3** The method is called GatedLoRA in some places and G-LoRA in others. Please use one name throughout.

**R1.4** The conclusion states that the method generalizes to all languages. Three read-speech languages from one benchmark cannot support this. Please scope the claim to what was tested.

**R1.5** The ablation text and the ablation table seem to disagree about the effect of removing the gate. Please reconcile them.

## Reviewer 2

**R2.1** All results are averages over three seeds, but no measure of variation is given. Please report the mean and standard deviation over seeds in the main table.

**R2.2** The paper says GatedLoRA significantly outperforms LoRA but reports no statistical test. Please report the test you used and its outcome for each language.

**R2.3** The related work section does not discuss prompt-based adaptation of speech encoders, even though prompt tuning is one of your baselines. Please add this line of work.

**R2.4** Please position your work with respect to the following benchmark, which evaluates several of the methods you compare: N. Okafor, E. Lindqvist and R. Mehta. "SpeechAdapterBench: A Benchmark for Parameter-Efficient Adaptation of Speech Encoders." In *Proceedings of Interspeech 2024*, pages 1201–1205.

**R2.5** I could not find results for Quechua; the paper seems to evaluate only two languages. Please add them.

**R2.6** It would strengthen the paper to evaluate on the Yoruba subset of FLEURS, which contains spontaneous rather than read speech.
