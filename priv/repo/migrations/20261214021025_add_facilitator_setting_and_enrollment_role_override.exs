defmodule Oli.Repo.Migrations.AddFacilitatorSettingAndEnrollmentRoleOverride do
  use Ecto.Migration

  def up do
    alter table(:sections) do
      add :uses_facilitator, :boolean, null: false, default: false
    end

    alter table(:enrollments) do
      add :role_overridden, :boolean, null: false, default: false
    end
  end

  def down do
    alter table(:enrollments) do
      remove :role_overridden
    end

    alter table(:sections) do
      remove :uses_facilitator
    end
  end
end
