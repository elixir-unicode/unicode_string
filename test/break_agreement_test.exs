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
        before = graphemes |> Enum.take(count) |> Enum.join()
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

  test "stream/2 and splitter/2 agree with split/2" do
    for locale <- locales(), text <- @texts, break <- @breaks, trim <- [false, true] do
      options = [break: break, locale: locale, trim: trim]
      expected = Unicode.String.split(text, options)

      assert text |> Unicode.String.stream(options) |> Enum.to_list() == expected
      assert text |> Unicode.String.splitter(options) |> Enum.to_list() == expected
    end
  end

  test "break?/2 reads a Thai word boundary from the dictionary" do
    assert Unicode.String.split("สวัสดีเจ้านาย", break: :word, locale: :th) ==
             ["สวัสดี", "เจ้า", "นาย"]

    assert Unicode.String.break?({"สวัสดี", "เจ้านาย"}, break: :word, locale: :th)
    refute Unicode.String.break?({"สวัส", "ดีเจ้านาย"}, break: :word, locale: :th)
  end
end
