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

  A binary that is not valid UTF-8 is passed through rather than raising, as
  Elixir's `String` module passes it through: segmentation returns each invalid
  byte as a segment of its own, and casing and folding leave it unchanged.

  """

  alias Unicode.Property
  alias Unicode.String.Break
  alias Unicode.String.Case
  alias Unicode.String.Dictionary
  alias Unicode.String.Nif
  alias Unicode.String.Segment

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

  if Code.ensure_loaded?(Localize.LanguageTag) do
    # With Localize, a caller's locale is validated and resolved to the chain of
    # CLDR locale ids it inherits from, and each data set is keyed by the
    # `:resolved_locale_id` of its own locales' validated tags. Several data
    # locales can resolve to one CLDR locale: `en-US` and `en-US-POSIX` both
    # resolve to `en`, whose data they inherit unchanged, and `root` resolves to
    # `und`, which no chain names, so it is reached only as the default. Where
    # locales share an id, the one that is that CLDR locale keeps it.
    resolved_locale_map = fn locales ->
      Enum.reduce(locales, %{}, fn locale, locale_map ->
        case Localize.validate_locale(locale) do
          {:ok, %{resolved_locale_id: resolved_locale_id}} ->
            Map.update(locale_map, resolved_locale_id, locale, fn existing ->
              if existing == resolved_locale_id do
                existing
              else
                locale
              end
            end)

          {:error, _reason} ->
            locale_map
        end
      end)
    end

    @casing_locale_map resolved_locale_map.(@casing_locales)
    @segmentation_locale_map resolved_locale_map.(@segmentation_locales)
    @dictionary_locale_map resolved_locale_map.(@dictionary_locales)
  else
    # Without Localize there is no language tag to compare, so a caller's locale
    # is resolved by looking up candidate names, and each set is keyed by its
    # locale names in one spelling. The known locales are hyphenated
    # (`:"zh-Hant"`) while callers write either `"zh-Hant"` or `"zh_Hant"`, so
    # keys and candidates are both spelled with underscores.
    @casing_locale_map Map.new(
                         @casing_locales,
                         &{String.replace(Atom.to_string(&1), "-", "_"), &1}
                       )
    @segmentation_locale_map Map.new(
                               @segmentation_locales,
                               &{String.replace(Atom.to_string(&1), "-", "_"), &1}
                             )
    @dictionary_locale_map Map.new(
                             @dictionary_locales,
                             &{String.replace(Atom.to_string(&1), "-", "_"), &1}
                           )
  end

  @breaks [:word, :grapheme, :line, :sentence]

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

  if Code.ensure_loaded?(Localize.LanguageTag) do
    defp locale_candidates(locale, component)
         when is_atom(locale) or is_binary(locale) or is_struct(locale, Localize.LanguageTag) do
      case Localize.validate_locale(locale) do
        {:ok, language_tag} -> chain_candidates(language_tag, component)
        {:error, _reason} -> []
      end
    end
  else
    defp locale_candidates(locale, component) when is_atom(locale) do
      locale_candidates(Atom.to_string(locale), component)
    end

    defp locale_candidates(locale, _component) when is_binary(locale) do
      prefix_candidates(locale)
    end
  end

  defp locale_candidates(_other, _component) do
    []
  end

  if Code.ensure_loaded?(Localize.LanguageTag) do
    defp chain_candidates(%Localize.LanguageTag{resolved_locale_id: locale_id}, component) do
      case Localize.Locale.fallback_chain(locale_id, component: component) do
        {:ok, chain} -> chain
        {:error, _reason} -> []
      end
    end
  else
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
  end

  defp validate(:break, break) do
    if break in @breaks do
      {:ok, break}
    else
      {:error, "Unknown break #{inspect(break)}. Valid breaks are #{inspect(@breaks)}"}
    end
  end
end
