defmodule Unicode.String.Break do
  @moduledoc """
  Implements the Unicode break algorithms for graphemes, words,
  sentences and line-breaks.

  This module is a thin dispatcher: it inspects the requested break
  type and locale, delegates dictionary-based word segmentation to
  `Unicode.String.Dictionary` / `Unicode.String.DictionaryBreak`, and
  routes everything else to the table-driven break engines.

  Those engines are generated at compile time from the state machine tables
  published in PRI #555, so no rule of either annex appears as code.
  """

  alias Unicode.String.Dfa.Grapheme, as: G
  alias Unicode.String.Dfa.Line, as: L
  alias Unicode.String.Dfa.Sentence, as: S
  alias Unicode.String.Dfa.Word, as: W
  alias Unicode.String.Dictionary
  alias Unicode.String.DictionaryBreak
  alias Unicode.String.Segment

  @dictionary_locales Dictionary.known_dictionary_locales()

  @break_map %{
    grapheme: :grapheme_cluster_break,
    word: :word_break,
    sentence: :sentence_break,
    line: :line_break,
    graphemes: :grapheme_cluster_break,
    grapheme_cluster: :grapheme_cluster_break,
    words: :word_break,
    sentences: :sentence_break,
    lines: :line_break
  }

  @break_keys Map.keys(@break_map)

  # Southeast Asian scripts use the lookahead-based dictionary
  # break algorithm for script-specific ranges.
  @lookahead_dictionary_locales [:th, :lo, :km, :my]

  # Scripts whose runs need dictionary-based line break.
  @dict_line_scripts [
    {:th, 0x0E01..0x0E5B},
    {:lo, 0x0E81..0x0EDF},
    {:my, 0x1000..0x109F},
    {:km, 0x1780..0x17FF}
  ]

  # Minimum codepoints in a contiguous dict-script run before we attempt
  # dictionary-based line break on it. Mirrors DictionaryBreak.@min_word_span.
  @min_dict_run 4

  # Every dictionary script lies in U+0E01..U+17FF, which UTF-8 encodes with a
  # lead byte of 0xE0 or 0xE1. Neither byte can occur as a continuation byte, so
  # a string containing neither cannot contain a dictionary character. The test
  # is a single `:binary.match`, against `detect_dict_script/1`'s scan of the
  # segment once per script. It over-reports — other scripts in U+0800..U+1FFF
  # share those lead bytes — and the full check then rejects them.
  @dictionary_lead_bytes [<<0xE0>>, <<0xE1>>]

  @combining_categories [:Mn, :Mc, :Me]

  @empty_set MapSet.new()

  ## ----------------------------------------------------------------------
  ## Public API: break? / break / split / next
  ## ----------------------------------------------------------------------

  @doc false
  def break(string, locale, break, options) when break in @break_keys do
    break_at(string, locale, Map.fetch!(@break_map, break), options)
  end

  @doc false
  def break_at("", _locale, _segment_type, _options) do
    {:no_break, {"", {"", ""}}}
  end

  def break_at({"", string_after}, _locale, _segment_type, _options) do
    {:break, {"", {"", string_after}}}
  end

  def break_at(string, locale, segment_type, options) when is_binary(string) do
    break_at({"", string}, locale, segment_type, options)
  end

  def break_at({string_before, string_after}, locale, segment_type, options) do
    op = break_op(segment_type, string_before, string_after, locale, options)

    case {op, string_after} do
      {_, ""} ->
        {op, {string_before, {"", ""}}}

      {_, _} ->
        {op, {string_before, first_character(string_after)}}
    end
  end

  # The first character and the rest. A byte that is not valid UTF-8 counts as
  # a character of its own, as it does when segmenting.
  defp first_character(<<char::utf8, rest::binary>>) do
    {<<char::utf8>>, rest}
  end

  defp first_character(<<byte, rest::binary>>) do
    {<<byte>>, rest}
  end

  # Resolve the break operation for a single boundary by delegating to
  # the segment-type-specific evaluator.
  defp break_op(:grapheme_cluster_break, string_before, string_after, _locale, _options) do
    to_op(G.break?(string_before, string_after))
  end

  # With a dictionary loaded, word breaks in a dictionary script are chosen by
  # the dictionary for the whole run, so the answer is read from a split.
  defp break_op(:word_break, string_before, string_after, locale, options)
       when locale in @dictionary_locales do
    if Dictionary.loaded?(locale) do
      split_break_op(string_before, string_after, locale, :word, options)
    else
      to_op(W.break?(string_before, string_after))
    end
  end

  defp break_op(:word_break, string_before, string_after, _locale, _options) do
    to_op(W.break?(string_before, string_after))
  end

  defp break_op(:sentence_break, string_before, string_after, locale, options) do
    suppressions = sentence_suppressions(locale, options)
    to_op(S.break?(string_before, string_after, locale, suppressions))
  end

  # Line breaking adds the dictionary pass for Thai, Lao, Khmer and Burmese in
  # every locale, so text that may hold one of those scripts is read from a split.
  defp break_op(:line_break, string_before, string_after, locale, options) do
    if maybe_dictionary_script?(string_before) or maybe_dictionary_script?(string_after) do
      split_break_op(string_before, string_after, locale, :line, options)
    else
      to_op(L.break?(string_before, string_after, locale))
    end
  end

  defp to_op(true) do
    :break
  end

  defp to_op(false) do
    :no_break
  end

  # Whether `split/4` puts a boundary between `string_before` and `string_after`,
  # so `break/4` answers as `split/4` does wherever a dictionary is involved.
  defp split_break_op(string_before, string_after, locale, break, options) do
    string = string_before <> string_after
    options = Keyword.delete(options, :trim)

    string
    |> split(locale, break, options)
    |> boundary_at?(byte_size(string_before), 0)
    |> to_op()
  end

  defp boundary_at?(_segments, position, offset) when offset == position do
    true
  end

  defp boundary_at?(_segments, position, offset) when offset > position do
    false
  end

  defp boundary_at?([], _position, _offset) do
    false
  end

  defp boundary_at?([segment | rest], position, offset) do
    boundary_at?(rest, position, offset + byte_size(segment))
  end

  ## ---- split / next dispatch -------------------------------------------

  @doc false
  def split(string, locale, :word = break, options)
      when locale in @lookahead_dictionary_locales do
    Dictionary.ensure_dictionary_loaded_if_available(locale)

    DictionaryBreak.split_with_fallback(string, locale, fn non_dict_segment ->
      split_segment(non_dict_segment, locale, break, options)
    end)
  end

  def split(string, locale, :line = break, options) when break in @break_keys do
    segments = rule_based_line_split(string, locale, options)

    # Checking the whole string once is much cheaper than checking every
    # segment, and text with no dictionary script at all — most Western text —
    # skips the post-pass entirely.
    if maybe_dictionary_script?(string) do
      Enum.flat_map(segments, &dict_subsplit_line/1)
    else
      segments
    end
  end

  # Sentence breaking carries both of the locale-dependent behaviours — class
  # tailoring and suppressions — so it takes the same tailor-once path as line
  # breaking rather than being driven a segment at a time.
  def split(string, locale, :sentence = break, options) when break in @break_keys do
    string
    |> S.split(locale, sentence_suppressions(locale, options))
    |> reject_white_space(options)
  end

  def split(string, locale, break, options) when break in @break_keys do
    case next(string, locale, break, options) do
      {fore, aft} -> [fore | split(aft, locale, break, options)]
      nil -> []
    end
  end

  # `trim: true` drops segments that are entirely white space.
  defp reject_white_space(segments, options) do
    if Keyword.get(options, :trim, false) do
      Enum.reject(segments, &white_space?/1)
    else
      segments
    end
  end

  defp stream_reject_white_space(segments, options) do
    if Keyword.get(options, :trim, false) do
      Stream.reject(segments, &white_space?/1)
    else
      segments
    end
  end

  @doc false
  # Whether a segment is white space. A byte that is not valid UTF-8 is not, and
  # `Unicode.Property.white_space?/1` raises on one, so it is not asked.
  def white_space?(segment) do
    String.valid?(segment) and Unicode.Property.white_space?(segment)
  end

  @doc false
  # The lazy counterpart of `split/4`, used by `Unicode.String.splitter/2` and
  # `Unicode.String.stream/2`.
  #
  # Line and sentence breaking get their own clauses so that the locale tailoring
  # is applied once when the stream is built rather than to the remainder at
  # every boundary. Driving them through `next/4` a segment at a time is
  # quadratic in the length of the input.
  def splitter(string, locale, :line, options) do
    segments =
      string
      |> L.splitter(locale)
      |> stream_reject_white_space(options)

    if maybe_dictionary_script?(string) do
      Stream.flat_map(segments, &dict_subsplit_line/1)
    else
      segments
    end
  end

  def splitter(string, locale, :sentence, options) do
    string
    |> S.splitter(locale, sentence_suppressions(locale, options))
    |> stream_reject_white_space(options)
  end

  def splitter(string, locale, break, options) do
    Stream.unfold(string, &next(&1, locale, break, options))
  end

  # Standard rule-based line-break split (the path used before the
  # dictionary post-pass was added).
  #
  # `Unicode.String.Dfa.Line.split/2` applies the locale's break class tailoring
  # once for the whole string. Taking one segment at a time here instead would
  # re-apply it to the remainder at every boundary, which is quadratic in the
  # length of the input and falls hardest on the locales that have a tailoring.
  defp rule_based_line_split(string, locale, options) do
    string
    |> L.split(locale)
    |> reject_white_space(options)
  end

  @doc false
  # Applies dictionary-based breaking to a rule-based line segment. Exposed so
  # that an alternative rule engine can reuse it rather than reimplement the
  # dictionary pass; `Unicode.String.Dfa` does exactly that.
  #
  # If a rule-based segment contains a contiguous run of chars in one
  # of the dictionary scripts, replace that run with its dictionary
  # word breaks (keeping any surrounding non-dict prefix attached to
  # the first dict word and any non-dict suffix attached to the last).
  def dict_subsplit_line(segment) do
    if maybe_dictionary_script?(segment) do
      dict_subsplit_run(segment)
    else
      [segment]
    end
  end

  defp maybe_dictionary_script?(string) do
    :binary.match(string, @dictionary_lead_bytes) != :nomatch
  end

  defp dict_subsplit_run(segment) do
    case detect_dict_script(segment) do
      nil ->
        [segment]

      {locale, range} ->
        Dictionary.ensure_dictionary_loaded_if_available(locale)

        case DictionaryBreak.split_with_fallback(segment, locale, &[&1]) do
          [] ->
            [segment]

          parts when length(parts) <= 1 ->
            [segment]

          parts ->
            parts
            |> merge_across_non_dictionary(range)
            |> merge_trailing_whitespace()
        end
    end
  end

  # The rules produced this segment as one unit, so they forbid a break at every
  # position inside it. The dictionary is licensed to break a run of its own
  # script and nothing else, so a boundary survives only where the characters on
  # both sides of it belong to that script.
  #
  # Without this the dictionary returns adjacent punctuation as its own span and
  # each becomes a segment, breaking after an opening bracket where LB14 forbids
  # it and before a closing one where LB13 does. `Unicode.String.break?/2` and
  # `Unicode.String.split/2` then disagree about the same position.
  defp merge_across_non_dictionary([head | rest], range) do
    rest
    |> Enum.reduce([head], fn part, [previous | earlier] ->
      if ends_in_script?(previous, range) and starts_in_script?(part, range) do
        [part, previous | earlier]
      else
        [previous <> part | earlier]
      end
    end)
    |> Enum.reverse()
  end

  defp starts_in_script?(<<codepoint::utf8, _rest::binary>>, range) do
    codepoint in range
  end

  defp starts_in_script?(_binary, _range) do
    false
  end

  defp ends_in_script?(binary, range) do
    case :unicode.characters_to_list(binary) do
      [_ | _] = codepoints -> List.last(codepoints) in range
      _not_valid_utf8 -> false
    end
  end

  # Merge any segment that is purely whitespace into the preceding
  # segment. This matches LB18 ("SP ÷"), where a trailing space attaches
  # to the word it follows. The dictionary fallback tends to emit such
  # whitespace as standalone segments.
  defp merge_trailing_whitespace([head | rest]) do
    merge_trailing_whitespace(rest, [head])
  end

  defp merge_trailing_whitespace([], acc) do
    Enum.reverse(acc)
  end

  defp merge_trailing_whitespace([next | rest], [prev | acc_rest] = acc) do
    if whitespace_only?(next) and prev != "" do
      merge_trailing_whitespace(rest, [prev <> next | acc_rest])
    else
      merge_trailing_whitespace(rest, [next | acc])
    end
  end

  defp whitespace_only?("") do
    false
  end

  defp whitespace_only?(s) do
    String.trim(s) == ""
  end

  # Returns `{locale, range}` of the dictionary script if `segment`
  # contains a run of at least `@min_dict_run` consecutive characters
  # in that script. Otherwise `nil`.
  defp detect_dict_script(segment) do
    Enum.find(@dict_line_scripts, fn {_locale, range} ->
      has_run_in?(segment, range, 0)
    end)
  end

  defp has_run_in?(_, _range, run) when run >= @min_dict_run do
    true
  end

  defp has_run_in?(<<>>, _range, _run) do
    false
  end

  defp has_run_in?(<<cp::utf8, rest::binary>>, range, run) do
    if cp in range do
      has_run_in?(rest, range, run + 1)
    else
      has_run_in?(rest, range, 0)
    end
  end

  # A byte that is not valid UTF-8 ends any run.
  defp has_run_in?(<<_byte, rest::binary>>, range, _run) do
    has_run_in?(rest, range, 0)
  end

  defp split_segment(string, locale, break, options) do
    case next(string, locale, break, options) do
      {fore, aft} -> [fore | split_segment(aft, locale, break, options)]
      nil -> []
    end
  end

  @doc false
  def next("", _locale, _break, _options) do
    nil
  end

  def next(string, locale, :word = break, options)
      when locale in @dictionary_locales do
    # The guard restricts `locale` to the locales that have a dictionary, so
    # this always resolves.
    {:ok, dictionary} = Dictionary.dictionary_locale(locale)

    # Without a downloaded dictionary the trie lookups find nothing and every
    # character becomes its own segment. The standard rules are a much better
    # answer than that, so fall back to them.
    if Dictionary.loaded?(dictionary) do
      next_word_with_dictionary(string, locale, dictionary, break, options)
    else
      next_by_rules(string, locale, break, options)
    end
  end

  def next(string, locale, break, options) when break in @break_keys and is_binary(string) do
    next_by_rules(string, locale, break, options)
  end

  # A dictionary only knows how to segment the script(s) it covers. Applying it
  # to anything else - Latin words, digits, punctuation - shatters that text
  # into single characters, so only runs of dictionary script go to the
  # dictionary and everything else goes to the standard rules.

  defp next_word_with_dictionary(string, locale, dictionary, break, options) do
    string
    |> word_pair_with_dictionary(dictionary, locale, break, options)
    |> repeat_if_trimming_required(locale, break, options, options[:trim])
  end

  defp word_pair_with_dictionary(
         <<char::utf8, rest::binary>> = string,
         dictionary,
         locale,
         break,
         options
       ) do
    if Dictionary.dictionary_script?(char, dictionary) do
      next_dict({<<char::utf8>>, rest}, dictionary, options)
    else
      string
      |> break_pair(locale, break, options)
      |> truncate_at_dictionary_run(dictionary)
    end
  end

  # Not valid UTF-8. Leave it to the standard rules to deal with.
  defp word_pair_with_dictionary(string, _dictionary, locale, break, options) do
    break_pair(string, locale, break, options)
  end

  # A rule such as WB13b (`$ExtendNumLet × $Katakana`) can carry a segment past
  # the start of a dictionary script run. Cut the segment back so the
  # dictionary, not the rules, decides how that run is broken.

  defp truncate_at_dictionary_run(nil, _dictionary) do
    nil
  end

  defp truncate_at_dictionary_run({segment, rest}, dictionary) do
    case Dictionary.split_at_dictionary_run(segment, dictionary) do
      {^segment, ""} -> {segment, rest}
      {truncated, remaining} -> {truncated, remaining <> rest}
    end
  end

  defp next_by_rules(string, locale, break, options) do
    string
    |> break_pair(locale, break, options)
    |> repeat_if_trimming_required(locale, break, options, options[:trim])
  end

  defp break_pair(string, locale, break, options) do
    case Map.fetch!(@break_map, break) do
      :grapheme_cluster_break ->
        G.next(string)

      :word_break ->
        W.next(string)

      :sentence_break ->
        S.next(string, locale, sentence_suppressions(locale, options))

      :line_break ->
        L.next(string, locale)
    end
  end

  defp repeat_if_trimming_required(nil, _locale, _break, _options, _) do
    nil
  end

  defp repeat_if_trimming_required({match, rest}, locale, break, options, true) do
    if white_space?(match) do
      next(rest, locale, break, options)
    else
      {match, rest}
    end
  end

  defp repeat_if_trimming_required({match, rest}, _locale, _break, _options, _) do
    {match, rest}
  end

  ## ---- dictionary-driven word splitting (CJK and friends) --------------

  defp next_dict({string_before, ""}, _locale, _options) do
    {string_before, ""}
  end

  defp next_dict({string_before, <<next::utf8, rest::binary>> = string_after}, locale, options) do
    if Dictionary.dictionary_script?(next, locale) do
      next_dict_word({string_before, string_after}, {next, rest}, locale, options)
    else
      # The end of the dictionary script run. The standard rules take over from
      # here so the dictionary must not consume any further.
      {string_before, string_after}
    end
  end

  # A byte that is not valid UTF-8 also ends the dictionary script run.
  defp next_dict({string_before, string_after}, _locale, _options) do
    {string_before, string_after}
  end

  defp next_dict_word({string_before, string_after}, {next, rest}, locale, options) do
    word = string_before <> <<next::utf8>>

    case Dictionary.find_prefix(word, locale) do
      {:ok, _} ->
        # Found a complete word; absorb any following combining marks.
        {word, rest} = absorb_combining_marks(word, rest)
        next_dict({word, rest}, locale, options)

      :prefix ->
        case next_dict({word, rest}, locale, options) do
          {fore, _aft} when fore == word -> {string_before, string_after}
          other -> other
        end

      :error ->
        {string_before, string_after}
    end
  end

  defp absorb_combining_marks(word, <<next::utf8, rest::binary>> = after_word) do
    if Unicode.category(next) in @combining_categories do
      absorb_combining_marks(word <> <<next::utf8>>, rest)
    else
      {word, after_word}
    end
  end

  defp absorb_combining_marks(word, "") do
    {word, ""}
  end

  # A byte that is not valid UTF-8 is not a combining mark.
  defp absorb_combining_marks(word, after_word) do
    {word, after_word}
  end

  ## ----------------------------------------------------------------------
  ## Suppressions (sentence break, locale-specific abbreviations)
  ## ----------------------------------------------------------------------

  # Pull the suppression data out at compile time and freeze a MapSet of
  # lower-cased suppression words *without* the trailing period.
  for locale <- Segment.known_segmentation_locales() do
    {:ok, segments} = Segment.segments(locale)

    for {segment_type, _content} <- segments do
      raw = Segment.suppressions!(locale, segment_type)

      cleaned =
        raw
        |> Enum.map(fn entry ->
          entry
          |> String.replace_trailing(".", "")
          |> String.trim()
          |> String.downcase()
        end)
        |> Enum.reject(&(&1 == ""))

      # Only emit a per-locale clause when the suppression set is
      # non-empty. Empty sets fall through to the catch-all below.
      if match?([_ | _], cleaned) do
        defp suppression_set(unquote(locale), unquote(segment_type)) do
          unquote(Macro.escape(MapSet.new(cleaned)))
        end
      end

      def suppressions(unquote(locale), unquote(segment_type)) do
        unquote(Macro.escape(raw))
      end

      def variables(unquote(locale), unquote(segment_type)) do
        unquote(Macro.escape(get_in(segments, [segment_type, :variables])))
      end
    end
  end

  defp suppression_set(_locale, _segment_type) do
    @empty_set
  end

  def suppressions(_locale, _segment_type) do
    []
  end

  def variables(_locale, _segment_type) do
    []
  end

  defp sentence_suppressions(locale, options) do
    if Keyword.get(options, :suppressions, true) do
      suppression_set(locale, :sentence_break)
    else
      MapSet.new()
    end
  end

  ## Recompile this module if any segment file changes (preserved from
  ## the original implementation so locale-specific suppressions stay
  ## fresh).
  for {_locale, file} <- Segment.locale_map() do
    @external_resource Path.join(Segment.segments_dir(), file)
  end
end
