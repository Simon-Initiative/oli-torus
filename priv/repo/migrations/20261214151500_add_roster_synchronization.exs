defmodule Oli.Repo.Migrations.AddRosterSynchronization do
  use Ecto.Migration

  def up do
    alter table(:enrollments) do
      add :managed_by, :string, null: false, default: "unclassified"
      add :lms_membership_status, :string, null: false, default: "unknown"
    end

    alter table(:sections) do
      add :roster_authority, :map
      add :roster_version, :bigint, null: false, default: 0
    end

    create constraint(:enrollments, :enrollments_managed_by_check,
             validate: false,
             check: "managed_by IN ('unclassified','lms','torus')"
           )

    create constraint(:enrollments, :enrollments_membership_check,
             validate: false,
             check: "lms_membership_status IN ('unknown','active','inactive')"
           )

    create table(:lms_identities) do
      add :registration_id, references(:lti_1p3_registrations, on_delete: :delete_all),
        null: false

      add :subject, :string, null: false
      add :user_id, references(:users, on_delete: :delete_all), null: false
    end

    create unique_index(:lms_identities, [:registration_id, :subject])
    create unique_index(:lms_identities, [:user_id, :registration_id])

    create table(:roster_sync_runs) do
      add :section_id, references(:sections, on_delete: :delete_all), null: false
      add :requester, :map, null: false
      add :approver, :map
      add :binding, :string, null: false
      add :status, :string, null: false
      add :step, :string, null: false
      add :fence, :integer, null: false, default: 0
      add :attempt, :integer, null: false, default: 0
      add :version, :bigint
      add :snapshot_hash, :string
      add :preview_ref, :string
      add :reason, :string
      add :pages, :integer, null: false, default: 0
      add :retrieved, :integer, null: false, default: 0
      add :counts, :map, null: false, default: %{}
      add :started_at, :utc_datetime_usec
      add :expires_at, :utc_datetime_usec
      add :retry_at, :utc_datetime_usec
      add :finished_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec)
    end

    create unique_index(:roster_sync_runs, [:section_id],
             where: "status IN ('queued','running','awaiting_confirmation')",
             name: :roster_sync_one_open
           )

    create index(:roster_sync_runs, [:section_id, :inserted_at, :id])

    create table(:roster_sync_members, primary_key: false) do
      add :run_id, references(:roster_sync_runs, on_delete: :delete_all), primary_key: true
      add :subject, :string, primary_key: true
      add :status, :string, null: false
      add :roles, {:array, :string}, null: false
      add :name, :string
    end

    create table(:enrollment_transitions) do
      add :enrollment_id, references(:enrollments, on_delete: :delete_all), null: false
      add :run_id, references(:roster_sync_runs)
      add :mechanism, :string, null: false
      add :actor, :map
      add :outcome, :string, null: false
      add :reason, :string, null: false
      add :before, :map
      add :after, :map, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:enrollment_transitions, [:run_id, :enrollment_id])
    create index(:enrollment_transitions, [:enrollment_id, :inserted_at])

    execute """
    CREATE FUNCTION section_role_mapping_version() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN
      NEW.roster_version := OLD.roster_version + 1;
      RETURN NEW;
    END $$
    """

    execute """
    CREATE TRIGGER section_role_mapping_version BEFORE UPDATE OF uses_facilitator ON sections
    FOR EACH ROW WHEN (OLD.uses_facilitator IS DISTINCT FROM NEW.uses_facilitator)
    EXECUTE FUNCTION section_role_mapping_version()
    """

    # Transition tables cover Ecto and bulk SQL alike. One statement touches a
    # section once, even when it replaces thousands of enrollment or role rows.
    for {table, operation, affected} <- version_triggers() do
      name = "#{table}_roster_#{operation}"

      execute """
      CREATE FUNCTION #{name}() RETURNS trigger LANGUAGE plpgsql AS $$
      BEGIN
        UPDATE sections SET roster_version = roster_version + 1
        WHERE id IN (#{affected});
        RETURN NULL;
      END $$
      """

      refs =
        case operation do
          "insert" -> "NEW TABLE AS added"
          "delete" -> "OLD TABLE AS removed"
          "update" -> "OLD TABLE AS removed NEW TABLE AS added"
        end

      execute "CREATE TRIGGER #{name} AFTER #{operation} ON #{table} REFERENCING #{refs} FOR EACH STATEMENT EXECUTE FUNCTION #{name}()"
    end
  end

  def down do
    # Old binaries cannot interpret withdrawn memberships. Require explicit
    # compensation before allowing a rollback to discard the transition ledger.
    execute """
    DO $$ BEGIN
      IF EXISTS (SELECT 1 FROM enrollments WHERE status = 'unenrolled') THEN
        RAISE EXCEPTION 'Reconcile withdrawn enrollments before rolling back roster synchronization';
      END IF;
    END $$
    """

    execute "DROP TRIGGER section_role_mapping_version ON sections"
    execute "DROP FUNCTION section_role_mapping_version()"

    for {table, operation, _} <- version_triggers() do
      name = "#{table}_roster_#{operation}"
      execute "DROP TRIGGER #{name} ON #{table}"
      execute "DROP FUNCTION #{name}()"
    end

    drop table(:enrollment_transitions)
    drop table(:roster_sync_members)
    drop table(:roster_sync_runs)
    drop table(:lms_identities)

    alter table(:sections) do
      remove :roster_version
      remove :roster_authority
    end

    alter table(:enrollments) do
      remove :managed_by
      remove :lms_membership_status
    end
  end

  defp version_triggers do
    [
      {"enrollments", "insert", "SELECT section_id FROM added"},
      {"enrollments", "delete", "SELECT section_id FROM removed"},
      {"enrollments", "update",
       """
       SELECT a.section_id FROM added a JOIN removed r USING (id)
       WHERE (a.status,a.managed_by,a.lms_membership_status,a.role_overridden)
         IS DISTINCT FROM (r.status,r.managed_by,r.lms_membership_status,r.role_overridden)
       """},
      {"enrollments_context_roles", "insert",
       "SELECT e.section_id FROM enrollments e JOIN added a ON e.id = a.enrollment_id"},
      {"enrollments_context_roles", "delete",
       "SELECT e.section_id FROM enrollments e JOIN removed r ON e.id = r.enrollment_id"}
    ]
  end
end
