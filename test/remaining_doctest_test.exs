defmodule Unicode.String.RemainingDoctestTest do
  use ExUnit.Case, async: true

  doctest Unicode.String.Dictionary
  doctest Unicode.String.DictionaryBreak
  doctest Unicode.String.Case.Mapping
  doctest Unicode.String.Case.Folding
  doctest Unicode.String.Case.Mapping.Greek
  doctest Unicode.String.Nif
  doctest Unicode.String.Dfa.Grapheme
  doctest Unicode.String.Dfa.Word
  doctest Unicode.String.Dfa.Line
  doctest Unicode.String.Dfa.Sentence
end
