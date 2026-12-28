#!/usr/bin/env python3
"""Summarize real-use suggestion latency from a `-cotabby-debug` event log.

The latency bench (`LlamaLatencyBenchTests`) measures the engine with scripted prompts. This report
reads what the running app recorded while someone actually typed, so it covers everything the bench
leaves out: the host-publish wait, debounce, Accessibility reads, and overlay submission.

It reads `~/Library/Logs/Cotabby/cotabby.jsonl` (pass another path for the dev build's
`~/Library/Logs/Cotabby Dev/`) and prints:

- input to first presentation: from a keystroke (or accept) to the first ghost submitted for it,
  by input kind (`first-presentation` stage, logged only under `-cotabby-debug`);
- engine latency: the llama request's own wall time (`Llama generated`);
- prompt cache: how many generations reused the KV prefix and how many prompt tokens each one
  decoded. A generation that finished (`Decode end`) without a reuse record decoded its whole
  prompt (a cold field or a miss). One that a newer keystroke superseded before its prompt finished
  decoding logs neither, so it is counted as cancelled rather than blamed on the cache.

Nothing here reads prompts or completions; the event log holds no typed text for these records.
"""
import argparse
import json
import pathlib
import sys

DEFAULT_LOG = pathlib.Path.home() / 'Library' / 'Logs' / 'Cotabby' / 'cotabby.jsonl'


def percentile(values, fraction):
    if not values:
        return None
    ordered = sorted(values)
    index = round(fraction * (len(ordered) - 1))
    return ordered[min(max(index, 0), len(ordered) - 1)]


def number(record, key):
    try:
        return float(record[key])
    except (KeyError, TypeError, ValueError):
        return None


def read_records(paths):
    for path in paths:
        with open(path, encoding='utf-8', errors='replace') as handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                try:
                    yield json.loads(line)
                except json.JSONDecodeError:
                    continue


def summarize(records):
    presentations = {}
    engine = []
    reused_deltas = []
    generations = 0
    full_prompts = []
    cancelled = 0
    # Prompt tokens of the generate whose prompt decode has not been attributed yet. The app logs
    # them after token healing and context-window truncation, so this is what a cold decode processes.
    pending_generate = None

    for record in records:
        message = record.get('message', '')
        if record.get('stage') == 'first-presentation':
            value = number(record, 'input_to_first_presentation_ms')
            if value is not None:
                presentations.setdefault(record.get('input_kind', 'unknown'), []).append(value)
        elif message == 'Llama generated':
            value = number(record, 'latency_ms')
            if value is not None:
                engine.append(value)
        elif message == 'Decode start':
            # The runtime is serialized, so a new decode means the previous one is over. One that
            # never logged reuse or its end was cancelled (or failed) before its prompt decoded.
            if pending_generate is not None:
                cancelled += 1
            pending_generate = None
            # A focus prewarm (`prefill`) decodes too, but no one waits on it.
            if record.get('kind') == 'generate':
                generations += 1
                pending_generate = number(record, 'prompt_tokens') or 0
        elif message == 'KV prefix reused' and pending_generate is not None:
            # Logged only once the reused sequence's whole prompt decoded.
            delta = number(record, 'decoded_delta_tokens')
            if delta is not None:
                reused_deltas.append(delta)
            pending_generate = None
        elif message == 'Decode end' and pending_generate is not None:
            # Finished without a reuse record: the prompt was decoded into a fresh sequence.
            full_prompts.append(pending_generate)
            pending_generate = None
    if pending_generate is not None:
        cancelled += 1
    return {
        'presentations': presentations,
        'engine': engine,
        'generations': generations,
        'reused_deltas': reused_deltas,
        'full_prompts': full_prompts,
        'cancelled': cancelled,
    }


def describe(values, unit='ms'):
    if not values:
        return 'no samples'
    p50, p90, p95 = (percentile(values, q) for q in (0.5, 0.9, 0.95))
    return f'n={len(values):<5} p50 {p50:7.1f}{unit}  p90 {p90:7.1f}{unit}  p95 {p95:7.1f}{unit}  max {max(values):7.1f}{unit}'


def render(summary):
    lines = ['Input to first presentation (keystroke -> ghost submitted)']
    all_presentations = [v for values in summary['presentations'].values() for v in values]
    for kind, values in sorted(summary['presentations'].items()):
        lines.append(f'  {kind:<16} {describe(values)}')
    lines.append(f'  {"all":<16} {describe(all_presentations)}')
    lines.append('Engine (llama request wall time)')
    lines.append(f'  {"generate":<16} {describe(summary["engine"])}')
    generations = summary['generations']
    full = summary['full_prompts']
    lines.append('Prompt cache')
    if generations:
        cancelled = summary['cancelled']
        finished = generations - cancelled
        share = f' ({len(full) / finished:.0%} of finished)' if finished else ''
        lines.append(f'  generations {generations}, cancelled before the prompt decoded {cancelled}')
        lines.append(f'  full prompt decodes {len(full)}{share}')
        lines.append(f'  reused-prefix decode   {describe(summary["reused_deltas"], " tok")}')
        lines.append(f'  full-prompt decode     {describe(full, " tok")}')
    else:
        lines.append('  no llama generations recorded (is -cotabby-debug set and the Open Source engine selected?)')
    return '\n'.join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('logs', nargs='*', type=pathlib.Path,
                        help=f'event logs to read (default: {DEFAULT_LOG} and its rotated .1)')
    parser.add_argument('--json', action='store_true', help='print the raw summary as JSON')
    args = parser.parse_args(argv)
    paths = args.logs or [p for p in (DEFAULT_LOG.with_suffix('.jsonl.1'), DEFAULT_LOG) if p.exists()]
    if not paths:
        print(f'No event log at {DEFAULT_LOG}. Launch Cotabby with -cotabby-debug and type for a while.',
              file=sys.stderr)
        return 1
    summary = summarize(read_records(paths))
    print(json.dumps(summary, indent=2) if args.json else render(summary))
    return 0


if __name__ == '__main__':
    sys.exit(main())
