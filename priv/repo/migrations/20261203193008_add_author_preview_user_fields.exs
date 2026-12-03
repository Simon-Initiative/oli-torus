defmodule Oli.Repo.Migrations.AddAuthorPreviewUserFields do
  use Ecto.Migration

  # Constraints are added as NOT VALID so this migration does not scan `users` while holding
  # its exclusive lock; they still apply to new and updated rows. Existing rows are validated
  # and the indexes are built concurrently in the follow-up migration.

  def up do
    alter table(:users) do
      add :is_preview, :boolean, null: false, default: false
      add :preview_owner_author_id, references(:authors, on_delete: :nilify_all, validate: false)
      add :preview_superseded_at, :utc_datetime
    end

    # Only preview users can have a preview owner.
    create constraint(:users, :preview_owner_requires_is_preview,
             check: "preview_owner_author_id IS NULL OR is_preview",
             validate: false
           )

    # Preview users are never linked to an author account through author_id.
    create constraint(:users, :preview_user_without_author_link,
             check: "NOT is_preview OR author_id IS NULL",
             validate: false
           )
  end

  def down do
    drop constraint(:users, :preview_user_without_author_link)
    drop constraint(:users, :preview_owner_requires_is_preview)

    alter table(:users) do
      remove :preview_superseded_at
      remove :preview_owner_author_id
      remove :is_preview
    end
  end
end
