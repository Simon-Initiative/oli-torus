defmodule Oli.Repo.Migrations.ValidateAuthorPreviewUserConstraints do
  use Ecto.Migration

  # Builds indexes concurrently and validates constraints without blocking reads or writes
  # on `users`, which requires running outside a transaction.
  #
  # Retrying after a failure: steps that already ran are not rolled back, so every step is
  # idempotent and `mix ecto.migrate` can simply be run again. The only exception is a failed
  # concurrent index build, which leaves an INVALID index that `create_if_not_exists` would
  # skip. Before retrying, find and drop it:
  #
  #     SELECT c.relname FROM pg_index i JOIN pg_class c ON c.oid = i.indexrelid
  #     WHERE i.indrelid = 'users'::regclass AND NOT i.indisvalid;
  #
  #     DROP INDEX CONCURRENTLY <index_name>;
  @disable_ddl_transaction true
  @disable_migration_lock true

  def up do
    # Indexes cover only preview users, so they stay small.
    create_if_not_exists index(:users, [:preview_owner_author_id],
                           where: "preview_owner_author_id IS NOT NULL",
                           concurrently: true
                         )

    # At most one current (not superseded) preview user per author.
    create_if_not_exists unique_index(:users, [:preview_owner_author_id],
                           where:
                             "preview_owner_author_id IS NOT NULL AND preview_superseded_at IS NULL",
                           name: :users_current_preview_user_per_author_index,
                           concurrently: true
                         )

    # Validating an already valid constraint is a no-op, so these are safe to retry.
    execute "ALTER TABLE users VALIDATE CONSTRAINT users_preview_owner_author_id_fkey"
    execute "ALTER TABLE users VALIDATE CONSTRAINT preview_owner_requires_is_preview"
    execute "ALTER TABLE users VALIDATE CONSTRAINT preview_user_without_author_link"
  end

  def down do
    # Validated constraints are dropped by the previous migration's down/0.
    drop_if_exists index(:users, [:preview_owner_author_id],
                     name: :users_current_preview_user_per_author_index,
                     concurrently: true
                   )

    drop_if_exists index(:users, [:preview_owner_author_id], concurrently: true)
  end
end
