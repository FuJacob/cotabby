#!/usr/bin/env python3
"""Build a SymSpell frequency dictionary for a language SymSpell does not publish.

SymSpell's multilingual dictionaries were made by intersecting corpus word frequencies with
Hunspell word lists. This script does the same for Turkish (tr) and Macedonian (mk) from
pinned, openly licensed sources:

  * word frequencies (tr, mk): hermitdave/FrequencyWords, OpenSubtitles 2018 "full" list
    (content CC BY-SA 4.0)
  * word frequencies (uk): the wordfreq package, pinned to version 3.1.1, "large" Ukrainian list
    (data CC BY-SA 4.0). FrequencyWords' tokenizer splits Ukrainian words at the apostrophe
    (м'ясо becomes "м" + "ясо"), which would drop thousands of common words such as п'ять,
    пам'ять and сім'я; wordfreq keeps them whole.
  * spelling validation: wooorm/dictionaries Hunspell files, checked with the `hunspell` CLI
    (tr: MIT, mk: GPL-3.0-or-later, uk: GPL-3.0)

Only alphabetic words that Hunspell accepts are kept, most frequent first, capped at 100,000.
Ukrainian words may also contain one apostrophe between letters; every apostrophe variant
(' ’ ʼ) is stored as the ASCII apostrophe so the runtime can fold whichever one the user types.
Hunspell is run on each word (not matched against the .dic stems) because these languages are
inflected: most valid word forms never appear literally in the stem list.

Usage:  scripts/build_hunspell_frequency_dictionary.py tr|mk|uk OUTPUT_DIR
Requires: hunspell on PATH (`brew install hunspell`), network access, and for uk the pinned
wordfreq package (`pip install wordfreq==3.1.1`).
"""

import importlib.metadata
import subprocess
import sys
import tempfile
import urllib.request
from pathlib import Path

FREQUENCY_WORDS_COMMIT = "525f9b560de45753a5ea01069454e72e9aa541c6"
DICTIONARIES_COMMIT = "8cfea406b505e4d7df52d5a19bce525df98c54ab"
MAX_WORDS = 100_000
# Turkish's full list has ~2M rows; the first 400k frequency-ranked rows already yield far more
# than MAX_WORDS valid words, and validating the long tail would only add noise and time.
CANDIDATE_LIMIT = {"tr": 400_000, "mk": None, "uk": 400_000}
WORDFREQ_VERSION = "3.1.1"
# wordfreq reports proportions of all tokens; SymSpell wants integer counts. Scaling by 10^9 keeps
# every word in the "large" list (smallest proportion 10^-8) at a positive count.
WORDFREQ_SCALE = 1_000_000_000
APOSTROPHES = str.maketrans({"’": "'", "ʼ": "'"})


def is_dictionary_word(word: str, language: str) -> bool:
    if len(word) > 40:
        return False
    if language != "uk":
        return word.isalpha()
    # The Ukrainian Hunspell dictionary accepts English words ("the", "of"), so require Cyrillic.
    # Ukrainian also spells many words with an apostrophe (м'ясо, п'ять); allow exactly one,
    # between letters.
    parts = word.split("'")
    return len(parts) <= 2 and all(part and all(is_cyrillic(c) for c in part) for part in parts)


def is_cyrillic(character: str) -> bool:
    return character.isalpha() and "\u0400" <= character <= "\u04ff"


def frequency_rows(language: str, work_dir: Path):
    """Yields (word, count) pairs, most frequent first."""
    if language == "uk":
        installed = importlib.metadata.version("wordfreq")
        if installed != WORDFREQ_VERSION:
            raise SystemExit(f"wordfreq {WORDFREQ_VERSION} is required for a reproducible build, found {installed}")
        import wordfreq  # pinned third-party dependency, only needed for Ukrainian

        merged = {}
        for word, frequency in wordfreq.get_frequency_dict(language, wordlist="large").items():
            word = word.translate(APOSTROPHES)
            merged[word] = merged.get(word, 0) + round(frequency * WORDFREQ_SCALE)
        # Stable sort: equal counts keep wordfreq's own order.
        yield from sorted(merged.items(), key=lambda row: -row[1])
        return

    frequencies = work_dir / f"{language}_full.txt"
    fetch(
        f"https://raw.githubusercontent.com/hermitdave/FrequencyWords/{FREQUENCY_WORDS_COMMIT}"
        f"/content/2018/{language}/{language}_full.txt",
        frequencies,
    )
    for line in frequencies.read_text(encoding="utf-8").splitlines():
        parts = line.split()
        if len(parts) == 2:
            yield parts[0], int(parts[1])


def fetch(url: str, destination: Path) -> None:
    with urllib.request.urlopen(url) as response:
        destination.write_bytes(response.read())


def main() -> int:
    if len(sys.argv) != 3 or sys.argv[1] not in CANDIDATE_LIMIT:
        print(__doc__)
        return 2
    language, output_dir = sys.argv[1], Path(sys.argv[2])
    with tempfile.TemporaryDirectory() as work:
        work_dir = Path(work)
        for extension in ("aff", "dic"):
            fetch(
                f"https://raw.githubusercontent.com/wooorm/dictionaries/{DICTIONARIES_COMMIT}"
                f"/dictionaries/{language}/index.{extension}",
                work_dir / f"index.{extension}",
            )

        rows = []
        limit = CANDIDATE_LIMIT[language]
        for word, count in frequency_rows(language, work_dir):
            if count <= 0 or not is_dictionary_word(word, language):
                continue
            rows.append((word, count))
            if limit and len(rows) >= limit:
                break

        accepted = subprocess.run(
            ["hunspell", "-d", str(work_dir / "index"), "-G", "-i", "utf-8"],
            input="\n".join(word for word, _ in rows).encode("utf-8"),
            capture_output=True,
            check=True,
        ).stdout.decode("utf-8")
        valid = set(accepted.splitlines())
        kept = [(word, count) for word, count in rows if word in valid][:MAX_WORDS]

    output = output_dir / f"{language}-100k.txt"
    output.write_text("".join(f"{word} {count}\n" for word, count in kept), encoding="utf-8")
    print(f"{language}: {len(rows)} candidates, {len(kept)} kept -> {output}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
