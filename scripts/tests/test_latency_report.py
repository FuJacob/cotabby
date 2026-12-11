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
            {'message': 'Llama generated', 'latency_ms': '80'},
            {'message': 'First suggestion presentation submitted after input', 'stage': 'first-presentation',
             'input_kind': 'textMutation', 'input_to_first_presentation_ms': '95.5'},
            # A cold generation: no reuse record before the next decode.
            {'message': 'Decode start', 'kind': 'generate', 'prompt_tokens': '1200'},
            {'message': 'Llama generated', 'latency_ms': '400'},
            # A prewarm's reuse must not be credited to the cold generation above.
            {'message': 'Decode start', 'kind': 'prefill', 'prompt_tokens': '1200'},
            {'message': 'KV prefix reused', 'reused_tokens': '1199', 'decoded_delta_tokens': '1'},
            {'message': 'unrelated'},
        ]

    def test_summarize_attributes_reuse_and_full_decodes(self):
        summary = latency_report.summarize(self.records())
        self.assertEqual(summary['generations'], 2)
        self.assertEqual(summary['reused_deltas'], [2.0])
        self.assertEqual(summary['full_prompts'], [1200.0])
        self.assertEqual(summary['engine'], [80.0, 400.0])
        self.assertEqual(summary['presentations'], {'textMutation': [95.5]})

    def test_main_reads_jsonl_and_skips_malformed_lines(self):
        with tempfile.TemporaryDirectory() as directory:
            log = pathlib.Path(directory) / 'cotabby.jsonl'
            log.write_text('\n'.join(json.dumps(r) for r in self.records()) + '\nnot json\n', encoding='utf-8')
            summary = latency_report.summarize(latency_report.read_records([log]))
            self.assertEqual(summary['generations'], 2)
            rendered = latency_report.render(summary)
            self.assertIn('full prompt decodes 1 (50%)', rendered)

    def test_percentile_handles_empty_and_single_values(self):
        self.assertIsNone(latency_report.percentile([], 0.5))
        self.assertEqual(latency_report.percentile([7.0], 0.95), 7.0)


if __name__ == '__main__':
    unittest.main()
