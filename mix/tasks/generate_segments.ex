defmodule Mix.Tasks.Unicode.String.GenerateSegments do
  @shortdoc "Generates priv/segments.etf from the CLDR segmentation XML"

  @moduledoc """
  Generates `priv/segments.etf` from the CLDR segmentation files in
  `priv/segments/*.xml`.

  The library reads the generated file, so `sweet_xml` is needed only by the
  maintainer who runs this task after the XML is updated from CLDR. The output
  is a map of locale name (`"en"`, `"zh-Hant"`, `"root"`) to a map of segment
  type (`:word_break`, `:sentence_break` and so on) to its `:rules`,
  `:variables` and `:suppressions`, encoded deterministically so the file is
  unchanged when the XML is.

  ### Usage

  ```bash
  mix unicode.string.generate_segments
  ```

  """

  use Mix.Task

  import SweetXml

  @segments_dir "priv/segments"
  @output "priv/segments.etf"
  @doctype "<!DOCTYPE ldml SYSTEM \"../../common/dtd/ldml.dtd\">"

  @impl Mix.Task
  def run(_arguments) do
    segments =
      @segments_dir
      |> File.ls!()
      |> Enum.filter(&String.ends_with?(&1, ".xml"))
      |> Map.new(fn file ->
        locale =
          file
          |> Path.rootname()
          |> String.replace("_", "-")

        {locale, read_segments(Path.join(@segments_dir, file))}
      end)

    File.write!(@output, :erlang.term_to_binary(segments, [:deterministic]))
    Mix.shell().info("Wrote #{@output} with #{map_size(segments)} locales")
  end

  defp read_segments(path) do
    path
    |> File.read!()
    |> String.replace(@doctype, "")
    |> xpath(~x"//segmentation"l,
      type: ~x"./@type"s,
      variables: [
        ~x".//variable"l,
        name: ~x"./@id"s,
        value: ~x"./text()"s
      ],
      rules: [
        ~x".//rule"l,
        id: ~x"./@id"f,
        value: ~x"./text()"s
      ],
      suppressions: ~x".//suppression/text()"ls
    )
    |> Map.new(fn segmentation ->
      type =
        segmentation.type
        |> Macro.underscore()
        |> String.replace("__", "_")
        |> String.to_atom()

      {type,
       %{
         rules: segmentation.rules,
         variables: segmentation.variables,
         suppressions: segmentation.suppressions
       }}
    end)
  end
end
