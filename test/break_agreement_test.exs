defmodule Unicode.String.BreakAgreementTest do
  use ExUnit.Case, async: true

  alias Unicode.String.Dictionary
  alias Unicode.String.Segment

  # `break/2` answers for one position what `split/2` answers for the whole
  # string. Where a dictionary chooses the boundaries - word breaks in a
  # dictionary locale, line breaks in Thai, Lao, Khmer and Burmese text in any
  # locale - the two must still agree.

  @texts [
    "สวัสดีครับ hello 100 ภาษาไทย.",
    "กขคง",
    "ພາສາລາວເປັນພາສາທີ່ໃຊ້ໃນປະເທດລາວ ok",
    "(สวัสดี)ครับ",
    "ສະບາຍດີ hello",
    "ជំរាបសួរ hello",
    "မင်္ဂလာပါ hello",
    "日本語のテキストです。Hello 100",
    "我们是中国人。Hi",
    "a (日本) b",
    "Hello, world. Mr. Smith left. e.g. this.",
    "L'homme a dit: «Bonjour.» Ça va?"
  ]

  @breaks [:grapheme, :word, :line, :sentence]

  defp locales do
    Enum.uniq(Segment.known_segmentation_locales() ++ Dictionary.known_dictionary_locales())
  end

  test "break/2 and break?/2 agree with split/2 at every position" do
    for locale <- locales(), text <- @texts, break <- @breaks do
      options = [break: break, locale: locale]

      boundaries =
        text
        |> Unicode.String.split(options)
        |> Enum.scan(0, &(byte_size(&1) + &2))

      graphemes = String.graphemes(text)

      for count <- 1..(length(graphemes) - 1) do
        before =
          graphemes
          |> Enum.take(count)
          |> Enum.join()

        rest = binary_part(text, byte_size(before), byte_size(text) - byte_size(before))
        boundary? = byte_size(before) in boundaries

        expected =
          if boundary? do
            :break
          else
            :no_break
          end

        assert {^expected, _} = Unicode.String.break({before, rest}, options),
               "#{inspect(locale)} #{break} #{inspect(before)} | #{inspect(rest)}"

        assert Unicode.String.break?({before, rest}, options) == boundary?
      end
    end
  end

  defp segments(enumerable) do
    Enum.to_list(enumerable)
  end

  defp unfold_next(text, options) do
    text
    |> Stream.unfold(&Unicode.String.next(&1, options))
    |> Enum.to_list()
  end

  test "stream/2, splitter/2 and next/2 agree with split/2" do
    for locale <- locales(), text <- @texts, break <- @breaks, trim <- [false, true] do
      options = [break: break, locale: locale, trim: trim]
      expected = Unicode.String.split(text, options)

      assert segments(Unicode.String.stream(text, options)) == expected
      assert segments(Unicode.String.splitter(text, options)) == expected
      assert unfold_next(text, options) == expected
    end
  end

  # The word rules read past the characters beside a position: across the
  # separator in a number and past combining marks and joiners. Where the text
  # holds a dictionary script, `split/2` applies them run by run, so `break?/2`
  # must too, even when neither neighbour is in that script.
  @rule_context_cases [
    {"๑,2", :th},
    {"1,๒", "th-TH"},
    {"ภาษาไทย๑,234", :th},
    {"໑,2", :lo},
    {"1,៣", :km},
    {"១\u200DZ", :km},
    {"၁,2", :my},
    {"カ\u3099_", :ja},
    {"カ\u3099_", "ja-JP"},
    {"日本\u3099\u200D", :zh},
    {"ภาษาไทย\u200D", :th},
    {"ภาษาไทย\u0300ok", :th},
    {"😀\u0E31ภาษา", :th},
    {"\n\u0E31", :th},
    {"ជំរាបសួរ\u200D\u17D2", :km},
    {"日本\u200D語", :zh},
    {"\u0301\uFF9E,", :ja},
    {"a\uFF9Eカ", :ja},
    {"\n\u0E31\u200D😀", :th},
    {"\r\n\u0E31\u200D👍", "th-TH"},
    {"\n\u17B4\u200D😀", :km},
    {"\n\uFF9E\u200D😀", :ja},
    {"ก\u200D😀", :th},
    {"日\u200D😀", :ja},
    {"ก\u200Dℹa", :th},
    {"ก\u200Dℹ'a", :th},
    {"日\u200Dℹ_x", :ja},
    {"ก\u200Dℹ1,๑", :th},
    {"ກ\u200Dℹ1.໑", :lo},
    {"ក\u200Dℹ1,១", :km},
    {"က\u200Dℹ1,၁", :my}
  ]

  defp codepoint_positions(text) do
    text
    |> String.codepoints()
    |> Enum.scan(0, &(byte_size(&1) + &2))
    |> Enum.drop(-1)
  end

  test "stream/2 and splitter/2 agree with split/2 where a word rule reads past the neighbours" do
    for {text, locale} <- @rule_context_cases, trim <- [false, true] do
      options = [break: :word, locale: locale, trim: trim]
      expected = Unicode.String.split(text, options)

      assert segments(Unicode.String.stream(text, options)) == expected,
             "#{inspect(locale)} #{inspect(text)}"

      assert segments(Unicode.String.splitter(text, options)) == expected
    end
  end

  test "break?/2 agrees with split/2 where a word rule reads past the neighbours" do
    for {text, locale} <- @rule_context_cases, position <- codepoint_positions(text) do
      options = [break: :word, locale: locale]

      boundaries =
        text
        |> Unicode.String.split(options)
        |> Enum.scan(0, &(byte_size(&1) + &2))

      before = binary_part(text, 0, position)
      rest = binary_part(text, position, byte_size(text) - position)

      assert Unicode.String.break?({before, rest}, options) == position in boundaries,
             "#{inspect(locale)} #{inspect(before)} | #{inspect(rest)}"
    end
  end

  # Extend, Format and ZWJ characters attach to the character before them
  # (UAX #29 WB4), whether that character is in a dictionary's script or not.
  test "split/2 keeps Extend, Format and ZWJ characters with the character before them" do
    assert Unicode.String.split("ภาษาไทย\u200D", break: :word, locale: :th) ==
             ["ภาษา", "ไทย\u200D"]

    assert Unicode.String.split("ภาษาไทย\u0300ok", break: :word, locale: :th) ==
             ["ภาษา", "ไทย\u0300", "ok"]

    assert Unicode.String.split("😀\u0E31ภาษา", break: :word, locale: :th) ==
             ["😀\u0E31", "ภาษา"]

    assert Unicode.String.split("カ\u3099_", break: :word, locale: :ja) == ["カ\u3099", "_"]
    assert Unicode.String.split("日本\u200D語", break: :word, locale: :zh) == ["日本\u200D", "語"]
    assert Unicode.String.split("a\uFF9Eカ", break: :word, locale: :ja) == ["a\uFF9E", "カ"]
  end

  # A ZWJ joins a pictograph to what precedes it (UAX #29 WB3c), and a mark
  # after a newline may start a new word (WB3a).
  test "split/2 keeps a pictograph with the ZWJ before it after dictionary text" do
    assert Unicode.String.split("ก\u200D😀", break: :word, locale: :th) == ["ก\u200D😀"]
    assert Unicode.String.split("ภาษา\u200D👍", break: :word, locale: :th) == ["ภาษา\u200D👍"]
    assert Unicode.String.split("日\u200D😀", break: :word, locale: :ja) == ["日\u200D😀"]

    assert Unicode.String.split("\n\u0E31\u200D😀", break: :word, locale: :th) ==
             ["\n", "\u0E31\u200D😀"]

    # A pictograph such as ℹ is a letter to the word rules, so the letters after
    # it stay in the same word.
    assert Unicode.String.split("ก\u200Dℹa", break: :word, locale: :th) == ["ก\u200Dℹa"]
    assert Unicode.String.split("ก\u200Dℹ'a", break: :word, locale: :th) == ["ก\u200Dℹ'a"]
    assert Unicode.String.split("日\u200Dℹa", break: :word, locale: :ja) == ["日\u200Dℹa"]
  end

  test "break?/2 reads a Thai word boundary from the dictionary" do
    assert Unicode.String.split("สวัสดีเจ้านาย", break: :word, locale: :th) ==
             ["สวัสดี", "เจ้า", "นาย"]

    assert Unicode.String.break?({"สวัสดี", "เจ้านาย"}, break: :word, locale: :th)
    refute Unicode.String.break?({"สวัส", "ดีเจ้านาย"}, break: :word, locale: :th)
  end
end
