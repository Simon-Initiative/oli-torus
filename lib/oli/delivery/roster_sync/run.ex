defmodule Oli.Delivery.RosterSync.Run do
  @moduledoc "Persists roster retrieval, review and application progress for a section."
  use Ecto.Schema

  @open [:queued, :running, :awaiting_confirmation]

  schema "roster_sync_runs" do
    belongs_to :section, Oli.Delivery.Sections.Section
    field :requester, :map
    field :approver, :map
    field :binding, :string
    field :status, Ecto.Enum, values: @open ++ [:failed, :completed], default: :queued
    field :step, Ecto.Enum, values: [:retrieve, :preview, :apply], default: :retrieve
    field :job_generation, :integer, default: 0
    field :fence, :integer, default: 0
    field :attempt, :integer, default: 0
    field :version, :integer
    field :preview_ref, :string
    field :reason, :string
    field :pages, :integer, default: 0
    field :retrieved, :integer, default: 0
    field :counts, :map, default: %{}
    field :started_at, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec
    field :retry_at, :utc_datetime_usec
    field :finished_at, :utc_datetime_usec
    timestamps(type: :utc_datetime_usec)
  end

  @doc "Statuses occupying a section's single open run slot."
  def open_statuses, do: @open
end
