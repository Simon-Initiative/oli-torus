defmodule Oli.Delivery.Paywall.PaymentCodeBatch do
  use Ecto.Schema
  import Ecto.Changeset

  @moduledoc """
  A set of payment codes created together for one product (template).

  Every payment that carries a code belongs to exactly one batch. The batch's `section_id` is the
  product that manages its codes; it moves only when a product's codes are transferred to another
  product, and becomes nil if that product is deleted. Batches created before batches existed
  carry `source: :legacy`, the name "Legacy Codes" and no creator or creation time.
  """

  schema "payment_code_batches" do
    field :name, :string
    field :source, Ecto.Enum, values: [:admin, :api, :legacy, :system]
    field :created_at, :utc_datetime
    field :request_id, Ecto.UUID

    belongs_to :section, Oli.Delivery.Sections.Section
    belongs_to :created_by, Oli.Accounts.Author, foreign_key: :created_by_author_id
    has_many :payments, Oli.Delivery.Paywall.Payment

    timestamps(type: :utc_datetime)
  end

  @doc """
  Changeset for a new batch of codes: the name is trimmed, required and at most 255 characters
  (counted as the database counts them); the product is required. `request_id`, when given, is
  the submission id that makes a named creation safe to retry; the database keeps it unique.
  """
  def changeset(batch, attrs) do
    batch
    |> cast(attrs, [:name, :source, :created_at, :section_id, :created_by_author_id, :request_id])
    |> update_change(:name, &String.trim/1)
    |> validate_required([:name, :source, :section_id])
    |> validate_length(:name, max: 255, count: :codepoints)
    |> foreign_key_constraint(:section_id)
    |> foreign_key_constraint(:created_by_author_id)
    |> unique_constraint(:request_id)
  end
end
