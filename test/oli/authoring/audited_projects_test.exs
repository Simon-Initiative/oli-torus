defmodule Oli.Authoring.AuditedProjectsTest do
  # The audit failure tests add a trigger to the audit table, which locks it until the test ends.
  use Oli.DataCase, async: false

  import ExUnit.CaptureLog
  import Oli.Factory

  alias Oli.Activities.ActivityRegistrationProject
  alias Oli.Auditing.{Context, LogEvent}
  alias Oli.Authoring.Audited
  alias Oli.Authoring.Course.Project
  alias Oli.Lti.PlatformExternalTools.LtiExternalToolProjectGrant
  alias Oli.Publishing
  alias Oli.Publishing.Publications.Publication

  setup do
    author = insert(:author)
    %{author: author, context: Context.for_actor(author, source: :ui)}
  end

  describe "affected owner" do
    # Each command records two projects for one author. If an event stored a project's ID in
    # place of the owner's, the two events would hold two different IDs, and the author's ID can
    # equal at most one of them, so this fails whatever values the ID sequences have.
    test "creation records the creating author as the owner of each project", %{
      author: author,
      context: context
    } do
      {:ok, %{project: first}} = Audited.create_project(context, "Biology", author)
      {:ok, %{project: second}} = Audited.create_project(context, "Chemistry", author)

      assert [%{affected_author_id: first_owner}] = events(first, :project_created)
      assert [%{affected_author_id: second_owner}] = events(second, :project_created)
      assert {first_owner, second_owner} == {author.id, author.id}
    end

    test "duplication records the copying author as the owner of each copy", %{
      author: author,
      context: context
    } do
      {:ok, %{project: source}} = Audited.create_project(context, "Biology", author)
      copier = insert(:author)
      copier_context = Context.for_actor(copier, source: :ui)

      {:ok, first} = Audited.duplicate_project(copier_context, source.slug, copier)
      {:ok, second} = Audited.duplicate_project(copier_context, source.slug, copier)

      assert [%{affected_author_id: first_owner}] = events(first, :project_duplicated)
      assert [%{affected_author_id: second_owner}] = events(second, :project_duplicated)
      assert {first_owner, second_owner} == {copier.id, copier.id}
    end
  end

  describe "project lifecycle" do
    test "creation records the creator as the owner", %{author: author, context: context} do
      assert {:ok, %{project: project}} = Audited.create_project(context, "Biology", author)

      assert [created] = events(project, :project_created)
      assert created.author_id == author.id
      assert created.affected_author_id == author.id
      assert created.entity_type == :project
      assert created.details == %{"project_title" => "Biology"}
      assert created.event_key == "project:#{project.id}:created"

      # The initial working publication is bookkeeping, not a publication.
      assert events(project, :project_published) == []
    end

    test "duplication records the source project and the new owner", %{
      author: author,
      context: context
    } do
      {:ok, %{project: source}} = Audited.create_project(context, "Biology", author)
      copier = insert(:author)

      assert {:ok, copy} =
               Audited.duplicate_project(
                 Context.for_actor(copier, source: :ui),
                 source.slug,
                 copier
               )

      assert [duplicated] = events(copy, :project_duplicated)
      assert duplicated.affected_author_id == copier.id

      assert duplicated.details == %{
               "project_title" => copy.title,
               "source_project_id" => source.id,
               "copied_lti_deployment_ids" => [],
               "copied_activity_registration_statuses" => %{}
             }

      assert duplicated.refs == [
               %{"role" => "source", "type" => "project", "id" => source.id, "label" => "Biology"}
             ]
    end

    test "deletion is recorded once", %{author: author, context: context} do
      {:ok, %{project: project}} = Audited.create_project(context, "Biology", author)

      assert {:ok, %Project{status: :deleted}} = Audited.delete_project(context, project.id)
      assert {:ok, %Project{status: :deleted}} = Audited.delete_project(context, project.id)

      assert [deleted] = events(project, :project_deleted)
      assert deleted.details == %{"project_title" => "Biology"}
    end

    test "an import inside a rolled-back ingest leaves no project and no event", %{
      author: author,
      context: context
    } do
      title = "Imported #{System.unique_integer([:positive])}"

      assert {:error, :ingest_failed} =
               Repo.transaction(fn ->
                 {:ok, _} = Audited.import_project(context, title, author, :naive, %{})
                 Repo.rollback(:ingest_failed)
               end)

      refute Repo.get_by(Project, title: title)

      assert Repo.all(from(e in LogEvent, where: e.event_type == :project_imported)) == []
    end

    test "an audit failure rolls the creation back", %{author: author, context: context} do
      reject_audit_inserts()
      title = "Rejected #{System.unique_integer([:positive])}"

      capture_log(fn ->
        assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
                 Audited.create_project(context, title, author)
      end)

      refute Repo.get_by(Project, title: title)
    end
  end

  describe "audit failures" do
    test "leave a duplication, a deletion, and an import undone", %{
      author: author,
      context: context
    } do
      {:ok, %{project: source}} = Audited.create_project(context, "Biology", author)
      tool = insert(:lti_external_tool_activity_deployment, availability: :private)

      insert(:activity_registration_project,
        activity_registration_id: tool.activity_registration_id,
        project_id: source.id,
        status: :disabled
      )

      {:ok, :granted} = Oli.Lti.Audited.grant_project(context, tool.deployment_id, source.id)
      projects = Repo.aggregate(Project, :count)
      reject_audit_inserts()

      capture_log(fn ->
        assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
                 Audited.duplicate_project(context, source.slug, author)

        assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
                 Audited.delete_project(context, source.id)

        assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
                 Audited.import_project(context, "Imported", author, :naive, %{})
      end)

      activity_project_ids =
        Repo.all(
          from(r in ActivityRegistrationProject,
            where: r.activity_registration_id == ^tool.activity_registration_id,
            select: r.project_id
          )
        )

      grant_project_ids =
        Repo.all(
          from(g in LtiExternalToolProjectGrant,
            where: g.deployment_id == ^tool.deployment_id,
            select: g.project_id
          )
        )

      assert {activity_project_ids, grant_project_ids} == {[source.id], [source.id]}
      assert Repo.aggregate(Project, :count) == projects
      assert Repo.get!(Project, source.id).status == :active
    end

    test "an event that fails validation leaves the project unchanged", %{
      author: author,
      context: context
    } do
      {:ok, %{project: project}} = Audited.create_project(context, "Biology", author)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.delete_project(invalid_audit_context(context), project.id)

      assert Repo.get!(Project, project.id).status == :active
    end

    test "a publication whose event fails validation is rolled back and releases its locks", %{
      author: author,
      context: context
    } do
      {:ok, %{project: project}} = Audited.create_project(context, "Biology", author)
      working = Publishing.project_working_publication(project.slug)

      assert {:error, {:error, %Ecto.Changeset{valid?: false}}} =
               Oli.Publishing.Audited.publish_project(
                 invalid_audit_context(context),
                 project,
                 "Rejected",
                 author.id
               )

      assert %Publication{published: nil} = Repo.get!(Publication, working.id)

      assert Repo.all(
               from(pr in Oli.Publishing.PublishedResource,
                 where: pr.publication_id == ^working.id and not is_nil(pr.locked_by_id)
               )
             ) == []
    end
  end

  describe "project creation with associations" do
    setup %{author: author, context: context} do
      {:ok, results} = Audited.create_project(context, "test project", author)
      results
    end

    test "creates a new family", %{project_family: family} do
      assert !is_nil(family)
    end

    test "creates a new project tied to the family", %{project: project, project_family: family} do
      project = Repo.preload(project, [:family])
      assert project.family.slug == family.slug
    end

    test "associates the creating author with the new project as its owner", %{
      author_project: author_project,
      project: project,
      author: author
    } do
      assert author_project.author_id == author.id
      assert author_project.project_id == project.id
      assert Repo.preload(author_project, [:project_role]).project_role.type == "owner"
    end

    test "creates a new container resource and its revision", %{
      resource: resource,
      resource_revision: resource_revision
    } do
      revision = Repo.preload(resource_revision, [:resource])
      assert revision.slug =~ "curriculum"
      assert revision.resource == resource
    end

    test "the project has an unpublished, active publication", %{project: project} do
      assert Enum.find(
               Repo.preload(project, [:publications]).publications,
               &(&1.published == nil)
             )
    end

    test "creates a publication of the project rooted at the container resource", %{
      publication: publication,
      resource: resource,
      project: project
    } do
      publication = Repo.preload(publication, [:project, :root_resource])
      assert publication.project == project
      assert publication.root_resource == resource
    end

    test "associates the default publisher with the new project", %{project: project} do
      assert project.publisher_id == Oli.Inventories.default_publisher().id
    end
  end

  describe "publication" do
    setup %{author: author, context: context} do
      {:ok, %{project: project}} = Audited.create_project(context, "Biology", author)
      %{project: project}
    end

    test "records the resulting and previous publications", %{
      author: author,
      context: context,
      project: project
    } do
      {:ok, first} = Oli.Publishing.Audited.publish_project(context, project, "First", author.id)

      {:ok, second} =
        Oli.Publishing.Audited.publish_project(context, project, "Second", author.id)

      assert [first_event, second_event] = events(project, :project_published)

      assert first_event.details == %{
               "project_title" => "Biology",
               "publication_id" => first.id,
               "description" => "First",
               "version" => version(first)
             }

      assert first_event.refs == [
               %{
                 "role" => "resulting",
                 "type" => "publication",
                 "id" => first.id,
                 "label" => version(first)
               }
             ]

      assert [
               %{"role" => "resulting", "id" => second_id},
               %{"role" => "previous", "id" => previous_id}
             ] = second_event.refs

      assert {second_id, previous_id} == {second.id, first.id}
    end

    test "an audit failure leaves the working publication unpublished", %{
      author: author,
      context: context,
      project: project
    } do
      working = Publishing.project_working_publication(project.slug)
      reject_audit_inserts()

      capture_log(fn ->
        assert {:error, {:error, %Oli.Auditing.Error{code: :insert_failed}}} =
                 Oli.Publishing.Audited.publish_project(context, project, "Rejected", author.id)
      end)

      assert %Publication{published: nil} = Repo.get!(Publication, working.id)
      assert Publishing.project_working_publication(project.slug).id == working.id

      # The locks taken for the publication are released
      assert Repo.all(
               from(pr in Oli.Publishing.PublishedResource,
                 where: pr.publication_id == ^working.id and not is_nil(pr.locked_by_id)
               )
             ) == []
    end
  end

  defp version(%Publication{} = publication),
    do: "#{publication.edition}.#{publication.major}.#{publication.minor}"

  defp events(project, event_type) do
    Repo.all(
      from(e in LogEvent,
        where: e.event_type == ^event_type and e.project_id == ^project.id,
        order_by: e.id
      )
    )
  end
end
