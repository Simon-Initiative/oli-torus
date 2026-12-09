defmodule OliWeb.Admin.AuditLog.ValueLabelsTest do
  use ExUnit.Case, async: true

  alias Oli.Accounts.SystemRole
  alias Oli.Auditing.{Context, EventCatalog}
  alias Oli.Authoring.Course.Project
  alias Oli.Authoring.Course.ProjectAttributes.License
  alias Oli.Delivery.Gating.GatingCondition
  alias Oli.Delivery.Sections.{GrantedCertificate, Section, SectionResource}
  alias Oli.Institutions.Institution
  alias Oli.Resources.Collaboration.Post
  alias Oli.Resources.{Revision, ScoringStrategy}
  alias OliWeb.Admin.AuditLog.ValueLabels

  # The stored values each entry may name, read from the schema that stores them.
  @stored_values %{
    {:project_settings, "visibility"} => {Project, :visibility},
    {:project_settings, "license_type"} => {License, :license_type},
    {:project_settings, "learning_model_version"} => {Project, :learning_model_version},
    {:section_lifecycle, "class_modality"} => {Section, :class_modality},
    {:payments, "payment_options"} => {Section, :payment_options},
    {:payments, "grace_period_strategy"} => {Section, :grace_period_strategy},
    {:any, "purpose"} => {Revision, :purpose},
    {:any, "replacement_strategy"} => {SectionResource, :replacement_strategy},
    {:gating, "type"} => {GatingCondition, :type},
    {:gating, "graded_resource_policy"} => {GatingCondition, :graded_resource_policy},
    {:gating, "scheduling_type"} => {SectionResource, :scheduling_type},
    {:post, "status"} => {Post, :status},
    {:certificates, "state"} => {GrantedCertificate, :state},
    {:organizations, "research_consent"} => {Institution, :research_consent},
    {:student_exceptions, "scoring_strategy_id"} => :scoring_strategy,
    {:any, "scoring_strategy_id"} => :scoring_strategy,
    {:any, "system_role_id"} => :system_role,
    {:any, "batch_scoring"} => :boolean,
    {:assessment_settings, "allow_hints"} => :boolean,
    {:authoring_configuration, "graded"} => :boolean,
    {:authoring_configuration, "retake_mode"} => {Revision, :retake_mode},
    {:authoring_configuration, "assessment_mode"} => {Revision, :assessment_mode},
    {:authoring_configuration, "replacement_strategy"} => {Revision, :replacement_strategy},
    {:any, "assessment_mode"} => {SectionResource, :assessment_mode},
    {:any, "retake_mode"} => {SectionResource, :retake_mode},
    {:any, "feedback_mode"} => {SectionResource, :feedback_mode},
    {:any, "review_submission"} => {SectionResource, :review_submission},
    {:any, "late_start"} => {SectionResource, :late_start},
    {:any, "late_submit"} => {SectionResource, :late_submit}
  }

  describe "label/3" do
    test "names a value by the screen of the event's family" do
      assert ValueLabels.label(:project_settings_changed, "visibility", "global") == "Open"
      assert ValueLabels.label(:project_settings_changed, :license_type, "cc_by") =~ "CC BY"
      assert ValueLabels.label(:gating_changed, "type", "always_open") == "Always available"

      # A section's visibility, a discount's type, or an unknown event has no screen name.
      assert ValueLabels.label(:section_created, "visibility", "global") == nil
      assert ValueLabels.label(:discount_changed, "type", "always_open") == nil
      assert ValueLabels.label(nil, "visibility", "global") == nil
    end

    test "prefers the family's name over the one for any event, and shows both scheduler names" do
      assert ValueLabels.label(:student_exception_updated, "scoring_strategy_id", 3) == "Last"

      assert ValueLabels.label(:assessment_settings_changed, "scoring_strategy_id", 3) ==
               "Most recent"

      assert ValueLabels.label(nil, "system_role_id", 4) == "Content Admin"

      assert ValueLabels.label(:curriculum_schedule_changed, "scheduling_type", "read_by") ==
               "Read by / Suggested by"
    end

    test "is nil for values that read well as stored" do
      assert ValueLabels.label(:authoring_settings_changed, "purpose", "foundation") == nil
      assert ValueLabels.label(:project_settings_changed, "visibility", "public") == nil
    end
  end

  describe "field_title/2" do
    test "gives the title of the event family's screen" do
      assert ValueLabels.field_title(:assessment_settings_changed, "assessment_mode") ==
               "Presentation"

      assert ValueLabels.field_title(:authoring_settings_changed, "batch_scoring") ==
               "Scoring policy"

      assert ValueLabels.field_title(:student_exception_updated, :end_date) == "Due date"
      assert ValueLabels.field_title(:project_settings_changed, "assessment_mode") == nil
      assert ValueLabels.field_title(nil, "end_date") == nil
    end

    test "titles only fields the family's events record" do
      for {family, titles} <- ValueLabels.field_titles(), field <- Map.keys(titles) do
        recorded =
          family
          |> EventCatalog.family_events()
          |> Enum.flat_map(&Map.keys(EventCatalog.contract!(&1).change_fields))
          |> Enum.map(&Atom.to_string/1)

        assert field in recorded, "#{family} does not record #{field}"
      end
    end
  end

  test "names every source the envelope accepts" do
    assert Enum.sort(ValueLabels.named_sources()) == Enum.sort(Context.sources())
  end

  test "every entry names only values its schema stores" do
    for entry <- ValueLabels.entries() do
      key = {entry.scope, entry.field}
      assert Map.has_key?(@stored_values, key), "no schema declared for #{inspect(key)}"

      stored = stored_values(Map.fetch!(@stored_values, key))
      unknown = Map.keys(entry.names) -- stored

      assert unknown == [], "#{inspect(key)} names values no longer stored: #{inspect(unknown)}"
    end
  end

  defp stored_values({schema, field}),
    do: schema |> Ecto.Enum.values(field) |> Enum.map(&Atom.to_string/1)

  defp stored_values(:scoring_strategy), do: Enum.map(ScoringStrategy.get_types(), & &1.id)
  defp stored_values(:system_role), do: Map.values(SystemRole.role_id())
  defp stored_values(:boolean), do: [true, false]
end
