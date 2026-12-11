defmodule Oli.Auditing.Browse.TextQuery do
  @moduledoc """
  Turns Audit Log search input into a prefix `tsquery` that PostgreSQL always accepts.

  Each whitespace-separated token keeps only letters, digits, and `@ . _ -`; tokens without a
  letter or digit are dropped, and at most 8 remain. They are joined as `token:*` with `&`,
  so every token must match the start of a word. Removing the `tsquery` operators
  (`& | ! ( ) : * < > '` and backslashes) is what makes malformed input such as `foo(` or
  `a <->` safe; `to_tsquery` would raise on it.

  An email stays one token, and PostgreSQL's parser reads it as one lexeme, so
  `jane@school.edu` matches the stored email. The tokens are lowercased; both text search
  configurations used for search (`simple` and `english`) lowercase too.
  """

  @max_tokens 8
  @max_length 200

  @doc """
  Parses search input into a `tsquery` string, or `:empty` when nothing searchable remains.

      iex> Oli.Auditing.Browse.TextQuery.parse("Jane  jane@School.edu")
      {:ok, "jane:* & jane@school.edu:*"}

      iex> Oli.Auditing.Browse.TextQuery.parse("(&!)")
      :empty
  """
  @spec parse(String.t() | nil) :: {:ok, String.t()} | :empty
  def parse(input) do
    case terms(input) do
      {:ok, tsquery, _tokens} -> {:ok, tsquery}
      :empty -> :empty
    end
  end

  @doc """
  Parses search input once into its `tsquery` and its tokens, for callers that need both.

      iex> Oli.Auditing.Browse.TextQuery.terms("Jane  jane@School.edu")
      {:ok, "jane:* & jane@school.edu:*", ["jane", "jane@school.edu"]}
  """
  @spec terms(String.t() | nil) :: {:ok, String.t(), [String.t()]} | :empty
  def terms(input) when is_binary(input) do
    case tokens(input) do
      [] -> :empty
      tokens -> {:ok, Enum.map_join(tokens, " & ", &(&1 <> ":*")), tokens}
    end
  end

  def terms(_input), do: :empty

  @doc """
  Returns the searchable tokens of the input, lowercased, in order, without duplicates.

  Characters other than letters, digits, and `@ . _ -` separate words, as they do when
  PostgreSQL parses the stored text, so `O'Brien` searches for `o` and `brien`.

      iex> Oli.Auditing.Browse.TextQuery.tokens("Intro-Bio  (fall) intro-bio")
      ["intro-bio", "fall"]
  """
  @spec tokens(String.t()) :: [String.t()]
  def tokens(input) when is_binary(input) do
    input
    |> String.slice(0, @max_length)
    |> String.downcase()
    |> String.replace(~r/[^\p{L}\p{N}@._-]/u, " ")
    |> String.split()
    |> Enum.filter(&String.match?(&1, ~r/[\p{L}\p{N}]/u))
    |> Enum.uniq()
    |> Enum.take(@max_tokens)
  end
end
