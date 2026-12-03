defmodule Unicode.String.Validity do
  @moduledoc """
  Applies a string function to the valid UTF-8 parts of a binary only.

  The library passes invalid UTF-8 through rather than raising, as Elixir's
  `String` module does: casing and folding leave an invalid byte unchanged, and
  segmentation returns each invalid byte as a segment of its own. The functions
  here split a binary into its valid and invalid runs so that the code which
  works on characters only ever sees valid ones.

  This is internal machinery and not part of the supported API.

  """

  @doc false
  # Applies `fun` to each valid run of `string` and joins the results, keeping
  # invalid runs unchanged. A valid string, the common case, costs one scan.
  @spec map_valid(binary(), (String.t() -> String.t())) :: binary()
  def map_valid(string, fun) do
    if String.valid?(string) do
      fun.(string)
    else
      string
      |> String.chunk(:valid)
      |> Enum.map_join(&map_chunk(&1, fun))
    end
  end

  @doc false
  # Applies `fun`, which returns a list of segments, to each valid run of
  # `string`, and returns each byte of an invalid run as a segment of its own.
  @spec flat_map_valid(binary(), (String.t() -> [String.t()])) :: [binary()]
  def flat_map_valid(string, fun) do
    if String.valid?(string) do
      fun.(string)
    else
      string
      |> String.chunk(:valid)
      |> Enum.flat_map(&flat_map_chunk(&1, fun))
    end
  end

  @doc false
  # Returns each byte of `bytes` as a binary of its own.
  @spec bytes(binary()) :: [binary()]
  def bytes(bytes) do
    for <<byte <- bytes>> do
      <<byte>>
    end
  end

  defp map_chunk(chunk, fun) do
    if String.valid?(chunk) do
      fun.(chunk)
    else
      chunk
    end
  end

  defp flat_map_chunk(chunk, fun) do
    if String.valid?(chunk) do
      fun.(chunk)
    else
      bytes(chunk)
    end
  end
end
