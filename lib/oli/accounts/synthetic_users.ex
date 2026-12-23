defmodule Oli.Accounts.SyntheticUsers do
  @moduledoc """
  Tells generated users apart from real people.

  Synthetic users are the author preview users (`is_preview`, see `Oli.Accounts.PreviewUsers`)
  and the legacy shared hidden instructors (`hidden`). They use course content like anyone else,
  but they are left out of rosters, user listings, manual grading, course statistics, xAPI and
  experiments.
  """

  import Ecto.Query, warn: false

  alias Oli.Accounts.User

  @doc """
  Query expression that is true when the given `Oli.Accounts.User` binding is a synthetic user.

  `hidden` is nullable. `IS TRUE` keeps real users with no value and, unlike `coalesce`, lets the
  planner use the column statistics.
  """
  defmacro is_synthetic(user) do
    quote do
      unquote(user).is_preview or fragment("? IS TRUE", unquote(user).hidden)
    end
  end

  @doc """
  Leaves out the rows of the given query that belong to synthetic users. The first binding of the
  query must have a `user_id` field.
  """
  @spec exclude_synthetic(Ecto.Queryable.t()) :: Ecto.Query.t()
  def exclude_synthetic(query) do
    from(row in query,
      left_join: u in User,
      on: u.id == row.user_id and is_synthetic(u),
      where: is_nil(u.id)
    )
  end

  @doc """
  Returns true if the given user is synthetic.
  """
  @spec synthetic?(User.t() | nil) :: boolean()
  def synthetic?(%User{is_preview: is_preview, hidden: hidden}),
    do: is_preview == true or hidden == true

  def synthetic?(_user), do: false
end
