defmodule Oli.AutomationSetup do
  @moduledoc """
  Sets up data in a torus instance that is meant be used with automated e2e tests to
  enable testing of content in remote torus instances.
  """

  alias Oli.Accounts.User
  alias Oli.Analytics.Summary.ResourcePartResponse
  alias Oli.Analytics.Summary.ResourceSummary
  alias Oli.Analytics.Summary.ResponseSummary
  alias Oli.Analytics.Summary.StudentResponse
  alias Oli.AutomationSetup.ProjectTeardownWorker
  alias Oli.Authoring.Course.Project
  alias Oli.Authoring.Course.ProjectResource
  alias Oli.Authoring.MediaLibrary.MediaItem
  alias Oli.Delivery.Sections.Section
  alias Oli.Delivery.Sections.SectionsProjectsPublications
  alias Oli.Groups.Community
  alias Oli.Repo
  alias Oli.Resources.Resource

  alias Ecto.Multi

  import Ecto.Query, warn: false
  require Logger

  @automation_community_prefix "Automation test community"

  def setup_data(
        project_archive,
        create_learner?,
        create_educator?,
        create_author?,
        create_section?
      ) do
    result =
      Multi.new()
      |> Multi.run(:author, fn _repo, _ ->
        create_author(create_author? or project_archive != nil)
      end)
      |> Multi.run(:project, fn _repo, %{author: {author, _}} ->
        create_project(project_archive, author)
      end)
      |> Multi.run(:educator, fn _repo, %{author: {author, _}} ->
        create_educator(create_educator? or create_section?, author)
      end)
      |> Multi.run(:publication, fn _repo, %{project: project, author: {author, _}} ->
        publish_project(project, author.id)
      end)
      |> Multi.run(:section, fn _repo,
                                %{
                                  project: project,
                                  educator: {educator, _},
                                  publication: publication
                                } ->
        create_section(create_section?, publication, project, educator)
      end)
      |> Multi.run(:learner, fn _repo, %{section: section} ->
        create_learner(create_learner?, section)
      end)
      |> Repo.transaction()

    case result do
      {:ok,
       %{
         author: {author, author_password},
         educator: {educator, educator_password},
         learner: {learner, learner_password},
         project: project,
         section: section
       }} ->
        {:ok, author, author_password, educator, educator_password, learner, learner_password,
         project, section}

      error ->
        error
    end
  end

  @doc """
  Validates an automation project and queues its full teardown.
  """
  @spec enqueue_project_teardown(String.t()) ::
          %{success: true, queued: true, job_id: pos_integer()}
          | %{success: false, message: String.t()}
  def enqueue_project_teardown(slug) do
    with {:ok, project} <-
           Repo.one(from p in Project, where: p.slug == ^slug, preload: [:authors])
           |> validate_project_for_teardown(),
         {:ok, job} <-
           %{project_slug: project.slug}
           |> ProjectTeardownWorker.new()
           |> Oban.insert() do
      %{success: true, queued: true, job_id: job.id}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        Logger.error(
          "Could not enqueue automation project teardown: #{inspect(changeset.errors)}"
        )

        %{success: false, message: "Could not queue project teardown"}

      {:error, message} ->
        %{success: false, message: message}

      _ ->
        %{success: false, message: "Unknown Reason"}
    end
  end

  # Tears down a test project, including publications, project-resource
  # associations, revisions, analytics rollups with non-cascading resource
  # references, resources, and imported media.
  # Only works on automation-test projects
  def teardown_project(slug) do
    with {:ok, project} <-
           Repo.one(
             from p in Project,
               where: p.slug == ^slug,
               preload: [
                 :authors,
                 :resources,
                 :family,
                 :activity_registrations,
                 :part_component_registrations,
                 :communities,
                 :publications
               ]
           )
           |> validate_project_for_teardown() do
      resource_ids = for r <- project.resources, do: r.id
      publication_ids = for p <- project.publications, do: p.id

      project_sections =
        from(s in Section, where: s.base_project_id == ^project.id)

      context = Oli.Auditing.Context.for_system(:playwright_teardown, source: :job)

      result =
        Multi.new()
        # The deletion and its audit event commit together
        |> Multi.run(:audit, fn _repo, _changes ->
          case Oli.Authoring.Audited.record_project_teardown(context, project) do
            :ok -> {:ok, :recorded}
            error -> error
          end
        end)
        # Full-course archives can contain delivery sections in addition to the
        # section created by automation setup. Release every section owned by
        # this disposable project before revision deletion cascades into its
        # section_resources.
        |> Multi.update_all(
          :clear_project_section_roots,
          project_sections,
          set: [root_section_resource_id: nil]
        )
        |> Multi.delete_all(:project_sections, project_sections)
        # Delete section/publication pins before deleting publications. Sections created by automation
        # usually clear these via section deletion, but projects may still have pinned publications from
        # additional or stale section mappings.
        |> Multi.delete_all(
          :section_project_publications,
          from(spp in SectionsProjectsPublications,
            where: spp.project_id == ^project.id or spp.publication_id in ^publication_ids
          )
        )
        # Delete all the publications for this project, this will also get the publication_resources
        |> Multi.run(:publications, fn _, _ ->
          {:ok, Enum.each(project.publications, &Oli.Publishing.delete_publication/1)}
        end)
        # Delete all the associations between this project and resources
        |> Multi.delete_all(
          :project_resources,
          from(pr in ProjectResource, where: pr.project_id == ^project.id, select: pr)
        )
        # Delete the revisions that go along with the resources in this project.
        |> Multi.delete_all(
          :revisions,
          from(r in Oli.Resources.Revision, where: r.resource_id in ^resource_ids)
        )
        # These rollups reference resources with ON DELETE NO ACTION, so they
        # must precede the resources themselves; response summaries also
        # reference resource part responses, so they precede those too.
        |> Multi.delete_all(
          :resource_summaries,
          from(rs in ResourceSummary, where: rs.resource_id in ^resource_ids)
        )
        |> Multi.delete_all(
          :response_summaries,
          from(rs in ResponseSummary,
            where: rs.page_id in ^resource_ids or rs.activity_id in ^resource_ids
          )
        )
        |> Multi.delete_all(
          :resource_part_responses,
          from(rpr in ResourcePartResponse, where: rpr.resource_id in ^resource_ids)
        )
        # Delete the project resources
        |> Multi.delete_all(:resources, from(r in Resource, where: r.id in ^resource_ids))
        # Importing a course archive brings its media along, and those rows
        # reference the project with ON DELETE NO ACTION
        |> Multi.delete_all(
          :media_items,
          from(m in MediaItem, where: m.project_id == ^project.id)
        )
        |> Multi.delete(:project, project)
        |> Repo.transaction()

      case result do
        {:ok, _} ->
          %{success: true}

        _ ->
          %{success: false}
      end
    else
      {:error, message} -> %{success: false, message: message}
      _ -> %{success: false, message: "Unknown Reason"}
    end
  rescue
    e in Ecto.ConstraintError ->
      Logger.error("Could not delete automation test project: #{Exception.message(e)}")
      %{success: false, message: "Could not delete project"}
  end

  def teardown_section(nil) do
    %{success: false, message: "No section slug provided"}
  end

  def teardown_section(slug) do
    with {:ok, section} <-
           Oli.Delivery.Sections.get_section_by(slug: slug) |> can_delete_section(),
         {:ok, _} <-
           Oli.Delivery.Sections.Audited.teardown_section(
             Oli.Auditing.Context.for_system(:playwright_teardown, source: :api),
             section
           ) do
      %{success: true}
    else
      {:error, message} when is_binary(message) -> %{success: false, message: message}
      # The deletion or its audit event failed; nothing was removed
      {:error, _reason} -> %{success: false, message: "Could not delete section"}
      _ -> %{success: false, message: "Unknown Reason"}
    end
  rescue
    e in Ecto.ConstraintError ->
      Logger.error("Could not delete automation test section: #{Exception.message(e)}")
      %{success: false, message: "Could not delete section"}
  end

  @doc """
  Hard deletes the named community (in any status) and, by cascade, its associations, and
  records the deletion. Only names starting with "#{@automation_community_prefix}" are accepted.
  """
  def teardown_community(@automation_community_prefix <> _ = name) do
    with id when not is_nil(id) <-
           Repo.one(from(c in Community, where: c.name == ^name, select: c.id)),
         {:ok, _} <-
           Oli.Groups.Audited.hard_delete_community(
             Oli.Auditing.Context.for_system(:playwright_teardown, source: :api),
             id,
             name
           ) do
      %{success: true}
    else
      nil -> %{success: false, message: "Community not found"}
      {:error, :not_found} -> %{success: false, message: "Community not found"}
      # The deletion or its audit event failed; nothing was removed
      {:error, _reason} -> %{success: false, message: "Could not delete community"}
    end
  end

  def teardown_community(_name) do
    %{
      success: false,
      message: "Can only delete communities named '#{@automation_community_prefix}...'"
    }
  end

  def teardown_educator(email, password) do
    teardown_user(email, password, :user, "Test Educator")
  end

  def teardown_learner(email, password) do
    teardown_user(email, password, :user, "Test Learner")
  end

  def teardown_author(email, password) do
    teardown_user(email, password, :author, "Test Author")
  end

  defp publish_project(nil, _) do
    {:ok, nil}
  end

  defp publish_project(project, author_id) do
    Oli.Publishing.Audited.publish_project(
      setup_context(),
      project,
      "Automated test setup",
      author_id
    )
  end

  defp create_project(nil, _) do
    # It's normal & ok if we don't want to set up a project.
    {:ok, nil}
  end

  defp create_project(archive_file, author) do
    Oli.Interop.Ingest.ingest(archive_file, author, setup_context())
  end

  # End-to-end fixture setup is technical work, recorded under the Setup PW system actor.
  defp setup_context, do: Oli.Auditing.Context.for_system(:playwright_setup, source: :api)

  defp create_section(false, _, _, _) do
    {:ok, nil}
  end

  defp create_section(true, _, nil, _) do
    # Needs a project to create a section, but this is a normal use-case, not an error.
    {:ok, nil}
  end

  defp create_section(true, publication, project, educator) do
    customizations =
      case project.customizations do
        nil -> nil
        labels -> Map.from_struct(labels)
      end

    with {:ok, section} <-
           Oli.Delivery.Sections.Audited.create_section_from_publication(
             setup_context(),
             %{publication | project: project},
             %{
               title: "Automation test section",
               context_id: UUID.uuid4(),
               start_date: Timex.now(),
               end_date: Timex.add(Timex.now(), Timex.Duration.from_days(1)),
               base_project_id: project.id,
               open_and_free: true,
               customizations: customizations
             },
             # The educator's enrollment is part of the creation, as in the course builder
             enroll: educator
           ) do
      {:ok, section}
    end
  end

  defp create_learner(false, _section) do
    {:ok, {nil, nil}}
  end

  defp create_learner(true, section) do
    password = random_password()

    {:ok, user} =
      insert_fixture_user(%{
        email: generate_email("learner"),
        given_name: "Test",
        family_name: "Learner",
        password: password,
        password_confirmation: password,
        age_verified: true,
        email_verified: true,
        email_confirmed_at: Timex.now(),
        research_opt_out: true,
        can_create_sections: false
      })

    {:ok, user} = confirm_user_email(user)

    with :ok <- enroll_learner(user, section) do
      {:ok, {user, password}}
    end
  end

  defp enroll_learner(_user, nil), do: :ok

  defp enroll_learner(user, section) do
    case Oli.Delivery.Sections.Audited.enroll_users(setup_context(), section, [user.id], :student) do
      {:ok, _enrollments} -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp create_educator(false, _) do
    {:ok, nil, nil}
  end

  defp create_educator(true, author) do
    password = random_password()

    {:ok, user} =
      insert_fixture_user(%{
        email: generate_email("educator"),
        given_name: "Test",
        family_name: "Educator",
        password: password,
        password_confirmation: password,
        age_verified: true,
        email_verified: true,
        email_confirmed_at: Timex.now(),
        research_opt_out: true,
        can_create_sections: true,
        author_id: if(is_nil(author), do: nil, else: author.id)
      })

    {:ok, user} = confirm_user_email(user)

    {:ok, {user, password}}
  end

  # These accounts are E2E fixtures created and torn down by the automation API, not by a
  # person, so they are inserted directly and not audited, like their teardown.
  defp insert_fixture_user(attrs) do
    %User{independent_learner: true, guest: false}
    |> User.registration_changeset(attrs,
      email_verification_required: Oli.Accounts.user_email_verification_required?()
    )
    |> Repo.insert()
  end

  defp insert_fixture_author(attrs) do
    %Oli.Accounts.Author{}
    |> Oli.Accounts.Author.registration_changeset(attrs,
      email_verification_required: Oli.Accounts.author_email_verification_required?()
    )
    |> Repo.insert()
  end

  # User.registration_changeset does not cast email confirmation attrs, so
  # confirm explicitly — otherwise automated logins get gated by the
  # "confirm your email" interstitial.
  defp confirm_user_email(user) do
    user
    |> User.noauth_changeset(%{
      email_verified: true,
      email_confirmed_at: DateTime.utc_now() |> DateTime.truncate(:second)
    })
    |> Repo.update()
  end

  defp create_author(false) do
    {:ok, nil}
  end

  defp create_author(true) do
    password = random_password()

    {:ok, user} =
      insert_fixture_author(%{
        email: generate_email("author"),
        given_name: "Test",
        family_name: "Author",
        password: password,
        password_confirmation: password,
        system_role_id: Oli.Accounts.SystemRole.role_id().author,
        email_confirmed_at: Timex.now()
      })

    {:ok, {user, password}}
  end

  defp has_project(nil) do
    {:error, "Project not found"}
  end

  defp has_project(project) do
    {:ok, project}
  end

  defp validate_project_for_teardown(project) do
    with {:ok, project} <- has_project(project),
         {:ok} <- no_duplicates(project),
         {:ok} <- has_no_authors(project.authors) do
      {:ok, project}
    end
  end

  defp has_no_authors([]) do
    {:ok}
  end

  defp has_no_authors(_) do
    {:error, "Can only delete projects with no authors"}
  end

  defp can_delete_section(nil) do
    {:error, "Section not found"}
  end

  defp can_delete_section(%{:title => "Automation test section"} = section) do
    {:ok, section}
  end

  defp can_delete_section(_) do
    {:error, "Can only delete sections with title 'Automation test section'"}
  end

  defp no_duplicates(project) do
    child_project_exists =
      Repo.exists?(
        from p in Project,
          where: p.project_id == ^project.id,
          select: p
      )

    unless project.allow_duplication or child_project_exists do
      {:ok}
    else
      # If we have child projects, or the project allows duplicates, don't let us delete it.
      {:error, "Project allows duplicates"}
    end
  end

  defp teardown_user(nil, _, _, _),
    do: %{
      success: false,
      message: "User not specififed"
    }

  defp teardown_user(_, nil, _, _),
    do: %{
      success: false,
      message: "Password not specified"
    }

  defp teardown_user(email, password, user_type, expected_name) do
    case(validate_user(email, password, user_type, expected_name)) do
      {:error, message} ->
        %{
          success: false,
          message: message
        }

      {:ok, user} ->
        Logger.info("Deleting test user #{email}")

        # student_responses has non-cascading FKs on user_id, section_id, and
        # page_id — clearing this user's rows here (before user/section/project
        # teardown) removes the same rows that would otherwise block those
        # later steps too. Wrapped in a transaction with the user delete so a
        # later constraint failure rolls back the response cleanup too,
        # instead of leaving the user partially cleaned up.
        try do
          Repo.transaction(fn ->
            case user_type do
              :user -> Repo.delete_all(from(sr in StudentResponse, where: sr.user_id == ^user.id))
              :author -> :ok
            end

            Repo.delete!(user)
          end)

          %{success: true}
        rescue
          e in Ecto.ConstraintError ->
            Logger.error(
              "Could not delete automation test user #{email}: #{Exception.message(e)}"
            )

            %{success: false, message: "Could not delete user"}
        end
    end
  end

  defp validate_user(email, password, user_type, expected_name) do
    user_mod =
      case user_type do
        :author -> Oli.Accounts.Author
        :user -> Oli.Accounts.User
      end

    case Repo.get_by(user_mod, name: expected_name, email: email) do
      nil ->
        {:error, "User not found"}

      user ->
        case user.__struct__.valid_password?(user, password) do
          true -> {:ok, user}
          false -> {:error, "Credentials didn't match"}
        end
    end
  end

  defp generate_email(prefix) do
    "#{prefix}-e2e-test-#{System.os_time()}@argos.test"
  end

  defp random_password do
    for _ <- 1..20, into: "", do: <<Enum.random(~c"0123456789abcdefghijklmnopqrstuvwxyz_$#@!")>>
  end
end
