defmodule Oli.Delivery.Attempts.Audited.Support do
  @moduledoc false
  # Transactions, event recording, and scope shared by the private modules of
  # `Oli.Delivery.Attempts.Audited`.

  import Ecto.Query, only: [from: 2]

  alias Oli.Auditing
  alias Oli.Auditing.Context
  alias Oli.Delivery.Attempts.Core.ResourceAccess
  alias Oli.Delivery.Sections.Section
  alias Oli.Repo

  @doc "Builds the event from `proposal` and inserts it in the current transaction."
  def record(%Context{} = context, proposal) do
    with {:ok, changeset} <- Auditing.build(context, proposal),
         {:ok, _event} <- Auditing.insert(changeset) do
      :ok
    end
  end

  @doc """
  Builds an event from each of `proposals` and inserts them in one statement in the current
  transaction. Proposals of events that record nothing without changes (`no_op: :skip`) and
  have none are left out.
  """
  def record_many(%Context{} = context, proposals) do
    proposals
    |> Enum.reduce_while({:ok, []}, fn proposal, {:ok, changesets} ->
      case Auditing.build(context, proposal) do
        {:ok, changeset} -> {:cont, {:ok, [changeset | changesets]}}
        {:error, :no_changes} -> {:cont, {:ok, changesets}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, []} -> :ok
      {:ok, changesets} -> changesets |> Enum.reverse() |> Auditing.insert_all()
      error -> error
    end
  end

  @doc "The scope of an event about `resource_id` in `section`."
  def scope(%Section{} = section, resource_id) do
    %{
      section_id: section.id,
      project_id: section.base_project_id,
      institution_id: section.institution_id,
      resource_id: resource_id
    }
    |> Map.reject(fn {_column, value} -> not is_integer(value) end)
  end

  @doc """
  Locks and returns the resource access of `user_id` for `resource_id` in `section`, or
  `:not_found`.
  """
  def lock_access(%Section{id: section_id}, user_id, resource_id) do
    from(access in ResourceAccess,
      where:
        access.section_id == ^section_id and access.user_id == ^user_id and
          access.resource_id == ^resource_id,
      lock: "FOR UPDATE"
    )
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      access -> {:ok, access}
    end
  end

  @doc """
  Runs `fun` (returning `{:ok, result}` or `{:error, reason}`) in a transaction that rolls
  back on error; a caller's transaction is `:nested_transaction`.
  """
  def transaction(fun) do
    case Repo.in_transaction?() do
      true ->
        {:error, :nested_transaction}

      false ->
        Repo.transaction(fn ->
          case fun.() do
            {:ok, result} -> result
            {:error, reason} -> Repo.rollback(reason)
          end
        end)
    end
  end
end
