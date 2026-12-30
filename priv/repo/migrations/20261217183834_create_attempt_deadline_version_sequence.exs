defmodule Oli.Repo.Migrations.CreateAttemptDeadlineVersionSequence do
  use Ecto.Migration

  # All Torus nodes share this sequence so clients can ignore deadline updates
  # that arrive out of order for the same attempt. Gaps after rollbacks are harmless.
  def up, do: execute("CREATE SEQUENCE attempt_deadline_version")
  def down, do: execute("DROP SEQUENCE attempt_deadline_version")
end
