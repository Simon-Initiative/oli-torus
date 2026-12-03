defmodule Oli.Delivery.Sections.AuditedSettingsTest do
  use Oli.DataCase

  import Ecto.Query, only: [from: 2]
  import Oli.Factory

  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections.Audited
  alias Oli.Delivery.Sections.{Section, SectionResource}
  alias Oli.Resources.Collaboration.CollabSpaceConfig
  alias Oli.Utils.Seeder

  setup do
    author = insert(:author)

    seeds =
      Seeder.Project.create_sample_project(%{}, author,
        project_tag: :project,
        publication_tag: :publication
      )

    survey = create_project_survey_fixture(seeds.project, author)
    Seeder.Project.ensure_published(seeds, seeds.publication)
    publication = Oli.Publishing.get_latest_published_publication_by_slug(seeds.project.slug)

    {:ok, section} =
      Audited.create_section_from_publication(
        audit_context(),
        publication,
        %{
          title: "Settings",
          type: :enrollable,
          base_project_id: seeds.project.id,
          context_id: UUID.uuid4(),
          open_and_free: true
        },
        rebuild: true
      )

    %{section: section, survey: survey, instructor: insert(:user)}
  end

  describe "settings forms" do
    test "write only the allowed fields and record the audited ones that changed", %{
      section: section,
      instructor: instructor
    } do
      context = Context.for_actor(instructor, source: :ui)

      assert {:ok, updated} =
               Audited.update_section_settings(
                 context,
                 section,
                 %{
                   "title" => "Renamed",
                   "grace_period_days" => "5",
                   "context_id" => "pushed",
                   "registration_open" => "true"
                 },
                 [:title, :grace_period_days]
               )

      assert {updated.title, updated.grace_period_days, updated.context_id,
              updated.registration_open} ==
               {"Renamed", 5, section.context_id, section.registration_open}

      event =
        assert_audited(:section_settings_changed,
          section_id: section.id,
          actor: instructor,
          source: :ui
        )

      assert Map.keys(event.changes) == ["title"]

      assert {event.entity_type, event.event_key} ==
               {:section, "section:#{section.id}:settings_changed"}

      payment =
        assert_audited(:payment_settings_changed,
          section_id: section.id,
          actor: instructor,
          source: :ui
        )

      stored = Repo.get!(Section, section.id)

      assert payment.changes == %{
               "grace_period_days" => %{"operation" => "set", "before" => 0, "after" => 5}
             }

      assert stored.grace_period_days == 5
    end

    test "the price is recorded with its currency, and an unchanged price records nothing", %{
      section: section
    } do
      allowed = [:amount, :requires_payment]

      assert {:ok, priced} =
               Audited.update_section_settings(
                 audit_context(),
                 section,
                 %{"amount" => Money.new(:USD, "30"), "requires_payment" => "true"},
                 allowed
               )

      assert %{changes: %{"amount" => %{"currency" => "USD", "after" => "30"}}} =
               assert_audited(:pricing_changed, section_id: section.id)

      assert %{changes: %{"requires_payment" => %{"before" => false, "after" => true}}} =
               assert_audited(:payment_settings_changed, section_id: section.id)

      assert {:ok, _} =
               Audited.update_section_settings(
                 audit_context(),
                 priced,
                 %{"amount" => Money.new(:USD, "30.00")},
                 allowed
               )

      assert length(audit_events(:pricing_changed, section_id: section.id)) == 1
    end

    test "the generic writer refuses payment and price fields", %{section: section} do
      for attrs <- [%{amount: Money.new(:USD, "5")}, %{requires_payment: true}] do
        assert {:error, :protected} = Oli.Delivery.Sections.update_section(section, attrs)
      end
    end

    test "a save that changes nothing records nothing", %{section: section} do
      assert {:ok, _} =
               Audited.update_section_settings(
                 audit_context(),
                 section,
                 %{title: section.title},
                 [:title]
               )

      assert audit_events(:section_settings_changed, section_id: section.id) == []
    end

    test "fields no settings form writes are refused", %{section: section} do
      for field <- [
            :grade_passback_enabled,
            :context_id,
            :assistant_enabled,
            :previous_next_index
          ] do
        assert {:error, :invalid_request} =
                 Audited.update_section_settings(audit_context(), section, %{}, [field])
      end
    end

    test "the publication update policy has its own event", %{section: section} do
      assert {:ok, _} =
               Audited.update_section_settings(
                 audit_context(),
                 section,
                 %{apply_major_updates: true},
                 [:apply_major_updates]
               )

      event = assert_audited(:publication_update_policy_changed, section_id: section.id)
      assert event.project_id == section.base_project_id
      assert audit_events(:section_settings_changed, section_id: section.id) == []
    end

    test "archiving and reactivating through the status field", %{section: section} do
      assert {:ok, archived} =
               Audited.update_section_settings(
                 audit_context(),
                 section,
                 %{status: :archived},
                 [:status]
               )

      assert_audited(:section_archived, section_id: section.id)
      assert audit_events(:section_settings_changed, section_id: section.id) == []

      assert {:ok, _} =
               Audited.update_section_settings(
                 audit_context(),
                 archived,
                 %{status: :active},
                 [:status]
               )

      event = assert_audited(:section_settings_changed, section_id: section.id)

      assert event.changes["status"] == %{
               "operation" => "set",
               "before" => "archived",
               "after" => "active"
             }
    end

    test "nothing is written when the event cannot be recorded", %{section: section} do
      reject_audit_inserts()

      assert {:error, %Oli.Auditing.Error{code: :insert_failed}} =
               capture_log_result(fn ->
                 Audited.update_section_settings(
                   audit_context(),
                   section,
                   %{title: "Unrecorded"},
                   [:title]
                 )
               end)

      assert Repo.get!(Section, section.id).title == section.title
    end

    test "a large description is saved and recorded by its size and hash", %{section: section} do
      # Over the 64 KiB limit on an event's changes if it were recorded whole
      description = String.duplicate("A long course description. ", 3_000)

      assert {:ok, updated} =
               Audited.update_section_settings(
                 audit_context(),
                 section,
                 %{description: description},
                 [:description]
               )

      assert updated.description == description

      event = assert_audited(:section_settings_changed, section_id: section.id)

      assert %{"value_omitted" => true, "value_bytes" => bytes, "value_sha256" => _} =
               event.changes["description"]["after"]

      assert bytes > 12 * 1024
    end

    test "nothing is written when the event fails validation before any SQL", %{
      section: section
    } do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.update_section_settings(
                 invalid_audit_context(audit_context()),
                 section,
                 %{title: "Unrecorded"},
                 [:title]
               )

      assert Repo.get!(Section, section.id).title == section.title
    end
  end

  describe "DOT settings" do
    test "a prompt longer than 2,000 characters is recorded cut, with its length and hash", %{
      section: section
    } do
      prompt = String.duplicate("a", 2_100)

      assert {:ok, updated} =
               Audited.update_section_dot(
                 audit_context(),
                 section,
                 %{page_prompt_template: prompt},
                 [:page_prompt_template]
               )

      assert updated.page_prompt_template == prompt

      event = assert_audited(:dot_settings_changed, section_id: section.id)
      recorded = event.changes["page_prompt_template"]["after"]
      assert String.length(recorded["prompt"]) == 2_000
      assert recorded["prompt_length"] == 2_100
      assert event.details["prompt_truncated"] == true

      # An edit after the cut keeps the same recorded text but changes the hash
      edited = String.duplicate("a", 2_050) <> String.duplicate("b", 50)

      assert {:ok, _} =
               Audited.update_section_dot(
                 audit_context(),
                 updated,
                 %{page_prompt_template: edited},
                 [:page_prompt_template]
               )

      [_first, second] = audit_events(:dot_settings_changed, section_id: section.id)
      %{"before" => before, "after" => after_edit} = second.changes["page_prompt_template"]

      assert before["prompt"] == after_edit["prompt"]
      assert before["prompt_sha256"] != after_edit["prompt_sha256"]
    end

    test "settings forms cannot write DOT settings, nor DOT commands other settings", %{
      section: section
    } do
      assert {:error, :invalid_request} =
               Audited.update_section_dot(audit_context(), section, %{}, [:title])

      assert {:error, :invalid_request} =
               Audited.update_section_settings(audit_context(), section, %{}, [:triggers_enabled])
    end
  end

  describe "certificates toggle" do
    test "records turning certificates on and nothing when unchanged", %{section: section} do
      assert {:ok, %Section{certificate_enabled: true} = enabled} =
               Audited.set_certificate_enabled(audit_context(), section, true)

      assert {:ok, _same} = Audited.set_certificate_enabled(audit_context(), enabled, true)

      event =
        assert_audited(:certificate_settings_changed,
          entity_type: :section,
          entity_id: "#{section.id}"
        )

      assert event.section_id == section.id

      assert event.changes == %{
               "certificate_enabled" => %{
                 "operation" => "set",
                 "before" => false,
                 "after" => true
               }
             }

      assert audit_events(:section_settings_changed, section_id: section.id) == []
    end

    test "a product records the product as entity" do
      product = insert(:section, type: :blueprint, certificate_enabled: true)

      assert {:ok, %Section{certificate_enabled: false}} =
               Audited.set_certificate_enabled(audit_context(), product, false)

      assert_audited(:certificate_settings_changed, entity_type: :product)
    end

    test "rejects a value that is not a boolean", %{section: section} do
      assert {:error, :invalid_request} =
               Audited.set_certificate_enabled(audit_context(), section, "on")
    end
  end

  describe "required survey" do
    test "is required and removed with a settings event", %{section: section, survey: survey} do
      assert {:ok, with_survey} = Audited.create_section_survey(audit_context(), section)
      assert with_survey.required_survey_resource_id == survey.resource_id

      assert {:error, :survey_already_required} =
               Audited.create_section_survey(audit_context(), with_survey)

      assert {:ok, without_survey} = Audited.delete_section_survey(audit_context(), with_survey)
      assert without_survey.required_survey_resource_id == nil

      assert {:error, :no_required_survey} =
               Audited.delete_section_survey(audit_context(), without_survey)

      assert [created, deleted] =
               audit_events(:section_settings_changed, section_id: section.id)

      assert created.changes["required_survey_resource_id"]["after"] == survey.resource_id
      assert deleted.changes["required_survey_resource_id"]["after"] == nil
    end
  end

  describe "discussions" do
    test "the course board records its configuration and the section flag", %{
      section: section
    } do
      assert {:ok, %{section: updated, section_resource: root}} =
               Audited.update_course_discussions(audit_context(), section, %{status: :enabled})

      assert {updated.contains_discussions, root.collab_space_config.status} == {true, :enabled}

      event = assert_audited(:discussion_settings_changed, section_id: section.id)
      assert event.entity_type == :section
      assert event.changes["contains_discussions"]["after"] == true

      assert {:ok, %{section: unchanged_flag}} =
               Audited.update_course_discussions(audit_context(), updated, %{auto_accept: false})

      assert unchanged_flag.contains_discussions

      [_, auto_accept] = audit_events(:discussion_settings_changed, section_id: section.id)
      assert Map.keys(auto_accept.changes) == ["auto_accept"]
    end

    test "a section without a root container is not found" do
      section = insert(:section, root_section_resource_id: nil)

      assert {:error, :not_found} =
               Audited.update_course_discussions(audit_context(), section, %{status: :enabled})
    end

    test "a page records its configuration as a resource of the section", %{section: section} do
      page = first_page(section)

      assert {:ok, %{section_resource: updated_page}} =
               Audited.update_page_discussions(
                 audit_context(),
                 section,
                 page.resource_id,
                 %{status: :enabled, threaded: false}
               )

      assert %CollabSpaceConfig{status: :enabled, threaded: false} =
               updated_page.collab_space_config

      event =
        assert_audited(:discussion_settings_changed,
          section_id: section.id,
          resource_id: page.resource_id
        )

      assert {event.entity_type, event.entity_id} == {:resource, to_string(page.resource_id)}
    end
  end

  describe "generic section resource writer" do
    test "refuses the discussion configuration", %{section: section} do
      page = first_page(section)

      assert {:error, :protected} =
               Oli.Delivery.Sections.update_section_resource(page, %{
                 collab_space_config: %{status: :enabled}
               })

      assert Repo.get!(SectionResource, page.id).collab_space_config == page.collab_space_config
    end
  end

  # A curriculum entry other than the root container.
  defp first_page(section) do
    Repo.one!(
      from(sr in SectionResource,
        where: sr.section_id == ^section.id and sr.id != ^section.root_section_resource_id,
        order_by: sr.id,
        limit: 1
      )
    )
  end

  defp capture_log_result(fun) do
    {result, _log} = ExUnit.CaptureLog.with_log(fun)
    result
  end
end
