defmodule Oli.Delivery.Certificates.AuditedTest do
  use Oli.DataCase

  import Oli.Factory

  alias Oli.Auditing.Changes
  alias Oli.Delivery.Certificates.Audited
  alias Oli.Delivery.Sections.Certificate

  @thresholds [
    :required_discussion_posts,
    :required_class_notes,
    :min_percentage_for_completion,
    :min_percentage_for_distinction,
    :assessments_apply_to,
    :title,
    :description
  ]

  @logo "data:image/png;base64, iVBORw0KGgo="

  setup do
    project = insert(:project)
    section = insert(:section, base_project: project)

    %{section: section}
  end

  describe "save_certificate_settings/4" do
    test "creates the certificate of the section received and records what it sets", ctx do
      other = insert(:section)

      assert {:ok, %Certificate{} = certificate} =
               Audited.save_certificate_settings(
                 audit_context(),
                 ctx.section,
                 %{
                   "title" => "Biology",
                   "description" => "Course completion",
                   "required_discussion_posts" => 2,
                   "required_class_notes" => 0,
                   "min_percentage_for_completion" => 70.0,
                   "min_percentage_for_distinction" => 90.0,
                   "assessments_apply_to" => :all,
                   "section_id" => other.id
                 },
                 @thresholds
               )

      assert certificate.section_id == ctx.section.id

      event =
        assert_audited(:certificate_settings_changed,
          entity_type: :certificate,
          entity_id: "#{certificate.id}"
        )

      assert {event.section_id, event.project_id} ==
               {ctx.section.id, ctx.section.base_project_id}

      assert event.event_key == "certificate:#{certificate.id}:settings_changed"
      assert event.changes["title"] == %{"operation" => "set", "after" => "Biology"}

      assert event.changes["min_percentage_for_completion"] ==
               %{"operation" => "set", "after" => 70.0}
    end

    test "updates only the fields the form offers and records them", ctx do
      certificate = insert(:certificate, section: ctx.section, admin_name1: "Dr. Smith")

      assert {:ok, updated} =
               Audited.save_certificate_settings(
                 audit_context(),
                 ctx.section,
                 %{min_percentage_for_completion: 60.0, admin_name1: "Crafted"},
                 [:min_percentage_for_completion]
               )

      assert {updated.id, updated.admin_name1} == {certificate.id, "Dr. Smith"}

      event = assert_audited(:certificate_settings_changed, entity_id: "#{certificate.id}")

      assert event.changes == %{
               "min_percentage_for_completion" => %{
                 "operation" => "set",
                 "before" => 50.0,
                 "after" => 60.0
               }
             }
    end

    test "a save that changes nothing records nothing", ctx do
      certificate = insert(:certificate, section: ctx.section)

      assert {:ok, _certificate} =
               Audited.save_certificate_settings(
                 audit_context(),
                 ctx.section,
                 %{"title" => certificate.title, "required_class_notes" => 1},
                 @thresholds
               )

      assert audit_events(:certificate_settings_changed) == []
    end

    test "a logo records only that it changed, never the image", ctx do
      insert(:certificate, section: ctx.section)

      assert {:ok, %Certificate{logo1: @logo}} =
               Audited.save_certificate_settings(
                 audit_context(),
                 ctx.section,
                 %{logo1: @logo},
                 [:logo1]
               )

      event = assert_audited(:certificate_settings_changed)
      assert event.changes == %{"logo1" => Changes.secret_record()}
      refute inspect(stored_audit_fields(event)) =~ "iVBORw0KGgo"
    end

    test "invalid values return the changeset and record nothing", ctx do
      certificate = insert(:certificate, section: ctx.section)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.save_certificate_settings(
                 audit_context(),
                 ctx.section,
                 %{min_percentage_for_completion: 95.0, min_percentage_for_distinction: 80.0},
                 @thresholds
               )

      assert Repo.get!(Certificate, certificate.id).min_percentage_for_completion == 50.0
      assert audit_events(:certificate_settings_changed) == []
    end

    test "nothing is saved with an invalid context", ctx do
      certificate = insert(:certificate, section: ctx.section)

      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.save_certificate_settings(
                 invalid_audit_context(audit_context()),
                 ctx.section,
                 %{min_percentage_for_completion: 60.0},
                 @thresholds
               )

      assert Repo.get!(Certificate, certificate.id).min_percentage_for_completion == 50.0
    end

    test "a command inside another transaction is rejected", ctx do
      assert {:ok, {:error, :nested_transaction}} =
               Repo.transaction(fn ->
                 Audited.save_certificate_settings(
                   audit_context(),
                   ctx.section,
                   %{title: "T"},
                   @thresholds
                 )
               end)
    end
  end

  describe "remove_certificate_logo/3" do
    test "removes only that logo and records that it changed", ctx do
      certificate = insert(:certificate, section: ctx.section, logo1: @logo, logo2: @logo)

      assert {:ok, %Certificate{logo1: nil, logo2: @logo}} =
               Audited.remove_certificate_logo(audit_context(), ctx.section, :logo1)

      event = assert_audited(:certificate_settings_changed, entity_id: "#{certificate.id}")
      assert event.changes == %{"logo1" => Changes.secret_record()}
    end

    test "a section without a certificate is not found", ctx do
      assert {:error, :not_found} =
               Audited.remove_certificate_logo(audit_context(), ctx.section, :logo1)
    end

    test "only a logo field can be removed", ctx do
      certificate = insert(:certificate, section: ctx.section, admin_name1: "Dr. Smith")

      assert {:error, :invalid_request} =
               Audited.remove_certificate_logo(audit_context(), ctx.section, :admin_name1)

      assert Repo.get!(Certificate, certificate.id).admin_name1 == "Dr. Smith"
    end
  end
end
