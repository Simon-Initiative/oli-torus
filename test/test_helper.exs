Application.ensure_all_started(:ex_machina)

# ExUnit keeps only the last exclude list it is given, so every exclusion goes in one list.
python_exclude =
  case Oli.PythonRunner.available?() do
    true -> []
    false -> [:skip_if_no_python]
  end

# PostgreSQL 12 cannot create BEFORE row triggers on a partitioned table.
%{rows: [[server_version]]} = Oli.Repo.query!("SHOW server_version_num")

postgres_exclude =
  case String.to_integer(server_version) >= 130_000 do
    true -> []
    false -> [:requires_postgres_13]
  end

ExUnit.start(exclude: [:skip, :nightly] ++ python_exclude ++ postgres_exclude, capture_log: true)

# Audit events need a partition for every inserted_at a test can produce, regardless of when the
# test database was migrated.
{:ok, _} = Oli.Auditing.Partitions.ensure_through(Date.shift(Date.utc_today(), year: 2))

Ecto.Adapters.SQL.Sandbox.mode(Oli.Repo, :manual)
