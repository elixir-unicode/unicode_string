defmodule Unicode.String.Dictionary do
  @moduledoc """
  Word break dictionaries for the scripts that do not put spaces between
  words.

  Word breaking uses a dictionary when the `:locale` option is one of
  `known_dictionary_locales/0`:

  * Chinese (`zh`, `zh-Hant`, `zh-Hant-HK`, `yue`, `yue-Hant` and `yue-Hans`)
    and Japanese (`ja`), which share one dictionary.

  * Thai (`th`), Lao (`lo`), Khmer (`km`) and Burmese (`my`).

  Line breaking uses the Thai, Lao, Khmer and Burmese dictionaries for text in
  those scripts, whatever the locale.

  A dictionary is applied only to runs of text written in the script(s) it
  covers: Han, Hiragana and Katakana for Chinese and Japanese, and the
  corresponding script for Thai, Lao, Khmer and Burmese. Text in any other
  script, such as Latin words or digits embedded in Japanese text, is broken
  by the standard [Unicode Segmentation](https://unicode.org/reports/tr29/)
  rules.

  The dictionaries are those [ICU](https://icu.unicode.org) uses, under an
  open source licence. They are not part of the Hex package: download them
  with `mix unicode.string.download.dictionaries`, which writes them to this
  library's `priv` directory. Without them, word and line breaking in these
  scripts fall back to the Unicode rules; nothing raises or returns an error.
  The [Dictionaries](dictionaries.md) guide describes the fallback and how to
  keep the files in a release, CI or Docker build.

  Each dictionary is parsed the first time it is used and kept in
  [persistent_term](https://www.erlang.org/doc/man/persistent_term). Each has
  a sizable memory footprint as measured by `:persistent_term.info/0`:

  | Dictionary           | Memory Mb   |
  | -------------------- | ----------: |
  | Chinese and Japanese | 104.8       |
  | Thai                 | 9.6         |
  | Lao                  | 11.4        |
  | Khmer                | 38.8        |
  | Burmese              | 23.1        |

  """

  alias Unicode.String.Trie

  require Unicode.Set

  @app_name :unicode_string
  @dictionary_dir "dictionaries/"

  @dictionary_locales [
    :zh,
    :th,
    :lo,
    :my,
    :km,
    :ja,
    :"zh-Hant",
    :"zh-Hant-HK",
    :yue,
    :"yue-Hant",
    :"yue-Hans"
  ]

  @typedoc "A locale with a word break dictionary, as returned by `known_dictionary_locales/0`."
  @type dictionary_locale :: unquote(Enum.reduce(@dictionary_locales, &{:|, [], [&1, &2]}))

  @comment_marker ["#", " #", "  #", "\uFEFF #"]

  @doc """
  Returns the locales that have a dictionary supporting word breaking.

  These are the locales whose scripts do not mark word boundaries with spaces,
  so segmenting them requires a dictionary rather than the UAX #29 rules alone.

  ### Returns

  * A list of locale atoms.

  ### Examples

      iex> locales = Unicode.String.Dictionary.known_dictionary_locales()
      iex> :th in locales and :ja in locales
      true

  """
  @spec known_dictionary_locales() :: [dictionary_locale(), ...]
  def known_dictionary_locales do
    @dictionary_locales
  end

  @doc false
  def ensure_dictionary_loaded_if_available(locale) when locale in @dictionary_locales do
    require Logger

    with {:ok, locale} <- dictionary_locale(locale) do
      status =
        if dictionary = dictionary(locale) do
          {:ok, dictionary}
        else
          load(locale)
        end

      case status do
        {:ok, dictionary} ->
          {:ok, dictionary}

        _other ->
          message =
            "No dictionary for #{locale} found. Have you run `mix unicode.string.download.dictionaries`?"

          Logger.debug(message)
          {:error, message}
      end
    end
  end

  def ensure_dictionary_loaded_if_available(locale) do
    {:ok, "No dictionary for #{inspect(locale)} found"}
  end

  @doc false
  def load(locale) do
    with {:ok, locale} <- dictionary_locale(locale) do
      load_dictionary(locale)
    end
  end

  @doc false
  def loaded?(locale) do
    case dictionary_locale(locale) do
      {:ok, locale} -> :persistent_term.get({@app_name, locale}, false) && true
      _other -> false
    end
  end

  @doc false
  def dictionary(locale) when locale in @dictionary_locales do
    :persistent_term.get({@app_name, locale}, nil)
  end

  # The characters each dictionary is able to segment. These sets mirror the
  # ones used by the ICU dictionary break engines so that a dictionary is
  # applied only to text written in the script(s) it actually covers. Any other
  # text - Latin words, digits, punctuation - is segmented by the standard
  # Unicode word break rules.
  #
  # See https://github.com/unicode-org/icu/blob/main/icu4c/source/common/dictbe.cpp

  @doc false
  def dictionary_script?(codepoint, dictionary)

  # ー and ｰ are the prolonged sound marks and ﾞ and ﾟ the halfwidth voiced
  # sound marks. All four are Script=Common but only occur in Japanese text.
  def dictionary_script?(codepoint, :zh)
      when Unicode.Set.match?(
             codepoint,
             "[[:sc=Han:][:sc=Hiragana:][:sc=Katakana:]\\u30FC\\uFF70\\uFF9E\\uFF9F]"
           ) do
    true
  end

  def dictionary_script?(codepoint, :th)
      when Unicode.Set.match?(codepoint, "[[:sc=Thai:]&[:lb=SA:]]") do
    true
  end

  def dictionary_script?(codepoint, :lo)
      when Unicode.Set.match?(codepoint, "[[:sc=Lao:]&[:lb=SA:]]") do
    true
  end

  def dictionary_script?(codepoint, :km)
      when Unicode.Set.match?(codepoint, "[[:sc=Khmer:]&[:lb=SA:]]") do
    true
  end

  def dictionary_script?(codepoint, :my)
      when Unicode.Set.match?(codepoint, "[[:sc=Myanmar:]&[:lb=SA:]]") do
    true
  end

  def dictionary_script?(codepoint, _dictionary) when is_integer(codepoint) do
    false
  end

  # Splits `string` at the start of the first run of dictionary script,
  # returning `{text_before_the_run, run_and_everything_after_it}`. When there
  # is no dictionary script in `string` the second element is `""`.

  @doc false
  def split_at_dictionary_run(string, dictionary) do
    bytes = bytes_before_dictionary_run(string, dictionary, 0)
    <<before_run::binary-size(^bytes), from_run::binary>> = string
    {before_run, from_run}
  end

  # A character of the dictionary's script that is Extend, such as the
  # halfwidth voiced sound marks, attaches to the character before it (UAX #29
  # WB4), so it does not start a run after other text.
  defp bytes_before_dictionary_run(<<codepoint::utf8, rest::binary>> = string, dictionary, bytes) do
    if run_start?(codepoint, dictionary, bytes) do
      bytes
    else
      bytes_before_dictionary_run(rest, dictionary, bytes + byte_size(string) - byte_size(rest))
    end
  end

  # Either the end of the string or not valid UTF-8. Either way there is no
  # dictionary script run left to split at.
  defp bytes_before_dictionary_run(string, _dictionary, bytes) do
    bytes + byte_size(string)
  end

  @doc false
  # Whether a character attaches to the one before it in word breaking: Extend,
  # Format or ZWJ (UAX #29 WB4).
  @spec word_extend?(non_neg_integer()) :: boolean()
  def word_extend?(codepoint)
      when Unicode.Set.match?(codepoint, "[[:WB=Extend:][:WB=Format:][:WB=ZWJ:]]") do
    true
  end

  def word_extend?(codepoint) when is_integer(codepoint) do
    false
  end

  @doc false
  # Whether a ZWJ before this character joins it to what precedes the ZWJ
  # (UAX #29 WB3c).
  @spec extended_pictographic?(non_neg_integer()) :: boolean()
  def extended_pictographic?(codepoint)
      when Unicode.Set.match?(codepoint, "[:Extended_Pictographic:]") do
    true
  end

  def extended_pictographic?(codepoint) when is_integer(codepoint) do
    false
  end

  @doc false
  # Whether word breaking allows a break after this character even before an
  # Extend, Format or ZWJ character: CR, LF or Newline (UAX #29 WB3a).
  @spec word_newline?(non_neg_integer() | nil) :: boolean()
  def word_newline?(codepoint)
      when Unicode.Set.match?(codepoint, "[[:WB=CR:][:WB=LF:][:WB=Newline:]]") do
    true
  end

  def word_newline?(_codepoint) do
    false
  end

  defp run_start?(codepoint, dictionary, 0) do
    dictionary_script?(codepoint, dictionary)
  end

  defp run_start?(codepoint, dictionary, _bytes) do
    dictionary_script?(codepoint, dictionary) and not word_extend?(codepoint)
  end

  # These are called for every character of a dictionary script run so they
  # take the dictionary directly from :persistent_term. A dictionary that was
  # never downloaded is absent rather than empty, hence the explicit default.

  @doc false
  def has_key(string, locale) do
    with {:ok, locale} <- dictionary_locale(locale) do
      dictionary = :persistent_term.get({@app_name, locale}, nil)

      if is_nil(dictionary) do
        false
      else
        Trie.has_key(string, dictionary)
      end
    end
  end

  @doc false
  def find_prefix(string, locale) do
    with {:ok, locale} <- dictionary_locale(locale) do
      dictionary = :persistent_term.get({@app_name, locale}, nil)

      if is_nil(dictionary) do
        :error
      else
        Trie.find_prefix(string, dictionary)
      end
    end
  end

  @doc false
  @dialyzer {:nowarn_function, load_dictionary: 1}
  defp load_dictionary(:zh) do
    load_dictionary(:zh, "chinese_japanese.txt")
  end

  defp load_dictionary(:ja) do
    load_dictionary(:zh)
  end

  defp load_dictionary(:lo) do
    load_dictionary(:lo, "lao.txt")
  end

  defp load_dictionary(:th) do
    load_dictionary(:th, "thai.txt")
  end

  defp load_dictionary(:my) do
    load_dictionary(:my, "burmese.txt")
  end

  defp load_dictionary(:km) do
    load_dictionary(:km, "khmer.txt")
  end

  defp load_dictionary(locale, file_name) do
    require Logger

    with {:ok, contents} <- read_dictionary(file_name) do
      trie =
        contents
        |> dictionary_entries()
        |> Trie.new()

      :ok = :persistent_term.put({@app_name, locale}, trie)
      trie = :persistent_term.get({@app_name, locale})

      # Logger.debug("[unicode_string] Loaded word break dictionary for locale #{inspect locale}")
      {:ok, trie}
    end
  end

  defp dictionary_entries(contents) do
    contents
    |> String.split("\n")
    |> Enum.reject(&(String.starts_with?(&1, @comment_marker) or String.length(&1) == 0))
    |> Enum.map(&dictionary_entry/1)
  end

  defp dictionary_entry(line) do
    case String.split(line, "\t") do
      [word] -> word
      [word, value] -> {word, String.to_integer(value)}
    end
  end

  # A dictionary that has not been downloaded is not an error the caller
  # should have to rescue - word breaking falls back to the standard
  # Unicode rules - so the read returns an error rather than raising.

  defp read_dictionary(file_name) do
    priv_dir = to_string(:code.priv_dir(@app_name))
    path = Path.join(priv_dir, [@dictionary_dir, file_name])

    case File.read(path) do
      {:ok, contents} ->
        {:ok, contents}

      {:error, reason} ->
        {:error, "Could not read #{inspect(path)}: #{:file.format_error(reason)}"}
    end
  end

  @doc false
  def dictionary_locale(:zh) do
    {:ok, :zh}
  end

  def dictionary_locale(:"zh-Hant") do
    {:ok, :zh}
  end

  def dictionary_locale(:"zh-Hant-HK") do
    {:ok, :zh}
  end

  def dictionary_locale(:yue) do
    {:ok, :zh}
  end

  def dictionary_locale(:"yue-Hant") do
    {:ok, :zh}
  end

  def dictionary_locale(:"yue-Hans") do
    {:ok, :zh}
  end

  def dictionary_locale(:lo) do
    {:ok, :lo}
  end

  def dictionary_locale(:my) do
    {:ok, :my}
  end

  def dictionary_locale(:th) do
    {:ok, :th}
  end

  def dictionary_locale(:km) do
    {:ok, :km}
  end

  def dictionary_locale(:ja) do
    {:ok, :zh}
  end

  def dictionary_locale(%{language: language}) do
    dictionary_locale(language)
  end

  def dictionary_locale(language) do
    {:error, "No dictionary for #{inspect(language)} found."}
  end
end
