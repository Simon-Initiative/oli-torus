defmodule Oli.Repo.Migrations.AddPreviewSectionUniqueIndex do
  use Ecto.Migration

  # Built concurrently so the sections table is not locked against writes while the
  # index scans it.
  @disable_ddl_transaction true
  @disable_migration_lock true

  # A project has at most one active Full Course Preview section. Retired preview
  # sections keep type 'preview' with status 'deleted', so they are not constrained.
  def up do
    create unique_index(:sections, [:base_project_id],
             where: "type = 'preview' AND status = 'active'",
             name: :sections_one_active_preview_per_project,
             concurrently: true
           )
  end

  def down do
    drop index(:sections, [:base_project_id],
           name: :sections_one_active_preview_per_project,
           concurrently: true
         )
  end
end
