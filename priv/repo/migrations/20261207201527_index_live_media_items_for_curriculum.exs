defmodule Oli.Repo.Migrations.IndexLiveMediaItemsForCurriculum do
  use Ecto.Migration

  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # Imported URLs are unrestricted text. Index a fixed-width digest and still compare the URL.
    create index(:media_items, [:project_id, "md5(url)"],
             name: :media_items_live_project_url_index,
             where: "deleted IS FALSE",
             concurrently: true
           )
  end

  def down do
    drop index(:media_items, [:project_id, "md5(url)"],
           name: :media_items_live_project_url_index,
           concurrently: true
         )
  end
end
