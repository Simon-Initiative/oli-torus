defmodule OliWeb.Admin.AuditLog.SearchMarks do
  @moduledoc """
  Marks the search words in the text the Audit Log shows, so a row says why it matched.

  The words are the search tokens (`Oli.Auditing.Browse.TextQuery.tokens/1`), marked one by
  one, case-insensitively, where a word starts, as the database matches them. The search
  runs in the database and this only reads the shown text, so a row may show no mark: it
  matched a slug, or a value only the details show.

  Each part is escaped with `Phoenix.HTML.html_escape/1` before a mark wraps it, and no
  whitespace goes between parts, so the words read as they were. The mark uses the shared
  `search-highlight` class.
  """

  use Phoenix.Component

  alias Oli.Auditing.Browse.TextQuery

  @doc """
  Returns the regex that finds the tokens of `text_search` at the start of a word, or `nil`
  when there is nothing to mark. Longer tokens come first, so the longest match wins.
  """
  @spec regex(String.t() | nil) :: Regex.t() | nil
  def regex(text_search) when is_binary(text_search) do
    case TextQuery.tokens(text_search) do
      [] ->
        nil

      tokens ->
        alternatives =
          tokens
          |> Enum.sort_by(&String.length/1, :desc)
          |> Enum.map_join("|", &Regex.escape/1)

        Regex.compile!("(?<![\\p{L}\\p{N}])(?:#{alternatives})", "iu")
    end
  end

  def regex(_text_search), do: nil

  @doc """
  Splits `text` into `{part, marked?}` pairs, in order.

      iex> regex = OliWeb.Admin.AuditLog.SearchMarks.regex("due")
      iex> OliWeb.Admin.AuditLog.SearchMarks.parts("Due date, overdue", regex)
      [{"Due", true}, {" date, overdue", false}]
  """
  @spec parts(String.t(), Regex.t() | nil) :: [{String.t(), boolean()}]
  def parts(text, nil), do: [{text, false}]

  def parts(text, regex) do
    # With the captures included, the parts alternate: unmarked, marked, unmarked, ...
    regex
    |> Regex.split(text, include_captures: true)
    |> Enum.with_index()
    |> Enum.map(fn {part, index} -> {part, rem(index, 2) == 1} end)
    |> Enum.reject(fn {part, _marked?} -> part == "" end)
  end

  attr :text, :string, required: true
  attr :regex, :any, default: nil

  @doc "Renders `text` with the search words marked."
  def marked(assigns) do
    assigns = assign(assigns, :html, html(parts(assigns.text, assigns.regex)))

    ~H"{@html}"
  end

  defp html(parts) do
    {:safe,
     Enum.map(parts, fn
       {part, true} -> [~s(<mark class="search-highlight">), escape(part), "</mark>"]
       {part, false} -> escape(part)
     end)}
  end

  defp escape(text) do
    {:safe, iodata} = Phoenix.HTML.html_escape(text)
    iodata
  end
end
