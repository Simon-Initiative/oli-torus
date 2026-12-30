defmodule Oli.Repo.Migrations.AddExtendedMinutesToResourceAttempts do
  use Ecto.Migration

  # Minutes an instructor added to this attempt with "Extend time". Postgres stores a constant
  # default in the catalog, so adding the column does not rewrite this large table.
  def up do
    alter table(:resource_attempts) do
      add :extended_minutes, :integer, null: false, default: 0
    end
  end

  def down do
    alter table(:resource_attempts) do
      remove :extended_minutes
    end
  end
end
