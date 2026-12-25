defmodule Unicode.String.DisplayWidthTest do
  use ExUnit.Case, async: true

  import Unicode.String, only: [display_width: 1, display_width: 2]

  # Codepoints that combine with each other, or that do so only in some orders.
  @codepoints [?a, ?1, ?\t, ?\r, ?\n, 0xA7, 0xAD, 0x301, 0x600, 0x915, 0x93F, 0x94D] ++
                [0x937, 0x1100, 0x1161, 0x11A8, 0xAC00, 0x200B, 0x200D, 0x20E3, 0x2764] ++
                [0x65E5, 0xFE0E, 0xFE0F, 0xFF76, 0xFF9E, 0x1F1E6, 0x1F1FA, 0x1F3FD, 0x1F468]

  describe "display_width/2 for single characters" do
    test "counts printable ASCII as one column each" do
      assert display_width("") == 0
      assert display_width("a") == 1
      assert display_width("Hello, world ~") == 14
    end

    test "counts wide and fullwidth characters as two" do
      assert display_width("日本語") == 6
      assert display_width("한글") == 4
      assert display_width("Ａ") == 2
      assert display_width("👍") == 2
      assert display_width("a日b") == 4
    end

    test "counts halfwidth kana and their voicing marks as one each" do
      assert display_width("\uFF76") == 1
      assert display_width("\uFF76\uFF9E") == 2
    end

    test "counts characters not yet assigned in the ideographic planes as wide" do
      assert display_width(<<0x2FFFD::utf8>>) == 2
    end

    test "counts control characters as zero" do
      for codepoint <- Enum.concat(0x00..0x1F, 0x7F..0x9F) do
        assert display_width(<<codepoint::utf8>>) == 0
      end

      assert display_width("a\tb\r\nc") == 3
    end

    test "counts zero-width characters and the soft hyphen as zero" do
      for character <- ["\u00AD", "\u200B", "\u200D", "\u2060", "\uFEFF", "\u2028", "\u2029"] do
        assert display_width(character) == 0
        assert display_width("a" <> character <> "b") == 2
        assert display_width(character, ambiguous: :wide) == 0
      end
    end

    test "counts format characters that are drawn, such as the Arabic number sign" do
      assert display_width("\u0600") == 1
      assert display_width("\u0600\u0661") == 2
    end
  end

  describe "display_width/2 for combining marks" do
    test "gives a composed and a decomposed letter the same width" do
      assert display_width("\u00E9") == 1
      assert display_width("e\u0301") == 1
    end

    test "counts a mark with no base as zero" do
      assert display_width("\u0301") == 0
      assert display_width("\u0301a") == 1
    end

    test "counts Indic consonants, and not their vowel signs or viramas" do
      assert display_width("कि") == 1
      assert display_width("क्षि") == 2
      assert display_width("க்க") == 2
      assert display_width("கொ") == 1
    end
  end

  describe "display_width/2 for Hangul" do
    test "gives a syllable the same width composed and as conjoining jamo" do
      assert display_width("각") == 2
      assert display_width("\u1100\u1161\u11A8") == 2
      assert display_width("\uAC00\u11A8") == 2
    end

    test "counts one syllable for a run of leading consonants" do
      assert display_width("\u1100\u1100\u1161") == 2
      assert display_width("\u1100\uAC00") == 2
    end

    test "counts vowels and trailing consonants alone as zero" do
      assert display_width("\u1161") == 0
      assert display_width("\u11A8") == 0
    end
  end

  describe "display_width/2 for emoji" do
    test "counts a joined sequence as one emoji" do
      assert display_width("👨‍👩‍👧") == 2
      assert display_width("❤️‍🔥") == 2
      assert display_width("\u{1F441}\u200D\u{1F5E8}") == 2
    end

    test "does not join emoji that are separate graphemes" do
      assert display_width("👨👩") == 4
      assert display_width("👩\u200B\u200D👩") == 4
    end

    test "counts a flag as two and a lone regional indicator as one" do
      assert display_width("🇦🇺") == 2
      assert display_width("🇦") == 1
      assert display_width("🇦🇺🇦") == 3
    end

    test "widens an emoji shown as text only when U+FE0F follows it" do
      assert display_width("\u2764") == 1
      assert display_width("\u2764\uFE0F") == 2
      assert display_width("1\uFE0F\u20E3") == 2
      assert display_width("a\uFE0F") == 1
    end

    test "keeps a wide emoji at two when U+FE0E follows it" do
      assert display_width("👍\uFE0E") == 2
    end

    test "counts a skin tone with its emoji, and alone as an emoji" do
      assert display_width("👍🏽") == 2
      assert display_width("\u261D🏽") == 2
      assert display_width("🏽") == 2
    end

    test "counts every standard emoji sequence as two" do
      for file <- ["emoji_sequences.txt", "emoji_zwj_sequences.txt"],
          sequence <- emoji_sequences(file) do
        assert {sequence, display_width(sequence)} == {sequence, 2}
      end
    end
  end

  describe "display_width/2 with :ambiguous" do
    test "sets the width of ambiguous characters only" do
      assert display_width("§α─") == 3
      assert display_width("§α─", ambiguous: :narrow) == 3
      assert display_width("§α─", ambiguous: :wide) == 6
      assert display_width("a日", ambiguous: :wide) == 3
      assert display_width("e\u0301", ambiguous: :wide) == 1
    end

    test "is narrow for any other value" do
      for value <- [nil, 2, true, "wide", :""] do
        assert display_width("§", ambiguous: value) == 1
      end
    end
  end

  describe "display_width/2 for invalid UTF-8" do
    test "counts each invalid byte as the replacement character" do
      assert display_width(<<0xFF>>) == 1
      assert display_width(<<0xFF, 0xFE>>) == 2
      assert display_width(<<"日", 0xE6, 0x97, "a">>) == 5
      assert display_width(<<0xFF>>, ambiguous: :wide) == 2
    end
  end

  test "the width of a string is the sum of the widths of its graphemes" do
    :rand.seed(:exsss, {18, 0, 0})

    for _ <- 1..5_000, options <- [[], [ambiguous: :wide]] do
      string = random_string()

      sum =
        string
        |> Unicode.String.split(break: :grapheme)
        |> Enum.map(&display_width(&1, options))
        |> Enum.sum()

      assert {string, display_width(string, options)} == {string, sum}
    end
  end

  defp random_string do
    for _ <- 1..:rand.uniform(8), into: "" do
      <<Enum.random(@codepoints)::utf8>>
    end
  end

  # The sequences in a Unicode emoji data file, as `unicode` ships it. A line
  # is a range of single codepoints or one sequence, then `;` and its type.
  defp emoji_sequences(file) do
    Mix.Project.deps_paths()
    |> Map.fetch!(:unicode)
    |> Path.join("data/#{file}")
    |> File.stream!()
    |> Enum.map(&first_field/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.flat_map(&parse_sequence/1)
  end

  defp first_field(line) do
    [field | _rest] = String.split(line, ["#", ";"])
    String.trim(field)
  end

  defp parse_sequence(field) do
    case String.split(field, "..") do
      [first, last] -> Enum.map(hex(first)..hex(last), &<<&1::utf8>>)
      [sequence] -> [parse_codepoints(sequence)]
    end
  end

  defp parse_codepoints(sequence) do
    sequence
    |> String.split()
    |> Enum.map_join(&<<hex(&1)::utf8>>)
  end

  defp hex(digits) do
    String.to_integer(digits, 16)
  end
end
