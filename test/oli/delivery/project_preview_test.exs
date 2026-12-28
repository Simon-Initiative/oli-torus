defmodule Oli.Delivery.ProjectPreviewTest do
  use Oli.DataCase
  use Oban.Testing, repo: Oli.Repo

  import Ecto.Query, warn: false
  import Oli.Factory

  alias Oli.Delivery.Attempts.Core.{ResourceAccess, ResourceAttempt}
  alias Oli.Delivery.ProjectPreview
  alias Oli.Delivery.ProjectPreview.Worker
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Section, SectionResource, SectionResourceDepot}
  alias Oli.Publishing
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Repo
  alias Oli.Resources.Revision
  alias Oli.Seeder

  setup do
    Seeder.base_project_with_resource2()
  end

  describe "request/1" do
    test "returns :unpublished and enqueues nothing for a never-published project", %{
      project: project
    } do
      assert ProjectPreview.request(project) == {:error, :unpublished}
      refute_enqueued(worker: Worker)
      assert ProjectPreview.current_section(project.id) == nil
    end

    test "enqueues one creation job and reports updating", %{project: project, author: author} do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)

      assert ProjectPreview.request(project) == {:updating, nil}
      assert ProjectPreview.request(project) == {:updating, nil}

      assert [%{args: %{"project_id" => project_id}}] =
               all_enqueued(worker: Worker, args: %{"mode" => "ensure"})

      assert project_id == project.id
    end

    test "returns the ready section without enqueuing once it exists", %{
      project: project,
      author: author
    } do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      # The sync job enqueued by Publish finds the section up to date.
      drain_preview_jobs()

      assert {:ready, %{id: id}} = ProjectPreview.request(project)
      assert id == section.id
      refute_enqueued(worker: Worker, args: %{"mode" => "ensure"})
    end
  end

  describe "creation" do
    test "builds the section from the latest publication with preview settings", %{
      project: project,
      author: author,
      page1: page1,
      page2: page2
    } do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "first", author.id)
      {:ok, latest} = Oli.TestHelpers.publish_project_fixture(project, "second", author.id)

      assert :ok = perform_job(Worker, %{"project_id" => project.id, "mode" => "ensure"})

      section = ProjectPreview.current_section(project.id)

      assert %Section{
               type: :preview,
               status: :active,
               base_project_id: base_project_id,
               registration_open: false,
               open_and_free: false,
               requires_payment: false,
               certificate_enabled: false,
               grade_passback_enabled: false,
               start_date: nil,
               end_date: nil,
               required_survey_resource_id: nil,
               institution_id: nil,
               lti_1p3_deployment_id: nil,
               blueprint_id: nil
             } = section

      assert base_project_id == project.id
      assert section.title == project.title
      assert Sections.get_current_publication(section.id, project.id).id == latest.id

      # No resource carries a schedule.
      assert section
             |> section_resource_schedules()
             |> Enum.all?(&(&1 == {:read_by, nil, nil}))

      hierarchy = DeliveryResolver.full_hierarchy(section.slug)
      assert Enum.map(hierarchy.children, & &1.resource_id) == [page1.id, page2.id]

      # The sync jobs enqueued by both Publishes keep it updating until they run.
      assert {:updating, _} = ProjectPreview.status(project.id)
      drain_preview_jobs()
      assert {:ready, _} = ProjectPreview.status(project.id)
    end

    test "repeated creation reuses the current section", %{project: project, author: author} do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)

      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      assert {:ok, :up_to_date} = ProjectPreview.bring_up_to_date(project.id, :ensure)

      assert [%Section{id: id}] = Repo.all(ProjectPreview.preview_sections())
      assert id == section.id
    end

    test "the database rejects a second active preview section for a project", %{
      project: project,
      author: author
    } do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      {:ok, {:created, _section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)

      assert {:error, changeset} =
               %Section{type: :preview}
               |> Section.changeset(%{
                 title: "duplicate",
                 registration_open: false,
                 base_project_id: project.id
               })
               |> Repo.insert()

      assert {"has already been taken", _} = changeset.errors[:base_project_id]
    end

    test "a section cannot be created as a preview section from attributes", %{
      project: project
    } do
      assert {:error, changeset} =
               Sections.create_section(%{
                 type: :preview,
                 title: "not a preview",
                 registration_open: false,
                 base_project_id: project.id
               })

      assert changeset.errors[:type]
      assert ProjectPreview.current_section(project.id) == nil
    end

    test "is not performed for an unpublished project or in sync mode", %{
      project: project,
      author: author
    } do
      assert {:ok, :unpublished} = ProjectPreview.bring_up_to_date(project.id, :ensure)

      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      assert {:ok, :no_section} = ProjectPreview.bring_up_to_date(project.id, :sync)
      assert ProjectPreview.current_section(project.id) == nil
    end
  end

  describe "updates" do
    setup %{project: project, author: author} do
      {:ok, first} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)

      %{first: first, section: section}
    end

    test "sync applies the latest publication, including new pages", %{
      project: project,
      author: author,
      container: %{resource: root, revision: root_rev},
      section: section
    } do
      working = Publishing.project_working_publication(project.slug)
      %{resource: new_page} = Seeder.create_page("New page", working, project, author)
      Seeder.attach_pages_to([new_page], root, root_rev, working)
      {:ok, latest} = Oli.TestHelpers.publish_project_fixture(project, "add page", author.id)

      assert {:updating, _} = ProjectPreview.status(project.id)
      drain_preview_jobs()

      assert Sections.get_current_publication(section.id, project.id).id == latest.id
      assert new_page.id in hierarchy_ids(section)
      assert {:ready, _} = ProjectPreview.status(project.id)
    end

    test "a job for a section already at the latest publication changes nothing", %{
      project: project,
      section: section
    } do
      before = section_resources(section)

      assert {:ok, :up_to_date} = ProjectPreview.bring_up_to_date(project.id, :sync)
      assert section_resources(section) == before
    end

    test "an obsolete job never moves the section to an older publication", %{
      project: project,
      author: author,
      first: first,
      section: section
    } do
      {:ok, _second} = Oli.TestHelpers.publish_project_fixture(project, "second", author.id)
      {:ok, third} = Oli.TestHelpers.publish_project_fixture(project, "third", author.id)

      # Whatever triggered them, every run applies the latest publication.
      assert {:ok, {:updated, _}} = ProjectPreview.bring_up_to_date(project.id, :sync)
      assert {:ok, :up_to_date} = ProjectPreview.bring_up_to_date(project.id, :sync)

      current = Sections.get_current_publication(section.id, project.id)
      assert current.id == third.id
      refute current.id == first.id
    end

    test "a retired section is never modified and is not replaced by sync", %{
      project: project,
      author: author,
      first: first,
      section: section
    } do
      {:ok, _} =
        Oli.Delivery.Sections.Audited.delete_section(Oli.TestHelpers.audit_context(), section)

      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "second", author.id)

      assert {:ok, :no_section} = ProjectPreview.bring_up_to_date(project.id, :sync)
      assert Sections.get_current_publication(section.id, project.id).id == first.id

      assert [%Section{type: :preview, status: :deleted}] =
               Repo.all(ProjectPreview.preview_sections())
    end

    @tag capture_log: true
    test "a failed update leaves the section unchanged and a retry succeeds", %{
      project: project,
      author: author,
      container: %{resource: root, revision: root_rev},
      first: first,
      section: section
    } do
      working = Publishing.project_working_publication(project.slug)
      %{resource: new_page} = Seeder.create_page("New page", working, project, author)
      Seeder.attach_pages_to([new_page], root, root_rev, working)
      {:ok, latest} = Oli.TestHelpers.publish_project_fixture(project, "add page", author.id)

      # Only the sync job enqueued by this Publish remains.
      delete_preview_jobs(except_publication: latest)
      before = section_resources(section)

      # Fail late in the update (after section resources and the pinned publication have
      # been written) to prove that nothing from the attempt is kept.
      fail_contained_pages_inserts()

      assert %{failure: 1} = drain_preview_jobs()
      assert [%Oban.Job{state: "retryable", attempt: 1}] = preview_jobs()

      assert Sections.get_current_publication(section.id, project.id).id == first.id
      assert section_resources(section) == before
      # The retryable job is still live, so the preview keeps updating.
      assert {:updating, %{id: _, slug: _}} = ProjectPreview.status(project.id)

      allow_contained_pages_inserts()

      assert %{success: 1} = drain_preview_jobs()
      assert [%Oban.Job{state: "completed", attempt: 2}] = preview_jobs()
      assert Sections.get_current_publication(section.id, project.id).id == latest.id
      assert {:ready, _} = ProjectPreview.status(project.id)
    end

    test "after a sync, cached reads of the section return the new content", %{
      project: project,
      author: author,
      container: %{resource: root, revision: root_rev},
      section: section
    } do
      drain_preview_jobs()
      # Load the section's resources into the depot.
      _ = cached_hierarchy_ids(section)

      working = Publishing.project_working_publication(project.slug)
      %{resource: new_page} = Seeder.create_page("New page", working, project, author)
      Seeder.attach_pages_to([new_page], root, root_rev, working)
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "add page", author.id)

      # Until the update runs, the depot still serves the previous hierarchy.
      refute new_page.id in cached_hierarchy_ids(section)

      drain_preview_jobs()

      assert {:ready, _} = ProjectPreview.status(project.id)
      assert new_page.id in cached_hierarchy_ids(section)
    end

    test "active graded attempts and progress are preserved across an update", %{
      project: project,
      author: author,
      page1: page1,
      revision1: revision1,
      section: section
    } do
      from(r in Revision, where: r.id == ^revision1.id) |> Repo.update_all(set: [graded: true])

      access =
        insert(:resource_access,
          section: section,
          resource: page1,
          user: insert(:user),
          progress: 0.5,
          score: 3.0,
          out_of: 10.0
        )

      attempt =
        insert(:resource_attempt,
          resource_access: access,
          revision: revision1,
          lifecycle_state: :active,
          date_evaluated: nil
        )

      working = Publishing.project_working_publication(project.slug)

      Seeder.revise_page(
        %{"content" => %{"model" => [%{"type" => "p", "children" => [%{"text" => "v2"}]}]}},
        page1,
        revision1,
        working
      )

      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "edit page", author.id)
      assert {:ok, {:updated, _}} = ProjectPreview.bring_up_to_date(project.id, :sync)

      # The section now serves the new revision of the page...
      refute DeliveryResolver.from_resource_id(section.slug, page1.id).id == revision1.id

      # ...while the active attempt keeps its revision and the progress is unchanged.
      assert %ResourceAttempt{lifecycle_state: :active, date_evaluated: nil, revision_id: rev_id} =
               Repo.get!(ResourceAttempt, attempt.id)

      assert rev_id == revision1.id

      assert %ResourceAccess{progress: 0.5, score: 3.0, out_of: 10.0} =
               Repo.get!(ResourceAccess, access.id)
    end
  end

  describe "reset" do
    setup %{project: project, author: author} = context do
      {:ok, first} = Oli.TestHelpers.publish_project_fixture(project, "first", author.id)

      section =
        if context[:without_worker_lock] do
          # The sandbox keeps transaction locks acquired during setup until the test ends.
          # Seed the section outside the worker so a second connection can take its lock.
          {:ok, section} =
            Sections.create_section_from_source(
              %{title: project.title, base_project_id: project.id, context_id: UUID.uuid4()},
              project,
              %Section{type: :preview}
            )

          {:ok, section} = Sections.create_section_resources(section, first)
          section
        else
          {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
          section
        end

      {:ok, latest} = Oli.TestHelpers.publish_project_fixture(project, "second", author.id)
      delete_preview_jobs()
      %{first: first, section: section, latest: latest}
    end

    test "replaces a failed preview once and preserves progress on the retired section", %{
      project: project,
      section: section,
      first: first,
      latest: latest,
      page1: page,
      revision1: revision
    } do
      access = insert(:resource_access, section: section, resource: page, user: insert(:user))
      attempt = insert(:resource_attempt, resource_access: access, revision: revision)
      old_id = section.id

      assert {:updating, %{id: ^old_id}} = ProjectPreview.request_reset(project.id, old_id)
      assert {:updating, %{id: ^old_id}} = ProjectPreview.request_reset(project.id, old_id)
      assert [%Oban.Job{args: %{"mode" => "reset", "section_id" => ^old_id}}] = preview_jobs()

      assert %{success: 1} = drain_preview_jobs()
      replacement = ProjectPreview.current_section(project.id)
      assert replacement.id != old_id
      assert {:ready, %{id: id}} = ProjectPreview.status(project.id)
      assert id == replacement.id
      assert Sections.get_current_publication(replacement.id, project.id).id == latest.id
      assert page.id in hierarchy_ids(replacement)
      assert Sections.get_current_publication(old_id, project.id).id == first.id

      assert %Section{type: :preview, status: :deleted, base_project_id: project_id} =
               Repo.get!(Section, old_id)

      assert project_id == project.id
      assert Repo.get!(ResourceAttempt, attempt.id).resource_access_id == access.id

      refute Repo.exists?(from(a in ResourceAccess, where: a.section_id == ^replacement.id))
    end

    test "retries failed initial creation, and a delayed ensure leaves an existing preview alone",
         %{project: project, section: section, author: author} do
      {:ok, _} =
        Oli.Delivery.Sections.Audited.delete_section(Oli.TestHelpers.audit_context(), section)

      assert {:failed, nil} = ProjectPreview.status(project.id)
      assert {:updating, nil} = ProjectPreview.request_reset(project.id, nil)
      assert [%Oban.Job{args: %{"mode" => "ensure"} = args}] = preview_jobs()
      assert %{success: 1} = drain_preview_jobs()

      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "third", author.id)
      delete_preview_jobs()
      assert :ok = perform_job(Worker, args)
      assert {:failed, %{id: id}} = ProjectPreview.status(project.id)
      refute id == section.id
    end

    test "does not enqueue for inconsistent targets, applicable live work or a ready preview", %{
      project: project,
      section: section
    } do
      id = section.id
      assert {:failed, %{id: ^id}} = ProjectPreview.request_reset(project.id, id + 1)
      assert {:failed, %{id: ^id}} = ProjectPreview.request_reset(project.id, nil)
      assert [] = preview_jobs()

      job = insert_sync_job(project)

      for state <- ["available", "scheduled", "retryable", "executing"] do
        set_job_state(job, state, DateTime.utc_now())
        assert {:updating, %{id: ^id}} = ProjectPreview.request_reset(project.id, id)
        assert [_sync] = preview_jobs()
      end

      set_job_state(job, "available")
      drain_preview_jobs()
      assert {:ready, %{id: ^id}} = ProjectPreview.request_reset(project.id, id)

      %{project: unpublished} = Seeder.base_project_with_resource2()
      assert :unpublished = ProjectPreview.request_reset(unpublished.id, nil)
    end

    @tag capture_log: true
    test "a late build failure rolls back retirement and remains recoverable", %{
      project: project,
      section: section,
      first: first
    } do
      id = section.id
      assert {:updating, _} = ProjectPreview.request_reset(project.id, id)
      fail_contained_pages_inserts()

      assert %{failure: 1} = drain_preview_jobs()
      assert [%Section{id: ^id, status: :active}] = Repo.all(ProjectPreview.preview_sections())
      assert Sections.get_current_publication(id, project.id).id == first.id
      assert {:updating, %{id: ^id}} = ProjectPreview.status(project.id)

      allow_contained_pages_inserts()
      assert %{success: 1} = drain_preview_jobs()
      assert {:ready, %{id: new_id}} = ProjectPreview.status(project.id)
      refute new_id == id
    end

    @tag without_worker_lock: true
    test "a reset snoozes on contention and rechecks when Publish committed while it waited", %{
      project: project,
      section: section,
      author: author
    } do
      id = section.id
      assert {:updating, _} = ProjectPreview.request_reset(project.id, id)
      assert [%Oban.Job{args: args}] = preview_jobs()
      conn = hold_project_lock(project.id)
      assert {:snooze, _} = perform_job(Worker, args)

      {:ok, latest} = Oli.TestHelpers.publish_project_fixture(project, "during reset", author.id)

      assert %{rows: [[true]]} =
               Postgrex.query!(conn, "SELECT pg_advisory_unlock($1, $2)", [62_170, project.id])

      assert %{success: 2} = drain_preview_jobs()
      assert {:ready, %{id: ^id}} = ProjectPreview.status(project.id)
      assert Sections.get_current_publication(id, project.id).id == latest.id
    end

    test "obsolete reset and sync jobs leave a subsequently failed replacement alone", %{
      project: project,
      author: author,
      latest: latest,
      section: section
    } do
      assert {:updating, _} = ProjectPreview.request_reset(project.id, section.id)
      assert [%Oban.Job{args: reset_args}] = preview_jobs()

      obsolete_sync = %{
        "project_id" => project.id,
        "mode" => "sync",
        "publication_id" => latest.id
      }

      assert %{success: 1} = drain_preview_jobs()
      id = ProjectPreview.current_section(project.id).id
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "third", author.id)
      delete_preview_jobs()

      Oban.insert!(Worker.new(reset_args))
      Oban.insert!(Worker.new(obsolete_sync))
      assert {:failed, %{id: ^id}} = ProjectPreview.status(project.id)
      assert %{success: 2} = drain_preview_jobs()
      assert {:failed, %{id: ^id}} = ProjectPreview.status(project.id)
      assert Sections.get_current_publication(id, project.id).id == latest.id
    end

    test "a reset queued before project deletion leaves its preview alone", %{
      project: project,
      section: section
    } do
      assert {:updating, _} = ProjectPreview.request_reset(project.id, section.id)
      Repo.update!(Ecto.Changeset.change(project, status: :deleted))
      assert %{success: 1} = drain_preview_jobs()

      assert [%Section{id: id, status: :active}] = Repo.all(ProjectPreview.preview_sections())
      assert id == section.id
    end
  end

  describe "publish integration" do
    test "a successful publish enqueues a preview sync without pushing to sections", %{
      project: project,
      author: author
    } do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)

      assert_enqueued(worker: Worker, args: %{"project_id" => project.id, "mode" => "sync"})
      refute_enqueued(worker: Oli.Delivery.Updates.Worker)
    end

    test "each publish enqueues its own sync, even while an earlier one is pending", %{
      project: project,
      author: author
    } do
      {:ok, first} = Oli.TestHelpers.publish_project_fixture(project, "first", author.id)
      {:ok, second} = Oli.TestHelpers.publish_project_fixture(project, "second", author.id)

      assert [first.id, second.id] ==
               preview_jobs() |> Enum.map(& &1.args["publication_id"]) |> Enum.sort()
    end

    test "a rolled-back publish leaves no preview job", %{project: project, author: author} do
      {:error, :aborted} =
        Repo.transaction(fn ->
          {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
          Repo.rollback(:aborted)
        end)

      refute_enqueued(worker: Worker)
      assert Publishing.get_latest_published_publication_by_slug(project.slug) == nil
    end

    test "publishing brings an existing preview to the new publication", %{
      project: project,
      author: author
    } do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      delete_preview_jobs()

      {:ok, latest} = Oli.TestHelpers.publish_project_fixture(project, "second", author.id)
      assert {:updating, _} = ProjectPreview.status(project.id)

      assert %{success: 1, failure: 0} = Oban.drain_queue(queue: :updates)
      assert Sections.get_current_publication(section.id, project.id).id == latest.id
      assert {:ready, _} = ProjectPreview.status(project.id)
    end

    test "pushes and Publish page section lists exclude the preview section", %{
      project: project,
      author: author,
      institution: institution
    } do
      {:ok, first} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      {:ok, {:created, preview}} = ProjectPreview.bring_up_to_date(project.id, :ensure)

      {:ok, ordinary} =
        Sections.create_section(%{
          title: "Ordinary",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: institution.id,
          base_project_id: project.id,
          end_date: DateTime.add(DateTime.utc_now(), 30, :day)
        })

      {:ok, ordinary} = Sections.create_section_resources(ordinary, first)

      {:ok, second} = Oli.TestHelpers.publish_project_fixture(project, "second", author.id)

      Publishing.push_publication_update_to_sections(
        Oli.TestHelpers.audit_context(),
        project,
        first,
        second
      )

      pushed_slugs =
        all_enqueued(worker: Oli.Delivery.Updates.Worker)
        |> Enum.map(& &1.args["section_slug"])

      assert pushed_slugs == [ordinary.slug]

      assert [%Section{id: id}] = Sections.get_active_sections_by_project(project.id)
      assert id == ordinary.id

      assert %{section_count: 1, product_count: 0} =
               Sections.get_push_force_affected_sections(project.id, first.id)

      refute preview.slug in pushed_slugs
    end
  end

  describe "status/1" do
    setup %{project: project, author: author} do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      {:ok, {:created, section}} = ProjectPreview.bring_up_to_date(project.id, :ensure)
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "second", author.id)

      %{section: section}
    end

    test "is :unpublished for a project without publications" do
      %{project: other} = Seeder.base_project_with_resource2()
      assert ProjectPreview.status(other.id) == :unpublished
    end

    test "is ready when the section pins the latest publication, without job history", %{
      project: project
    } do
      drain_preview_jobs()
      assert {:ready, _} = ProjectPreview.status(project.id)
    end

    test "stays updating while any job is live, even for an up-to-date section", %{
      project: project
    } do
      drain_preview_jobs()
      assert {:ready, _} = ProjectPreview.status(project.id)

      # e.g. a redundant sync, or one still clearing caches after committing the update.
      job = insert_sync_job(project)
      set_job_state(job, "executing", DateTime.utc_now())
      assert {:updating, _} = ProjectPreview.status(project.id)
    end

    test "is updating while a job is available or retryable", %{project: project} do
      job = insert_sync_job(project)
      assert {:updating, %{id: _, slug: _}} = ProjectPreview.status(project.id)

      set_job_state(job, "retryable")
      assert {:updating, %{id: _, slug: _}} = ProjectPreview.status(project.id)
    end

    test "is failed for a stale section with no live job (discarded or pruned)", %{
      project: project
    } do
      # The job enqueued by Publish ran out of attempts and was pruned.
      delete_preview_jobs()
      assert {:failed, %{id: _, slug: _}} = ProjectPreview.status(project.id)

      job = insert_sync_job(project)
      set_job_state(job, "discarded")
      assert {:failed, %{id: _, slug: _}} = ProjectPreview.status(project.id)

      set_job_state(job, "cancelled")
      assert {:failed, %{id: _, slug: _}} = ProjectPreview.status(project.id)
    end

    test "counts an executing job only until it is considered orphaned", %{project: project} do
      job = insert_sync_job(project)
      now = DateTime.utc_now()

      set_job_state(job, "executing", now)
      assert {:updating, _} = ProjectPreview.status(project.id)

      orphaned_at =
        DateTime.add(now, -(ProjectPreview.executing_cutoff_minutes() + 1) * 60, :second)

      set_job_state(job, "executing", orphaned_at)
      assert {:failed, _} = ProjectPreview.status(project.id)
    end

    test "is failed with no section when none is current and no job is live", %{
      project: project
    } do
      # Same state as a creation whose job was discarded and pruned.
      {:ok, _} =
        Oli.Delivery.Sections.Audited.delete_section(
          Oli.TestHelpers.audit_context(),
          ProjectPreview.current_section(project.id)
        )

      delete_preview_jobs()

      assert ProjectPreview.status(project.id) == {:failed, nil}
    end

    test "without a section, only creation work counts as updating", %{project: project} do
      {:ok, _} =
        Oli.Delivery.Sections.Audited.delete_section(
          Oli.TestHelpers.audit_context(),
          ProjectPreview.current_section(project.id)
        )

      # The sync job enqueued by Publish never creates a section.
      assert ProjectPreview.status(project.id) == {:failed, nil}

      {:ok, _} = Oban.insert(Worker.new(%{"project_id" => project.id, "mode" => "ensure"}))
      assert ProjectPreview.status(project.id) == {:updating, nil}
    end

    test "ignores live jobs of other projects", %{project: project, section: section} do
      %{project: other, author: other_author} = Seeder.base_project_with_resource2()
      delete_preview_jobs()
      # Publishing the other project enqueues its own sync job.
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(other, "other", other_author.id)

      assert ProjectPreview.status(project.id) == {:failed, %{id: section.id, slug: section.slug}}
    end
  end

  describe "worker" do
    setup %{project: project, author: author} do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      :ok
    end

    test "snoozes instead of waiting while another run holds the project lock", %{
      project: project
    } do
      hold_project_lock(project.id)

      assert ProjectPreview.bring_up_to_date(project.id, :ensure) == {:error, :locked}

      assert {:snooze, _seconds} =
               perform_job(Worker, %{"project_id" => project.id, "mode" => "ensure"})

      assert ProjectPreview.current_section(project.id) == nil
    end

    test "creates the section and cancels jobs with an unknown mode", %{project: project} do
      assert :ok = perform_job(Worker, %{"project_id" => project.id, "mode" => "ensure"})
      assert %Section{type: :preview} = ProjectPreview.current_section(project.id)

      assert {:cancel, :unknown_mode} =
               perform_job(Worker, %{"project_id" => project.id, "mode" => "other"})
    end
  end

  describe "section type" do
    setup %{project: project, author: author, institution: institution} do
      {:ok, _} = Oli.TestHelpers.publish_project_fixture(project, "initial", author.id)
      {:ok, {:created, preview}} = ProjectPreview.bring_up_to_date(project.id, :ensure)

      ordinary =
        insert(:section, base_project: project, institution: institution, type: :enrollable)

      %{preview: preview, ordinary: ordinary}
    end

    test "an existing section cannot become a preview section", %{ordinary: ordinary} do
      assert {:error, changeset} = Sections.update_section(ordinary, %{"type" => "preview"})
      assert changeset.errors[:type]
      assert Repo.get(Section, ordinary.id).type == :enrollable
    end

    test "a preview section cannot change its type", %{preview: preview} do
      assert {:error, changeset} = Sections.update_section(preview, %{"type" => "enrollable"})
      assert changeset.errors[:type]
    end
  end

  # Leaves a single live sync job for the project's latest publication.
  defp insert_sync_job(project) do
    delete_preview_jobs()
    latest = Publishing.get_latest_published_publication_by_slug(project.slug)
    {:ok, job} = ProjectPreview.schedule_sync(project.id, latest.id)
    job
  end

  # Runs every pending preview job as Oban would, including retries that are due.
  defp drain_preview_jobs do
    Oban.drain_queue(queue: :updates, with_safety: true, with_scheduled: true)
  end

  defp preview_jobs do
    from(j in Oban.Job, where: j.worker == ^inspect(Worker), order_by: j.id) |> Repo.all()
  end

  # Holds the project's preview lock from a connection outside the test sandbox, as a
  # concurrent run in another process would.
  defp hold_project_lock(project_id) do
    options = Repo.config() |> Keyword.delete(:pool) |> Keyword.put(:pool_size, 1)
    conn = start_supervised!({Postgrex, options})
    Postgrex.query!(conn, "SELECT pg_advisory_lock($1, $2)", [62_170, project_id])
    conn
  end

  defp delete_preview_jobs(opts \\ []) do
    query = from(j in Oban.Job, where: j.worker == ^inspect(Worker))

    query =
      case Keyword.get(opts, :except_publication) do
        nil ->
          query

        publication ->
          where(
            query,
            [j],
            fragment("coalesce(?->>'publication_id', '')", j.args) != ^to_string(publication.id)
          )
      end

    Repo.delete_all(query)
  end

  defp set_job_state(job, state, attempted_at \\ nil) do
    from(j in Oban.Job, where: j.id == ^job.id)
    |> Repo.update_all(set: [state: state, attempted_at: attempted_at])
  end

  defp hierarchy_ids(section) do
    section.slug
    |> DeliveryResolver.full_hierarchy()
    |> collect_ids()
  end

  defp collect_ids(node), do: [node.resource_id | Enum.flat_map(node.children, &collect_ids/1)]

  defp cached_hierarchy_ids(section) do
    section
    |> SectionResourceDepot.get_delivery_resolver_full_hierarchy()
    |> collect_ids()
  end

  defp section_resource_schedules(section) do
    from(sr in SectionResource,
      where: sr.section_id == ^section.id,
      select: {sr.scheduling_type, sr.start_date, sr.end_date}
    )
    |> Repo.all()
  end

  defp section_resources(section) do
    from(sr in SectionResource,
      where: sr.section_id == ^section.id,
      order_by: sr.id,
      select: {sr.id, sr.resource_id, sr.children}
    )
    |> Repo.all()
  end

  defp fail_contained_pages_inserts do
    Repo.query!("""
    CREATE FUNCTION fail_contained_pages_insert() RETURNS trigger AS $$
    BEGIN RAISE EXCEPTION 'injected failure'; END;
    $$ LANGUAGE plpgsql
    """)

    Repo.query!("""
    CREATE TRIGGER fail_contained_pages_insert BEFORE INSERT ON contained_pages
    FOR EACH ROW EXECUTE FUNCTION fail_contained_pages_insert()
    """)
  end

  defp allow_contained_pages_inserts do
    Repo.query!("DROP TRIGGER fail_contained_pages_insert ON contained_pages")
    Repo.query!("DROP FUNCTION fail_contained_pages_insert()")
  end
end
