defmodule Oli.Delivery.RosterSync.Maintenance do
  @moduledoc "Expires unattended previews and releases abandoned roster run slots."
  use Oban.Worker, queue: :default
  import Ecto.Query
  alias Oli.Delivery.RosterSync
  alias Oli.Delivery.RosterSync.{Run, Worker}
  alias Oli.Repo

  @impl true
  def perform(_) do
    now = DateTime.utc_now()
    abandoned = DateTime.add(now, -600)

    {:ok, closed} =
      Repo.transact(fn ->
        rows =
          Repo.all(
            from r in Run,
              where:
                (r.status == :awaiting_confirmation and r.expires_at <= ^now) or
                  (r.status in [:queued, :running] and r.updated_at < ^abandoned),
              limit: 100,
              lock: "FOR UPDATE SKIP LOCKED"
          )

        {:ok,
         Enum.map(rows, fn r ->
           cond do
             r.expires_at && DateTime.compare(r.expires_at, now) != :gt ->
               Worker.fail!(r, "preview_expired")

             DateTime.diff(now, r.inserted_at) >= 1800 or r.attempt >= 4 ->
               Worker.fail!(r, "job_abandoned")

             true ->
               # Always retrieve a fresh preview after an abandoned operation.
               # Resetting status/ref fences any delayed worker before it can write.
               RosterSync.refresh!(r)
           end
         end)}
      end)

    Enum.each(closed, &RosterSync.notify/1)
    # Referenced run headers remain available for the lifetime of their audit entries.
    cutoff = DateTime.add(now, -365, :day)

    Repo.delete_all(
      from r in Run,
        as: :run,
        where:
          r.finished_at < ^cutoff and
            not exists(
              from t in "enrollment_transitions", where: t.run_id == parent_as(:run).id, select: 1
            )
    )

    :ok
  end
end
