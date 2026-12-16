defmodule Oli.Repo.Migrations.AddJobGenerationToRosterSyncRuns do
  use Ecto.Migration

  def up do
    alter table(:roster_sync_runs) do
      add :job_generation, :integer, null: false, default: 0
    end
  end

  def down do
    alter table(:roster_sync_runs) do
      remove :job_generation
    end
  end
end
