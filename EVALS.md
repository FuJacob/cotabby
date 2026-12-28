# Model-backed evaluations

Cotabby has three Python-driven harnesses that replay synthetic writing through the production
local llama pipeline. They are local-only, need real GGUF weights, and never upload prompts or
writing. The in-Xcode eval suites (`LlamaSuggestionEvalTests`, `LlamaTypingSessionEvalTests`, the
recall suite) are covered in [CONTRIBUTING.md](CONTRIBUTING.md#local-autocomplete-evaluations).

| Harness | Question it answers |
| --- | --- |
| `scripts/phrase_eval.py` | How well does one model predict the intended next word, with and without screen context? |
| `scripts/supported_model_eval.py` | How does every model in the shipping catalog behave, including typing traces and runtime checks? |
| `scripts/model_eval.py` | Should a candidate GGUF be admitted, measured against a baseline under fixed gates? |

The layering is deliberate. `model_eval.py` and `supported_model_eval.py` orchestrate campaigns;
`phrase_eval.py` owns build verification and test-host configuration; Swift
(`PhrasePredictionEvalTests` and `PhrasePredictionScoring`) owns replay and scoring. Prompt
construction, inference, normalization, and display eligibility exist only in Swift, so a model
cannot pass the benchmark and then behave differently in the app.

Every harness:

- builds Release with testability and `RUN_LLAMA_EVAL` into `build/DerivedData`, driven through an
  `.xctestrun` file; ordinary tests never run inference (the compile flag and
  `COTABBY_PHRASE_EVAL=1` are both required),
- defaults to `build/cotabby-dependencies/Cotabby.xcworkspace`, so run
  `scripts/prepare_cotabby_workspace.sh` first (pass `--workspace build/CotabbyDevelopment.xcworkspace`
  from `scripts/create-inference-workspace.py` to test a local CotabbyInference checkout),
- uses sampler seed 42 and otherwise product defaults,
- refuses to overwrite an existing output directory, and never resumes an interrupted run,
- fingerprints source, binaries, corpus, and model; `--skip-build` is refused when any changed.

Remove `build/DerivedData` when the runs finish; reports stay under `build/eval/`. Run with `--help`
for every flag.

## The corpus

`phrase_eval.py` replays **1,337 synthetic English scenarios**, 191 in each of seven categories
(conversation, science, entertainment, work, technology, everyday, travel). Each pairs a reference
phrase with authored screen text: a chat, email, note or message plus unrelated interface text.
The screen never contains the complete reference sentence, but facts and individual answer words
may appear: using them is what is measured. These are fixtures, not screenshots or user data. They
exercise OCR cleanup, excerpt selection, request construction, prompt budgets, generation,
normalization, and the display guard; not capture, Vision, Accessibility, keystrokes, or overlays.

A checkpoint's input is the existing draft plus the reference typed so far; future words are never
supplied. The replay advances through the reference regardless of the prediction, so one miss
cannot change later checkpoints. In **word** mode `Please send the report.` scores `send`, `the`,
`report`; **character** mode also scores `Please s`, `Please se`, `Please sen` (completing `se` with
`nd` passes, ` nd` or `nder` fails). The **none** condition drops the screen excerpt; **screen**
adds it. `--context paired` (the default) runs both, so the difference is the value of screen text.

## Scoring

A correct complete next word earns 1; anything else, including empty output, suppression, and
errors, earns 0 and stays in the denominator. A plausible synonym is a miss: this measures the
intended wording, not semantic quality. Matching ignores case, terminal punctuation, and apostrophe
style; `cat` never matches `cats` or `catalog`.

| Metric | Meaning |
| --- | --- |
| Next-word accuracy | Correct zero-letter predictions over all word-boundary checkpoints |
| Coverage | Display-eligible predictions over all checkpoints (wrong ones count) |
| Precision when shown | Correct over shown; never judge by this alone |
| All-checkpoint accuracy | Also includes partially typed words in character mode |
| Latency p50/p95 | Final generation plus display guard; excludes load, debounce, drawing |
| Screen-context lift | Screen accuracy minus no-screen accuracy, per phrase, category, and suite |

Negative lift is a real finding: the context is distracting or is not surviving selection. JSON
values are fractions; undefined metrics are omitted, never reported as zero. There is no accuracy
threshold in the phrase harness itself; gates live in `model_eval.py`.

## Phrase benchmark

```sh
python3 scripts/phrase_eval.py plan                       # 14,874 predictions, both conditions
python3 scripts/phrase_eval.py run --model /abs/model.gguf --per-category 2 --label smoke
python3 scripts/phrase_eval.py run --model /abs/model.gguf --label baseline
python3 scripts/phrase_eval.py compare baseline/report.json candidate/report.json
```

Omit `--model` to use the app's selected model. `--workers 3` (default) runs independent engines in
one host for throughput; use `--workers 1` for latency, since workers share the GPU. Narrow a run with
`--category`, `--phrase`, `--context screen|none`, `--mode character`, `--per-category N` (balanced),
or `--limit N` (not balanced).

`--split screen|heldout|all --split-seed 1337 --screen-per-category 20` partitions phrases by a stable
hash into 140 screening and 1,197 held-out scenarios. Tune on screening; freeze a finalist before
held-out, or held-out silently becomes development data. Sampler overrides (`--temperature`,
`--top-k`, `--top-p`, `--min-p`, `--repetition-penalty`, `--seed`) are test-only and verified against
the native configuration after replay; temperature 0 selects the greedy sampler.

A run writes `report.json` (every observation with its prompt, raw and displayed output),
`summary.txt`, `phrases.jsonl` (survives interruption), `metadata.json`, `manifest.json`,
`working-tree.patch`, `build.log`, and `test.log`. `compare` requires the same corpus hash, mode,
context, seed, and selection. `save-baseline <run> --name <name>` exports a Git-trackable
`report.json`, `summary.txt`, and `manifest.json` under `benchmarks/phrase-prediction/<name>/`, with
model paths reduced to filenames and no prompts or completions.

For statistics, `scripts/analyze_phrase_experiments.py base.json cand.json --markdown` reports
paired deltas and category-stratified phrase-bootstrap intervals (`--metric all` for character
mode). `scripts/analyze_completion_prefixes.py` counts how many consecutive reference words a
completion matched. Neither replaces the primary score.

## Shipping catalog

```sh
python3 scripts/supported_model_eval.py --output build/eval/supported-screen --plan
python3 scripts/supported_model_eval.py --output build/eval/supported-screen
python3 scripts/supported_model_eval.py --stage validate --variants production \
  --output build/eval/supported-validation
```

The runner reads the catalog from `LlamaRuntimeModels.swift` and expects every file in
`~/Library/Application Support/Cotabby/LlamaRuntime` (or `--models-dir`). It downloads nothing and
changes no preferences. Default workloads: `word` and `character` scenarios with and without
screen context, `regressions` (14 development examples, 322 character checkpoints), and `runtime`
(cache restoration, discarded tails, cancellation, Unicode streaming, cold and prewarmed typing
traces in `typing.json`). Shorten with `--workloads word regressions` or `--model base`. The default
length is `--word-count 4-7`; do not compare latency across lengths.

`--variants` compares the production prompt with test-only ablations (`content-only`,
`compact-surface`, `compact-language`). The compact variants gave mixed or worse results and no
shipping prompt changed because of them. Validation uses 15 held-out word and 5 held-out character
scenarios per category; word and character samples overlap and must not be pooled. Each replay
stages a clean ad-hoc-signed test host under `/private/tmp`, so no signing identity is needed.
`campaign.json` and `report.md` update after each run; a failure leaves the campaign incomplete.

## Candidate qualification

```sh
python3 scripts/model_eval.py \
  --baseline build/models/Qwen3.5-0.8B-Base.i1-Q6_K.gguf \
  --output build/eval/model-qualification/<name>          # Hugging Face discovery
# add --models-dir <dir> or --manifest candidates.json for explicit candidates
# add --plan to see the shortlist without downloading or building
```

With neither `--models-dir` nor `--manifest`, `hf_model_discovery.py` searches the public Hub API
(no token, no remote inference, no repository code). It keeps public, ungated, explicitly base or
pretrained text-generation repos; skips chat, instruct, reasoning, and declared non-English models;
prefers `Q4_K_M`, then `Q5_K_M`, `Q6_K`, `Q8_0`; and pins each download to a commit with size and
SHA-256. Budgets: 120 repositories, 6 models, 16 GiB total, 8 GiB per file (`--hf-search-limit`,
`--max-candidates`, `--max-download-gib`). `discovery.json` records every skip reason. A manifest
is `{"models": [{"id", "path"}]}` or `{"id", "url", "sha256"}` entries; `--discover-hf` adds discovery
to explicit inputs.

Candidates run sequentially, one worker, paired context:

| Stage | Workload | Purpose |
| --- | --- | --- |
| Smoke | 2 screening phrases per category | Loads, generates, usable output, latency |
| Screen | 20 screening phrases per category | Reject weak candidates cheaply |
| Heldout | Remaining 171 phrases per category | Validate outside screening |
| Midword | 10 held-out phrases per category, character mode | Partially typed words |

Default gates, recorded in the result and overridable with `--max-*-drop-pp`, `--max-p95-ms`,
`--max-model-gib`, and `--timeout-seconds`:

- no inference errors or incomplete reports,
- at most 1 pp accuracy and 5 pp coverage regression in either context condition,
- at most 5 pp next-word regression in any category,
- final-generation p95 at most 500 ms in both conditions,
- model file at most 8 GiB, each replay at most 4 hours.

Each model ends `qualified`, `rejected`, or `failed`; `blocked-baseline` means infrastructure failed.
Exit 0 if any candidate qualified, 1 if none did, 2 for baseline or setup failure. `qualified` means
the candidate passed this policy, not that it is ready to ship: the corpus is synthetic English,
the size gate is file size rather than RAM, and p95 is not end-to-end typing latency. Thresholds are
engineering defaults, not significance tests. Large models can take hours.

## Harness tests

```sh
python3 -m unittest discover -s scripts/tests -p 'test_*eval.py'
xcodebuild test -project Cotabby.xcodeproj -scheme Cotabby -destination 'platform=macOS' \
  -derivedDataPath build/DerivedData -only-testing:CotabbyTests/PhrasePredictionScoringTests \
  -only-testing:CotabbyTests/PhrasePredictionScreenContextTests CODE_SIGNING_ALLOWED=NO
```

These use small fixtures and fake replay processes, plus a model-free pass of all 1,337 scenarios
through request construction to check that context reaches the prompt without the future answer.
