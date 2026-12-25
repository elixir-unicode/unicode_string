defmodule Unicode.String do
  @moduledoc """
  This module provides functions that implement some
  of the [Unicode](https://unicode.org) standards:

  * The [Unicode Case Mapping](https://www.unicode.org/versions/Unicode13.0.0/ch03.pdf) algorithm
    to provide mapping to upper, lower and title case text.

  * The [Unicode Case Folding](https://www.unicode.org/versions/Unicode13.0.0/ch03.pdf) algorithm
    to provide case-independent equality checking irrespective of language or script.

  * The [Unicode Segmentation](https://unicode.org/reports/tr29/) algorithm to detect,
    break or split strings into grapheme clusters, words and sentences.

  * The [Unicode Line Breaking](https://www.unicode.org/reports/tr14/) algorithm to determine
    line break placement to support word-wrapping.

  It also measures the terminal columns a string takes, with `display_width/2`.

  A binary that is not valid UTF-8 is passed through rather than raising, as
  Elixir's `String` module passes it through: segmentation returns each invalid
  byte as a segment of its own, and casing and folding leave it unchanged.

  """

  alias Unicode.Property
  alias Unicode.String.Break
  alias Unicode.String.Case
  alias Unicode.String.Dictionary
  alias Unicode.String.DisplayWidth
  alias Unicode.String.Nif
  alias Unicode.String.Segment

  @compile {:no_warn_undefined, [Localize, Localize.Locale]}

  @type string_interval :: {String.t(), String.t()}
  @type break_type :: :grapheme | :word | :line | :sentence
  @type error_return :: {:error, String.t()}

  @type option ::
          {:locale, String.t() | map}
          | {:break, break_type}
          | {:suppressions, boolean}

  @type split_option ::
          {:locale, String.t() | map}
          | {:break, break_type}
          | {:suppressions, boolean}
          | {:trim, boolean}

  @type display_width_option :: {:ambiguous, :narrow | :wide}

  @type break_or_no_break :: :break | :no_break

  @type break_match ::
          {break_or_no_break, {String.t(), {String.t(), String.t()}}}
          | {break_or_no_break, {String.t(), String.t()}}

  @type mode_or_language :: :turkic | nil | %{language: atom()}

  @default_locale "root"
  @default_break :word

  # These locales have some additional processing
  # beyond that specified in SpecialCasing.txt
  @special_casing_locales [:nl, :el]
  @casing_locales (@special_casing_locales ++ Unicode.Utils.known_casing_locales())
                  |> Enum.sort()

  @typedoc "A locale with casing rules of its own, as returned by `special_casing_locales/0`."
  @type casing_locale :: unquote(Enum.reduce(@casing_locales, &{:|, [], [&1, &2]}))

  @segmentation_locales Segment.known_segmentation_locales()
  @dictionary_locales Dictionary.known_dictionary_locales()

  # Each map is keyed two ways. Atom keys are CLDR locale ids, matched against
  # the fallback chain Localize gives for a caller's validated locale when
  # Localize is loaded: each data locale is keyed by its own id, which is the
  # `:resolved_locale_id` Localize gives it, and `root` by `:und`, which every
  # chain ends with. String keys are locale names spelled with underscores,
  # matched against a caller's locale name and its shorter prefixes when
  # Localize is not loaded; the known locales are hyphenated (`:"zh-Hant"`)
  # while callers write either `"zh-Hant"` or `"zh_Hant"`.
  locale_map = fn locales ->
    Map.new(locales, fn locale ->
      {String.replace(Atom.to_string(locale), "-", "_"), locale}
    end)
    |> Map.merge(Map.new(locales, &{&1, &1}))
  end

  @casing_locale_map locale_map.(@casing_locales)
  @segmentation_locale_map Map.put(locale_map.(@segmentation_locales), :und, :root)
  @dictionary_locale_map locale_map.(@dictionary_locales)

  @breaks [:word, :grapheme, :line, :sentence]

  # The Localize versions whose API the locale resolution below is written
  # against: `:resolved_locale_id` on a validated tag, and
  # `Localize.Locale.fallback_chain/2` with a `:component` option.
  @localize_requirement Version.parse_requirement!("~> 1.12")

  defdelegate fold(string), to: Unicode.String.Case.Folding
  defdelegate fold(string, type), to: Unicode.String.Case.Folding

  defguard is_language(language) when byte_size(language) == 2 or byte_size(language) == 3
  defguard is_script(script) when byte_size(script) == 4
  defguard is_territory(territory) when byte_size(territory) == 2

  @doc """
  Compares two strings in a case insensitive
  manner.

  Case folding is applied to the two string
  arguments which are then compared with the
  `==` operator.

  ### Arguments

  * `string_a` and `string_b` are two strings
    to be compared

  ### Returns

  * `true` or `false`

  ## Notes

  * This function applies the [Unicode Case Folding
    algorithm](https://www.unicode.org/versions/Unicode15.0.0/ch03.pdf)

  * The algorithm does not apply any treatment to diacritical
    marks hence "compare strings without accents" is not
    part of this function.

  * No string normalization is performed. Where the
    normalization state of the string cannot be guaranteed
    it is recommended they be normalized before comparison
    using `String.normalize(string, :nfc)`.

  ### Examples

      iex> Unicode.String.equals_ignoring_case? "ABC", "abc"
      true

      iex> Unicode.String.equals_ignoring_case? "beißen", "beissen"
      true

      iex> Unicode.String.equals_ignoring_case? "grüßen", "grussen"
      false

  """
  @spec equals_ignoring_case?(String.t(), String.t(), mode_or_language()) :: boolean
  def equals_ignoring_case?(string_a, string_b, mode_or_language_tag \\ nil) do
    fold(string_a, mode_or_language_tag) == fold(string_b, mode_or_language_tag)
  end

  @doc """
  Returns a boolean indicating if the
  requested break is applicable
  at the point between the two string
  segments represented by `{string_before, string_after}`.

  ### Arguments

  * `string_interval` is any 2-tuple consisting
    of the string before a possible break and the string
    after a possible break.

  * `options` is a keyword list of
    options.

  ### Options

  * `:locale` is any locale returned by
    `Unicode.String.Segment.known_segmentation_locales/0` or
    `Unicode.String.Dictionary.known_dictionary_locales/0`.
    The default is #{inspect(@default_locale)} which corresponds
    to the break rules defined by the
    [Unicode Segmentation](https://unicode.org/reports/tr29/) rules.

  * `:break` is the type of break. It is one of
    `:grapheme`, `:word`, `:line` or `:sentence`. The
    default is `#{inspect(@default_break)}`.

  * `:suppressions` is a boolean which,
    if `true`, will suppress breaks for common
    abbreviations defined for the `locale`. The
    default is `true`.

  ### Returns

  * `true` or `false` or

  * raises an exception if there is an error.

  ### Examples

      iex> Unicode.String.break? {"This is ", "some words"}
      true

      iex> Unicode.String.break? {"This is ", "some words"}, break: :sentence
      false

      iex> Unicode.String.break? {"This is one. ", "This is some words."}, break: :sentence
      true

  """
  @spec break?(string_interval :: string_interval(), options :: list(option())) ::
          boolean | no_return()

  def break?({string_before, string_after}, options \\ []) do
    case break({string_before, string_after}, options) do
      {:break, _} -> true
      {:no_break, _} -> false
      {:error, reason} -> raise ArgumentError, reason
    end
  end

  @doc """
  Returns match data indicating if the
  requested break is applicable
  at the point between the two string
  segments represented by `{string_before, string_after}`.

  ### Arguments

  * `string_interval` is any 2-tuple consisting
    of the string before a possible break and the string
    after a possible break.

  * `options` is a keyword list of
    options.

  ### Options

  * `:locale` is any locale returned by
    `Unicode.String.Segment.known_segmentation_locales/0` or
    `Unicode.String.Dictionary.known_dictionary_locales/0`.
    The default is #{inspect(@default_locale)} which corresponds
    to the break rules defined by the
    [Unicode Segmentation](https://unicode.org/reports/tr29/) rules.

  * `:break` is the type of break. It is one of
    `:grapheme`, `:word`, `:line` or `:sentence`. The
    default is `#{inspect(@default_break)}`.

  * `:suppressions` is a boolean which,
    if `true`, will suppress breaks for common
    abbreviations defined for the `locale`. The
    default is `true`.

  ### Returns

  A tuple indicating if a break would
  be applicable at this point between
  `string_before` and `string_after`.

  * `{:break, {string_before, {matched_string, remaining_string}}}` or

  * `{:no_break, {string_before, {matched_string, remaining_string}}}` or

  * `{:error, reason}`.

  ### Examples

      iex> Unicode.String.break {"This is ", "some words"}
      {:break, {"This is ", {"s", "ome words"}}}

      iex> Unicode.String.break {"This is ", "some words"}, break: :sentence
      {:no_break, {"This is ", {"s", "ome words"}}}

      iex> Unicode.String.break {"This is one. ", "This is some words."}, break: :sentence
      {:break, {"This is one. ", {"T", "his is some words."}}}

  """
  @spec break(string_interval :: string_interval(), options :: list(option())) ::
          break_match | error_return

  def break({string_before, string_after}, options \\ []) do
    break = Keyword.get(options, :break, @default_break)

    with {:ok, break} <- validate(:break, break),
         {:ok, locale} <- segmentation_locale_from_options(break, options) do
      Break.break({string_before, string_after}, locale, break, options)
    end
  end

  @doc """
  Returns an enumerable that splits a string on demand.

  ### Arguments

  * `string` is any `t:String.t/0`.

  * `options` is a keyword list of
    options.

  ### Returns

  * A function that implements the enumerable
    protocol or

  * `{:error, reason}`

  ### Options

  * `:locale` is any locale returned by
    `Unicode.String.Segment.known_segmentation_locales/0` or
    `Unicode.String.Dictionary.known_dictionary_locales/0`.
    The default is #{inspect(@default_locale)} which corresponds
    to the break rules defined by the
    [Unicode Segmentation](https://unicode.org/reports/tr29/) rules.

  * `:break` is the type of break. It is one of
    `:grapheme`, `:word`, `:line` or `:sentence`. The
    default is `#{inspect(@default_break)}`.

  * `:suppressions` is a boolean which,
    if `true`, will suppress breaks for common
    abbreviations defined for the `locale`. The
    default is `true`.

  * `:trim` is a boolean indicating if segments
    that are comprised of only white space are to be
    excluded from the returned list.  The default
    is `false`.

  ### Examples

      iex> enum = Unicode.String.splitter "This is a sentence. And another.", break: :word, trim: true
      iex> Enum.take enum, 3
      ["This", "is", "a"]

  """
  @spec splitter(string :: String.t(), split_options :: list(split_option)) ::
          function | error_return

  def splitter(string, options) when is_binary(string) do
    break = Keyword.get(options, :break, @default_break)

    with {:ok, break} <- validate(:break, break),
         {:ok, locale} <- segmentation_locale_from_options(break, options) do
      Break.splitter(string, locale, break, options)
    end
  end

  @doc """
  Returns next segment in a string.

  Each call starts afresh at the string it is given. In Thai, Lao, Khmer and
  Burmese, where a dictionary chooses the boundaries over a whole run of the
  script, a call that starts inside a run can occasionally choose a different
  boundary from `split/2`. `stream/2` and `splitter/2` segment each run whole
  and agree with `split/2`.

  ### Arguments

  * `string` is any `t:String.t/0`.

  * `options` is a keyword list of
    options.

  ### Returns

  * `{segment, rest_of_the_string}`, where `rest_of_the_string` is `""`
    after the last segment, or

  * `nil` when `string` is empty, or

  * `{:error, reason}`.

  ### Options

  * `:locale` is any locale returned by
    `Unicode.String.Segment.known_segmentation_locales/0` or
    `Unicode.String.Dictionary.known_dictionary_locales/0` or
    a [Localize.LanguageTag](https://hexdocs.pm/localize/Localize.LanguageTag.html)
    struct. The default is #{inspect(@default_locale)} which corresponds
    to the break rules defined by the
    [Unicode Segmentation](https://unicode.org/reports/tr29/) rules.

  * `:break` is the type of break. It is one of
    `:grapheme`, `:word`, `:line` or `:sentence`. The
    default is `#{inspect(@default_break)}`.

  * `:suppressions` is a boolean which,
    if `true`, will suppress breaks for common
    abbreviations defined for the `locale`. The
    default is `true`.

  ### Examples

      iex> Unicode.String.next "This is a sentence. And another.", break: :word
      {"This", " is a sentence. And another."}

      iex> Unicode.String.next "This is a sentence. And another.", break: :sentence
      {"This is a sentence. ", "And another."}

  """
  @spec next(string :: String.t(), split_options :: list(split_option)) ::
          {String.t(), String.t()} | nil | error_return

  def next(string, options \\ []) when is_binary(string) do
    break = Keyword.get(options, :break, @default_break)

    with {:ok, break} <- validate(:break, break),
         {:ok, locale} <- segmentation_locale_from_options(break, options) do
      Break.next(string, locale, break, options)
    end
  end

  @doc """
  Splits a string according to the
  specified break type.

  ### Arguments

  * `string` is any `t:String.t/0`.

  * `options` is a keyword list of
    options.

  ### Returns

  * A list of strings after applying the
    specified break rules or

  * `{:error, reason}`

  ### Options

  * `:locale` is any locale returned by
    `Unicode.String.Segment.known_segmentation_locales/0`  or
    `Unicode.String.Dictionary.known_dictionary_locales/0` or
    a [Localize.LanguageTag](https://hexdocs.pm/localize/Localize.LanguageTag.html)
    struct. The default is #{inspect(@default_locale)} which corresponds
    to the break rules defined by the
    [Unicode Segmentation](https://unicode.org/reports/tr29/) rules.

  * `:break` is the type of break. It is one of
    `:grapheme`, `:word`, `:line` or `:sentence`. The
    default is `#{inspect(@default_break)}`.

  * `:suppressions` is a boolean which,
    if `true`, will suppress breaks for common
    abbreviations defined for the `locale`. The
    default is `true`.

  * `:trim` is a boolean indicating if segments
    that are comprised of only white space are to be
    excluded from the returned list.  The default
    is `false`.

  ### Examples

      iex> Unicode.String.split "This is a sentence. And another.", break: :word
      ["This", " ", "is", " ", "a", " ", "sentence", ".", " ", "And", " ", "another", "."]

      iex> Unicode.String.split "This is a sentence. And another.", break: :word, trim: true
      ["This", "is", "a", "sentence", ".", "And", "another", "."]

      iex> Unicode.String.split "This is a sentence. And another.", break: :sentence
      ["This is a sentence. ", "And another."]

  """
  @spec split(string :: String.t(), split_options :: list(split_option)) ::
          [String.t()] | error_return

  def split(string, options \\ []) when is_binary(string) do
    break = Keyword.get(options, :break, @default_break)

    with {:ok, break} <- validate(:break, break),
         {:ok, locale} <- segmentation_locale_from_options(break, options) do
      split_with_backend(string, locale, break, options)
    end
    |> maybe_trim(options[:trim])
  end

  # `backend: :nif` asks for the optional ICU backend. It is advisory: when the
  # NIF was not built, or ICU cannot serve the request, the native
  # implementation answers instead, so the option is always safe to pass.
  defp split_with_backend(string, locale, break, options) do
    backend = Keyword.get(options, :backend, :native)
    split_with_backend(backend, string, locale, break, options)
  end

  defp split_with_backend(:nif, string, locale, break, options) do
    case Nif.split(string, break, icu_locale(locale)) do
      {:ok, segments} -> segments
      _unavailable -> Break.split(string, locale, break, options)
    end
  end

  defp split_with_backend(_native, string, locale, break, options) do
    Break.split(string, locale, break, options)
  end

  # ICU identifies locales with a string; this library uses an atom.
  defp icu_locale(locale) when is_atom(locale) do
    locale
    |> Atom.to_string()
    |> icu_locale()
  end

  defp icu_locale("root") do
    "root"
  end

  defp icu_locale(locale) when is_binary(locale) do
    String.replace(locale, "-", "_")
  end

  defp icu_locale(_locale) do
    "root"
  end

  defp maybe_trim(list, true) when is_list(list) do
    Enum.reject(list, &Break.white_space?/1)
  end

  defp maybe_trim(list, _) do
    list
  end

  @doc """
  Returns whether a segment is word-like.

  A segment is word-like when it contains at least one
  alphabetic or numeric codepoint — letters (including
  ideographs and kana), digits, and combinations such as
  "can't" or "١٢٣". Segments consisting only of white space,
  punctuation, or symbols are not word-like.

  This classification mirrors the `isWordLike` property of the
  JS `Intl.Segmenter` word segments (ICU's word-break rule
  status): apply it to the segments returned by `split/2` or
  `stream/2` with `break: :word`.

  ### Arguments

  * `segment` is any `t:String.t/0`, typically a segment
    returned by `split/2` with `break: :word`.

  ### Returns

  * `true` or `false`.

  ### Examples

      iex> Unicode.String.word_like?("sentence")
      true

      iex> Unicode.String.word_like?("can't")
      true

      iex> Unicode.String.word_like?("123")
      true

      iex> Unicode.String.word_like?(" ")
      false

      iex> Unicode.String.word_like?(".")
      false

      iex> "This is a sentence. And another." \\
      ...> |> Unicode.String.split(break: :word)
      ...> |> Enum.map(&{&1, Unicode.String.word_like?(&1)})
      ...> |> Enum.take(4)
      [{"This", true}, {" ", false}, {"is", true}, {" ", false}]

  """
  @doc since: "2.3.0"
  @spec word_like?(segment :: String.t()) :: boolean()
  def word_like?(segment) when is_binary(segment) do
    segment
    |> String.codepoints()
    |> Enum.any?(&alphanumeric_character?/1)
  end

  # A byte that is not valid UTF-8 is a codepoint of its own to
  # `String.codepoints/1`, and is not alphanumeric.
  defp alphanumeric_character?(<<codepoint::utf8>>) do
    Property.alphanumeric?(codepoint)
  end

  defp alphanumeric_character?(_invalid_byte) do
    false
  end

  @doc """
  Returns the number of columns a string takes in a terminal, or in any other
  display with a fixed-width grid.

  The width of a string is the sum of the widths of its graphemes, as
  `split/2` with `break: :grapheme` returns them. A string can therefore be cut
  between graphemes, its pieces measured separately and the widths added.

  ### Arguments

  * `string` is any `t:String.t/0`.

  * `options` is a keyword list of
    options.

  ### Options

  * `:ambiguous` is the width of a character whose
    [East Asian Width](https://www.unicode.org/reports/tr11/) is ambiguous,
    such as `§`, `α` or `─`. It is `:narrow` for one column or `:wide` for two,
    as in a legacy East Asian terminal. The default, also used for any other
    value, is `:narrow`.

  ### Returns

  * The width as a non-negative integer.

  ### Widths

  A character is one column wide unless it is listed here.

  * Two columns: a character whose East Asian Width is wide or fullwidth, which
    includes ideographs, kana, Hangul syllables and most emoji.

  * Two columns for the whole sequence: an emoji with a skin tone, emoji joined
    by a zero-width joiner, a keycap, and any emoji followed by U+FE0F. An emoji
    that is shown as text by default, such as `❤`, is one column without U+FE0F.

  * Two columns for a flag, which is a pair of regional indicators. One
    regional indicator alone is one column.

  * Two columns for a Hangul syllable written with conjoining jamo. The vowels
    and trailing consonants add nothing, even without a leading consonant.

  * No columns: a combining mark, whether or not it follows a base character.
    This includes the spacing marks of Indic scripts, as in the `wcwidth`
    library. Each consonant of an Indic conjunct is counted.

  * No columns: zero-width and other format characters, the soft hyphen, the
    line and paragraph separators, and control characters including tab and
    newline. Expand tabs, and split at newlines, before measuring.

  * One column for each byte that is not valid UTF-8, or two with
    `ambiguous: :wide`, as for the U+FFFD that is shown in its place.

  With `ambiguous: :wide` a precomposed letter such as `é` can be wider than its
  decomposed form, since only the first is ambiguous. Normalize to one form with
  `String.normalize/2` if that matters.

  U+FE0E, which asks for the text form of an emoji, does not change its width.
  Terminals differ on many of these sequences, and escape sequences such as ANSI
  colors are measured as the text they contain, so remove them first.

  ### Examples

      iex> Unicode.String.display_width("hello")
      5

      iex> Unicode.String.display_width("日本語")
      6

      iex> Unicode.String.display_width("👨‍👩‍👧")
      2

      iex> Unicode.String.display_width("±1", ambiguous: :wide)
      3

  """
  @doc since: "2.5.0"
  @spec display_width(string :: String.t(), options :: list(display_width_option())) ::
          non_neg_integer()

  def display_width(string, options \\ []) when is_binary(string) do
    if options[:ambiguous] == :wide do
      DisplayWidth.width(string, 2)
    else
      DisplayWidth.width(string, 1)
    end
  end

  @doc """
  Return a stream that breaks a string into
  graphemes, words, sentences or line breaks.

  ### Arguments

  * `string` is any `t:String.t/0`.

  * `options` is a keyword list of
    options.

  ### Returns

  * A stream that is an `t:Enumerable.t/0` that
    can be used with the functions in the `Stream`
    or `Enum` modules.

  * `{:error, reason}`

  ### Options

  * `:locale` is any locale returned by
    `Unicode.String.Segment.known_segmentation_locales/0` or
    `Unicode.String.Dictionary.known_dictionary_locales/0` or
    a [Localize.LanguageTag](https://hexdocs.pm/localize/Localize.LanguageTag.html)
    struct. The default is #{inspect(@default_locale)} which corresponds
    to the break rules defined by the
    [Unicode Segmentation](https://unicode.org/reports/tr29/) rules.

  * `:break` is the type of break. It is one of
    `:grapheme`, `:word`, `:line` or `:sentence`. The
    default is `#{inspect(@default_break)}`.

  * `:suppressions` is a boolean which,
    if `true`, will suppress breaks for common
    abbreviations defined for the `locale`. The
    default is `true`.

  * `:trim` is a boolean indicating if segments
    that are comprised of only white space are to be
    excluded from the returned list.  The default
    is `false`.

  ### Examples

    iex> Enum.to_list Unicode.String.stream("this is a set of words", trim: true)
    ["this", "is", "a", "set", "of", "words"]

    iex> Enum.to_list Unicode.String.stream("this is a set of words", break: :sentence, trim: true)
    ["this is a set of words"]

  """
  @doc since: "1.2.0"

  @spec stream(string :: String.t(), split_options :: list(split_option)) ::
          Enumerable.t() | {:error, String.t()}

  def stream(string, options \\ []) do
    break = Keyword.get(options, :break, @default_break)

    with {:ok, break} <- validate(:break, break),
         {:ok, locale} <- segmentation_locale_from_options(break, options) do
      Break.splitter(string, locale, break, options)
    end
  end

  @doc """
  Converts all characters in the given string to upper case
  according to the Unicode Casing algorithm.

  ### Arguments

  * `string` is any `t:String.t/0`.

  * `options` is a keyword list of options.

  ### Options

  * `:locale` is any [ISO 639](https://en.wikipedia.org/wiki/List_of_ISO_639-1_codes)
    language code or a [Localize.LanguageTag](https://hexdocs.pm/localize/Localize.LanguageTag.html)
    which provides integration with [localize](https://hex.pm/packages/localize)
    applications.  The default is `:any` which signifies the
    application of the base Unicode casing algorithm.

  ### Notes

  * The locale option determines the use of certain locale-specific
    casing rules.  Where no specific casing rules apply to
    the given locale, the base Unicode casing algorithm is
    applied. The locales which have customized casing rules
    are returned by `Unicode.String.special_casing_locales/0`.

  ### Returns

  * `downcased_string`

  ### Examples

      # Basic case transformation
      iex> Unicode.String.upcase("the quick brown fox")
      "THE QUICK BROWN FOX"

      # Dotted-I in Turkish and Azeri
      iex> Unicode.String.upcase("Diyarbakır", locale: :tr)
      "DİYARBAKIR"

      # Upper case in Greek removes diacritics
      iex> Unicode.String.upcase("Πατάτα, Αέρας, Μυστήριο", locale: :el)
      "ΠΑΤΑΤΑ, ΑΕΡΑΣ, ΜΥΣΤΗΡΙΟ"

  """
  @doc since: "1.3.0"

  @spec upcase(String.t(), Keyword.t()) :: String.t()
  def upcase(string, options \\ []) when is_list(options) do
    with {:ok, locale} <- casing_locale_from_options(options) do
      Case.Mapping.upcase(string, locale)
    end
  end

  @doc """
  Converts all characters in the given string to lower case
  according to the Unicode Casing algorithm.

  ### Arguments

  * `string` is any `t:String.t/0`.

  * `options` is a keyword list of options.

  ### Options

  * `:locale` is any [ISO 639](https://en.wikipedia.org/wiki/List_of_ISO_639-1_codes)
    language code or a [Localize.LanguageTag](https://hexdocs.pm/localize/Localize.LanguageTag.html)
    which provides integration with [localize](https://hex.pm/packages/localize)
    applications.  The default is `:any` which signifies the
    application of the base Unicode casing algorithm.

  ### Notes

  * The locale option determines the use of certain locale-specific
    casing rules.  Where no specific casing rules apply to
    the given locale, the base Unicode casing algorithm is
    applied. The locales which have customized casing rules
    are returned by `Unicode.String.special_casing_locales/0`.

  ### Returns

  * `downcased_string`

  ### Examples

      iex> Unicode.String.downcase("THE QUICK BROWN FOX")
      "the quick brown fox"

      # Lower case Greek with a final sigma
      iex> Unicode.String.downcase("ὈΔΥΣΣΕΎΣ", locale: :el)
      "ὀδυσσεύς"

      # Lower case in Turkish and Azeri correctly handles
      # undotted-i and undotted-I
      iex> Unicode.String.downcase("DİYARBAKIR", locale: :tr)
      "diyarbakır"

  """
  @doc since: "1.3.0"

  @spec downcase(String.t(), Keyword.t()) :: String.t()
  def downcase(string, options \\ []) when is_list(options) do
    with {:ok, locale} <- casing_locale_from_options(options) do
      Case.Mapping.downcase(string, locale)
    end
  end

  @doc """
  Converts the given string to title case
  according to the Unicode Casing algorithm.

  Title casing is the process of transforming
  the first character of each word in a string
  to upper case and the following characters
  in the word to lower case.

  As a result this algorithm does not conform
  to the norms of all languages and cultures.
  However special processing is performed for
  the Dutch dipthong "IJ" when using the `:nl`
  casing locale.

  Further work will focus on improving title
  casing of Greek dipthongs.

  ### Arguments

  * `string` is any `t:String.t/0`.

  * `options` is a keyword list of options.

  ### Options

  * `:locale` is any [ISO 639](https://en.wikipedia.org/wiki/List_of_ISO_639-1_codes)
    language code or a [Localize.LanguageTag](https://hexdocs.pm/localize/Localize.LanguageTag.html)
    which provides integration with [localize](https://hex.pm/packages/localize)
    applications.  The default is `:any` which signifies the
    application of the base Unicode casing algorithm.

  ### Notes

  * The locale option determines the use of certain locale-specific
    casing rules.  Where no specific casing rules apply to
    the given locale, the base Unicode casing algorithm is
    applied. The locales which have customized casing rules
    are returned by `Unicode.String.special_casing_locales/0`.

  * The string is broken into words using
    `Unicode.String.break/2` which implements the
    [Unicode segmentation algorithm](https://unicode.org/reports/tr29/).

  ### Returns

  * `title_cased_string`.

  ### Examples

      iex> Unicode.String.titlecase("THE QUICK BROWN FOX")
      "The Quick Brown Fox"

      # Title case Dutch with leading dipthong
      iex> Unicode.String.titlecase("ijsselmeer", locale: :nl)
      "IJsselmeer"

  """
  @doc since: "1.3.0"

  @spec titlecase(String.t(), Keyword.t()) :: String.t()
  def titlecase(string, options \\ []) when is_list(options) do
    with {:ok, casing_locale} <- casing_locale_from_options(options),
         {:ok, segmentation_locale} <- segmentation_locale_from_options(:word, options) do
      stream_options = Keyword.merge(options, break: :word, locale: segmentation_locale)

      string
      |> stream(stream_options)
      |> Enum.map_join("", &Case.Mapping.titlecase(&1, casing_locale))
    end
  end

  @doc """
  Returns a list of locales that have special
  casing rules.

  ### Returns

  * A list of locale atoms.

  ### Examples

      iex> Unicode.String.special_casing_locales()
      [:az, :el, :lt, :nl, :tr]

  """
  @spec special_casing_locales() :: [casing_locale(), ...]
  def special_casing_locales do
    @casing_locales
  end

  #
  # Helpers
  #

  @doc false
  def casing_locale(locale) do
    casing_locale_from_options(locale: locale)
  end

  @doc false
  def segmentation_locale(break, locale) do
    segmentation_locale_from_options(break, locale: locale)
  end

  defp casing_locale_from_options(options) do
    options
    |> Keyword.get(:locale)
    |> locale_candidates(:main)
    |> match_locale(@casing_locale_map, :any)
    |> wrap(:ok)
  end

  defp segmentation_locale_from_options(:word, options) do
    candidates =
      options
      |> Keyword.get(:locale)
      |> locale_candidates(:segmentations)

    segmentation_locale = match_locale(candidates, @segmentation_locale_map, :root)
    dictionary_locale = match_locale(candidates, @dictionary_locale_map, nil)

    if dictionary_locale do
      Dictionary.ensure_dictionary_loaded_if_available(dictionary_locale)
    end

    (dictionary_locale || segmentation_locale)
    |> wrap(:ok)
  end

  defp segmentation_locale_from_options(_break, options) do
    options
    |> Keyword.get(:locale)
    |> locale_candidates(:segmentations)
    |> match_locale(@segmentation_locale_map, :root)
    |> wrap(:ok)
  end

  @doc false
  def dictionary_locale(locale) do
    dictionary_locale_from_options(locale: locale)
  end

  defp dictionary_locale_from_options(options) do
    options
    |> Keyword.get(:locale)
    |> locale_candidates(:segmentations)
    |> match_locale(@dictionary_locale_map, nil)
    |> wrap(:ok)
  end

  defp wrap(term, atom) do
    {atom, term}
  end

  # The first candidate name the data set knows wins; `default` when none does.
  defp match_locale(candidates, known_locale_map, default) do
    Enum.find_value(candidates, default, &Map.get(known_locale_map, &1))
  end

  # The locale ids to look up for a caller's locale, most specific first.
  #
  # With Localize available the locale is validated once, here, and the
  # candidates are the CLDR locale ids its validated tag inherits from, as
  # `Localize.Locale.fallback_chain/2` gives them for `component`:
  # `:segmentations` for the segmentation and dictionary data, `:main` for
  # casing. The chain starts at the tag's `:resolved_locale_id`, the CLDR locale
  # the request names whatever locales the application is configured for, which
  # is what the CLDR data is keyed by; the `:matched_locale_id` is the
  # configured locale that serves it, and would segment Chinese text by English
  # rules in an application that supports only `en`. Every comparison is
  # between atom locale ids.
  #
  # Without Localize there is no tag, and the candidates are the locale name and
  # each of its shorter prefixes.
  defp locale_candidates(nil, _component) do
    []
  end

  defp locale_candidates(locale, component) do
    if localize_available?() do
      localize_candidates(locale, component)
    else
      name_candidates(locale)
    end
  end

  # Localize is an optional companion found at runtime, never a dependency, so
  # that neither library's application has to start before the other. Its
  # application is loaded whenever an application includes it, and asking for
  # its version is one table lookup, where `Code.ensure_loaded?/1` searches the
  # code path on every call when Localize is absent. A Localize older than 1.12
  # is passed over as if it were absent.
  defp localize_available? do
    localize_version_supported?(Application.spec(:localize, :vsn))
  end

  defp localize_version_supported?(nil) do
    false
  end

  defp localize_version_supported?(vsn) do
    case Version.parse(List.to_string(vsn)) do
      {:ok, version} -> Version.match?(version, @localize_requirement)
      :error -> false
    end
  end

  defp localize_candidates(locale, component)
       when is_atom(locale) or is_binary(locale) or is_struct(locale, Localize.LanguageTag) do
    case Localize.validate_locale(locale) do
      {:ok, language_tag} -> chain_candidates(language_tag, component)
      {:error, _reason} -> []
    end
  end

  defp localize_candidates(_other, _component) do
    []
  end

  defp chain_candidates(%{resolved_locale_id: locale_id}, component) do
    case Localize.Locale.fallback_chain(locale_id, component: component) do
      {:ok, chain} -> chain
      {:error, _reason} -> []
    end
  end

  defp name_candidates(locale) when is_atom(locale) do
    name_candidates(Atom.to_string(locale))
  end

  defp name_candidates(locale) when is_binary(locale) do
    prefix_candidates(locale)
  end

  defp name_candidates(_other) do
    []
  end

  # "zh-Hant-HK" is looked up as "zh_Hant_HK", "zh_Hant" and "zh".
  defp prefix_candidates(locale) do
    subtags =
      locale
      |> String.replace("-", "_")
      |> String.split("_")

    for count <- length(subtags)..1//-1 do
      subtags
      |> Enum.take(count)
      |> Enum.join("_")
    end
  end

  defp validate(:break, break) do
    if break in @breaks do
      {:ok, break}
    else
      {:error, "Unknown break #{inspect(break)}. Valid breaks are #{inspect(@breaks)}"}
    end
  end
end
