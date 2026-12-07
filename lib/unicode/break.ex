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

  # With a dictionary loaded, `split/4` segments text holding a character of
  # the dictionary's script run by run, so the answer is read from a split. The
  # word rules look past the neighbouring characters (across a number's
  # separator, past combining marks and joiners), so the test is whether the
  # text holds such a character at all, not whether one is beside the position.
  # Text with none takes the rules at this position.
  defp break_op(:word_break, string_before, string_after, locale, options)
       when locale in @dictionary_locales do
    if use_word_dictionary?(string_before, string_after, locale) do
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
  # every locale. It only ever adds a break inside a run of one of those
  # scripts, so a position beside one of their characters is read from a split.
  defp break_op(:line_break, string_before, string_after, locale, options) do
    if line_dictionary_neighbour?(string_before, string_after) do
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

  defp use_word_dictionary?(string_before, string_after, locale) do
    Dictionary.loaded?(locale) and dictionary_text?(string_before, string_after, locale)
  end

  defp dictionary_text?(string_before, string_after, locale)
       when locale in @lookahead_dictionary_locales do
    script_character? = &DictionaryBreak.script_character?(&1, locale)

    any_codepoint?(string_before, script_character?) or
      any_codepoint?(string_after, script_character?)
  end

  defp dictionary_text?(string_before, string_after, locale) do
    # `break_op/5` calls this only for the locales that have a dictionary, so
    # this always resolves.
    {:ok, dictionary} = Dictionary.dictionary_locale(locale)
    cjk_character? = &Dictionary.dictionary_script?(&1, dictionary)
    any_codepoint?(string_before, cjk_character?) or any_codepoint?(string_after, cjk_character?)
  end

  # Whether any code point of the string satisfies the test. A byte that is not
  # valid UTF-8 is passed over.
  defp any_codepoint?(<<codepoint::utf8, rest::binary>>, test) do
    test.(codepoint) or any_codepoint?(rest, test)
  end

  defp any_codepoint?(<<_byte, rest::binary>>, test) do
    any_codepoint?(rest, test)
  end

  defp any_codepoint?(<<>>, _test) do
    false
  end

  defp line_dictionary_neighbour?(string_before, string_after) do
    line_script_character?(last_codepoint(string_before)) or
      line_script_character?(first_codepoint(string_after))
  end

  defp line_script_character?(nil) do
    false
  end

  defp line_script_character?(codepoint) do
    Enum.any?(@dict_line_scripts, fn {_locale, range} -> codepoint in range end)
  end

  defp first_codepoint(<<codepoint::utf8, _rest::binary>>) do
    codepoint
  end

  defp first_codepoint(_string) do
    nil
  end

  # The last code point is in the final four bytes at most, so only those are
  # read, whatever the length of the string.
  defp last_codepoint(string) do
    size = byte_size(string)

    Enum.find_value(1..min(4, size)//1, fn length ->
      decode_codepoint(binary_part(string, size - length, length))
    end)
  end

  defp decode_codepoint(<<codepoint::utf8>>) do
    codepoint
  end

  defp decode_codepoint(_bytes) do
    nil
  end

  # Whether `split/4` puts a boundary between `string_before` and `string_after`,
  # so `break/4` answers as `split/4` does wherever a dictionary is involved.
  # The line dictionary pass runs over each rule-based segment and only adds
  # breaks, so only the rule segment holding the position goes to it.
  defp split_break_op(string_before, string_after, locale, :line, _options) do
    string = string_before <> string_after

    string
    |> L.split(locale)
    |> piece_break_op(byte_size(string_before), 0, &dict_subsplit_line/1)
  end

  # `split/4` segments each run of Thai, Lao, Khmer or Burmese, and each run
  # of anything else, on its own, so only the run holding the position is
  # segmented.
  defp split_break_op(string_before, string_after, locale, :word = break, options)
       when locale in @lookahead_dictionary_locales do
    string = string_before <> string_after
    options = Keyword.delete(options, :trim)
    run_break_op(string, byte_size(string_before), 0, locale, break, options)
  end

  defp split_break_op(string_before, string_after, locale, break, options) do
    string = string_before <> string_after
    options = Keyword.delete(options, :trim)

    string
    |> split(locale, break, options)
    |> boundary_at?(byte_size(string_before), 0)
    |> to_op()
  end

  defp piece_break_op(_pieces, position, offset, _segmenter) when offset == position do
    :break
  end

  defp piece_break_op([piece | rest], position, offset, segmenter) do
    size = byte_size(piece)

    if offset + size > position do
      piece
      |> segmenter.()
      |> boundary_at?(position - offset, 0)
      |> to_op()
    else
      piece_break_op(rest, position, offset + size, segmenter)
    end
  end

  defp piece_break_op([], _position, _offset, _segmenter) do
    :break
  end

  defp run_break_op(_string, position, offset, _locale, _break, _options)
       when offset == position do
    :break
  end

  # Runs before the one holding the position are only measured, not segmented.
  defp run_break_op(string, position, offset, locale, break, options) do
    {kind, run, rest} = DictionaryBreak.leading_run(string, locale)
    size = byte_size(run)

    if offset + size > position do
      run_position_op(kind, run, position - offset, locale, break, options)
    else
      run_break_op(rest, position, offset + size, locale, break, options)
    end
  end

  # A run of the dictionary's script is segmented by the dictionary. Any other
  # run is segmented by the word rules applied to that run alone, so the rules
  # at the position within the run give the answer without segmenting it.
  defp run_position_op(:other, run, position, _locale, _break, _options) do
    run_before = binary_part(run, 0, position)
    run_after = binary_part(run, position, byte_size(run) - position)
    to_op(W.break?(run_before, run_after))
  end

  defp run_position_op(_kind, run, position, locale, break, options) do
    {segments, _rest} = next_run_segments(run, locale, break, options)

    segments
    |> boundary_at?(position, 0)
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

  # The lookahead dictionary breaker chooses boundaries over a whole script
  # run, so the stream segments one run at a time, as `split/4` does, rather
  # than restarting the breaker after every word.
  def splitter(string, locale, :word = break, options)
      when locale in @lookahead_dictionary_locales do
    if Dictionary.loaded?(locale) do
      string
      |> Stream.unfold(&next_run_segments(&1, locale, break, options))
      |> Stream.flat_map(& &1)
    else
      Stream.unfold(string, &next(&1, locale, break, options))
    end
  end

  def splitter(string, locale, break, options) do
    Stream.unfold(string, &next(&1, locale, break, options))
  end

  defp next_run_segments("", _locale, _break, _options) do
    nil
  end

  defp next_run_segments(string, locale, break, options) do
    case DictionaryBreak.leading_run(string, locale) do
      {:invalid, byte, rest} ->
        {[byte], rest}

      {:dict, run, rest} ->
        {DictionaryBreak.split_with_fallback(run, locale, &[&1]), rest}

      {:other, run, rest} ->
        {split_segment(run, locale, break, options), rest}
    end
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

  # Thai, Lao, Khmer and Burmese are segmented by the lookahead dictionary
  # breaker in `split/4`, one script run at a time, so `next/4` takes the
  # first segment of the first run as `split/4` would.
  def next(string, locale, :word = break, options)
      when locale in @lookahead_dictionary_locales do
    if Dictionary.loaded?(locale) do
      next_word_by_lookahead(string, locale, break, options)
    else
      next_by_rules(string, locale, break, options)
    end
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

  # `split/4` runs the dictionary pass over each rule-based line segment, so
  # `next/4` runs it over the first one.
  def next(string, locale, :line = break, options) when is_binary(string) do
    string
    |> next_by_rules(locale, break, options)
    |> first_dictionary_line_part()
  end

  def next(string, locale, break, options) when break in @break_keys and is_binary(string) do
    next_by_rules(string, locale, break, options)
  end

  defp next_word_by_lookahead(string, locale, break, options) do
    case DictionaryBreak.leading_run(string, locale) do
      {:invalid, byte, rest} ->
        {byte, rest}

      {:dict, run, rest} ->
        first_dictionary_word(DictionaryBreak.split_with_fallback(run, locale, &[&1]), run, rest)

      {:other, run, rest} ->
        next_other_run(run, rest, locale, break, options)
    end
  end

  defp first_dictionary_word([word | others], _run, rest) do
    {word, Enum.join(others) <> rest}
  end

  defp first_dictionary_word([], run, rest) do
    {run, rest}
  end

  # The rules segment a run that is not in the dictionary's script on its own,
  # as `split/4` does, and the rest of the string follows it.
  defp next_other_run(run, rest, locale, break, options) do
    case next_by_rules(run, locale, break, options) do
      {segment, run_rest} -> {segment, run_rest <> rest}
      nil -> next(rest, locale, break, options)
    end
  end

  defp first_dictionary_line_part(nil) do
    nil
  end

  defp first_dictionary_line_part({segment, rest}) do
    case dict_subsplit_line(segment) do
      [part | [_ | _] = others] -> {part, Enum.join(others) <> rest}
      _whole -> {segment, rest}
    end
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
      {<<char::utf8>>, rest}
      |> next_dict(dictionary, options)
      |> attach_leading_extend(dictionary)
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

  # Extend, Format and ZWJ characters attach to the character before them
  # (UAX #29 WB4), so a dictionary word takes those that follow it.
  defp attach_leading_extend({segment, rest}, dictionary) do
    run_start? =
      &(Dictionary.dictionary_script?(&1, dictionary) and not Dictionary.word_extend?(&1))

    {extend, rest} = DictionaryBreak.leading_extend(rest, run_start?)
    {segment <> extend, rest}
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
