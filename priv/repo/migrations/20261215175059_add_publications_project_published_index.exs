defmodule Oli.Repo.Migrations.AddPublicationsProjectPublishedIndex do
  use Ecto.Migration

  # Built concurrently so the publications table is not locked against writes while the
  # index scans it.
  @disable_ddl_transaction true
  @disable_migration_lock true

  @index_name :publications_project_id_published_index

  # Supports finding a project's latest publication (`WHERE project_id = ? AND published IS
  # NOT NULL ORDER BY published DESC`), which Full Course Preview readiness runs repeatedly.
  # Without it the query scans every publication.
  #
  # An interrupted concurrent build leaves an invalid index behind, so `up` drops any
  # leftover first and a rerun rebuilds it.
  def up do
    drop_if_exists index(:publications, [:project_id, :published],
                     name: @index_name,
                     concurrently: true
                   )

    create index(:publications, [:project_id, :published],
             name: @index_name,
             concurrently: true
           )
  end

  def down do
    drop_if_exists index(:publications, [:project_id, :published],
                     name: @index_name,
                     concurrently: true
                   )
  end
end
