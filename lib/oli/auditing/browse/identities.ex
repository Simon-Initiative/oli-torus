defmodule Oli.Auditing.Browse.Identities do
  @moduledoc """
  Resolves Audit Log search text to the current accounts, projects, and sections it names.

  Text search matches the text stored with each event (snapshots and reference labels), and
  also the events of the records this module returns. That keeps three searches working:
  migrated rows that store no identity, events whose section or project title is not part of
  their stored text, and accounts renamed after their events.

  Each kind returns at most 200 IDs, in no particular order; the Audit Log resolves a search
  once and reuses the IDs for its rows, its count, and every page, so they stay consistent.
  `capped` lists the kinds where more than 200 matched, so the page can say its results may be
  incomplete; each query reads one row past the limit to tell. The queries have no
  `ORDER BY`: ordering would let PostgreSQL walk the primary key and compute `to_tsvector` on
  every row until 200 match, which is the slow path for a rare name in a large table. Instead
  they read the matches through these indexes:

    * users by name: `users_name_trgm_idx` (`to_tsvector('english', name)`);
    * projects and sections by title: `projects_title_trgm_idx` and `sections_title_trgm_idx`;
    * projects and sections by exact slug: their unique slug indexes.

  The `english` configuration is the one these indexes were built with. It stems words, so a
  partly typed word can stem differently from the whole word: `universit` does not match
  "University", while `univers` and `university` do. The event's own stored text still
  matches, since it uses `simple`; matching names with `simple` would need new indexes.

  Users by email run only for a one-word search that contains `@`, and scan `users` (there is no general
  email index); authors are a small table and match name or email by word prefix.

  An email or a slug alone is a whole search: these two shortcuts run only for a one-word
  search. With more words, every word must match, as everywhere else, so
  `admin@t thermodynamics` does not list all of an account's events.

  Emails also match by plain prefix (`LIKE 'token%'`), for users and authors. Word prefix is
  not enough while an email is being typed: PostgreSQL reads `admin@t` as the words `admin`
  and `t`, not as the start of the stored lexeme `admin@test.com`, until the text looks like
  a whole email (`admin@test.co`).
  """

  import Ecto.Query, warn: false

  alias Oli.Accounts.{Author, User}
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.Sections.Section
  alias Oli.Repo

  @limit 200
  # One row past the limit tells whether more matched.
  @fetch @limit + 1

  @type kind :: :users | :authors | :projects | :sections

  @type t :: %{
          users: [pos_integer()],
          authors: [pos_integer()],
          projects: [pos_integer()],
          sections: [pos_integer()],
          capped: [kind()]
        }

  @doc "The most IDs `resolve/2` returns for each kind."
  @spec limit() :: pos_integer()
  def limit, do: @limit

  @doc """
  Returns the IDs of the accounts, projects, and sections matching `tokens` (from
  `Oli.Auditing.Browse.TextQuery.tokens/1`) and their prefix `tsquery`, and in `capped` the
  kinds where some match was left out.
  """
  @spec resolve([String.t()], String.t()) :: t()
  def resolve(tokens, tsquery) when is_list(tokens) and is_binary(tsquery) do
    matches = [
      users: [users_by_name(tsquery), by_email(User, tokens)],
      authors: [authors(tsquery), by_email(Author, tokens)],
      projects: [by_title_or_slug(Project, tsquery, tokens)],
      sections: [by_title_or_slug(Section, tsquery, tokens)]
    ]

    capped = for {kind, results} <- matches, Enum.any?(results, &(length(&1) > @limit)), do: kind

    matches
    |> Map.new(fn {kind, results} ->
      {kind, results |> Enum.flat_map(&Enum.take(&1, @limit)) |> Enum.uniq()}
    end)
    |> Map.put(:capped, capped)
  end

  defp users_by_name(tsquery) do
    from(u in User,
      where: fragment("to_tsvector('english', ?) @@ to_tsquery('english', ?)", u.name, ^tsquery),
      limit: @fetch,
      select: u.id
    )
    |> Repo.all()
  end

  defp by_email(schema, [token]) do
    case String.contains?(token, "@") do
      false ->
        []

      true ->
        from(r in schema,
          where: fragment("lower(?) LIKE ?", r.email, ^(escape_like(token) <> "%")),
          limit: @fetch,
          select: r.id
        )
        |> Repo.all()
    end
  end

  defp by_email(_schema, _tokens), do: []

  defp authors(tsquery) do
    from(a in Author,
      where:
        fragment(
          "to_tsvector('simple', coalesce(?, '') || ' ' || coalesce(?, '')) @@ to_tsquery('simple', ?)",
          a.name,
          a.email,
          ^tsquery
        ),
      limit: @fetch,
      select: a.id
    )
    |> Repo.all()
  end

  defp by_title_or_slug(schema, tsquery, tokens) do
    by_title =
      from(r in schema,
        where:
          fragment("to_tsvector('english', ?) @@ to_tsquery('english', ?)", r.title, ^tsquery),
        limit: @fetch,
        select: r.id
      )

    # A union's first query lends its LIMIT to the whole union, so the title match is wrapped
    # to keep its own and stop at 201 matches.
    query =
      case tokens do
        [token] ->
          union(
            from(t in subquery(by_title), select: t.id),
            ^from(r in schema, where: r.slug == ^token, select: r.id)
          )

        _tokens ->
          by_title
      end

    from(r in subquery(query), limit: @fetch, select: r.id)
    |> Repo.all()
  end

  defp escape_like(value), do: String.replace(value, ~r/([\\%_])/, "\\\\\\1")
end
