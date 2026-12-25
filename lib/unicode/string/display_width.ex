defmodule Unicode.String.DisplayWidth do
  @moduledoc """
  Measures how many terminal columns a string takes.

  `Unicode.String.display_width/2` is the public function and documents the
  widths. This is the machinery behind it: a table of the codepoints that are
  not one column wide, and the rules for a grapheme cluster whose width is not
  the sum of its codepoints.

  A string is measured one grapheme cluster at a time, with the clusters of
  UAX #29 as `Unicode.String.split/2` finds them, so its width is always the sum
  of the widths of its graphemes.

  This is internal machinery and not part of the supported API.

  """

  import Unicode.String.ExtendedPictographic, only: [is_extended_pictographic: 1]

  alias Unicode.EastAsianWidth
  alias Unicode.GeneralCategory
  alias Unicode.HangulSyllableType
  alias Unicode.Property
  alias Unicode.RangeSearch
  alias Unicode.String.Dfa
  alias Unicode.String.Validity

  @emoji_variation_selector 0xFE0F
  @replacement_character 0xFFFD

  codepoints = fn ranges ->
    for {first, last} <- ranges, codepoint <- first..last, into: MapSet.new() do
      codepoint
    end
  end

  fetch = fn module, values ->
    values
    |> Enum.flat_map(&Map.fetch!(module, &1))
    |> codepoints.()
  end

  widths = EastAsianWidth.east_asian_width_categories()
  categories = GeneralCategory.categories()
  syllables = HangulSyllableType.hangul_syllable_types()
  {:ok, default_ignorable} = Property.fetch(:default_ignorable_code_point)
  {:ok, prepended} = Property.fetch(:prepended_concatenation_mark)

  # The Arabic number sign and its relatives are format characters, but are
  # drawn. The Hangul fillers are ignorable, but are letters that hold a space.
  visible = MapSet.union(codepoints.(prepended), fetch.(categories, [:Lo]))

  # The vowels and trailing consonants of a Hangul syllable are drawn inside
  # the square of its leading consonant. They are letters, so they are added
  # after the letters are taken out.
  zero_width =
    categories
    |> fetch.([:Mn, :Me, :Mc, :Cc, :Cf, :Zl, :Zp])
    |> MapSet.union(codepoints.(default_ignorable))
    |> MapSet.difference(visible)
    |> MapSet.union(fetch.(syllables, [:v, :t]))

  wide = MapSet.difference(fetch.(widths, [:w, :f]), zero_width)
  ambiguous = MapSet.difference(fetch.(widths, [:a]), zero_width)

  # Merges the codepoints of a set into sorted ranges.
  ranges = fn set ->
    set
    |> Enum.sort()
    |> Enum.chunk_while(
      nil,
      fn
        codepoint, nil -> {:cont, {codepoint, codepoint}}
        codepoint, {first, last} when codepoint == last + 1 -> {:cont, {first, codepoint}}
        codepoint, range -> {:cont, range, {codepoint, codepoint}}
      end,
      fn range -> {:cont, range, nil} end
    )
  end

  # Every codepoint that is not in the table is one column wide.
  @widths RangeSearch.new_value_table(%{
            0 => ranges.(zero_width),
            2 => ranges.(wide),
            :ambiguous => ranges.(ambiguous)
          })

  @emoji RangeSearch.new_membership_table(Map.fetch!(Unicode.Emoji.emoji(), :emoji))
  @leading_consonants RangeSearch.new_membership_table(Map.fetch!(syllables, :l))

  defguardp is_emoji_modifier(codepoint) when codepoint in 0x1F3FB..0x1F3FF

  @doc false
  # `ambiguous_width` is the width of a character whose East Asian Width is
  # ambiguous.
  @spec width(binary(), 1 | 2) :: non_neg_integer()
  def width(string, ambiguous_width) do
    if String.valid?(string) do
      valid_width(string, ambiguous_width, 0)
    else
      string
      |> String.chunk(:valid)
      |> Enum.reduce(0, &(chunk_width(&1, ambiguous_width) + &2))
    end
  end

  # An invalid byte is a segment of its own, and is shown as U+FFFD.
  defp chunk_width(chunk, ambiguous_width) do
    if String.valid?(chunk) do
      valid_width(chunk, ambiguous_width, 0)
    else
      length(Validity.bytes(chunk)) * codepoint_width(@replacement_character, ambiguous_width)
    end
  end

  # An ASCII character is a cluster of its own when another follows it, or when
  # it ends the string. The one exception is CR LF, and both are zero.
  defp valid_width("", _ambiguous_width, width) do
    width
  end

  defp valid_width(<<first, second, _::binary>> = string, ambiguous_width, width)
       when first < 0x80 and second < 0x80 do
    <<_, rest::binary>> = string
    valid_width(rest, ambiguous_width, width + ascii_width(first))
  end

  defp valid_width(<<last>>, _ambiguous_width, width) do
    width + ascii_width(last)
  end

  defp valid_width(string, ambiguous_width, width) do
    {cluster, rest} = Dfa.Grapheme.next(string)
    cluster_width = cluster_width(String.to_charlist(cluster), ambiguous_width)
    valid_width(rest, ambiguous_width, width + cluster_width)
  end

  defp ascii_width(codepoint) when codepoint in 0x20..0x7E do
    1
  end

  defp ascii_width(_control) do
    0
  end

  defp cluster_width([], _ambiguous_width) do
    0
  end

  defp cluster_width([codepoint], ambiguous_width) do
    codepoint_width(codepoint, ambiguous_width)
  end

  defp cluster_width([codepoint | rest] = cluster, ambiguous_width) do
    if emoji_sequence?(cluster) or RangeSearch.member?(@leading_consonants, codepoint) do
      2
    else
      codepoint_width(codepoint, ambiguous_width) + cluster_width(rest, ambiguous_width)
    end
  end

  # Whether the cluster is drawn as one emoji: a character given emoji
  # presentation by U+FE0F, which includes the keycaps, or a pictograph with a
  # skin tone or joined to another. A pictograph follows another in a cluster
  # only where a zero-width joiner joins them.
  defp emoji_sequence?([codepoint, @emoji_variation_selector | _rest]) do
    RangeSearch.member?(@emoji, codepoint)
  end

  defp emoji_sequence?([codepoint | rest]) when is_extended_pictographic(codepoint) do
    Enum.any?(rest, &joins_pictograph?/1)
  end

  defp emoji_sequence?(_cluster) do
    false
  end

  defp joins_pictograph?(codepoint) do
    is_emoji_modifier(codepoint) or is_extended_pictographic(codepoint)
  end

  defp codepoint_width(codepoint, ambiguous_width) do
    case RangeSearch.find(@widths, codepoint, 1) do
      :ambiguous -> ambiguous_width
      width -> width
    end
  end
end
