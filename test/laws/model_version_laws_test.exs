defmodule Oli.LearningModel.ModelVersionLawsTest do
  use ExUnit.Case, async: true
  use Lynx.Case

  alias Oli.LearningModel.ModelVersion

  laws "model version archive roundtrip" do
    law(decode_encode_roundtrip(version, fallback),
      requires: valid_version(version) and valid_version(fallback),
      expects:
        ModelVersion.decode_archive(ModelVersion.encode(version), fallback) == {:ok, version},
      proof: ~LEAN"""
      simp [«decode_encode_roundtrip:requires/2», «valid_version/1»] at requires
      obtain ⟨validVersion, validFallback⟩ := requires
      have versionCases :
          version = Lynx.Term.atom "naive" ∨ version = Lynx.Term.atom "lkt_aoa" := by
        by_cases isNaive : version = Lynx.Term.atom "naive"
        · exact Or.inl isNaive
        · exact Or.inr (validVersion isNaive)
      have fallbackCases :
          fallback = Lynx.Term.atom "naive" ∨ fallback = Lynx.Term.atom "lkt_aoa" := by
        by_cases isNaive : fallback = Lynx.Term.atom "naive"
        · exact Or.inl isNaive
        · exact Or.inr (validFallback isNaive)
      rcases versionCases with rfl | rfl <;> rcases fallbackCases with rfl | rfl <;>
        simp [«decode_encode_roundtrip:ensures/2»,
          Elixir.Oli.LearningModel.ModelVersion.«encode/1»,
          Elixir.Oli.LearningModel.ModelVersion.«decode_archive/2», Erlang.erlang.«==/2»]
      """
    )
  end

  defp valid_version(version), do: version == :naive or version == :lkt_aoa
end
