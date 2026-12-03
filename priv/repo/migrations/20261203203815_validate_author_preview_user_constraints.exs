defmodule Oli.Repo.Migrations.ValidateAuthorPreviewUserConstraints do
  use Ecto.Migration

  # Builds indexes concurrently and validates constraints without blocking reads or writes
  # on `users`, which requires running outside a transaction.
  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # Indexes cover only preview users, so they stay small.
    create index(:users, [:preview_owner_author_id],
             where: "preview_owner_author_id IS NOT NULL",
             concurrently: true
           )

    # At most one current (not superseded) preview user per author.
    create unique_index(:users, [:preview_owner_author_id],
             where: "preview_owner_author_id IS NOT NULL AND preview_superseded_at IS NULL",
             name: :users_current_preview_user_per_author_index,
             concurrently: true
           )

    execute "ALTER TABLE users VALIDATE CONSTRAINT users_preview_owner_author_id_fkey"
    execute "ALTER TABLE users VALIDATE CONSTRAINT preview_owner_requires_is_preview"
    execute "ALTER TABLE users VALIDATE CONSTRAINT preview_user_without_author_link"
  end

  def down do
    # Validated constraints are dropped by the previous migration's down/0.
    drop index(:users, [:preview_owner_author_id],
           name: :users_current_preview_user_per_author_index,
           concurrently: true
         )

    drop index(:users, [:preview_owner_author_id], concurrently: true)
  end
end
