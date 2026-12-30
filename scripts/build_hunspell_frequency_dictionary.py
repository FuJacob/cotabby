#!/usr/bin/env python3
"""Build a SymSpell frequency dictionary for a language SymSpell does not publish.

SymSpell's multilingual dictionaries were made by intersecting corpus word frequencies with
Hunspell word lists. This script does the same for Turkish (tr), Macedonian (mk) and
Ukrainian (uk) from pinned sources:

  * word frequencies: hermitdave/FrequencyWords, OpenSubtitles 2018 "full" list
    (content CC BY-SA 4.0)
  * spelling validation (tr, mk): wooorm/dictionaries Hunspell files, checked with the
    `hunspell` CLI (tr: MIT, mk: GPL-3.0-or-later)
  * spelling validation (uk): the uk_UA Hunspell files in LibreOffice/dictionaries (MPL 1.1)
  * Ukrainian subtitle text (uk): OPUS OpenSubtitles v2018, the corpus FrequencyWords counted

Only alphabetic words that Hunspell accepts are kept, most frequent first, capped at 100,000.
Hunspell is run on each word (not matched against the .dic stems) because these languages are
inflected: most valid word forms never appear literally in the stem list.

Ukrainian needs the subtitle text as well, for two reasons:

  * FrequencyWords splits words at the apostrophe (м'ясо becomes "м" + "ясо"). The whole words are
    counted in the text instead, and the counts of the halves are corrected with it.
  * Part of the "Ukrainian" subtitles is in Russian, and Hunspell accepts every Russian word that
    is also some Ukrainian form (после, получить). The text shows which words those are.

Usage:  scripts/build_hunspell_frequency_dictionary.py tr|mk|uk OUTPUT_DIR
Requires: hunspell on PATH (`brew install hunspell`), network access.
"""

import gzip
import hashlib
import re
import subprocess
import sys
import tempfile
import unicodedata
import urllib.request
from collections import Counter
from pathlib import Path

FREQUENCY_WORDS_COMMIT = "525f9b560de45753a5ea01069454e72e9aa541c6"
DICTIONARIES_COMMIT = "8cfea406b505e4d7df52d5a19bce525df98c54ab"
MAX_WORDS = 100_000
# Turkish's full list has ~2M rows; the first 400k frequency-ranked rows already yield far more
# than MAX_WORDS valid words, and validating the long tail would only add noise and time.
CANDIDATE_LIMIT = {"tr": 400_000, "mk": None, "uk": None}

LIBREOFFICE_COMMIT = "589a31b2c7e8a592270012e111a51a80d0176f6e"
UKRAINIAN_SUBTITLES_URL = "https://object.pouta.csc.fi/OPUS-OpenSubtitles/v2018/mono/uk.txt.gz"
# The subtitle text has no commit to pin, so its hash is what makes the Ukrainian build repeatable.
UKRAINIAN_SHA256 = {
    "frequencies": "bfa15b3512a41771ac8ecf47f5ef8314badb76f867fb9a6afbb409265b41709f",
    "subtitles": "d9440ca9a21d347f73a42ff13b849fb9cf247067557686575ebc7f5869988bd3",
    "aff": "2219dd15e9802adebc45722c60943b1472640260491af38dd3e43b07e75585e6",
    "dic": "2e5a9e67be63bdb089b3459addb5d71113319d13768e277bcae20f3cc1ad5a93",
}
UKRAINIAN_WORD = re.compile(r"[абвгґдеєжзиіїйклмнопрстуфхцчшщьюя]+(?:'[абвгґдеєжзиіїйклмнопрстуфхцчшщьюя]+)?")
# The other single letters in the list are abbreviations and pieces of split words.
UKRAINIAN_ONE_LETTER_WORDS = set("абвєжзійоуя")
# The marks subtitle writers put where a Ukrainian apostrophe belongs. The output has only "'",
# and the app folds whichever apostrophe the user types to it.
APOSTROPHES = "'’ʼ`´\""
# Unicode calls ʼ a letter. Left among the letters, one that closes a quotation would stay on the word.
LETTER = r"[^\W\d_ʼ]"
TOKEN = re.compile(rf"{LETTER}+(?:[{APOSTROPHES}]{LETTER}+)*")
UKRAINIAN_ONLY_LETTERS = set("іїєґ")
RUSSIAN_ONLY_LETTERS = set("ыэёъ")
# FrequencyWords' count of a word is not used when under a tenth of its uses are uses of the
# Ukrainian word: the rest are pieces of apostrophe words, or lines in Russian. Most words both
# languages share are above this (не 0.63, там 0.69, уже 0.18), and Russian words Hunspell happens
# to accept are near zero (после 0). For a word with no use in a Ukrainian line, one in a Russian
# line is enough: Ukrainian words have two thirds of their uses in the first and 1% in the second.
MIN_UKRAINIAN_SHARE = 0.1
# Some Ukrainian words fall below it only because Russian uses them far more (об 0.05, дома 0.09).
# A word with this many uses in clearly Ukrainian lines is kept, counted by those uses alone.
# Russian words rarely get there: of the 691 that Hunspell rejects and that are used 100 times or
# more in Russian lines, 7 do, most of them single letters.
MIN_UKRAINIAN_USES = 30


