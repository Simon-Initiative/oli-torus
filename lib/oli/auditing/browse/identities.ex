defmodule Oli.Auditing.Browse.Identities do
  @moduledoc """
  Resolves Audit Log search text to the current accounts, projects, and sections it names.

  Text search matches the text stored with each event (snapshots and reference labels), and
  also the events of the records this module returns. That keeps three searches working:
  migrated rows that store no identity, events whose section or project title is not part of
  their stored text, and accounts renamed after their events.

  Each kind returns at most 50 IDs, in no particular order. The queries have no
  `ORDER BY`: ordering would let PostgreSQL walk the primary key and compute `to_tsvector` on
  every row until 50 match, which is the slow path for a rare name in a large table. Instead
  they read the matches through these indexes:

    * users by name: `users_name_trgm_idx` (`to_tsvector('english', name)`);
    * projects and sections by title: `projects_title_trgm_idx` and `sections_title_trgm_idx`;
    * projects and sections by exact slug: their unique slug indexes.

  Users by email run only for tokens that contain `@`, and scan `users` (there is no general
  email index); authors are a small table and match name or email by word prefix.
  """

  import Ecto.Query, warn: false

  alias Oli.Accounts.{Author, User}
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.Sections.Section
  alias Oli.Repo

  @limit 50

  @type t :: %{
          users: [pos_integer()],
          authors: [pos_integer()],
          projects: [pos_integer()],
          sections: [pos_integer()]
        }

  @doc """
  Returns the IDs of the accounts, projects, and sections matching `tokens` (from
  `Oli.Auditing.Browse.TextQuery.tokens/1`) and their prefix `tsquery`.
  """
  @spec resolve([String.t()], String.t()) :: t()
  def resolve(tokens, tsquery) when is_list(tokens) and is_binary(tsquery) do
    %{
      users: Enum.uniq(users_by_name(tsquery) ++ users_by_email(tokens)),
      authors: authors(tsquery),
      projects: by_title_or_slug(Project, tsquery, tokens),
      sections: by_title_or_slug(Section, tsquery, tokens)
    }
  end

  defp users_by_name(tsquery) do
    from(u in User,
      where: fragment("to_tsvector('english', ?) @@ to_tsquery('english', ?)", u.name, ^tsquery),
      limit: @limit,
      select: u.id
    )
    |> Repo.all()
  end

  defp users_by_email(tokens) do
    case Enum.filter(tokens, &String.contains?(&1, "@")) do
      [] ->
        []

      emails ->
        prefixes = Enum.map(emails, &(escape_like(&1) <> "%"))

        from(u in User,
          where: fragment("lower(?) LIKE ANY(?)", u.email, ^prefixes),
          limit: @limit,
          select: u.id
        )
        |> Repo.all()
    end
  end

  defp authors(tsquery) do
    from(a in Author,
      where:
        fragment(
          "to_tsvector('simple', coalesce(?, '') || ' ' || coalesce(?, '')) @@ to_tsquery('simple', ?)",
          a.name,
          a.email,
          ^tsquery
        ),
      limit: @limit,
      select: a.id
    )
    |> Repo.all()
  end

  defp by_title_or_slug(schema, tsquery, tokens) do
    by_title =
      from(r in schema,
        where:
          fragment("to_tsvector('english', ?) @@ to_tsquery('english', ?)", r.title, ^tsquery),
        limit: @limit,
        select: r.id
      )

    by_slug = from(r in schema, where: r.slug in ^tokens, select: r.id)

    from(r in subquery(union(by_title, ^by_slug)), limit: @limit, select: r.id)
    |> Repo.all()
  end

  defp escape_like(value), do: String.replace(value, ~r/([\\%_])/, "\\\\\\1")
end
