defmodule Oli.Delivery.Paywall.PaymentCodeBatchTest do
  use ExUnit.Case, async: true

  alias Oli.Delivery.Paywall.PaymentCodeBatch

  @valid %{name: "Spring", source: :admin, section_id: 1}

  test "name is trimmed, required and at most 255 characters; source is one of four values" do
    assert %{valid?: true, changes: %{name: "Spring codes"}} =
             changeset(%{name: "  Spring codes  "})

    assert errors_on(changeset(%{name: "   "})) == %{name: ["can't be blank"]}
    assert changeset(%{name: String.duplicate("é", 255)}).valid?

    assert %{name: ["should be at most 255 character(s)"]} =
             errors_on(changeset(%{name: String.duplicate("e", 255) <> "́"}))

    for source <- [:admin, :api, :legacy, :system] do
      assert changeset(%{source: source}).valid?
    end

    assert %{source: ["is invalid"]} = errors_on(changeset(%{source: :imported}))
    assert %{section_id: ["can't be blank"]} = errors_on(changeset(%{section_id: nil}))
  end

  defp changeset(attrs),
    do: PaymentCodeBatch.changeset(%PaymentCodeBatch{}, Map.merge(@valid, attrs))

  defp errors_on(changeset) do
    Ecto.Changeset.traverse_errors(changeset, fn {message, opts} ->
      Regex.replace(~r"%{(\w+)}", message, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
  end
end
