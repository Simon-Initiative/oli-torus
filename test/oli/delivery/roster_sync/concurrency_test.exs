defmodule Oli.Delivery.RosterSync.ConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query
  import Oli.Factory
  alias Ecto.Adapters.SQL.Sandbox
  alias Oli.Delivery.RosterSync
  alias Oli.Repo

  test "two independent database connections share one open run and retrieval job" do
    url = "https://lms.example.edu/members"

    {section, admin, deployment} =
      Sandbox.unboxed_run(Repo, fn ->
        deployment = insert(:lti_deployment)

        section =
          Repo.insert!(%Oli.Delivery.Sections.Section{
            slug: UUID.uuid4(),
            context_id: UUID.uuid4(),
            type: :enrollable,
            institution_id: deployment.institution_id,
            lti_1p3_deployment_id: deployment.id,
            nrps_enabled: true,
            nrps_context_memberships_url: url
          })

        admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().system_admin)
        {section, admin, deployment}
      end)

    old = Application.fetch_env!(:oli, :roster_sync_scopes)

    policy = %{
      "mode" => "apply",
      "endpoint" => url,
      "deployment_id" => section.lti_1p3_deployment_id,
      "context_id" => section.context_id
    }

    Application.put_env(:oli, :roster_sync_scopes, Map.put(old, to_string(section.id), policy))

    on_exit(fn ->
      Application.put_env(:oli, :roster_sync_scopes, old)

      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(
          from j in Oban.Job,
            where:
              j.worker == "Oli.Delivery.RosterSync.Worker" and
                fragment("?->>'section_id' = ?", j.args, ^to_string(section.id))
        )

        Repo.delete_all(from event in Oli.Auditing.LogEvent, where: event.author_id == ^admin.id)

        Enum.each(
          [section, deployment, deployment.registration, deployment.institution, admin],
          &Repo.delete!/1
        )
      end)
    end)

    parent = self()

    first =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          Repo.transact(fn ->
            {:ok, run} = RosterSync.request(admin, section.id)
            send(parent, :queued)

            receive do
              :commit -> {:ok, run.id}
            after
              5_000 -> flunk("request never committed")
            end
          end)
        end)
      end)

    assert_receive :queued, 5_000

    second =
      Task.async(fn ->
        Sandbox.unboxed_run(Repo, fn ->
          send(parent, :requesting)
          RosterSync.request(admin, section.id)
        end)
      end)

    assert_receive :requesting, 5_000
    assert Task.yield(second, 50) == nil
    send(first.pid, :commit)
    assert {:ok, id} = Task.await(first)
    assert {:ok, %{id: ^id}} = Task.await(second)

    Sandbox.unboxed_run(Repo, fn ->
      assert Repo.aggregate(
               from(j in Oban.Job,
                 where:
                   j.worker == "Oli.Delivery.RosterSync.Worker" and
                     fragment("?->>'section_id' = ?", j.args, ^to_string(section.id))
               ),
               :count
             ) == 1
    end)
  end
end