class SubtitleCounts:
    """How each word is used in the Ukrainian subtitle text."""

    def __init__(self, lines):
        self.with_apostrophe = Counter()
        # Uses of a run of letters on its own, and as a piece of a word with an apostrophe.
        self.whole = Counter()
        self.pieces = Counter()
        # Uses in lines only Ukrainian or only Russian letters can have written. A line with
        # neither or both, such as "Так.", says nothing about its language.
        self.in_ukrainian = Counter()
        self.in_russian = Counter()
        for line in lines:
            self._add(unicodedata.normalize("NFC", line).lower())

    def _add(self, line: str) -> None:
        letters = set(line)
        ukrainian = bool(letters & UKRAINIAN_ONLY_LETTERS)
        russian = bool(letters & RUSSIAN_ONLY_LETTERS)
        for token in TOKEN.findall(line):
            pieces = re.split(f"[{APOSTROPHES}]", token)
            word = "'".join(pieces)
            if len(pieces) == 1:
                self.whole[word] += 1
            else:
                self.with_apostrophe[word] += 1
                self.pieces.update(pieces)
            if ukrainian != russian:
                (self.in_ukrainian if ukrainian else self.in_russian)[word] += 1

    def ukrainian_count(self, word: str, count: int) -> int:
        """How much of `count` to keep for the Ukrainian word, 0 when it is not used as one."""
        whole, pieces = self.whole[word], self.pieces[word]
        if whole < MIN_UKRAINIAN_SHARE * (whole + pieces):
            return 0
        ukrainian, russian = self.in_ukrainian[word], self.in_russian[word]
        if ukrainian >= MIN_UKRAINIAN_SHARE * (ukrainian + russian):
            return count
        return ukrainian if ukrainian >= MIN_UKRAINIAN_USES else 0


def ukrainian_rows(frequency_lines, subtitles: SubtitleCounts) -> list:
    """(word, count) candidates for Hunspell, most frequent first."""
    counts = Counter()
    for line in frequency_lines:
        parts = line.split()
        if len(parts) == 2:
            # Some subtitles spell й and ї as two code points; both spellings are one word.
            counts[unicodedata.normalize("NFC", parts[0])] += int(parts[1])
    # In a list of split words, сім also counts every сім'я. Its own uses are in the text.
    for word in counts.keys() & subtitles.pieces.keys():
        counts[word] = min(counts[word], subtitles.whole[word])

    # The sort keeps the order of equal counts. Listing the whole words first keeps the rare ones
    # when MAX_WORDS cuts through the words counted once.
    rows = sorted(subtitles.with_apostrophe.items()) + list(counts.items())
    rows = [
        (word, subtitles.ukrainian_count(word, count))
        for word, count in rows
        if len(word) <= 40
        and UKRAINIAN_WORD.fullmatch(word)
        and (len(word) > 1 or word in UKRAINIAN_ONE_LETTER_WORDS)
    ]
    return sorted((row for row in rows if row[1] > 0), key=lambda row: -row[1])


