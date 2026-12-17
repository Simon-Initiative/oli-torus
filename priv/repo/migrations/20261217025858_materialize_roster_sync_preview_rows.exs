defmodule Oli.Repo.Migrations.MaterializeRosterSyncPreviewRows do
  use Ecto.Migration

  def up do
    create table(:roster_sync_preview_rows, primary_key: false) do
      add :run_id, references(:roster_sync_runs, on_delete: :delete_all), primary_key: true
      add :id, :integer, primary_key: true
      add :preview_ref, :text, null: false
      add :subject, :text
      add :user_id, :bigint
      add :enrollment_id, :bigint
      add :name, :text
      add :outcome, :text, null: false
      add :reason, :text
      add :before, :map
      add :after, :map
      add :unmapped, :boolean, null: false
    end

    create index(:roster_sync_preview_rows, [:run_id, :outcome, :id])
  end

  def down do
    drop table(:roster_sync_preview_rows)
  end
end
