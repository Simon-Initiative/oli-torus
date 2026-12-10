defmodule Oli.Scenarios.Engine do
  @moduledoc """
  Execution engine for processing course specification directives.
  Maintains state across directive execution and coordinates handlers.
  """

  alias Oli.Scenarios.DirectiveTypes.{
    ExecutionState,
    ExecutionResult,
    ProjectDirective,
    CloneDirective,
    SectionDirective,
    ProductDirective,
    RemixDirective,
    ManipulateDirective,
    ObjectivesDirective,
    PublishDirective,
    AssertDirective,
    UserDirective,
    EnrollDirective,
    BulkCreateEnrollUsersDirective,
    SimulateProgressDirective,
    InstitutionDirective,
    OwnershipDirective,
    InstitutionDiscountDirective,
    CommunityDirective,
    AssertSourcesDirective,
    UpdateDirective,
    CustomizeDirective,
    ActivityDirective,
    ActivityBankDirective,
    InstructorCustomizationDirective,
    EditPageDirective,
    EditAdaptivePageDirective,
    ViewPracticePageDirective,
    VisitPageDirective,
    StartAttemptDirective,
    GateDirective,
    TimeDirective,
    WaitDirective,
    DashboardAnalyticsReadyDirective,
    AnswerQuestionDirective,
    RequestHintDirective,
    ResetActivityDirective,
    CertificateDirective,
    DiscussionPostDirective,
    DiscussionConfigDirective,
    PageCollabConfigDirective,
    DiscussionModerationDirective,
    DiscussionDeleteDirective,
    ClassNoteDirective,
    PostReactionDirective,
    CompleteScoredPageDirective,
    FinalizeAttemptDirective,
    StudentExceptionDirective,
    CertificateActionDirective,
    UseDirective,
    CollaboratorDirective,
    MediaDirective,
    BibliographyDirective,
    HookDirective
  }

  alias Oli.Scenarios.Directives.{
    ProjectHandler,
    CloneHandler,
    SectionHandler,
    ProductHandler,
    RemixHandler,
    ManipulateHandler,
    ObjectivesHandler,
    PublishHandler,
    AssertHandler,
    UserHandler,
    EnrollmentHandler,
    BulkCreateEnrollUsersHandler,
    SimulateProgressHandler,
    InstitutionHandler,
    OwnershipHandler,
    InstitutionDiscountHandler,
    CommunityHandler,
    AssertSourcesHandler,
    UpdateHandler,
    CustomizeHandler,
    ActivityHandler,
    ActivityBankHandler,
    InstructorCustomizationHandler,
    EditPageHandler,
    EditAdaptivePageHandler,
    ViewPracticePageHandler,
    VisitPageHandler,
    StartAttemptHandler,
    GateHandler,
    TimeHandler,
    WaitHandler,
    DashboardAnalyticsReadyHandler,
    AnswerQuestionHandler,
    RequestHintHandler,
    ResetActivityHandler,
    CertificateHandler,
    DiscussionPostHandler,
    DiscussionConfigHandler,
    PageCollabConfigHandler,
    DiscussionModerationHandler,
    DiscussionDeleteHandler,
    ClassNoteHandler,
    PostReactionHandler,
    CompleteScoredPageHandler,
    FinalizeAttemptHandler,
    StudentExceptionHandler,
    CertificateActionHandler,
    UseHandler,
    CollaboratorHandler,
    MediaHandler,
    BibliographyHandler,
    HookHandler
  }

  @doc """
  Executes a list of directives sequentially, maintaining state throughout.
  Returns an ExecutionResult with final state and any verification results.

  Seed execution may supply `:preview_account_defaults`, a `DemoAccounts` settings struct
  containing creation-only confirmation and login flags without credentials. Omitting the
  option preserves inherited defaults; explicitly passing `nil` clears them.
  """
  def execute(directives, opts \\ []) when is_list(directives) do
    previous_time_override = Oli.DateTime.get_override()
    initial_state = initialize_state(opts)

    try do
      {final_state, verifications, errors} =
        Enum.reduce_while(directives, {initial_state, [], []}, fn
          directive, {state, verifs, errs} ->
            case execute_checked_directive(directive, state) do
              {:ok, new_state} ->
                {:cont, {new_state, verifs, errs}}

              {:ok, new_state, verification} ->
                {:cont, {new_state, [verification | verifs], errs}}

              {:error, reason} ->
                result = {state, verifs, [{directive, reason} | errs]}

                if state.ownership do
                  {:halt, result}
                else
                  {:cont, result}
                end

              {:error, reason, new_state} ->
                result = {new_state, verifs, [{directive, reason} | errs]}

                if new_state.ownership do
                  {:halt, result}
                else
                  {:cont, result}
                end
            end
        end)

      %ExecutionResult{
        state: final_state,
        verifications: Enum.reverse(verifications),
        errors: Enum.reverse(errors)
      }
    after
      Oli.DateTime.set_override(previous_time_override)
    end
  end

  @doc """
  Executes a single YAML file containing directives.
  """
  def execute_file(yaml_path, opts \\ []) do
    # Add the file's directory to opts so 'use' directives can resolve relative paths
    dir = Path.dirname(Path.expand(yaml_path))
    opts_with_dir = Keyword.put(opts, :current_dir, dir)

    yaml_path
    |> Oli.Scenarios.DirectiveParser.load_file!()
    |> execute(opts_with_dir)
  end

  # Initialize execution state with defaults
  defp initialize_state(opts) do
    # If a complete state is provided, use it
    case opts[:state] do
      %ExecutionState{} = state ->
        apply_execution_opts(state, opts)

      nil ->
        # Use provided author or create a default one
        author = opts[:author] || maybe_create_default_author(opts)

        # Use provided institution or create a default one
        institution = opts[:institution] || maybe_create_default_institution(opts)

        base_state = %ExecutionState{
          projects: %{},
          sections: %{},
          products: %{},
          users: initial_reference_map("default_author", author),
          institutions: initial_reference_map("default", institution),
          communities: %{},
          activities: %{},
          activity_virtual_ids: %{},
          activity_bank_results: %{},
          page_attempts: %{},
          finalized_attempts: %{},
          activity_evaluations: %{},
          discussion_posts: %{},
          annotation_posts: %{},
          gates: %{},
          scenario_time: nil,
          current_author: author,
          current_institution: institution,
          ownership: opts[:ownership] || false
        }

        apply_execution_opts(base_state, opts)
    end
  end

  defp initial_reference_map(_name, nil), do: %{}
  defp initial_reference_map(name, value), do: %{name => value}

  defp maybe_create_default_author(opts) do
    if opts[:ownership], do: nil, else: create_default_author()
  end

  defp maybe_create_default_institution(opts) do
    if opts[:ownership], do: nil, else: create_default_institution()
  end

  @doc false
  def execute_checked_directive(directive, %{ownership: true} = state) do
    if ownership_bootstrap_directive?(directive) or ownership_established?(state) do
      execute_directive(directive, state)
    else
      {:error,
       "release scenario must establish an active author and institution before #{directive_name(directive)}"}
    end
  end

  def execute_checked_directive(directive, state), do: execute_directive(directive, state)

  defp ownership_bootstrap_directive?(%UserDirective{type: :author}), do: true
  defp ownership_bootstrap_directive?(%InstitutionDirective{}), do: true
  defp ownership_bootstrap_directive?(%OwnershipDirective{}), do: true
  defp ownership_bootstrap_directive?(%UseDirective{}), do: true
  defp ownership_bootstrap_directive?(_), do: false

  defp ownership_established?(state) do
    match?(%Oli.Accounts.Author{}, state.current_author) and
      match?(%Oli.Institutions.Institution{status: :active}, state.current_institution)
  end

  defp directive_name(directive) do
    directive.__struct__ |> Module.split() |> List.last()
  end

  defp apply_execution_opts(%ExecutionState{} = state, opts) do
    state
    |> maybe_put_current_dir(opts)
    |> Map.put(
      :preview_account_defaults,
      Keyword.get(opts, :preview_account_defaults, state.preview_account_defaults)
    )
    |> Map.put(:seed_remaining_bytes, opts[:seed_remaining_bytes])
    |> Map.put(:seed_max_include_depth, opts[:seed_max_include_depth])
    |> Map.put(:params, opts[:params] || Map.get(state, :params, %{}))
  end

  defp maybe_put_current_dir(state, opts) do
    if opts[:current_dir] do
      Map.put(state, :current_dir, opts[:current_dir])
    else
      state
    end
  end

  defp create_default_author do
    # Use production API to create an author
    alias Oli.Accounts.Author

    changeset =
      %Author{}
      |> Author.registration_changeset(%{
        email: "author_#{System.unique_integer([:positive])}@example.com",
        given_name: "Default",
        family_name: "Author",
        password: "temporarypassword123",
        password_confirmation: "temporarypassword123"
      })
      |> Author.noauth_changeset(%{
        email: "author_#{System.unique_integer([:positive])}@example.com",
        given_name: "Default",
        family_name: "Author"
      })

    {:ok, author} =
      Oli.Accounts.Audited.provision_account(
        Oli.Auditing.Context.for_system(:playwright_setup, source: :scenario),
        {:author, nil, changeset, "scenario"}
      )

    author
  end

  defp create_default_institution do
    {:ok, institution} =
      Oli.Institutions.Audited.create_institution(
        Oli.Auditing.Context.for_system(:playwright_setup, source: :scenario),
        %{
          name: "Default Institution #{System.unique_integer([:positive])}",
          institution_email: "admin@institution.edu",
          country_code: "US",
          institution_url: "http://institution.edu"
        }
      )

    institution
  end

  # Execute individual directives
  @doc false
  def execute_directive(%UseDirective{} = directive, state) do
    UseHandler.handle(directive, state)
  end

  def execute_directive(%ProjectDirective{} = directive, state) do
    ProjectHandler.handle(directive, state)
  end

  def execute_directive(%CloneDirective{} = directive, state) do
    CloneHandler.handle(directive, state)
  end

  def execute_directive(%SectionDirective{} = directive, state) do
    SectionHandler.handle(directive, state)
  end

  def execute_directive(%ProductDirective{} = directive, state) do
    ProductHandler.handle(directive, state)
  end

  def execute_directive(%RemixDirective{} = directive, state) do
    RemixHandler.handle(directive, state)
  end

  def execute_directive(%ManipulateDirective{} = directive, state) do
    ManipulateHandler.handle(directive, state)
  end

  def execute_directive(%ObjectivesDirective{} = directive, state) do
    ObjectivesHandler.handle(directive, state)
  end

  def execute_directive(%PublishDirective{} = directive, state) do
    PublishHandler.handle(directive, state)
  end

  def execute_directive(%AssertDirective{} = directive, state) do
    AssertHandler.handle(directive, state)
  end

  def execute_directive(%UserDirective{} = directive, state) do
    UserHandler.handle(directive, state)
  end

  def execute_directive(%EnrollDirective{} = directive, state) do
    EnrollmentHandler.handle(directive, state)
  end

  def execute_directive(%BulkCreateEnrollUsersDirective{} = directive, state) do
    BulkCreateEnrollUsersHandler.handle(directive, state)
  end

  def execute_directive(%SimulateProgressDirective{} = directive, state) do
    SimulateProgressHandler.handle(directive, state)
  end

  def execute_directive(%InstitutionDirective{} = directive, state) do
    InstitutionHandler.handle(directive, state)
  end

  def execute_directive(%OwnershipDirective{} = directive, state) do
    OwnershipHandler.handle(directive, state)
  end

  def execute_directive(%InstitutionDiscountDirective{} = directive, state) do
    InstitutionDiscountHandler.handle(directive, state)
  end

  def execute_directive(%CommunityDirective{} = directive, state) do
    CommunityHandler.handle(directive, state)
  end

  def execute_directive(%AssertSourcesDirective{} = directive, state) do
    AssertSourcesHandler.handle(directive, state)
  end

  def execute_directive(%UpdateDirective{} = directive, state) do
    UpdateHandler.handle(directive, state)
  end

  def execute_directive(%CustomizeDirective{} = directive, state) do
    CustomizeHandler.handle(directive, state)
  end

  def execute_directive(%ActivityDirective{} = directive, state) do
    ActivityHandler.handle(directive, state)
  end

  def execute_directive(%ActivityBankDirective{} = directive, state) do
    ActivityBankHandler.handle(directive, state)
  end

  def execute_directive(%InstructorCustomizationDirective{} = directive, state) do
    InstructorCustomizationHandler.handle(directive, state)
  end

  def execute_directive(%EditPageDirective{} = directive, state) do
    EditPageHandler.handle(directive, state)
  end

  def execute_directive(%EditAdaptivePageDirective{} = directive, state) do
    EditAdaptivePageHandler.handle(directive, state)
  end

  def execute_directive(%ViewPracticePageDirective{} = directive, state) do
    ViewPracticePageHandler.handle(directive, state)
  end

  def execute_directive(%VisitPageDirective{} = directive, state) do
    VisitPageHandler.handle(directive, state)
  end

  def execute_directive(%StartAttemptDirective{} = directive, state) do
    StartAttemptHandler.handle(directive, state)
  end

  def execute_directive(%GateDirective{} = directive, state) do
    GateHandler.handle(directive, state)
  end

  def execute_directive(%TimeDirective{} = directive, state) do
    TimeHandler.handle(directive, state)
  end

  def execute_directive(%WaitDirective{} = directive, state) do
    WaitHandler.handle(directive, state)
  end

  def execute_directive(%DashboardAnalyticsReadyDirective{} = directive, state) do
    DashboardAnalyticsReadyHandler.handle(directive, state)
  end

  def execute_directive(%AnswerQuestionDirective{} = directive, state) do
    AnswerQuestionHandler.handle(directive, state)
  end

  def execute_directive(%RequestHintDirective{} = directive, state) do
    RequestHintHandler.handle(directive, state)
  end

  def execute_directive(%ResetActivityDirective{} = directive, state) do
    ResetActivityHandler.handle(directive, state)
  end

  def execute_directive(%CertificateDirective{} = directive, state) do
    CertificateHandler.handle(directive, state)
  end

  def execute_directive(%DiscussionPostDirective{} = directive, state) do
    DiscussionPostHandler.handle(directive, state)
  end

  def execute_directive(%DiscussionConfigDirective{} = directive, state) do
    DiscussionConfigHandler.handle(directive, state)
  end

  def execute_directive(%PageCollabConfigDirective{} = directive, state) do
    PageCollabConfigHandler.handle(directive, state)
  end

  def execute_directive(%DiscussionModerationDirective{} = directive, state) do
    DiscussionModerationHandler.handle(directive, state)
  end

  def execute_directive(%DiscussionDeleteDirective{} = directive, state) do
    DiscussionDeleteHandler.handle(directive, state)
  end

  def execute_directive(%ClassNoteDirective{} = directive, state) do
    ClassNoteHandler.handle(directive, state)
  end

  def execute_directive(%PostReactionDirective{} = directive, state) do
    PostReactionHandler.handle(directive, state)
  end

  def execute_directive(%CompleteScoredPageDirective{} = directive, state) do
    CompleteScoredPageHandler.handle(directive, state)
  end

  def execute_directive(%FinalizeAttemptDirective{} = directive, state) do
    FinalizeAttemptHandler.handle(directive, state)
  end

  def execute_directive(%StudentExceptionDirective{} = directive, state) do
    StudentExceptionHandler.handle(directive, state)
  end

  def execute_directive(%CertificateActionDirective{} = directive, state) do
    CertificateActionHandler.handle(directive, state)
  end

  def execute_directive(%CollaboratorDirective{} = directive, state) do
    CollaboratorHandler.handle(directive, state)
  end

  def execute_directive(%MediaDirective{} = directive, state) do
    MediaHandler.handle(directive, state)
  end

  def execute_directive(%BibliographyDirective{} = directive, state) do
    BibliographyHandler.handle(directive, state)
  end

  def execute_directive(%HookDirective{} = directive, state) do
    HookHandler.handle(directive, state)
  end

  # Handle lists of directives (from complex parsing)
  def execute_directive(directives, state) when is_list(directives) do
    Enum.reduce_while(directives, {:ok, state}, fn directive, {:ok, acc_state} ->
      case execute_directive(directive, acc_state) do
        {:ok, new_state} -> {:cont, {:ok, new_state}}
        {:ok, new_state, _verification} -> {:cont, {:ok, new_state}}
        error -> {:halt, error}
      end
    end)
  end

  # Helper functions for accessing state

  @doc """
  Gets a project from the state by name.
  """
  def get_project(state, name) do
    Map.get(state.projects, name)
  end

  @doc """
  Gets a section from the state by name.
  """
  def get_section(state, name) do
    Map.get(state.sections, name)
  end

  @doc """
  Gets a product from the state by name.
  """
  def get_product(state, name) do
    Map.get(state.products, name)
  end

  @doc """
  Gets a user from the state by name.
  """
  def get_user(state, name) do
    Map.get(state.users, name)
  end

  @doc """
  Gets an institution from the state by name.
  """
  def get_institution(state, name) do
    Map.get(state.institutions, name)
  end

  @doc """
  Upserts a project by name into the state.
  """
  def put_project(state, name, project) do
    %{state | projects: Map.put(state.projects, name, project)}
  end

  @doc """
  Upserts a section by name into the state.
  """
  def put_section(state, name, section) do
    %{state | sections: Map.put(state.sections, name, section)}
  end

  @doc """
  Upserts a product by name into the state.
  """
  def put_product(state, name, product) do
    %{state | products: Map.put(state.products, name, product)}
  end

  @doc """
  Upserts a user by name into the state.
  """
  def put_user(state, name, user) do
    %{state | users: Map.put(state.users, name, user)}
  end

  @doc """
  Gets a named discussion post from the state.
  """
  def get_discussion_post(state, name) do
    Map.get(state.discussion_posts, name)
  end

  @doc """
  Upserts a discussion post by name into the state.
  """
  def put_discussion_post(state, name, post) do
    %{state | discussion_posts: Map.put(state.discussion_posts, name, post)}
  end

  @doc """
  Gets a named annotation post from the state.
  """
  def get_annotation_post(state, name) do
    Map.get(state.annotation_posts, name)
  end

  @doc """
  Upserts an annotation post by name into the state.
  """
  def put_annotation_post(state, name, post) do
    %{state | annotation_posts: Map.put(state.annotation_posts, name, post)}
  end

  @doc """
  Gets a named annotation or discussion post from the state.
  """
  def get_named_post(state, name) do
    Map.get(state.annotation_posts, name) || Map.get(state.discussion_posts, name)
  end

  @doc """
  Gets a named gate from the state.
  """
  def get_gate(state, name) do
    Map.get(state.gates, name)
  end

  @doc """
  Upserts a named gate into the state.
  """
  def put_gate(state, name, gate) do
    %{state | gates: Map.put(state.gates, name, gate)}
  end

  @doc """
  Upserts an institution by name in the state.
  """
  def put_institution(state, name, institution) do
    %{state | institutions: Map.put(state.institutions, name, institution)}
  end
end
