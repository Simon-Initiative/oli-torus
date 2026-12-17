defmodule Oli.Delivery.Certificates.AuditedTest do
  use Oli.DataCase
  use Oban.Testing, repo: Oli.Repo

  import Oli.Factory

  alias Oli.Auditing.{Changes, Context}
  alias Oli.Delivery.Certificates.Audited
  alias Oli.Delivery.Sections.{Certificate, GrantedCertificate}
  alias Oli.Delivery.Sections.Certificates.Workers.GeneratePdf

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

  describe "decide_certificate/6" do
    setup ctx do
      %{certificate: insert(:certificate, section: ctx.section), student: insert(:user)}
    end

    test "creates the certificate of a student without one, issued by the actor", ctx do
      instructor = insert(:user)

      assert {:ok, %GrantedCertificate{} = granted} =
               Audited.decide_certificate(
                 Context.for_actor(instructor, source: :ui),
                 ctx.section,
                 ctx.student.id,
                 :create,
                 :earned
               )

      assert {granted.certificate_id, granted.user_id, granted.state} ==
               {ctx.certificate.id, ctx.student.id, :earned}

      assert {granted.issued_by, granted.issued_by_type} == {instructor.id, :user}

      event =
        assert_audited(:certificate_decision_changed,
          actor: instructor,
          entity_type: :granted_certificate,
          entity_id: "#{granted.id}",
          affected_user_id: ctx.student.id
        )

      assert {event.section_id, event.project_id} ==
               {ctx.section.id, ctx.section.base_project_id}

      assert event.event_key == "granted_certificate:#{granted.id}:decision_changed"

      assert event.changes == %{
               "state" => %{"operation" => "set", "after" => "earned"},
               "with_distinction" => %{"operation" => "set", "after" => false}
             }

      assert_enqueued(
        worker: GeneratePdf,
        args: %{"granted_certificate_id" => granted.id, "send_email?" => false}
      )
    end

    test "creating a certificate the student already has fails and records nothing", ctx do
      insert(:granted_certificate, certificate: ctx.certificate, user: ctx.student)

      assert {:error, %Ecto.Changeset{}} =
               Audited.decide_certificate(
                 audit_context(),
                 ctx.section,
                 ctx.student.id,
                 :create,
                 :denied
               )

      assert audit_events(:certificate_decision_changed) == []
    end

    test "a pending decision changes only the state", ctx do
      pending =
        insert(:granted_certificate,
          certificate: ctx.certificate,
          user: ctx.student,
          state: :pending,
          with_distinction: true
        )

      assert {:ok, earned} =
               Audited.decide_certificate(
                 audit_context(),
                 ctx.section,
                 ctx.student.id,
                 :pending,
                 :earned
               )

      assert {earned.state, earned.guid, earned.with_distinction} ==
               {:earned, pending.guid, true}

      event = assert_audited(:certificate_decision_changed, entity_id: "#{pending.id}")

      assert event.changes == %{
               "state" => %{"operation" => "set", "before" => "pending", "after" => "earned"}
             }

      assert_enqueued(
        worker: GeneratePdf,
        args: %{"granted_certificate_id" => pending.id, "send_email?" => false}
      )
    end

    test "a pending decision on a decided certificate changes nothing", ctx do
      earned =
        insert(:granted_certificate,
          certificate: ctx.certificate,
          user: ctx.student,
          state: :earned,
          url: "https://example.com/certificate.pdf"
        )

      assert {:error, :invalid_request} =
               Audited.decide_certificate(
                 audit_context(),
                 ctx.section,
                 ctx.student.id,
                 :pending,
                 :denied
               )

      assert Repo.get!(GrantedCertificate, earned.id) |> Map.take([:state, :url, :guid]) ==
               Map.take(earned, [:state, :url, :guid])

      assert audit_events(:certificate_decision_changed) == []
    end

    test "an edit gets a new GUID, loses the PDF, and schedules a new one when approved", ctx do
      denied =
        insert(:granted_certificate,
          certificate: ctx.certificate,
          user: ctx.student,
          state: :denied,
          url: "https://example.com/certificate.pdf",
          student_email_sent: true
        )

      assert {:ok, earned} =
               Audited.decide_certificate(
                 audit_context(),
                 ctx.section,
                 ctx.student.id,
                 :edit,
                 :earned
               )

      assert {earned.state, earned.url, earned.student_email_sent} == {:earned, nil, false}
      assert earned.guid != denied.guid

      event = assert_audited(:certificate_decision_changed, entity_id: "#{denied.id}")

      assert event.changes == %{
               "state" => %{"operation" => "set", "before" => "denied", "after" => "earned"}
             }

      assert_enqueued(
        worker: GeneratePdf,
        args: %{"granted_certificate_id" => denied.id, "send_email?" => false}
      )
    end

    test "an edit can leave the PDF unscheduled", ctx do
      insert(:granted_certificate,
        certificate: ctx.certificate,
        user: ctx.student,
        state: :denied
      )

      assert {:ok, %GrantedCertificate{state: :earned}} =
               Audited.decide_certificate(
                 audit_context(),
                 ctx.section,
                 ctx.student.id,
                 :edit,
                 :earned,
                 generate_pdf?: false
               )

      refute_enqueued(worker: GeneratePdf)
    end

    test "an edit of the current state records nothing", ctx do
      earned =
        insert(:granted_certificate,
          certificate: ctx.certificate,
          user: ctx.student,
          state: :earned
        )

      assert {:ok, edited} =
               Audited.decide_certificate(
                 audit_context(),
                 ctx.section,
                 ctx.student.id,
                 :edit,
                 :earned,
                 generate_pdf?: false
               )

      assert edited.guid != earned.guid
      assert audit_events(:certificate_decision_changed) == []
    end

    test "an edit or a pending decision needs the student's certificate in the section", ctx do
      other_section = insert(:section)
      other_certificate = insert(:certificate, section: other_section)
      insert(:granted_certificate, certificate: other_certificate, user: ctx.student)

      for branch <- [:edit, :pending] do
        assert {:error, :not_found} =
                 Audited.decide_certificate(
                   audit_context(),
                   ctx.section,
                   ctx.student.id,
                   branch,
                   :denied
                 )
      end
    end

    test "a section without a certificate is not found" do
      assert {:error, :not_found} =
               Audited.decide_certificate(
                 audit_context(),
                 insert(:section),
                 insert(:user).id,
                 :create,
                 :earned
               )
    end

    test "only an account decides, with a known branch, as earned or denied", ctx do
      system = Context.for_system(:playwright_setup, source: :scenario)

      for {context, branch, state} <- [
            {system, :create, :earned},
            {audit_context(), :approve, :earned},
            {audit_context(), :create, :pending}
          ] do
        assert {:error, :invalid_request} =
                 Audited.decide_certificate(context, ctx.section, ctx.student.id, branch, state)
      end
    end

    test "nothing is saved with an invalid context", ctx do
      assert {:error, %Ecto.Changeset{valid?: false}} =
               Audited.decide_certificate(
                 invalid_audit_context(audit_context()),
                 ctx.section,
                 ctx.student.id,
                 :create,
                 :earned
               )

      refute Repo.get_by(GrantedCertificate, user_id: ctx.student.id)
      refute_enqueued(worker: GeneratePdf)
    end
  end
end
