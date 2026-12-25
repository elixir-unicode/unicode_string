# Unicode String

![Build status](https://github.com/elixir-unicode/unicode_string/actions/workflows/ci.yml/badge.svg)
[![Hex.pm](https://img.shields.io/hexpm/v/unicode_string.svg)](https://hex.pm/packages/unicode_string)
[![Hex.pm](https://img.shields.io/hexpm/dw/unicode_string.svg?)](https://hex.pm/packages/unicode_string)
[![Hex.pm](https://img.shields.io/hexpm/l/unicode_string.svg)](https://hex.pm/packages/unicode_string)

Locale-aware string algorithms from the Unicode standard: case folding, case mapping, grapheme, word, sentence and line segmentation, and display width.

## Features

* **Case folding** — case-insensitive comparison with `Unicode.String.fold/2` and `Unicode.String.equals_ignoring_case?/3`, following the [Unicode Case Folding](https://www.unicode.org/versions/Unicode15.0.0/ch03.pdf) algorithm.

* **Locale-aware case mapping** — `Unicode.String.upcase/2`, `Unicode.String.downcase/2` and `Unicode.String.titlecase/2`, with the Turkish, Azeri, Lithuanian, Dutch and Greek rules of the [Unicode Case Mapping](https://www.unicode.org/versions/Unicode15.0.0/ch03.pdf) algorithm.

* **Segmentation** — grapheme cluster, word and sentence breaking with `Unicode.String.split/2`, `Unicode.String.next/2` and `Unicode.String.stream/2`, generated from the [Unicode Segmentation](https://unicode.org/reports/tr29/) state machines and tailored per locale from CLDR.

* **Line breaking** — where a line may be wrapped, following the [Unicode Line Breaking](https://www.unicode.org/reports/tr14/) algorithm.

* **Display width** — the number of terminal columns a string takes, with `Unicode.String.display_width/2`, counting wide characters, combining marks and emoji sequences.

* **Dictionary word breaking** — Chinese, Japanese, Thai, Lao, Khmer and Burmese, using the CLDR dictionaries.

* **Optional ICU backend** — an opt-in NIF that hands segmentation to ICU4C for workloads that need its speed.

## Supported Elixir and OTP versions

This library supports **Elixir 1.17 and later** on **OTP 26 and later**.

## Installation

The package can be installed by adding `:unicode_string` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:unicode_string, "~> 2.5"}
  ]
end
```

Then run `mix deps.get`.

> #### Word break dictionary download {: .info}
>
> Word breaking in Chinese, Japanese, Thai, Lao, Khmer and Burmese, and line breaking in Thai, Lao, Khmer and Burmese, use dictionaries that are not part of the Hex package. Run `mix unicode.string.download.dictionaries` after `mix deps.get`, and again whenever the dependency is fetched afresh. Without them those scripts fall back to the Unicode rules, and nothing else is affected. The [Dictionaries guide](https://hexdocs.pm/unicode_string/dictionaries.html) covers releases, CI and Docker.

## Quick start

```elixir
iex> Unicode.String.split("Hello there. How are you?", break: :sentence)
["Hello there. ", "How are you?"]

iex> Unicode.String.split("Hello there.", break: :word, trim: true)
["Hello", "there", "."]

iex> Unicode.String.upcase("istanbul", locale: :tr)
"İSTANBUL"

iex> Unicode.String.equals_ignoring_case?("Straße", "STRASSE")
true
```

A locale is given as an atom, a string or a `Localize.LanguageTag`. When the application includes [Localize](https://hex.pm/packages/localize) 1.12 or later it validates the locale, and segmentation follows the CLDR locale the request names even when the application's configured locales do not include it.

## Casing

### Case folding

The [Unicode Case Folding](https://www.unicode.org/versions/Unicode15.0.0/ch03.pdf) algorithm defines how to perform case folding. This allows comparison of strings in a case-insensitive fashion. It does not define the means to compare ignoring diacritical marks (accents). Some examples follow, for details see:

* `Unicode.String.fold/2`.

* `Unicode.String.equals_ignoring_case?/3`.

> #### Note {: .info}
>
> Although the folding algorithm commonly downcases characters, folding is not a general purpose downcasing process. It exists only to facilitate case insensitive string comparison.

```elixir
iex> Unicode.String.equals_ignoring_case? "ABC", "abc"
true

iex> Unicode.String.equals_ignoring_case? "beißen", "beissen"
true

iex> Unicode.String.equals_ignoring_case? "grüßen", "grussen"
false
```

### Case mapping

The [Unicode Case Mapping](https://www.unicode.org/versions/Unicode15.0.0/ch03.pdf) algorithm defines the process and data to transform text into upper case, lower case or title case. Since most languages are not bicameral, characters which have no case mapping remain unchanged.

Three case mapping functions are provided:

* `Unicode.String.upcase/2` which will convert text to upper case characters.

* `Unicode.String.downcase/2` which will convert text to lower case characters.

* `Unicode.String.titlecase/2` which will convert text to title case. Title case means that the first character of each word is set to upper case and all other characters in the word are set to lower case. `Unicode.String.split/2` is used to split the string into words before title casing.

Each function operates in a locale-aware manner implementing some basic capabilities:

* Casing rules for the Turkish dotted capital `I` and dotless small `i`.

* Casing rules for the retention of dots over `i` for Lithuanian letters with additional accents.

* Titlecasing of IJ at the start of words in Dutch.

* Removal of diacritics when upper casing letters in Greek.

There are other casing rules that are not currently implemented such as:

* Titlecasing of second or subsequent letters in words in orthographies that include caseless letters such as apostrophes.

* Uppercasing of U+00DF `ß` latin small letter sharp `s` to U+1E9E `ẞ` latin capital letter sharp `s`.

```elixir
# Basic case transformation
iex> Unicode.String.upcase("the quick brown fox")
"THE QUICK BROWN FOX"

# Dotted-I in Turkish and Azeri
iex> Unicode.String.upcase("Diyarbakır", locale: :tr)
"DİYARBAKIR"

# Upper case in Greek removes diacritics
iex> Unicode.String.upcase("Πατάτα, Αέρας, Μυστήριο", locale: :el)
"ΠΑΤΑΤΑ, ΑΕΡΑΣ, ΜΥΣΤΗΡΙΟ"

# Lower case Greek with a final sigma
iex> Unicode.String.downcase("ὈΔΥΣΣΕΎΣ", locale: :el)
"ὀδυσσεύς"

# Title case Dutch with leading dipthong
iex> Unicode.String.titlecase("ijsselmeer", locale: :nl)
"IJsselmeer"
```

## Segmentation

The [Unicode Segmentation](https://unicode.org/reports/tr29/) annex details the algorithm to be applied with segmenting text (Elixir strings) into words, sentences, graphemes and line breaks. Some examples follow, for details see:

* `Unicode.String.split/2`.

* `Unicode.String.break?/2`.

* `Unicode.String.break/2`.

* `Unicode.String.splitter/2`.

* `Unicode.String.next/2`.

* `Unicode.String.stream/2`.

```elixir
# Split text at a word boundary.
iex> Unicode.String.split "This is a sentence. And another.", break: :word
["This", " ", "is", " ", "a", " ", "sentence", ".", " ", "And", " ", "another", "."]

# Split text at a word boundary but omit any whitespace
iex> Unicode.String.split "This is a sentence. And another.", break: :word, trim: true
["This", "is", "a", "sentence", ".", "And", "another", "."]

# Split text at a sentence boundary.
iex> Unicode.String.split "This is a sentence. And another.", break: :sentence
["This is a sentence. ", "And another."]

# By default, common abbreviations are suppressed (ie
# they do not cause a break)
iex> Unicode.String.split "No, I don't have a Ph.D. but I don't think it matters.", break: :word, trim: true
["No", ",", "I", "don't", "have", "a", "Ph.D", ".", "but", "I", "don't",
 "think", "it", "matters", "."]

iex> Unicode.String.split "No, I don't have a Ph.D. but I don't think it matters.", break: :sentence, trim: true
["No, I don't have a Ph.D. but I don't think it matters."]

# Sentence Break suppressions are locale sensitive.
iex> Unicode.String.Segment.known_segmentation_locales
[:de, :el, :en, :"en-US", :"en-US-POSIX", :es, :fi, :fr, :it, :ja, :pt, :root,
 :ru, :sv, :zh, :"zh-Hant"]

iex> Unicode.String.split "Non, c'est M. Dubois.", break: :sentence, trim: true, locale: "fr"
["Non, c'est M. Dubois."]

# Note that break: :line does NOT mean split the string
# at newlines. It splits the string where a line break would be
# acceptable. This is very useful for calculating where
# to perform word-wrap on some text.
iex> Unicode.String.split "This is a sentence. And another.", break: :line
["This ", "is ", "a ", "sentence. ", "And ", "another."]
```

### Dictionary-based word segmentation

Some languages, commonly East Asian and Southeast Asian languages, don't typically use whitespace to separate words, so a dictionary lookup is needed for word-break segmentation.

This implementation supports dictionary-based word breaking for:

* Chinese (`zh`, `zh-Hant`, `zh-Hant-HK`, `yue`, `yue-Hant` and `yue-Hans`) locales.

* Japanese (`ja`) using the same dictionary as for Chinese.

* Thai (`th`).

* Lao (`lo`).

* Khmer (`km`).

* Burmese (`my`).

The dictionaries are those used in [CLDR](https://cldr.unicode.org) since they are under an open source license and are consistent with [ICU](https://icu.unicode.org).

The dictionaries are not part of the Hex package. The [Dictionaries guide](https://hexdocs.pm/unicode_string/dictionaries.html) says when they are needed, what you get without them, how much memory they take and how to make sure a release has them.

#### How dictionary break works

For Thai, Lao, Khmer, and Burmese the dictionary break algorithm is implemented in `Unicode.String.DictionaryBreak`. It uses the same approach as ICU's `DictionaryBreakEngine`: a cost-based lookahead that considers multiple word candidates at each position to find the best segmentation.

The algorithm proceeds through the text as follows:

1. **Candidate gathering.** At each position, all dictionary words that start at that position are found (shortest to longest match) using prefix search against the trie-structured dictionary.

2. **Single candidate.** If exactly one candidate matches, it is accepted immediately.

3. **Multiple candidates with 3-word lookahead.** When multiple candidates exist, each is tested by looking ahead up to two more words. The candidate that leads to the longest chain of consecutive dictionary words wins. Candidates are tried longest-first, and the first candidate confirmed by a 3-word chain is accepted.

4. **Non-dictionary resync.** When no dictionary word is found (or only a very short one), the algorithm scans forward through non-dictionary characters until reaching a position where dictionary words resume. The non-dictionary stretch is combined with the preceding word.

5. **Combining mark absorption.** After each word boundary, any following Unicode combining marks (General Category M — vowel signs, tone marks, virama/coeng characters) are absorbed into the preceding word so that diacritics remain attached to their base.

6. **Thai suffix handling.** For Thai, the suffix characters PAIYANNOI (U+0E2F) and MAIYAMOK (U+0E46) are absorbed into the preceding word when no dictionary word follows.

For Chinese and Japanese, the standard [UAX #29](https://unicode.org/reports/tr29/) word-break rules are used with dictionary lookups for ideographic character sequences. The dictionary determines word boundaries within runs of CJK ideographs.

#### Mixed-script text

When text contains a mix of dictionary-script characters and other scripts (e.g., a Khmer sentence with embedded Latin words), the `Unicode.String.DictionaryBreak.split_with_fallback/3` function partitions the text into same-script runs. Dictionary breaking is applied to the target-script ranges, and a fallback function (typically the standard UAX #29 word breaker) handles the rest. The results are concatenated to produce a single segmentation covering the full string.

See the [Conformance guide](https://hexdocs.pm/unicode_string/conformance.html) for details on conformance with the UAX #29 break algorithm and differences between this implementation and ICU.

## Segment streaming

Segmentation can also be streamed using `Unicode.String.stream/2`. For large strings this may improve memory usage since the intermediate segments will be garbage collected when they fall out of scope.

```elixir
iex> Enum.to_list Unicode.String.stream("this is a list of words", trim: true)
["this", "is", "a", "list", "of", "words"]

iex> Enum.map Unicode.String.stream("this is a list of words", trim: true),
...>   fn word -> %{word: word, length: String.length(word)} end
[
  %{length: 4, word: "this"},
  %{length: 2, word: "is"},
  %{length: 1, word: "a"},
  %{length: 4, word: "list"},
  %{length: 2, word: "of"},
  %{length: 5, word: "words"}
]
```

## Display width

`Unicode.String.display_width/2` returns the number of columns a string takes in a terminal. It measures grapheme clusters, so an emoji sequence, a flag or an accented letter is counted as it is drawn. Its documentation lists the width of each kind of character.

```elixir
iex> Unicode.String.display_width("日本語")
6

iex> Unicode.String.display_width("👨‍👩‍👧")
2
```

A character whose [East Asian Width](https://www.unicode.org/reports/tr11/) is ambiguous is one column by default, and two with `ambiguous: :wide`.

```elixir
iex> Unicode.String.display_width("§ 1", ambiguous: :wide)
4
```

## References

* Unicode maintains a [break testing utility](https://util.unicode.org/UnicodeJsps/breaks.jsp).

## Documentation

* [Introduction](https://hexdocs.pm/unicode_string/introduction.html) — an overview of the library and the four break types.

* [Grapheme Cluster Break](https://hexdocs.pm/unicode_string/grapheme_break.html) — user-perceived characters, emoji and Indic conjuncts.

* [Word Break](https://hexdocs.pm/unicode_string/word_break.html) — word segmentation, CLDR tailoring and dictionary locales.

* [Sentence Break](https://hexdocs.pm/unicode_string/sentence_break.html) — sentence boundaries and abbreviation suppressions.

* [Line Break](https://hexdocs.pm/unicode_string/line_break.html) — where a line may be wrapped, and CJK tailoring.

* [Casing](https://hexdocs.pm/unicode_string/casing.html) — locale-aware upper, lower and title casing, and case-insensitive comparison.

* [Dictionaries](https://hexdocs.pm/unicode_string/dictionaries.html) — when the word and line break dictionaries are needed, the fallback without them, and downloading them for releases, CI and Docker.

* [Conformance](https://hexdocs.pm/unicode_string/conformance.html) — conformance results and differences from ICU.

The full API documentation is on [HexDocs](https://hexdocs.pm/unicode_string).

## License

Unicode String is released under the Apache License 2.0, and redistributes Unicode data under the Unicode License v3. See [LICENSE.md](https://github.com/elixir-unicode/unicode_string/blob/v2.5.0/LICENSE.md).

