defmodule Unicode.String.DictionaryUnavailableTest do
  # Runs synchronously - it removes the dictionaries from the priv directory and
  # from :persistent_term, both of which are global.
  use ExUnit.Case, async: false

  alias Unicode.String.Dictionary

  @app_name :unicode_string

  @dictionaries [
    zh: "chinese_japanese.txt",
    th: "thai.txt",
    lo: "lao.txt",
    km: "khmer.txt",
    my: "burmese.txt"
  ]

  @texts [
    zh: "我们是中国人。Hello 100",
    ja: "日本語のテキストです。Hello",
    yue: "我哋係香港人 hello",
    th: "สวัสดีครับ hello 100",
    lo: "ສະບາຍດີ hello 100",
    km: "ជំរាបសួរ hello 100",
    my: "မင်္ဂလာပါ hello 100"
  ]

  @breaks [:grapheme, :word, :line, :sentence]

  # The ICU dictionaries are downloaded with `mix unicode.string.download.dictionaries`
  # rather than shipped in the package, so a consumer can reasonably call a
  # dictionary locale without one being present. That must degrade to the
  # standard Unicode rules, not raise into the caller or return an error.
  # The setup also passes when the dictionaries were never downloaded.

  setup do
    moved =
      for {locale, file_name} <- @dictionaries do
        path = dictionary_path(file_name)
        backup = path <> ".unavailable-test"
        dictionary = :persistent_term.get({@app_name, locale}, nil)

        if File.exists?(path) do
          File.rename!(path, backup)
        end

        :persistent_term.erase({@app_name, locale})
        {locale, path, backup, dictionary}
      end

    on_exit(fn ->
      for {locale, path, backup, dictionary} <- moved do
        if File.exists?(backup) do
          File.rename!(backup, path)
        end

        if dictionary do
          :persistent_term.put({@app_name, locale}, dictionary)
        end
      end
    end)

    :ok
  end

  defp dictionary_path(file_name) do
    @app_name
    |> :code.priv_dir()
    |> to_string()
    |> Path.join(["dictionaries/", file_name])
  end

  test "load/1 returns an error rather than raising" do
    assert {:error, message} = Dictionary.load(:km)
    assert message =~ "Could not read"
  end

  test "ensure_dictionary_loaded_if_available/1 returns an error" do
    assert {:error, message} = Dictionary.ensure_dictionary_loaded_if_available(:km)
    assert message =~ "No dictionary"
  end

  test "loaded?/1 is false and lookups find nothing rather than raising" do
    refute Dictionary.loaded?(:km)
    assert Dictionary.find_prefix("ជំរាប", :km) == :error
    refute Dictionary.has_key("ជំរាប", :km)
  end

  test "split/2 falls back to the standard rules" do
    string = "ជំរាបសួរ hello 100"
    segments = Unicode.String.split(string, break: :word, locale: :km, trim: true)

    assert "hello" in segments
    assert "100" in segments
    assert Enum.join(Unicode.String.split(string, break: :word, locale: :km)) == string
  end

  test "next/2 and stream/2 fall back to the standard rules" do
    assert {segment, rest} = Unicode.String.next("ជំរាបសួរ hello", break: :word, locale: :km)
    assert is_binary(segment) and is_binary(rest)

    assert Unicode.String.stream("ជំរាបសួរ hello", break: :word, locale: :km, trim: true)
           |> Enum.to_list()
           |> Enum.member?("hello")
  end

  test "line breaking falls back to the standard rules" do
    string = "ជំរាបសួរ hello"
    assert Enum.join(Unicode.String.split(string, break: :line, locale: :km)) == string
  end

  test "every entry point segments every dictionary locale by the rules" do
    for {locale, text} <- @texts, break <- @breaks do
      options = [break: break, locale: locale]
      expected = Unicode.String.split(text, options)

      assert Enum.join(expected) == text
      assert Enum.to_list(Unicode.String.stream(text, options)) == expected
      assert Enum.to_list(Unicode.String.splitter(text, options)) == expected
      assert {_segment, _rest} = Unicode.String.next(text, options)
    end
  end

  test "break/2 and break?/2 agree with split/2 at every position" do
    for {locale, text} <- @texts, break <- @breaks do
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

        assert {^expected, _} = Unicode.String.break({before, rest}, options)
        assert Unicode.String.break?({before, rest}, options) == boundary?
      end
    end
  end
end
