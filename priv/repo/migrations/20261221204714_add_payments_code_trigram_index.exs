defmodule Oli.Repo.Migrations.AddPaymentsCodeTrigramIndex do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  # Payment code searches look for text anywhere in a code's Crockford form
  # (Oli.Delivery.Paywall.PaymentCodeBatches). A trigram index on that form lets a search of three
  # or more characters read only candidate codes. pg_trgm comes from earlier migrations.
  def up do
    create index(:payments, ["crockford_base32_encode(code) gin_trgm_ops"],
             name: :payments_code_trgm_index,
             using: "GIN",
             where: "code IS NOT NULL",
             concurrently: true
           )
  end

  def down do
    drop index(:payments, ["crockford_base32_encode(code) gin_trgm_ops"],
           name: :payments_code_trgm_index,
           concurrently: true
         )
  end
end
