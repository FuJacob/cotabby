"""Guard the real-use latency summary against log-shape drift, without the app."""
import importlib.util
import json
import pathlib
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'latency_report.py'
SPEC = importlib.util.spec_from_file_location('latency_report', SCRIPT)
latency_report = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(latency_report)


class LatencyReportTests(unittest.TestCase):
    def records(self):
        return [
            {'message': 'Decode start', 'kind': 'generate', 'prompt_tokens': '900'},
            {'message': 'KV prefix reused', 'reused_tokens': '898', 'decoded_delta_tokens': '2'},
            {'message': 'Decode end', 'kind': 'generate'},
            {'message': 'Llama generated', 'latency_ms': '80'},
            {'message': 'First suggestion presentation submitted after input', 'stage': 'first-presentation',
             'input_kind': 'textMutation', 'input_to_first_presentation_ms': '95.5'},
            # A cold generation: it finishes without a reuse record.
            {'message': 'Decode start', 'kind': 'generate', 'prompt_tokens': '1200'},
            {'message': 'Decode end', 'kind': 'generate'},
            {'message': 'Llama generated', 'latency_ms': '400'},
            # A prewarm's reuse must not be credited to the cold generation above.
            {'message': 'Decode start', 'kind': 'prefill', 'prompt_tokens': '1200'},
            {'message': 'KV prefix reused', 'reused_tokens': '1199', 'decoded_delta_tokens': '1'},
            # Superseded by the next keystroke before its prompt decoded: neither reuse nor end.
            {'message': 'Decode start', 'kind': 'generate', 'prompt_tokens': '1201'},
            {'message': 'Llama generation cancelled (runtime task)'},
            {'message': 'Decode start', 'kind': 'generate', 'prompt_tokens': '1202'},
            {'message': 'KV prefix reused', 'reused_tokens': '1199', 'decoded_delta_tokens': '3'},
            {'message': 'Decode end', 'kind': 'generate'},
            # The log ends mid-decode: unfinished, not a full decode.
            {'message': 'Decode start', 'kind': 'generate', 'prompt_tokens': '1203'},
            {'message': 'unrelated'},
        ]

    def test_summarize_attributes_reuse_and_full_decodes(self):
        summary = latency_report.summarize(self.records())
        self.assertEqual(summary['generations'], 5)
        self.assertEqual(summary['reused_deltas'], [2.0, 3.0])
        self.assertEqual(summary['full_prompts'], [1200.0])
        self.assertEqual(summary['cancelled'], 2)
        self.assertEqual(summary['engine'], [80.0, 400.0])
        self.assertEqual(summary['presentations'], {'textMutation': [95.5]})

    def test_main_reads_jsonl_and_skips_malformed_lines(self):
        with tempfile.TemporaryDirectory() as directory:
            log = pathlib.Path(directory) / 'cotabby.jsonl'
            log.write_text('\n'.join(json.dumps(r) for r in self.records()) + '\nnot json\n', encoding='utf-8')
            summary = latency_report.summarize(latency_report.read_records([log]))
            self.assertEqual(summary['generations'], 5)
            rendered = latency_report.render(summary)
            self.assertIn('cancelled before the prompt decoded 2', rendered)
            self.assertIn('full prompt decodes 1 (33% of finished)', rendered)

    def test_percentile_handles_empty_and_single_values(self):
        self.assertIsNone(latency_report.percentile([], 0.5))
        self.assertEqual(latency_report.percentile([7.0], 0.95), 7.0)


if __name__ == '__main__':
    unittest.main()
