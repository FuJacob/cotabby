"""Guard how the Ukrainian list repairs its source: split words, Russian lines, two-part letters."""
import importlib.util
import pathlib
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / 'build_hunspell_frequency_dictionary.py'
SPEC = importlib.util.spec_from_file_location('build_hunspell_frequency_dictionary', SCRIPT)
build = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(build)


class UkrainianRowsTests(unittest.TestCase):
    def rows(self, frequencies, subtitles):
        return build.ukrainian_rows(frequencies, build.SubtitleCounts(subtitles))

    def test_apostrophe_words_are_counted_whole_and_their_halves_dropped(self):
        rows = self.rows(['м 4', 'ясо 4', 'є 2'], ["Є м'ясо.", 'М’ясо є!', 'мʼясо', 'м"ясо'])
        self.assertEqual(rows, [("м'ясо", 4), ('є', 2)])

    def test_a_real_word_that_is_also_a_half_keeps_only_its_own_uses(self):
        rows = self.rows(['сім 3', 'я 1'], ["Моя сім'я", 'Їх сім', "сім'я"])
        self.assertIn(('сім', 1), rows)

    def test_words_used_almost_only_in_russian_lines_are_dropped(self):
        subtitles = ['это после', 'мы после', 'это там', 'він там']
        self.assertEqual(self.rows(['после 9', 'там 5'], subtitles), [('там', 5)])

    def test_a_closing_modifier_apostrophe_is_not_part_of_the_word(self):
        self.assertEqual(self.rows([], ['ʼмʼясоʼ', '’м’ясо’']), [("м'ясо", 2)])

    def test_a_mostly_russian_word_with_many_ukrainian_lines_is_counted_by_those(self):
        russian = ['это об'] * 400
        self.assertEqual(self.rows(['об 430'], russian + ['об її стіл'] * 30), [('об', 30)])
        self.assertEqual(self.rows(['об 429'], russian + ['об її стіл'] * 29), [])

    def test_a_word_the_subtitles_never_place_keeps_its_count(self):
        self.assertEqual(self.rows(['слово 3'], ['Так.']), [('слово', 3)])

    def test_two_code_point_letters_are_merged(self):
        self.assertEqual(self.rows(['мій 2', 'міи\u0306 3'], []), [('мій', 5)])

    def test_other_alphabets_and_stray_letters_are_left_out(self):
        self.assertEqual(self.rows(['ты 9', 'the 8', 'п 7', 'з 6', 'будь-що 5'], []), [('з', 6)])


if __name__ == '__main__':
    unittest.main()
