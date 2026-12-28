defmodule Oli.Delivery.Sections.BlueprintTest do
  use Oli.DataCase

  import Oli.Factory
  import Ecto.Query, warn: false

  alias Oli.Accounts.SystemRole
  alias Oli.Authoring.Course.Project
  alias Oli.Delivery.InstructorCustomizations
  alias Oli.Delivery.InstructorCustomizations.ActivityExclusion
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.Blueprint
  alias Oli.Delivery.Gating
  alias Oli.Repo
  alias Oli.Repo.{Paging, Sorting}
  alias Oli.Publishing.DeliveryResolver

  alias Oli.Resources.ResourceType

  describe "get_authorized_certificate_section_id/2" do
    setup do
      author = insert(:author)
      project = insert(:project, authors: [author])
      blueprint = insert(:section, type: :blueprint, base_project: project)

      %{author: author, project: project, blueprint: blueprint}
    end

    test "returns the blueprint ID for a project author", %{author: author, blueprint: blueprint} do
      assert Blueprint.get_authorized_certificate_section_id(blueprint.id, author) == blueprint.id
    end

    test "admin access does not imply project authorship", %{blueprint: blueprint} do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)

      assert Blueprint.get_authorized_certificate_section_id(blueprint.id, admin) == blueprint.id
      refute Blueprint.is_author_of_blueprint?(blueprint.slug, admin.id)
    end

    test "denies an author of a different project", %{blueprint: blueprint} do
      other = insert(:author)
      insert(:project, authors: [other])

      assert is_nil(Blueprint.get_authorized_certificate_section_id(blueprint.id, other))
    end

    for status <- [:pending_confirmation, :rejected] do
      test "denies certificate downloads for a #{status} invitation", %{
        project: project,
        blueprint: blueprint
      } do
        invitee = insert(:author)

        insert(:author_project,
          author_id: invitee.id,
          project_id: project.id,
          status: unquote(status)
        )

        assert is_nil(Blueprint.get_authorized_certificate_section_id(blueprint.id, invitee))
      end
    end

    test "returns a course section ID for an admin", %{project: project} do
      admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
      section = insert(:section, type: :enrollable, base_project: project)

      assert Blueprint.get_authorized_certificate_section_id(section.id, admin) == section.id
    end

    test "rejects a course section even for its project author", %{
      author: author,
      project: project
    } do
      section = insert(:section, type: :enrollable, base_project: project)

      assert is_nil(Blueprint.get_authorized_certificate_section_id(section.id, author))
    end

    test "returns nil for a missing blueprint", %{author: author} do
      assert is_nil(Blueprint.get_authorized_certificate_section_id(-1, author))
    end
  end

  describe "duplicate/2" do
    @page_type_id ResourceType.get_id_by_type("page")
    @container_type_id ResourceType.get_id_by_type("container")
    @keys_to_take [:title, :blueprint_id, :required_survey_resource_id]
    @one_week_ago DateTime.utc_now() |> DateTime.add(-7, :day) |> DateTime.truncate(:second)
    @a_day_later DateTime.utc_now() |> DateTime.add(-6, :day) |> DateTime.truncate(:second)

    @updates %{
      start_date: @one_week_ago,
      end_date: @a_day_later,
      max_attempts: 200,
      retake_mode: :targeted,
      assessment_mode: :traditional,
      late_submit: :disallow,
      late_start: :disallow,
      time_limit: 90,
      grace_period: 100,
      password: "12345",
      scoring_strategy_id: 2,
      review_submission: :disallow,
      feedback_mode: :scheduled,
      feedback_scheduled_date: @a_day_later
    }

    test "section's setting is inherited from a project" do
      # Project and Author
      %{authors: [author]} = project = create_project_with_assocs()

      # Root container
      %{resource: container_resource, revision: container_revision, publication: publication} =
        create_bundle_for(@container_type_id, project, author, nil, nil, title: "Root container")

      # Page resource
      %{resource: page_resource} =
        create_bundle_for(@page_type_id, project, author, publication, nil, graded: true)

      # Link container - page
      assoc_resources([page_resource], container_revision, container_resource, publication)

      # Section and its section_resources
      {:ok, blueprint} =
        insert(:section, base_project: project, open_and_free: true, type: :blueprint)
        |> Sections.create_section_resources(publication)

      # Update page's section_resource
      {:ok, sr_page_blueprint} =
        get_section_resource_by_resource(page_resource)
        |> put_section_resource_fields(@updates)

      section_params =
        Map.merge(Map.take(blueprint, @keys_to_take), %{type: :enrollable, open_and_free: true})

      # Section from product action
      {:ok, duplicate} = Blueprint.duplicate(blueprint, section_params)

      assert duplicate.section_resource_migration_version ==
               Oli.Delivery.Sections.SectionResourceMigration.current_version()

      # Grab graded pages and its section_resources (only 1 at this moment)
      [{page_revision_duplicate, sr_page_duplicate}] =
        DeliveryResolver.graded_pages_revisions_and_section_resources(duplicate.slug)

      # Assert duplicate page is also graded
      assert page_revision_duplicate.graded

      # Assert duplicate data is inherited
      assert sr_page_blueprint.end_date == sr_page_duplicate.end_date
      assert sr_page_blueprint.max_attempts == sr_page_duplicate.max_attempts
      assert sr_page_blueprint.retake_mode == sr_page_duplicate.retake_mode
      assert sr_page_blueprint.assessment_mode == sr_page_duplicate.assessment_mode
      assert sr_page_blueprint.late_submit == sr_page_duplicate.late_submit
      assert sr_page_blueprint.late_start == sr_page_duplicate.late_start
      assert sr_page_blueprint.time_limit == sr_page_duplicate.time_limit
      assert sr_page_blueprint.grace_period == sr_page_duplicate.grace_period
      assert sr_page_blueprint.password == sr_page_duplicate.password
      assert sr_page_blueprint.scoring_strategy_id == sr_page_duplicate.scoring_strategy_id
      assert sr_page_blueprint.review_submission == sr_page_duplicate.review_submission
      assert sr_page_blueprint.feedback_mode == sr_page_duplicate.feedback_mode

      assert sr_page_blueprint.feedback_scheduled_date ==
               sr_page_duplicate.feedback_scheduled_date
    end

    test "copies the immediate source model and ignores an attrs override" do
      %{project: project, publication: publication} = Seeder.base_project_with_resource2()

      project =
        project
        |> Project.trusted_learning_model_changeset(%{learning_model_version: :lkt_aoa})
        |> Repo.update!()

      {:ok, source_section} =
        Sections.create_section_from_source(
          %{
            title: "LKT source Section",
            registration_open: true,
            context_id: UUID.uuid4(),
            base_project_id: project.id,
            publisher_id: project.publisher_id
          },
          project
        )

      {:ok, source_section} = Sections.create_section_resources(source_section, publication)

      assert {:ok, blueprint} =
               Blueprint.duplicate(source_section, %{learning_model_version: :naive})

      assert blueprint.type == :blueprint
      assert blueprint.learning_model_version == :lkt_aoa

      assert {:ok, enrollable_section} =
               Blueprint.duplicate(blueprint, %{
                 type: :enrollable,
                 learning_model_version: :naive
               })

      assert enrollable_section.type == :enrollable
      assert enrollable_section.learning_model_version == :lkt_aoa
    end

    test "duplicates a legacy description over the authoring character limit" do
      %{project: project, publication: publication, institution: institution} =
        Seeder.base_project_with_resource2()

      description = String.duplicate("Legacy description", 20)

      {:ok, blueprint} =
        Sections.create_section(%{
          type: :blueprint,
          title: "Legacy description template",
          description: description,
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: institution.id,
          base_project_id: project.id,
          publisher_id: project.publisher_id
        })
        |> then(fn {:ok, section} -> section end)
        |> Sections.create_section_resources(publication)

      assert {:ok, duplicate} = Blueprint.duplicate(blueprint)
      assert duplicate.description == description
    end
  end

  # Characterization coverage for the mechanics `Blueprint.duplicate/3` delegates
  # to `Oli.Delivery.Sections.SectionCopy`. These pin the behaviour product
  # duplication has today so the extraction of the copy engine, and any later
  # move of this path onto an allowlisted policy, cannot change it silently.
  describe "duplicate/3 mechanics" do
    setup do
      seed = Seeder.base_project_with_resource2()

      {:ok, product} =
        Sections.create_section(%{
          type: :blueprint,
          title: "A Product",
          registration_open: true,
          context_id: UUID.uuid4(),
          base_project_id: seed.project.id,
          publisher_id: seed.project.publisher_id
        })
        |> then(fn {:ok, section} -> section end)
        |> Sections.create_section_resources(seed.publication)

      {:ok, Map.put(seed, :product, product)}
    end

    test "legacy product duplication retains its existing delivery policy behavior", %{
      product: product,
      page1: page
    } do
      policy =
        %Oli.Delivery.DeliveryPolicy{}
        |> Ecto.Changeset.change(section_id: product.id, assessment_time_limit_sec: 120)
        |> Repo.insert!()

      source_page =
        Repo.get_by!(Oli.Delivery.Sections.SectionResource,
          section_id: product.id,
          resource_id: page.id
        )

      {:ok, _} = put_section_resource_fields(source_page, %{delivery_policy_id: policy.id})
      {:ok, duplicate} = Blueprint.duplicate(product)

      copied_page =
        Repo.get_by!(Oli.Delivery.Sections.SectionResource,
          section_id: duplicate.id,
          resource_id: page.id
        )

      assert copied_page.delivery_policy_id == policy.id
    end

    test "deep copies section resources onto new ids", %{product: product} do
      {:ok, duplicate} = Blueprint.duplicate(product)

      source_ids = product.id |> get_resources() |> Enum.map(& &1.id)
      duplicate_ids = duplicate.id |> get_resources() |> Enum.map(& &1.id)

      assert length(duplicate_ids) == length(source_ids)
      assert MapSet.disjoint?(MapSet.new(source_ids), MapSet.new(duplicate_ids))
    end

    test "rewires children onto the duplicate's own section resources", %{product: product} do
      {:ok, duplicate} = Blueprint.duplicate(product)

      duplicate_ids = duplicate.id |> get_resources() |> Enum.map(& &1.id) |> MapSet.new()

      children = duplicate.id |> get_resources() |> Enum.flat_map(& &1.children)

      assert children != []
      assert Enum.all?(children, &MapSet.member?(duplicate_ids, &1))
    end

    test "points root_section_resource_id at the duplicate's own root", %{product: product} do
      {:ok, duplicate} = Blueprint.duplicate(product)

      root = Repo.get(Oli.Delivery.Sections.SectionResource, duplicate.root_section_resource_id)

      assert root.section_id == duplicate.id
      assert duplicate.root_section_resource_id != product.root_section_resource_id
    end

    test "duplicates publication pins as rows owned by the duplicate", %{product: product} do
      {:ok, duplicate} = Blueprint.duplicate(product)

      source_pins = get_pub_mappings(product.id)
      duplicate_pins = get_pub_mappings(duplicate.id)

      assert length(duplicate_pins) == length(source_pins)
      assert Enum.all?(duplicate_pins, &(&1.section_id == duplicate.id))

      assert Enum.map(source_pins, & &1.publication_id) |> Enum.sort() ==
               Enum.map(duplicate_pins, & &1.publication_id) |> Enum.sort()
    end

    test "duplicates instructor activity exclusions", %{product: product, page1: page1} do
      excluded = insert(:resource)

      insert_activity_exclusion!(product.id, page1.id, %{
        kind: :embedded_activity,
        excluded_resource_id: excluded.id
      })

      {:ok, duplicate} = Blueprint.duplicate(product)

      assert exclusion_count(product.id) == 1
      assert exclusion_count(duplicate.id) == 1
    end

    test "duplicates top-level gates but not student exceptions",
         %{product: product, page1: page1} do
      {:ok, gate} =
        create_gating_condition_fixture(%{
          type: :schedule,
          section_id: product.id,
          resource_id: page1.id,
          graded_resource_policy: :allows_review,
          data: %{
            start_datetime: ~U[2026-04-01 12:00:00Z],
            end_datetime: ~U[2026-05-01 12:00:00Z]
          }
        })

      user = insert(:user)

      {:ok, _exception} =
        create_gating_condition_fixture(%{
          type: :schedule,
          section_id: product.id,
          resource_id: page1.id,
          parent_id: gate.id,
          user_id: user.id,
          graded_resource_policy: :allows_review,
          data: %{end_datetime: ~U[2026-06-01 12:00:00Z]}
        })

      {:ok, duplicate} = Blueprint.duplicate(product)

      copied = Gating.list_gating_conditions(duplicate.id)

      assert length(copied) == 1
      assert Enum.all?(copied, &is_nil(&1.parent_id))
      assert Enum.all?(copied, &is_nil(&1.user_id))
    end

    test "a gate that cannot be written rolls the whole duplication back",
         %{product: product, page1: page1} do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Repo.insert_all(Oli.Delivery.Gating.GatingCondition, [
        %{
          type: :schedule,
          section_id: product.id,
          resource_id: page1.id,
          graded_resource_policy: :allows_review,
          data: %Oli.Delivery.Gating.GatingConditionData{
            start_datetime: ~U[2026-05-01 12:00:00Z],
            end_datetime: ~U[2026-04-01 12:00:00Z]
          },
          inserted_at: now,
          updated_at: now
        }
      ])

      sections_before = Repo.aggregate(Oli.Delivery.Sections.Section, :count, :id)

      assert {:error, _reason} = Blueprint.duplicate(product)

      assert Repo.aggregate(Oli.Delivery.Sections.Section, :count, :id) == sections_before
    end

    test "the duplicate is independent of later source edits", %{product: product} do
      {:ok, duplicate} = Blueprint.duplicate(product)

      {:ok, _} = put_section_fields(product, %{title: "Renamed Product"})

      assert Repo.get(Oli.Delivery.Sections.Section, duplicate.id).title != "Renamed Product"
    end

    test "no enrollment is carried over", %{product: product} do
      user = insert(:user)

      {:ok, _} =
        Sections.enroll(user.id, product.id, [
          Lti_1p3.Roles.ContextRoles.get_role(:context_instructor)
        ])

      {:ok, duplicate} = Blueprint.duplicate(product)

      assert Repo.aggregate(
               from(e in Oli.Delivery.Sections.Enrollment, where: e.section_id == ^duplicate.id),
               :count,
               :id
             ) == 0
    end

    def exclusion_count(section_id) do
      Repo.aggregate(
        from(e in ActivityExclusion, where: e.section_id == ^section_id),
        :count,
        :id
      )
    end
  end

  describe "basic blueprint operations" do
    setup do
      Seeder.base_project_with_resource2()
    end

    test "is_author_of_blueprint?/2 correctly identifies authors", %{
      project: project,
      institution: institution,
      author: author
    } do
      {:ok, initial_pub} =
        Oli.TestHelpers.publish_project_fixture(project, "some changes", author.id)

      # Create a course section using the initial publication
      {:ok, section} =
        Sections.create_section(%{
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: institution.id,
          base_project_id: project.id,
          publisher_id: project.publisher_id
        })
        |> then(fn {:ok, section} -> section end)
        |> Sections.create_section_resources(initial_pub)

      {:ok, duplicate} = Blueprint.duplicate(section)

      assert duplicate.type == :blueprint
      refute duplicate.id == section.id
      refute duplicate.slug == section.slug

      assert Blueprint.is_author_of_blueprint?(duplicate.slug, author.id)
      refute Blueprint.is_author_of_blueprint?(section.slug, author.id)
    end

    test "duplicate/1 deep copies a course section, turning it into a blueprint", %{
      project: project,
      institution: institution,
      author: author
    } do
      {:ok, initial_pub} =
        Oli.TestHelpers.publish_project_fixture(project, "some changes", author.id)

      # Create a course section using the initial publication
      {:ok, section} =
        Sections.create_section(%{
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: institution.id,
          base_project_id: project.id,
          publisher_id: project.publisher_id,
          skip_email_verification: true,
          requires_enrollment: true
        })
        |> then(fn {:ok, section} -> section end)
        |> Sections.create_section_resources(initial_pub)

      {:ok, %{id: id} = duplicate} = Blueprint.duplicate(section)

      assert duplicate.type == :blueprint
      assert duplicate.skip_email_verification == true
      assert duplicate.registration_open == true
      assert duplicate.requires_enrollment == true

      assert duplicate.section_resource_migration_version ==
               Oli.Delivery.Sections.SectionResourceMigration.current_version()

      refute duplicate.id == section.id
      refute duplicate.slug == section.slug
      refute duplicate.root_section_resource_id == section.root_section_resource_id

      # Verify section resources were created and migrated
      section_resources = Sections.get_section_resources(duplicate.id)
      assert length(section_resources) > 0

      section_resources
      |> Enum.each(fn sr ->
        assert sr.section_id == duplicate.id
        # revision_id is a field that is populated by the migration
        assert sr.revision_id != nil
      end)

      duped =
        get_resources(id)
        |> Enum.map(fn s -> s.id end)
        |> MapSet.new()

      original =
        get_resources(section.id)
        |> Enum.map(fn s -> s.id end)
        |> MapSet.new()

      assert MapSet.size(duped) == MapSet.size(original)
      assert MapSet.disjoint?(duped, original)

      duped =
        get_pub_mappings(id)
        |> MapSet.new()

      original =
        get_pub_mappings(section.id)
        |> MapSet.new()

      assert MapSet.size(duped) == MapSet.size(original)
    end

    test "duplicate/2 copies template activity exclusions into the created section" do
      %{authors: [author]} = project = create_project_with_assocs()

      %{resource: container_resource, revision: container_revision, publication: publication} =
        create_bundle_for(@container_type_id, project, author, nil, nil, title: "Root container")

      %{resource: page_resource} =
        create_bundle_for(@page_type_id, project, author, publication, nil, graded: true)

      assoc_resources([page_resource], container_revision, container_resource, publication)

      {:ok, blueprint} =
        insert(:section, base_project: project, open_and_free: true, type: :blueprint)
        |> Sections.create_section_resources(publication)

      page_resource_id = page_resource.id

      excluded_activity_resource = insert(:resource)
      excluded_candidate_resource = insert(:resource)

      insert_activity_exclusion!(blueprint.id, page_resource_id, %{
        kind: :embedded_activity,
        excluded_resource_id: excluded_activity_resource.id
      })

      insert_activity_exclusion!(blueprint.id, page_resource_id, %{
        kind: :bank_selection,
        selection_id: "selection-1"
      })

      insert_activity_exclusion!(blueprint.id, page_resource_id, %{
        kind: :bank_candidate,
        selection_id: "selection-1",
        excluded_resource_id: excluded_candidate_resource.id
      })

      section_params = %{
        type: :enrollable,
        title: "Section from Template",
        open_and_free: true,
        blueprint_id: blueprint.id
      }

      assert {:ok, duplicate} = Blueprint.duplicate(blueprint, section_params)

      assert %InstructorCustomizations.PageExclusions{
               section_id: section_id,
               page_resource_id: ^page_resource_id,
               excluded_activity_ids: excluded_activity_ids,
               excluded_selection_ids: excluded_selection_ids,
               excluded_bank_candidate_ids_by_selection: candidates
             } = InstructorCustomizations.get_page_exclusion_view(duplicate, page_resource_id)

      assert section_id == duplicate.id
      assert excluded_activity_ids == MapSet.new([excluded_activity_resource.id])
      assert excluded_selection_ids == MapSet.new(["selection-1"])
      assert candidates == %{"selection-1" => MapSet.new([excluded_candidate_resource.id])}
    end

    test "creating a section from a template preserves the template brand" do
      %{authors: [author]} = project = create_project_with_assocs()

      %{resource: container_resource, revision: container_revision, publication: publication} =
        create_bundle_for(@container_type_id, project, author, nil, nil, title: "Root container")

      %{resource: page_resource} =
        create_bundle_for(@page_type_id, project, author, publication, nil, graded: true)

      assoc_resources([page_resource], container_revision, container_resource, publication)

      brand = insert(:brand)

      {:ok, blueprint} =
        insert(:section,
          base_project: project,
          open_and_free: true,
          type: :blueprint,
          brand: brand
        )
        |> Sections.create_section_resources(publication)

      section_params = %{
        type: :enrollable,
        title: "Section from Template",
        open_and_free: true,
        blueprint_id: blueprint.id
      }

      assert {:ok, duplicate} = Blueprint.duplicate(blueprint, section_params)
      assert duplicate.brand_id == brand.id
    end

    test "list/0 lists all the active products" do
      active_product_id = insert(:section).id
      insert(:section, status: :deleted)

      assert [%Sections.Section{id: ^active_product_id}] = Blueprint.list()
    end

    test "browse/3 lists products and applies paging" do
      product_id = insert(:section).id
      _product_id_2 = insert(:section).id

      assert [%Sections.Section{id: ^product_id}] =
               Blueprint.browse(%Paging{offset: 0, limit: 1}, %Sorting{
                 direction: :asc,
                 field: :title
               })
    end

    test "browse/3 lists products and applies sorting by base project title" do
      project_1 = insert(:project, title: "A")
      project_2 = insert(:project, title: "B")
      product_id_1 = insert(:section, base_project: project_1).id
      product_id_2 = insert(:section, base_project: project_2).id

      assert [%Sections.Section{id: ^product_id_1}, %Sections.Section{id: ^product_id_2}] =
               Blueprint.browse(%Paging{offset: 0, limit: 2}, %Sorting{
                 direction: :asc,
                 field: :base_project_id
               })
    end

    test "browse/3 lists products and applies sorting by amount" do
      product_id_1 = insert(:section, requires_payment: true, amount: Money.new(10, "USD")).id
      product_id_2 = insert(:section, requires_payment: true, amount: Money.new(20, "USD")).id

      assert [%Sections.Section{id: ^product_id_1}, %Sections.Section{id: ^product_id_2}] =
               Blueprint.browse(%Paging{offset: 0, limit: 2}, %Sorting{
                 direction: :asc,
                 field: :requires_payment
               })
    end

    test "browse/3 lists products and applies searching by product title" do
      product_id_1 = insert(:section, title: "A1").id
      _product_id_2 = insert(:section, title: "B1").id

      assert [%Sections.Section{id: ^product_id_1}] =
               Blueprint.browse(
                 %Paging{offset: 0, limit: 2},
                 %Sorting{direction: :asc, field: :title},
                 text_search: "A1"
               )
    end

    test "browse/3 lists products and applies searching by base project title" do
      project_1 = insert(:project, title: "A1")
      project_2 = insert(:project, title: "B1")
      product_id_1 = insert(:section, base_project: project_1).id
      _product_id_2 = insert(:section, base_project: project_2).id

      assert [%Sections.Section{id: ^product_id_1}] =
               Blueprint.browse(
                 %Paging{offset: 0, limit: 2},
                 %Sorting{direction: :asc, field: :title},
                 text_search: "A1"
               )
    end

    @tag :flaky
    test "browse/3 lists products and applies searching by amount" do
      product_id_1 = insert(:section, requires_payment: true, amount: Money.new(500, "USD")).id
      _product_id_2 = insert(:section, requires_payment: true, amount: Money.new(100, "USD")).id

      assert [%Sections.Section{id: ^product_id_1}] =
               Blueprint.browse(
                 %Paging{offset: 0, limit: 2},
                 %Sorting{direction: :asc, field: :title},
                 text_search: "500"
               )
    end

    test "browse/3 lists products and applies filtering by base project" do
      project_1 = insert(:project)
      project_2 = insert(:project)
      product_id_1 = insert(:section, base_project: project_1).id
      _product_id_2 = insert(:section, base_project: project_2).id

      assert [%Sections.Section{id: ^product_id_1}] =
               Blueprint.browse(
                 %Paging{offset: 0, limit: 2},
                 %Sorting{direction: :asc, field: :title},
                 project_id: project_1.id
               )
    end

    test "browse/3 lists products and applies filtering by status" do
      archived_product_id = insert(:section, title: "B", status: :archived).id
      product_id = insert(:section, title: "A").id

      assert [%Sections.Section{id: ^product_id}, %Sections.Section{id: ^archived_product_id}] =
               Blueprint.browse(
                 %Paging{offset: 0, limit: 2},
                 %Sorting{direction: :asc, field: :title},
                 include_archived: true
               )
    end

    test "browse/3 lists products and applies filtering by requires_payment" do
      # Create products with different payment requirements
      free_product = insert(:section, title: "Free", type: :blueprint, requires_payment: false)
      paid_product = insert(:section, title: "Paid", type: :blueprint, requires_payment: true)

      # Filter for products that require payment
      results =
        Blueprint.browse(
          %Paging{offset: 0, limit: 10},
          %Sorting{direction: :asc, field: :title},
          filter_requires_payment: true
        )

      assert Enum.any?(results, &(&1.id == paid_product.id))
      refute Enum.any?(results, &(&1.id == free_product.id))

      # Filter for products that don't require payment
      results =
        Blueprint.browse(
          %Paging{offset: 0, limit: 10},
          %Sorting{direction: :asc, field: :title},
          filter_requires_payment: false
        )

      assert Enum.any?(results, &(&1.id == free_product.id))
      refute Enum.any?(results, &(&1.id == paid_product.id))
    end

    test "browse/3 lists products and applies filtering by tags" do
      # Create an admin for tag operations
      admin = insert(:author, system_role_id: Oli.Accounts.SystemRole.role_id().content_admin)

      # Create tags
      tag1 = insert(:tag, name: "Tag1")
      tag2 = insert(:tag, name: "Tag2")

      # Create products and associate tags
      product1 = insert(:section, title: "Product1", type: :blueprint)
      product2 = insert(:section, title: "Product2", type: :blueprint)
      product3 = insert(:section, title: "Product3", type: :blueprint)

      Oli.Tags.associate_tag_with_section(product1, tag1, actor: admin)
      Oli.Tags.associate_tag_with_section(product2, tag1, actor: admin)
      Oli.Tags.associate_tag_with_section(product2, tag2, actor: admin)

      # Filter by tag1 - should find product1 and product2
      results =
        Blueprint.browse(
          %Paging{offset: 0, limit: 10},
          %Sorting{direction: :asc, field: :title},
          filter_tag_ids: [tag1.id]
        )

      product_ids = Enum.map(results, & &1.id)
      assert product1.id in product_ids
      assert product2.id in product_ids
      refute product3.id in product_ids

      # Filter by tag2 - should find only product2
      results =
        Blueprint.browse(
          %Paging{offset: 0, limit: 10},
          %Sorting{direction: :asc, field: :title},
          filter_tag_ids: [tag2.id]
        )

      product_ids = Enum.map(results, & &1.id)
      refute product1.id in product_ids
      assert product2.id in product_ids
      refute product3.id in product_ids
    end

    test "browse/3 lists products and applies filtering by date range" do
      # Create products with different insertion dates
      old_product =
        insert(:section,
          title: "Old",
          type: :blueprint,
          inserted_at: ~N[2024-01-10 12:00:00]
        )

      middle_product =
        insert(:section,
          title: "Middle",
          type: :blueprint,
          inserted_at: ~N[2024-01-15 12:00:00]
        )

      recent_product =
        insert(:section,
          title: "Recent",
          type: :blueprint,
          inserted_at: ~N[2024-01-20 12:00:00]
        )

      # Filter for products inserted after 2024-01-15
      results =
        Blueprint.browse(
          %Paging{offset: 0, limit: 10},
          %Sorting{direction: :asc, field: :title},
          filter_date_from: ~N[2024-01-15 00:00:00],
          filter_date_field: :inserted_at
        )

      product_ids = Enum.map(results, & &1.id)
      refute old_product.id in product_ids
      assert middle_product.id in product_ids
      assert recent_product.id in product_ids

      # Filter for products within a date range
      results =
        Blueprint.browse(
          %Paging{offset: 0, limit: 10},
          %Sorting{direction: :asc, field: :title},
          filter_date_from: ~N[2024-01-14 00:00:00],
          filter_date_to: ~N[2024-01-16 23:59:59],
          filter_date_field: :inserted_at
        )

      product_ids = Enum.map(results, & &1.id)
      refute old_product.id in product_ids
      assert middle_product.id in product_ids
      refute recent_product.id in product_ids
    end

    test "browse/3 lists products and applies filtering by institution" do
      institution1 = insert(:institution, name: "Institution 1")
      institution2 = insert(:institution, name: "Institution 2")

      product1 =
        insert(:section, title: "Product1", type: :blueprint, institution: institution1)

      product2 =
        insert(:section, title: "Product2", type: :blueprint, institution: institution2)

      product3 = insert(:section, title: "Product3", type: :blueprint, institution: nil)

      # Filter by institution1
      results =
        Blueprint.browse(
          %Paging{offset: 0, limit: 10},
          %Sorting{direction: :asc, field: :title},
          institution_id: institution1.id
        )

      product_ids = Enum.map(results, & &1.id)
      assert product1.id in product_ids
      refute product2.id in product_ids
      refute product3.id in product_ids
    end

    def insert_activity_exclusion!(section_id, page_resource_id, attrs) do
      %ActivityExclusion{}
      |> ActivityExclusion.changeset(section_id, page_resource_id, attrs)
      |> Repo.insert!()
    end

    def get_resources(id) do
      query =
        from(
          s in Oli.Delivery.Sections.SectionResource,
          where: s.section_id == ^id,
          select: s
        )

      Repo.all(query)
    end

    def get_pub_mappings(id) do
      query =
        from(
          s in Oli.Delivery.Sections.SectionsProjectsPublications,
          where: s.section_id == ^id,
          select: s
        )

      Repo.all(query)
    end
  end

  describe "create_blueprint/5" do
    setup do
      Seeder.base_project_with_resource2()
    end

    test "successfully creates a blueprint from a valid project", %{
      project: project,
      author: author
    } do
      {:ok, _publication} =
        Oli.TestHelpers.publish_project_fixture(project, "initial publication", author.id)

      custom_labels = %{"unit" => "Module", "lesson" => "Section"}

      attrs = %{
        "requires_payment" => true,
        "payment_options" => "direct",
        "amount" => %{"currency" => "USD", "amount" => 50}
      }

      {:ok, blueprint} =
        Blueprint.create_blueprint(
          project.slug,
          "Test Blueprint",
          custom_labels,
          nil,
          attrs
        )

      # Verify blueprint basic properties
      assert blueprint.type == :blueprint
      assert blueprint.status == :active
      assert blueprint.title == "Test Blueprint"
      assert blueprint.base_project_id == project.id
      assert blueprint.requires_payment == true
      assert blueprint.payment_options == :direct
      assert blueprint.amount == Money.new(50, "USD")
      assert blueprint.customizations.unit == "Module"
      refute blueprint.open_and_free

      # Verify section resources were created and migrated
      section_resources = Sections.get_section_resources(blueprint.id)
      assert length(section_resources) > 0

      section_resources
      |> Enum.each(fn sr ->
        assert sr.section_id == blueprint.id
        # revision_id is a field that is populated by the migration
        assert sr.revision_id != nil
      end)

      # Verify root section resource is set
      assert blueprint.root_section_resource_id != nil

      # Verify section project publication was created
      section_project_publications =
        from(spp in Oli.Delivery.Sections.SectionsProjectsPublications,
          where: spp.section_id == ^blueprint.id,
          select: spp
        )
        |> Repo.all()

      assert length(section_project_publications) == 1
      assert Enum.at(section_project_publications, 0).project_id == project.id
    end

    test "copies and pins the Project learning model", %{project: project, author: author} do
      project =
        project
        |> Project.trusted_learning_model_changeset(%{learning_model_version: :lkt_aoa})
        |> Repo.update!()

      {:ok, _publication} =
        Oli.TestHelpers.publish_project_fixture(project, "initial publication", author.id)

      {:ok, blueprint} = Blueprint.create_blueprint(project.slug, "LKT Blueprint", %{})

      assert blueprint.learning_model_version == :lkt_aoa

      project
      |> Project.trusted_learning_model_changeset(%{learning_model_version: :naive})
      |> Repo.update!()

      assert Repo.reload!(blueprint).learning_model_version == :lkt_aoa
    end

    test "creates blueprint with default values when attrs not provided", %{
      project: project,
      author: author
    } do
      {:ok, _publication} =
        Oli.TestHelpers.publish_project_fixture(project, "initial publication", author.id)

      {:ok, blueprint} =
        Blueprint.create_blueprint(
          project.slug,
          "Default Blueprint",
          %{}
        )

      # Verify default values
      assert blueprint.requires_payment == false
      assert blueprint.payment_options == :direct_and_deferred
      assert blueprint.pay_by_institution == false
      assert blueprint.registration_open == false
      assert blueprint.grace_period_days == 1
      assert blueprint.amount == Money.new(25, "USD")
      assert blueprint.certificate_enabled == false
    end

    test "returns error when project does not exist" do
      assert {:error, {:invalid_project}} =
               Blueprint.create_blueprint(
                 "non-existent-project",
                 "Test Blueprint",
                 %{}
               )
    end
  end

  describe "blueprint availability based on visibility" do
    setup do
      Seeder.base_project_with_resource2()
    end

    test "is_author_of_blueprint?/2 correctly identifies authors", %{
      project: project,
      institution: institution,
      author: author,
      author2: author2
    } do
      another = Seeder.another_project(author2, institution, "second one")

      {:ok, _} =
        Sections.create_section(%{
          type: :blueprint,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: institution.id,
          base_project_id: another.project.id,
          publisher_id: project.publisher_id
        })

      {:ok, initial_pub} =
        Oli.TestHelpers.publish_project_fixture(project, "some changes", author.id)

      # Create a blueprint using the initial publication
      {:ok, section} =
        Sections.create_section(%{
          type: :blueprint,
          title: "1",
          registration_open: true,
          context_id: UUID.uuid4(),
          institution_id: institution.id,
          base_project_id: project.id,
          publisher_id: project.publisher_id
        })
        |> then(fn {:ok, section} -> section end)
        |> Sections.create_section_resources(initial_pub)

      {:ok, _} = Blueprint.duplicate(section)

      # At this point, the author should only have access to two products (the
      # ones build from the project this author created)
      available = Blueprint.available_products(author, institution)
      assert length(available) == 2

      # We then change the other project to be global visibility, but project
      # does not yet have a publication, so the product created from it is not
      # visible.
      Oli.TestHelpers.update_project_fixture(another.project, %{visibility: :global})
      available = Blueprint.available_products(author, institution)
      assert length(available) == 2

      # After publishing the project, the product is now visible
      {:ok, _} =
        Oli.TestHelpers.publish_project_fixture(another.project, "some changes", author.id)

      available = Blueprint.available_products(author, institution)
      assert length(available) == 3
    end

    test "list_products_not_in_community/1 returns the products that are not associated to the community" do
      [first_section | _tail] = insert_list(2, :section)
      community_visibility = insert(:community_visibility, %{section: first_section})

      assert 2 = length(Blueprint.list())

      assert 1 =
               length(Blueprint.list_products_not_in_community(community_visibility.community_id))
    end
  end
end