def accepted_by_hunspell(words, dictionary: Path) -> set:
    accepted = subprocess.run(
        ["hunspell", "-d", str(dictionary), "-G", "-i", "utf-8"],
        input="\n".join(words).encode("utf-8"),
        capture_output=True,
        check=True,
    ).stdout.decode("utf-8")
    return set(accepted.splitlines())


def fetch(url: str, destination: Path, sha256: str = None) -> None:
    with urllib.request.urlopen(url) as response:
        data = response.read()
    if sha256 and hashlib.sha256(data).hexdigest() != sha256:
        raise SystemExit(f"{url} is not the file this build was made from (SHA-256 differs)")
    destination.write_bytes(data)


def main() -> int:
    if len(sys.argv) != 3 or sys.argv[1] not in CANDIDATE_LIMIT:
        print(__doc__)
        return 2
    language, output_dir = sys.argv[1], Path(sys.argv[2])
    with tempfile.TemporaryDirectory() as work:
        work_dir = Path(work)
        hashes = UKRAINIAN_SHA256 if language == "uk" else {}
        frequencies = work_dir / f"{language}_full.txt"
        fetch(
            f"https://raw.githubusercontent.com/hermitdave/FrequencyWords/{FREQUENCY_WORDS_COMMIT}"
            f"/content/2018/{language}/{language}_full.txt",
            frequencies,
            hashes.get("frequencies"),
        )
        dictionary_url = (
            f"https://raw.githubusercontent.com/LibreOffice/dictionaries/{LIBREOFFICE_COMMIT}/uk_UA/uk_UA"
            if language == "uk"
            else f"https://raw.githubusercontent.com/wooorm/dictionaries/{DICTIONARIES_COMMIT}"
            f"/dictionaries/{language}/index"
        )
        for extension in ("aff", "dic"):
            fetch(f"{dictionary_url}.{extension}", work_dir / f"index.{extension}", hashes.get(extension))

        lines = frequencies.read_text(encoding="utf-8").splitlines()
        if language == "uk":
            subtitles = work_dir / "subtitles.gz"
            fetch(UKRAINIAN_SUBTITLES_URL, subtitles, hashes["subtitles"])
            with gzip.open(subtitles, "rt", encoding="utf-8") as text:
                rows = ukrainian_rows(lines, SubtitleCounts(text))
            # FrequencyWords is all lowercase, and Hunspell accepts a name only with its capital
            # (Україна). A word that takes no capital is accepted either way.
            valid = accepted_by_hunspell((word.capitalize() for word, _ in rows), work_dir / "index")
            kept = [(word, count) for word, count in rows if word.capitalize() in valid][:MAX_WORDS]
        else:
            rows = []
            limit = CANDIDATE_LIMIT[language]
            for line in lines:
                parts = line.split()
                if len(parts) != 2 or not parts[0].isalpha() or len(parts[0]) > 40:
                    continue
                rows.append((parts[0], int(parts[1])))
                if limit and len(rows) >= limit:
                    break
            valid = accepted_by_hunspell((word for word, _ in rows), work_dir / "index")
            kept = [(word, count) for word, count in rows if word in valid][:MAX_WORDS]

    output = output_dir / f"{language}-100k.txt"
    output.write_text("".join(f"{word} {count}\n" for word, count in kept), encoding="utf-8")
    print(f"{language}: {len(rows)} candidates, {len(kept)} kept -> {output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
