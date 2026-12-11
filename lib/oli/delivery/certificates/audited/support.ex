defmodule Oli.Delivery.Certificates.Audited.Support do
  @moduledoc false
  # Transaction and event helpers shared by the commands of `Oli.Delivery.Certificates.Audited`.

  import Ecto.Query, only: [from: 2]

  alias Oli.Auditing
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections.{Certificate, Section}
  alias Oli.Repo

  # Builds and inserts the event of `proposal`; an event that records nothing without changes
  # and has none is left out.
  def record(%Context{} = context, proposal) do
    with {:ok, changeset} <- Auditing.build(context, proposal),
         {:ok, _event} <- Auditing.insert(changeset) do
      :ok
    else
      {:error, :no_changes} -> :ok
      error -> error
    end
  end

  # Runs `fun` in a transaction that rolls back on `{:error, reason}`. Commands never run inside
  # a caller's transaction, so their events are committed with the change and nothing else.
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

  def scope(%Section{} = section) do
    %{
      section_id: section.id,
      project_id: section.base_project_id,
      institution_id: section.institution_id
    }
    |> Map.reject(fn {_column, value} -> not is_integer(value) end)
  end

  # The certificate of the section; the first one if a section has several
  def certificate_of(%Section{} = section) do
    from(c in Certificate, where: c.section_id == ^section.id, order_by: [asc: c.id], limit: 1)
    |> Repo.one()
  end
end
