defmodule OliWeb.SchedulingControllerTest do
  use OliWeb.ConnCase
  use Oban.Testing, repo: Oli.Repo

  import Oli.Factory

  alias Oli.Seeder
  alias Oli.Delivery.Sections
  alias OliWeb.Common.Utils
  alias OliWeb.Router.Helpers, as: Routes

  defp again(conn, user) do
    recycle(conn)
    |> log_in_user(user)
  end

  describe "scheduling controller tests" do
    setup [:setup_session]

    test "can access and update scheduled resources", %{
      conn: conn,
      map: map
    } do
      user = map.teacher

      conn =
        get(
          conn,
          Routes.scheduling_path(conn, :index, map.section.slug)
        )

      assert %{"result" => "success", "resources" => resources} = json_response(conn, 200)
      assert length(resources) == 3

      # Change the end date for all 3
      updates = Enum.map(resources, fn sr -> Map.put(sr, "end_date", "2024-01-02") end)

      conn =
        again(conn, user)
        |> put(
          Routes.scheduling_path(conn, :update, map.section.slug),
          %{"updates" => updates}
        )

      assert %{"result" => "success", "count" => 3} = json_response(conn, 200)

      conn =
        again(conn, user)
        |> get(Routes.scheduling_path(conn, :index, map.section.slug))

      assert %{"result" => "success", "resources" => resources} = json_response(conn, 200)
      assert length(resources) == 3

      Enum.each(resources, fn sr -> assert sr["end_date"] == "2024-01-02" end)

      # One event per scheduled resource, as the instructor through the API
      events = audit_events(:curriculum_schedule_changed, section_id: map.section.id)
      assert length(events) == 3

      for event <- events do
        assert {event.actor_type, event.user_id, event.source} == {:user, user.id, :api}
        assert event.changes["end_date"]["after"] =~ "2024-01-02"
      end
    end

    test "refuses a schedule that takes time away from a student taking an exam", %{
      conn: conn,
      map: map
    } do
      user = map.teacher
      index = Routes.scheduling_path(conn, :index, map.section.slug)
      update = Routes.scheduling_path(conn, :update, map.section.slug)

      %{"resources" => resources} = conn |> get(index) |> json_response(200)
      [exam, other | _] = Enum.filter(resources, &(&1["resource_type_id"] == 1))
      due = DateTime.utc_now() |> DateTime.add(2, :day) |> DateTime.truncate(:second)

      {:ok, _} =
        Sections.get_section_resource(map.section.id, exam["resource_id"])
        |> put_section_resource_fields(%{
          graded: true,
          scheduling_type: :due_by,
          end_date: due,
          late_submit: :disallow
        })

      Oli.Delivery.DepotCoordinator.clear(
        Oli.Delivery.Sections.SectionResourceDepot.depot_desc(),
        map.section.id
      )

      student = insert(:user, given_name: "Ana", family_name: "Lopez")

      access =
        insert(:resource_access,
          section: map.section,
          user: student,
          resource: Oli.Repo.get!(Oli.Resources.Resource, exam["resource_id"])
        )

      insert(:resource_attempt,
        resource_access: access,
        revision: insert(:revision, graded: true)
      )

      %{"resources" => saved} = conn |> again(user) |> get(index) |> json_response(200)
      find = fn list, id -> Enum.find(list, &(&1["id"] == id)) end

      # The scheduler sends local times
      earlier =
        due
        |> DateTime.add(-1, :day)
        |> DateTime.shift_zone!("America/New_York")
        |> Calendar.strftime("%Y-%m-%d %H:%M:%S")

      updates = [
        Map.put(find.(saved, exam["id"]), "end_date", earlier),
        Map.put(find.(saved, other["id"]), "end_date", "2030-01-02")
      ]

      conn = conn |> again(user) |> put(update, %{"updates" => updates})

      assert %{"result" => "error", "error" => "shortens_in_progress", "exams" => [refused]} =
               json_response(conn, 409)

      assert refused ==
               saved
               |> find.(exam["id"])
               |> Map.take(
                 ~w(id title start_date end_date scheduling_type manually_scheduled removed_from_schedule)
               )
               |> Map.merge(%{"cut_off" => [Utils.name(student)], "marked_late" => []})

      # The whole save is rolled back, the unrelated page included
      %{"resources" => after_save} = conn |> again(user) |> get(index) |> json_response(200)
      assert after_save == saved
    end

    test "can access and clear scheduled resources", %{
      conn: conn,
      map: map
    } do
      user = map.teacher

      # Access the scheduling page for the first time
      conn =
        get(
          conn,
          Routes.scheduling_path(conn, :index, map.section.slug)
        )

      assert %{"result" => "success", "resources" => resources} = json_response(conn, 200)
      assert length(resources) == 3

      # Simulate setting the schedule for all 3 resources (change the start_date and end_date for all 3)
      updates =
        Enum.map(resources, fn sr ->
          Map.merge(sr, %{"start_date" => "2024-01-01", "end_date" => "2024-01-31"})
        end)

      conn =
        again(conn, user)
        |> put(
          Routes.scheduling_path(conn, :update, map.section.slug),
          %{"updates" => updates}
        )

      assert %{"result" => "success", "count" => 3} = json_response(conn, 200)

      # Check that start_date and end_date for all 3 resources are updated
      [sr1, sr2, sr3] = updates
      assert sr1["start_date"] == "2024-01-01"
      assert sr1["end_date"] == "2024-01-31"
      assert sr2["start_date"] == "2024-01-01"
      assert sr2["end_date"] == "2024-01-31"
      assert sr3["start_date"] == "2024-01-01"
      assert sr3["end_date"] == "2024-01-31"

      # Click the clear timelines button
      conn =
        again(conn, user)
        |> delete(Routes.scheduling_path(conn, :clear, map.section.slug))

      assert %{"result" => "success"} = json_response(conn, 200)

      # Access the scheduling page for the second time
      conn =
        again(conn, user)
        |> get(Routes.scheduling_path(conn, :index, map.section.slug))

      assert %{"result" => "success", "resources" => resources} = json_response(conn, 200)

      # Check that start_date and end_date for all 3 resources are nil (schedule is cleared)
      [sr1, sr2, sr3] = resources
      assert sr1["start_date"] == nil
      assert sr1["end_date"] == nil
      assert sr2["start_date"] == nil
      assert sr2["end_date"] == nil
      assert sr3["start_date"] == nil
      assert sr3["end_date"] == nil

      # Three events set the dates and three clear them, all as the instructor
      events = audit_events(:curriculum_schedule_changed, section_id: map.section.id, actor: user)
      assert length(events) == 6

      cleared = Enum.filter(events, &(&1.changes["end_date"]["after"] == nil))
      assert length(cleared) == 3
      assert Enum.all?(cleared, &(&1.source == :api))
    end

    test "an admin's schedule update is recorded as the admin, not the hidden instructor", %{
      map: map
    } do
      admin = author_fixture(%{system_role_id: Oli.Accounts.SystemRole.role_id().system_admin})

      conn =
        build_conn()
        |> Plug.Test.init_test_session(%{})
        |> log_in_author(admin)
        |> get(Routes.scheduling_path(build_conn(), :index, map.section.slug))

      assert %{"result" => "success", "resources" => resources} = json_response(conn, 200)
      updates = Enum.map(resources, &Map.put(&1, "end_date", "2024-02-02"))

      conn =
        conn
        |> recycle()
        |> log_in_author(admin)
        |> put(Routes.scheduling_path(conn, :update, map.section.slug), %{"updates" => updates})

      assert %{"result" => "success"} = json_response(conn, 200)

      events = audit_events(:curriculum_schedule_changed, section_id: map.section.id)
      assert length(events) == 3
      assert Enum.all?(events, &({&1.actor_type, &1.author_id} == {:author, admin.id}))
    end

    test "updating the agenda records the change", %{conn: conn, map: map} do
      user = map.teacher

      conn =
        again(conn, user)
        |> put(Routes.scheduling_path(conn, :update_agenda, map.section.slug), %{
          "agenda" => false
        })

      assert %{"result" => "success", "agenda" => false} = json_response(conn, 200)
      refute Sections.get_section!(map.section.id).agenda

      event =
        assert_audited(:section_settings_changed,
          section_id: map.section.id,
          actor: user,
          source: :api
        )

      assert event.changes["agenda"] == %{
               "operation" => "set",
               "before" => true,
               "after" => false
             }
    end

    test "a user without access to the section cannot update its agenda", %{
      conn: conn,
      map: map
    } do
      conn =
        again(conn, map.someone_else)
        |> put(Routes.scheduling_path(conn, :update_agenda, map.section.slug), %{
          "agenda" => false
        })

      assert response(conn, 401)
      assert Sections.get_section!(map.section.id).agenda
      assert audit_events(:section_settings_changed, section_id: map.section.id) == []
    end

    test "can catch unauthorized user access", %{
      conn: conn,
      map: map
    } do
      user = map.someone_else

      conn =
        again(conn, user)
        |> get(Routes.scheduling_path(conn, :index, map.section.slug))

      assert response(conn, 401)
    end
  end

  describe "suppression-aware numbering" do
    setup [:setup_session_with_hierarchy]

    test "containers show suppression-aware numbering, pages keep their own raw numbering", %{
      conn: conn,
      map: map
    } do
      {:ok, _section} =
        put_section_fields(map.section, %{unnumbered_unit_ids: [map.unit1_resource.id]})

      conn = get(conn, Routes.scheduling_path(conn, :index, map.section.slug))

      assert %{"result" => "success", "resources" => resources} = json_response(conn, 200)

      unit1 = Enum.find(resources, &(&1["resource_id"] == map.unit1_resource.id))
      unit2 = Enum.find(resources, &(&1["resource_id"] == map.unit2_resource.id))

      # Unit 1 is suppressed: no numbering shown at all, rather than a stale raw number.
      assert unit1["numbering_index"] == nil
      assert unit1["numbering_level"] == nil

      # Unit 2 is renumbered to "Unit 1" now that Unit 1 is suppressed.
      assert unit2["numbering_level"] == 1
      assert unit2["numbering_index"] == 1
    end
  end

  defp setup_session_with_hierarchy(%{conn: conn}) do
    map =
      Seeder.base_project_with_larger_hierarchy()
      |> Seeder.add_user(
        %{preferences: %{timezone: "America/New_York"}},
        :teacher
      )

    Sections.enroll(map.teacher.id, map.section.id, [
      Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
    ])

    Oli.Lti.TestHelpers.all_default_claims()
    |> put_in(["https://purl.imsglobal.org/spec/lti/claim/context", "id"], map.section.slug)
    |> cache_lti_params(map.teacher.id)

    conn =
      Plug.Test.init_test_session(conn, lti_session: nil)
      |> log_in_author(map.author)
      |> log_in_user(map.teacher)

    {:ok, conn: conn, map: map}
  end

  defp setup_session(%{conn: conn}) do
    map =
      Seeder.base_project_with_resource2()
      |> Seeder.add_user(
        %{
          preferences: %{timezone: "America/New_York"}
        },
        :teacher
      )
      |> Seeder.add_user(%{}, :someone_else)

    {:ok, initial_pub} =
      Oli.TestHelpers.publish_project_fixture(map.project, "some changes", map.author.id)

    {:ok, section} =
      Sections.create_section(%{
        title: "1",
        registration_open: true,
        context_id: UUID.uuid4(),
        institution_id: map.institution.id,
        base_project_id: map.project.id,
        publisher_id: map.project.publisher_id
      })
      |> then(fn {:ok, section} -> section end)
      |> Sections.create_section_resources(initial_pub)

    Sections.enroll(map.teacher.id, section.id, [
      Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
    ])

    map = Map.put(map, :section, section)

    user = map.teacher

    Oli.Lti.TestHelpers.all_default_claims()
    |> put_in(["https://purl.imsglobal.org/spec/lti/claim/context", "id"], map.section.slug)
    |> cache_lti_params(user.id)

    conn =
      Plug.Test.init_test_session(conn, lti_session: nil)
      |> log_in_author(map.author)
      |> log_in_user(user)

    {:ok, conn: conn, map: map}
  end
end
