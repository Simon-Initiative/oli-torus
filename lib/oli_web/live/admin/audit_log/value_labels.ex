defmodule OliWeb.Admin.AuditLog.ValueLabels do
  @moduledoc """
  The names the settings screens show for stored values, so the Audit Log can show both: the
  stored value first, then the screen's name, as in `global (Open)` or `2 (Best)`. It also
  holds the titles screens give some fields, as in "Assessment mode (Presentation)", and what
  each event source means, as in `api (Web app, through API)`.

  Only fields whose screens use clearly different words get a copied name. Values that differ
  from their screen names only in capitals and underscores, such as `one_at_a_time` and "One at
  a time", get names formatted from their schema's values, and the Audit Log shows only the
  formatted name.

  ## Where the names come from

    * Modules that already hold the names a screen shows are reused, so those stay current:
      `Oli.Authoring.Course.CreativeCommons` (licenses), `Oli.Delivery.Gating.ConditionTypes`
      (gating conditions), and `Oli.Accounts.SystemRole.label/1`.
    * The rest are copied from their screens; each entry names the file it was copied from.

  A field can mean different things in different events (`visibility` of a project or of a
  section, `type` of a gating condition or of a discount), so an entry can be limited to one
  event family. An entry can also depend on the event: the student exceptions screen calls
  scoring strategy 3 "Last", while the other screens call it "Most Recent".

  ## Known limitation

  A copied name does not follow its screen. If a screen renames an option and this module is
  not updated, the Audit Log keeps showing the old name. The stored value, shown first, stays
  correct, so the row never misstates what was saved; only the name in parentheses is stale.
  A renamed or removed stored value is caught: the test of this module compares every entry
  with the values its schema accepts. A new stored value without an entry shows as stored.

  The way to remove the limitation is one source per name: a domain function, such as
  `Oli.Authoring.Course.Project.visibility_label/1`, that both the screen and this module call.
  That changes every screen listed below, so it is left for a separate change.
  """

  alias Oli.Accounts.SystemRole
  alias Oli.Auditing.EventCatalog
  alias Oli.Authoring.Course.CreativeCommons
  alias Oli.Delivery.Gating.ConditionTypes
  alias Oli.Delivery.Sections.SectionResource
  alias Oli.Resources.ScoringStrategy

  @typedoc "Event family the entry applies to, or `:any`."
  @type scope :: atom()

  @typedoc "An entry: where it applies, the field, and the name of each stored value."
  @type entry :: %{
          scope: scope(),
          field: String.t(),
          names: %{optional(String.t() | integer()) => String.t()}
        }

  @license_names Map.new(CreativeCommons.cc_options(), fn {value, %{text: text}} ->
                   {Atom.to_string(value), text}
                 end)

  @gating_type_names Map.new(ConditionTypes.types(), fn {text, module} ->
                       {Atom.to_string(module.type()), text}
                     end)

  @system_role_names Map.new(Map.values(SystemRole.role_id()), &{&1, SystemRole.label(&1)})

  # Average, Best, Most recent, Total: the names the screens show, apart from capitals.
  @scoring_strategy_names Map.new(
                            ScoringStrategy.get_types(),
                            &{&1.id, &1.type |> String.replace("_", " ") |> String.capitalize()}
                          )

  # Assessment settings whose screens show the stored value formatted, as "One at a time".
  @formatted_names Map.new(
                     ~w(assessment_mode retake_mode feedback_mode review_submission late_start
                        late_submit)a,
                     fn field ->
                       {Atom.to_string(field),
                        Map.new(Ecto.Enum.values(SectionResource, field), fn value ->
                          value = Atom.to_string(value)
                          {value, value |> String.replace("_", " ") |> String.capitalize()}
                        end)}
                     end
                   )

  @entries [
             # lib/oli_web/live/projects/visibility.ex
             %{
               scope: :project_settings,
               field: "visibility",
               names: %{
                 "authors" => "Project authors",
                 "global" => "Open",
                 "selected" => "Restricted"
               }
             },
             # lib/oli_web/live/workspaces/course_author/overview_live.ex, through CreativeCommons
             %{scope: :project_settings, field: "license_type", names: @license_names},
             # lib/oli_web/live/workspaces/course_author/learning_proficiency_live.ex
             %{
               scope: :project_settings,
               field: "learning_model_version",
               names: %{"naive" => "Legacy framework (v1)", "lkt_aoa" => "LKT-AOA framework (v2)"}
             },
             # lib/oli_web/live/new_course/name_course.ex
             %{
               scope: :section_lifecycle,
               field: "class_modality",
               names: %{
                 "in_person" => "Only in person",
                 "online" => "Only online",
                 "hybrid" => "Both in person and online",
                 "never" => "Never, it's a self paced course"
               }
             },
             # lib/oli_web/live/sections/paywall_settings.ex
             %{
               scope: :payments,
               field: "payment_options",
               names: %{
                 "direct" => "Pay by credit card only",
                 "deferred" => "Pay by payment code only",
                 "direct_and_deferred" => "Pay by credit card or payment code"
               }
             },
             # lib/oli_web/live/sections/paywall_settings.ex
             %{
               scope: :payments,
               field: "grace_period_strategy",
               names: %{
                 "relative_to_section" => "Relative to section start",
                 "relative_to_student" => "Relative to student first access"
               }
             },
             # lib/oli_web/live/curriculum/entries/options_modal.ex
             %{scope: :any, field: "purpose", names: %{"application" => "Exploration"}},
             # lib/oli_web/live/sections/assessment_settings/settings_table_model.ex
             %{
               scope: :any,
               field: "replacement_strategy",
               names: %{
                 "none" => "All questions remain the same for all attempts",
                 "dynamic" => "Dynamic questions regenerate a new question"
               }
             },
             # lib/oli_web/live/sections/gating_and_scheduling/form.ex, through ConditionTypes
             %{scope: :gating, field: "type", names: @gating_type_names},
             # lib/oli_web/live/sections/gating_and_scheduling/form.ex
             %{
               scope: :gating,
               field: "graded_resource_policy",
               names: %{
                 "allows_nothing" => "Allow no access at all to graded pages",
                 "allows_review" => "Allow the review of previously completed attempts"
               }
             },
             # assets/src/apps/scheduler/ScheduleSlideout.tsx (one item) and SchedulerSaveBar.tsx (bulk);
             # the event does not say which one saved it, so both names are shown.
             %{
               scope: :gating,
               field: "scheduling_type",
               names: %{
                 "read_by" => "Read by / Suggested by",
                 "inclass_activity" => "In-Class Activity On"
               }
             },
             # lib/oli_web/live/collaboration_live/posts/show.ex
             %{scope: :post, field: "status", names: %{"submitted" => "Pending approval"}},
             # lib/oli_web/components/delivery/students/certificates/state_approval_component.ex
             %{
               scope: :certificates,
               field: "state",
               names: %{"earned" => "Approved", "pending" => "In Progress"}
             },
             # lib/oli_web/live/admin/institutions/research_consent_view.ex
             %{
               scope: :organizations,
               field: "research_consent",
               names: %{
                 "oli_form" => "OLI Research Consent Form",
                 "no_form" => "No Research Consent Form"
               }
             },
             # lib/oli_web/live/sections/assessment_settings/student_exceptions_table_model.ex
             %{
               scope: :student_exceptions,
               field: "scoring_strategy_id",
               names: Map.put(@scoring_strategy_names, 3, "Last")
             },
             # lib/oli_web/live/sections/assessment_settings/settings_table_model.ex and
             # lib/oli_web/live/curriculum/entries/options_modal.ex
             %{scope: :any, field: "scoring_strategy_id", names: @scoring_strategy_names},
             # Through SystemRole.label/1
             %{scope: :any, field: "system_role_id", names: @system_role_names},
             # lib/oli_web/live/curriculum/entries/options_modal.ex and
             # lib/oli_web/live/sections/assessment_settings/settings_table_model.ex
             %{
               scope: :any,
               field: "batch_scoring",
               names: %{true => "Score at the end", false => "Score as you go"}
             },
             # lib/oli_web/live/sections/assessment_settings/settings_table_model.ex
             %{
               scope: :assessment_settings,
               field: "allow_hints",
               names: %{true => "Allow", false => "Disallow"}
             },
             # lib/oli_web/live/curriculum/entries/options_modal.ex
             %{
               scope: :authoring_configuration,
               field: "graded",
               names: %{true => "Scored Assessment", false => "Unscored Practice Page"}
             },
             # lib/oli_web/live/curriculum/entries/options_modal.ex
             %{
               scope: :authoring_configuration,
               field: "retake_mode",
               names: %{
                 "normal" => "Normal: Students answer all questions in each attempt",
                 "targeted" =>
                   "Targeted: Students answer only incorrect questions from previous attempts"
               }
             },
             # lib/oli_web/live/curriculum/entries/options_modal.ex
             %{
               scope: :authoring_configuration,
               field: "assessment_mode",
               names: %{
                 "traditional" => "Traditional: Show all content and questions at once",
                 "one_at_a_time" => "One at a Time: Show one question at a time"
               }
             },
             # lib/oli_web/live/curriculum/entries/options_modal.ex
             %{
               scope: :authoring_configuration,
               field: "replacement_strategy",
               names: %{
                 "none" => "None: All questions remain the same for all attempts",
                 "dynamic" => "Dynamic only: Dynamic questions regenerate a new question"
               }
             }
           ] ++
             Enum.map(@formatted_names, fn {field, names} ->
               %{scope: :any, field: field, names: names}
             end)

  # Titles screens give fields, by event family, when they differ clearly from the field name.
  @field_titles %{
    # lib/oli_web/live/sections/assessment_settings/settings_table_model.ex
    assessment_settings: %{
      "start_date" => "Available date",
      "end_date" => "Due date",
      "max_attempts" => "# Attempts",
      "late_start" => "Late policy",
      "late_submit" => "Late policy",
      "assessment_mode" => "Presentation",
      "batch_scoring" => "Scoring mode",
      "feedback_mode" => "View feedback",
      "review_submission" => "View answers"
    },
    # lib/oli_web/live/sections/assessment_settings/student_exceptions_table_model.ex
    student_exceptions: %{
      "start_date" => "Available date",
      "end_date" => "Due date",
      "max_attempts" => "# Attempts",
      "late_start" => "Late policy",
      "late_submit" => "Late policy",
      "assessment_mode" => "Presentation",
      "feedback_mode" => "View feedback",
      "review_submission" => "View answers"
    },
    # lib/oli_web/live/curriculum/entries/options_modal.ex
    authoring_configuration: %{
      "graded" => "Scoring type",
      "max_attempts" => "Number of attempts",
      "batch_scoring" => "Scoring policy",
      "replacement_strategy" => "Replacement policy",
      "assessment_mode" => "Presentation"
    }
  }

  # What each source means. `api` is both the JSON endpoints Torus's own React screens call
  # (the scheduler, the authoring editor) and external clients such as the payments API; the
  # actor tells them apart, since external clients act as system actors.
  @source_names %{
    ui: "Web page",
    mcp: "AI assistant, through MCP",
    job: "Background job",
    scenario: "Test scenario or seed data",
    application: "Application code",
    system: "System"
  }

  @doc "Returns every entry, for the test that compares them with their schemas."
  @spec entries() :: [entry()]
  def entries, do: @entries

  @doc "Returns the field titles by event family, for the test that compares them with the catalog."
  @spec field_titles() :: %{optional(atom()) => %{optional(String.t()) => String.t()}}
  def field_titles, do: @field_titles

  @doc """
  Returns what an event's `source` means, given its actor type, or `nil` for an unknown source.
  """
  @spec source_name(atom() | nil, atom() | nil) :: String.t() | nil
  def source_name(:api, :system), do: "External API client"
  def source_name(:api, _actor_type), do: "Web app, through API"
  def source_name(source, _actor_type), do: Map.get(@source_names, source)

  @doc "Returns the sources this module names, for the test that compares them with `Oli.Auditing.Context`."
  @spec named_sources() :: [atom()]
  def named_sources, do: [:api | Map.keys(@source_names)]

  @doc """
  Returns the title the screen of `event_type` gives `field`, or `nil` when the field name
  reads the same.
  """
  @spec field_title(atom() | String.t() | nil, String.t() | atom()) :: String.t() | nil
  def field_title(event_type, field) do
    @field_titles |> Map.get(family(event_type), %{}) |> Map.get(to_string(field))
  end

  @doc """
  Returns the name a screen shows for `value` of `field` in an event of `event_type`, or `nil`
  when the stored value reads well enough on its own. An entry limited to the event's family
  wins over one for any family.
  """
  @spec label(atom() | String.t() | nil, String.t() | atom(), term()) :: String.t() | nil
  def label(event_type, field, value) do
    field = to_string(field)
    family = family(event_type)

    @entries
    |> Enum.filter(&(&1.field == field and &1.scope in [family, :any]))
    |> Enum.sort_by(&(&1.scope == :any))
    |> Enum.find_value(&Map.get(&1.names, value))
  end

  defp family(event_type) when is_atom(event_type) and not is_nil(event_type) do
    case EventCatalog.fetch(event_type) do
      {:ok, contract} -> contract.family
      :error -> nil
    end
  end

  defp family(_event_type), do: nil
end
