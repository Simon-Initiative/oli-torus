defmodule Oli.Accounts.PreviewUsersConcurrencyTest do
  # Runs outside the SQL sandbox so each task uses its own database connection and
  # transaction, exercising the real row locking and the partial unique index.
  use ExUnit.Case, async: false

  import Ecto.Query
  import Oli.Factory
  import Oli.TestHelpers, only: [assert_audited: 2]

  alias Oli.Accounts
  alias Oli.Accounts.{Author, PreviewUsers, User}
  alias Oli.Auditing.{Context, LogEvent}
  alias Oli.Delivery.Sections.Section
  alias Oli.Repo

  setup do
    author = unboxed(fn -> insert(:author) end)

    on_exit(fn ->
      unboxed(fn ->
        # Resets record `preview_user_reset` outside the sandbox; the audit log only allows
        # this cleanup with the mutation setting on.
        Repo.transaction(fn ->
          Repo.query!("SET LOCAL oli.audit_log_allow_mutation = 'on'")
          Repo.delete_all(from e in LogEvent, where: e.affected_author_id == ^author.id)
        end)

        Repo.delete_all(from u in User, where: u.preview_owner_author_id == ^author.id)
        Repo.delete_all(from a in Author, where: a.id == ^author.id)
      end)
    end)

    %{author: author}
  end

  test "concurrent first-use resolves yield a single current preview user", %{author: author} do
    results =
      1..10
      |> Enum.map(fn _ ->
        Task.async(fn -> unboxed(fn -> PreviewUsers.resolve_preview_user(author) end) end)
      end)
      |> Task.await_many(10_000)

    user_ids = for {:ok, user} <- results, uniq: true, do: user.id

    assert length(results) == 10
    assert Enum.all?(results, &match?({:ok, _}, &1))
    assert [_single_id] = user_ids
    assert unboxed(fn -> current_count(author) end) == 1
  end

  test "concurrent first enrollments create one enrollment event", %{author: author} do
    {section, project, institution} =
      unboxed(fn ->
        institution = insert(:institution)
        project = insert(:project, authors: [], family: nil, attributes: nil)

        section =
          Repo.insert!(%Section{
            title: "Concurrent preview",
            slug: "concurrent-preview-#{author.id}",
            base_project_id: project.id,
            institution_id: institution.id
          })

        {section, project, institution}
      end)

    on_exit(fn ->
      unboxed(fn ->
        Repo.transaction(fn ->
          Repo.query!("SET LOCAL oli.audit_log_allow_mutation = 'on'")
          Repo.delete_all(from e in LogEvent, where: e.section_id == ^section.id)
        end)

        Repo.delete!(section)
        Repo.delete!(project)
        Repo.delete!(project.publisher)
        Repo.delete!(institution)
      end)
    end)

    results =
      1..10
      |> Enum.map(fn _ ->
        Task.async(fn ->
          unboxed(fn -> PreviewUsers.enroll_preview_user(ui(author), author, section) end)
        end)
      end)
      |> Task.await_many(10_000)

    [{:ok, user} | _] = results
    assert Enum.all?(results, &match?({:ok, %{id: id}} when id == user.id, &1))

    unboxed(fn ->
      assert_audited(:enrollment_changed,
        actor: author,
        section_id: section.id,
        affected_user_id: user.id,
        source: :ui
      )
    end)
  end

  test "concurrent resolves and resets leave exactly one current preview user", %{
    author: author
  } do
    operations =
      for i <- 1..10 do
        case rem(i, 2) do
          0 -> &Accounts.Audited.reset_preview_user(ui(&1), &1)
          1 -> &PreviewUsers.resolve_preview_user/1
        end
      end

    results =
      operations
      |> Enum.map(fn op -> Task.async(fn -> unboxed(fn -> op.(author) end) end) end)
      |> Task.await_many(10_000)

    assert Enum.all?(results, &match?({:ok, _}, &1))

    unboxed(fn ->
      assert current_count(author) == 1

      superseded =
        Repo.aggregate(
          from(u in User,
            where: u.preview_owner_author_id == ^author.id and not is_nil(u.preview_superseded_at)
          ),
          :count
        )

      total =
        Repo.aggregate(from(u in User, where: u.preview_owner_author_id == ^author.id), :count)

      assert total == superseded + 1
      assert superseded in 4..5
    end)
  end

  defp current_count(author) do
    Repo.aggregate(
      from(u in User,
        where:
          u.is_preview and u.preview_owner_author_id == ^author.id and
            is_nil(u.preview_superseded_at)
      ),
      :count
    )
  end

  defp ui(author), do: Context.for_actor(author, source: :ui)

  defp unboxed(fun), do: Ecto.Adapters.SQL.Sandbox.unboxed_run(Repo, fun)
end
