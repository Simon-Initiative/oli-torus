defmodule Oli.Repo.Migrations.AddAuthorPreviewUserFields do
  use Ecto.Migration

  def up do
    alter table(:users) do
      add :is_preview, :boolean, null: false, default: false
      add :preview_owner_author_id, references(:authors, on_delete: :nilify_all)
      add :preview_superseded_at, :utc_datetime
    end

    create index(:users, [:preview_owner_author_id])

    # At most one current (not superseded) preview user per author.
    create unique_index(:users, [:preview_owner_author_id],
             where: "preview_superseded_at IS NULL",
             name: :users_current_preview_user_per_author_index
           )

    # Only preview users can have a preview owner.
    create constraint(:users, :preview_owner_requires_is_preview,
             check: "preview_owner_author_id IS NULL OR is_preview"
           )
  end

  def down do
    drop constraint(:users, :preview_owner_requires_is_preview)

    drop index(:users, [:preview_owner_author_id],
           name: :users_current_preview_user_per_author_index
         )

    drop index(:users, [:preview_owner_author_id])

    alter table(:users) do
      remove :preview_superseded_at
      remove :preview_owner_author_id
      remove :is_preview
    end
  end
end
