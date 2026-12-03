defmodule Unicode.String.InvalidUtf8Test do
  use ExUnit.Case, async: true

  # Invalid UTF-8 is passed through as Elixir's `String` passes it through: each
  # invalid byte is a segment of its own, and casing and folding leave it as it
  # is. The expected values follow `String.graphemes/1` and `String.upcase/1`.

  @lone <<0xFF>>
  @truncated <<"ab", 0xE2, 0x82>>
  @inside <<"ab ", 0xFF, " cd">>

  describe "segmentation" do
    test "a lone invalid byte is one segment for every break type" do
      for break <- [:grapheme, :word, :sentence, :line] do
        assert Unicode.String.split(@lone, break: break) == [@lone]
      end
    end

    test "each byte of a truncated sequence is a segment of its own" do
      assert Unicode.String.split(@truncated, break: :grapheme) == ["a", "b", <<0xE2>>, <<0x82>>]

      for break <- [:word, :sentence, :line] do
        assert Unicode.String.split(@truncated, break: break) == ["ab", <<0xE2>>, <<0x82>>]
      end
    end

    test "an invalid byte inside valid text ends the segment before it" do
      assert Unicode.String.split(@inside, break: :grapheme) ==
               ["a", "b", " ", <<0xFF>>, " ", "c", "d"]

      assert Unicode.String.split(@inside, break: :word) == ["ab", " ", <<0xFF>>, " ", "cd"]
      assert Unicode.String.split(@inside, break: :sentence) == ["ab ", <<0xFF>>, " cd"]
      assert Unicode.String.split(@inside, break: :line) == ["ab ", <<0xFF>>, " ", "cd"]
    end

    test "trim keeps an invalid byte, which is not white space" do
      assert Unicode.String.split(<<" ", 0xFF, " ">>, trim: true) == [<<0xFF>>]
      assert Unicode.String.split(<<" ", 0xFF, " ">>, break: :line, trim: true) == [<<0xFF>>]
    end

    test "dictionary locales pass invalid bytes through" do
      text = <<"สวัสดีครับ", 0xFF, "สวัสดีครับ">>

      for break <- [:word, :line] do
        segments = Unicode.String.split(text, locale: :th, break: break)
        assert Enum.join(segments) == text
        assert <<0xFF>> in segments
      end

      assert Unicode.String.DictionaryBreak.split(@lone, :th) == [@lone]
      assert Unicode.String.DictionaryBreak.split_with_fallback(@lone, :th, &[&1]) == [@lone]
    end

    test "a dictionary-script lead byte on its own is a segment" do
      for break <- [:word, :line] do
        assert Unicode.String.split(<<0xE0>>, locale: :th, break: break) == [<<0xE0>>]
      end
    end

    test "stream/2 and splitter/2 agree with split/2" do
      for input <- [@lone, @truncated, @inside], break <- [:grapheme, :word, :sentence, :line] do
        expected = Unicode.String.split(input, break: break)
        assert Enum.to_list(Unicode.String.stream(input, break: break)) == expected
        assert Enum.to_list(Unicode.String.splitter(input, break: break)) == expected
      end
    end

    test "next/2 and break?/2 treat an invalid byte as a character" do
      assert Unicode.String.next(<<0xFF, "a">>) == {<<0xFF>>, "a"}
      assert Unicode.String.break?({"a", @lone})
      assert Unicode.String.break?({@lone, <<0xFE>>})
    end
  end

  describe "casing" do
    test "upcase/2 leaves invalid bytes unchanged" do
      assert Unicode.String.upcase(@lone) == @lone
      assert Unicode.String.upcase(@truncated) == <<"AB", 0xE2, 0x82>>
      assert Unicode.String.upcase(@inside) == <<"AB ", 0xFF, " CD">>
      assert Unicode.String.upcase(@inside, locale: :tr) == <<"AB ", 0xFF, " CD">>
      assert Unicode.String.upcase(<<"Πατάτα", 0xFF>>, locale: :el) == <<"ΠΑΤΑΤΑ", 0xFF>>
    end

    test "downcase/2 leaves invalid bytes unchanged" do
      assert Unicode.String.downcase(@lone) == @lone
      assert Unicode.String.downcase(<<"AB", 0xE2, 0x82>>) == @truncated
      assert Unicode.String.downcase(<<"AB ", 0xFF, " CD">>) == @inside
      assert Unicode.String.downcase(<<"DİYAR", 0xFF>>, locale: :tr) == <<"diyar", 0xFF>>

      # The invalid byte ends the word, so the sigma before it is final.
      assert Unicode.String.downcase(<<"ΟΔΥΣΣΕΥΣ", 0xFF>>, locale: :el) == <<"οδυσσευς", 0xFF>>
    end

    test "titlecase/2 leaves invalid bytes unchanged" do
      assert Unicode.String.titlecase(@lone) == @lone
      assert Unicode.String.titlecase(@truncated) == <<"Ab", 0xE2, 0x82>>
      assert Unicode.String.titlecase(@inside) == <<"Ab ", 0xFF, " Cd">>
      assert Unicode.String.titlecase(<<"ijs", 0xFF>>, locale: :nl) == <<"IJs", 0xFF>>
    end
  end

  describe "folding and comparison" do
    test "fold/2 leaves invalid bytes unchanged" do
      assert Unicode.String.fold(@lone) == @lone
      assert Unicode.String.fold(<<"AB", 0xE2, 0x82>>) == @truncated
      assert Unicode.String.fold(<<"Grüßen ", 0xFF>>) == <<"grüssen ", 0xFF>>
      assert Unicode.String.fold(<<"I", 0xFF>>, :turkic) == <<"ı", 0xFF>>
    end

    test "equals_ignoring_case?/3 compares invalid bytes exactly" do
      assert Unicode.String.equals_ignoring_case?(@lone, @lone)
      assert Unicode.String.equals_ignoring_case?(<<"AB", 0xE2, 0x82>>, @truncated)
      refute Unicode.String.equals_ignoring_case?(<<"ab", 0xFF>>, <<"ab", 0xFE>>)
    end
  end

  describe "word_like?/1" do
    test "an invalid byte is not alphanumeric" do
      refute Unicode.String.word_like?(@lone)
      refute Unicode.String.word_like?(<<" ", 0xFF>>)
      assert Unicode.String.word_like?(@truncated)
    end
  end
end
