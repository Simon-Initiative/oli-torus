defmodule OliWeb.Api.GlobalStateControllerTest do
  use OliWeb.ConnCase

  import Ecto.Query

  alias Oli.Accounts.User
  alias Oli.Repo
  alias Oli.Seeder

  defp again(conn, user) do
    recycle(conn)
    |> log_in_user(user)
  end

  describe "global extrinsic endpoints" do
    setup [:setup_session]

    test "can read and update", %{
      conn: conn,
      user: user
    } do
      conn = get(conn, Routes.global_state_path(conn, :read))

      assert keys = json_response(conn, 200)
      assert Enum.empty?(keys)

      conn = again(conn, user)

      conn =
        put(conn, Routes.global_state_path(conn, :upsert), %{
          "one" => "1",
          "two" => 2,
          "three" => 3
        })

      assert _ = json_response(conn, 200)

      conn = again(conn, user)
      conn = get(conn, Routes.global_state_path(conn, :read))

      assert keys = json_response(conn, 200)
      assert length(Map.keys(keys)) == 3

      assert Map.get(keys, "one") == "1"
      assert Map.get(keys, "two") == 2
      assert Map.get(keys, "three") == 3

      conn = again(conn, user)

      conn =
        delete(
          conn,
          Routes.global_state_path(conn, :delete) <> "?keys[]=two&keys[]=three"
        )

      assert _ = json_response(conn, 200)

      conn = again(conn, user)
      conn = get(conn, Routes.global_state_path(conn, :read))

      assert keys = json_response(conn, 200)
      assert length(Map.keys(keys)) == 1

      assert Map.get(keys, "one") == "1"
    end
  end

  describe "global extrinsic endpoints for a user whose state is NULL" do
    setup [:setup_session, :nullify_user_state]

    test "reading ever-app keys on adaptive page load returns an empty map", %{conn: conn} do
      conn = get(conn, Routes.global_state_path(conn, :read) <> "?keys[]=notepad_app")

      assert json_response(conn, 200) == %{}
    end

    test "reading all keys returns an empty map", %{conn: conn} do
      conn = get(conn, Routes.global_state_path(conn, :read))

      assert json_response(conn, 200) == %{}
    end

    test "upserting keys stores them", %{conn: conn, user: user} do
      conn = put(conn, Routes.global_state_path(conn, :upsert), %{"one" => "1"})

      assert json_response(conn, 200)
      assert Repo.get!(User, user.id).state == %{"one" => "1"}
    end

    test "deleting keys succeeds", %{conn: conn} do
      conn = delete(conn, Routes.global_state_path(conn, :delete) <> "?keys[]=one")

      assert json_response(conn, 200)
    end
  end

  defp nullify_user_state(%{user: user}) do
    {1, _} =
      User
      |> where([u], u.id == ^user.id)
      |> Repo.update_all(set: [state: nil])

    :ok
  end

  defp setup_session(%{conn: conn}) do
    user = user_fixture()
    user2 = user_fixture()

    map = Seeder.base_project_with_resource2()

    section =
      section_fixture(%{
        context_id: "some-context-id",
        base_project_id: map.project.id,
        institution_id: map.institution.id,
        open_and_free: false
      })

    Oli.Lti.TestHelpers.all_default_claims()
    |> put_in(["https://purl.imsglobal.org/spec/lti/claim/context", "id"], section.slug)
    |> cache_lti_params(user.id)

    conn =
      Plug.Test.init_test_session(conn, lti_session: nil)
      |> log_in_author(map.author)
      |> log_in_user(user)

    {:ok,
     conn: conn,
     map: map,
     author: map.author,
     institution: map.institution,
     user: user,
     user2: user2,
     project: map.project,
     publication: map.publication,
     section: section}
  end
end
