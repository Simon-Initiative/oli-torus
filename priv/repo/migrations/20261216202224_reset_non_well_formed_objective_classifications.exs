defmodule Oli.Repo.Migrations.ResetNonWellFormedObjectiveClassifications do
  use Ecto.Migration

  def up do
    execute("SET LOCAL lock_timeout = '5s'")

    create table(:lo_well_formed_reset_projects, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all), primary_key: true
    end

    # Keep the IDs needed for rollback, including projects that are later reclassified.
    execute("""
    WITH reset_projects AS (
      UPDATE projects
      SET lo_well_formed = NULL
      WHERE lo_well_formed IS FALSE
      RETURNING id
    )
    INSERT INTO lo_well_formed_reset_projects (project_id)
    SELECT id FROM reset_projects
    """)
  end

  def down do
    execute("SET LOCAL lock_timeout = '5s'")

    execute("""
    UPDATE projects AS project
    SET lo_well_formed = FALSE
    FROM lo_well_formed_reset_projects AS reset
    WHERE project.id = reset.project_id
    """)

    drop table(:lo_well_formed_reset_projects)
  end
end
