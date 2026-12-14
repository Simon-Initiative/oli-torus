defmodule OliWeb.LtiRedirect do
  use OliWeb, :verified_routes

  import Ecto.Query
  import Phoenix.Controller

  alias Lti_1p3.DataProviders.EctoProvider.Marshaler
  alias Oli.Accounts
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{RoleDesignation, SectionResource, SectionResourceMigration}
  alias Oli.Repo
  alias Oli.Resources.Revision
  alias Oli.Lti.LtiParams

  require Logger
  @telemetry_prefix [:oli, :lti]

  def redirect_authenticated_user(conn, opts \\ []) do
    allow_new_section_creation = Keyword.get(opts, :allow_new_section_creation, false)

    with %Accounts.User{id: user_id, independent_learner: false} <- conn.assigns.current_user,
         %LtiParams{params: lti_params} <- LtiParams.get_latest_user_lti_params(user_id) do
      redirect_from_lti_params(conn, lti_params,
        allow_new_section_creation: allow_new_section_creation,
        source: :latest_user_lti_params
      )
    else
      _ ->
        redirect(conn, to: ~p"/workspaces/student")
    end
  end

  def redirect_from_lti_params(conn, lti_params, opts \\ []) do
    with %Accounts.User{independent_learner: false} = user <- conn.assigns.current_user,
         destination <- launch_destination(lti_params, Keyword.put(opts, :user, user)) do
      apply_destination(conn, destination, opts)
    else
      _ ->
        redirect(conn, to: ~p"/workspaces/student")
    end
  end

  @doc """
  Resolves a launch to its requested page or section. For an existing section,
  pass the authenticated `:user` to select the landing page from assigned roles.
  New-section setup uses the roles in the validated launch.
  """
  def launch_destination(lti_params, opts \\ []) do
    allow_new_section_creation = Keyword.get(opts, :allow_new_section_creation, false)
    source = Keyword.get(opts, :source, :current_launch)
    transport_method = Keyword.get(opts, :transport_method)

    case lti_params["https://purl.imsglobal.org/spec/lti/claim/context"] do
      %{"id" => context_id} ->
        can_create_section =
          allow_new_section_creation and LtiParams.can_configure_section_from_params?(lti_params)

        target =
          Keyword.get_lazy(opts, :target, fn ->
            resolve_target(lti_params, Sections.get_section_from_lti_params(lti_params))
          end)

        section = target.section

        case section do
          nil when can_create_section ->
            metadata = %{
              context_id: context_id,
              outcome: :section_new,
              source: source,
              transport_method: transport_method
            }

            observe_redirect_resolution(metadata)
            {:redirect, ~p"/sections/new/#{context_id}"}

          nil ->
            metadata = %{
              context_id: context_id,
              outcome: :course_not_configured,
              source: source,
              transport_method: transport_method
            }

            observe_redirect_resolution(metadata)
            :course_not_configured

          section ->
            section_destination(
              section,
              opts[:user],
              context_id,
              source,
              transport_method,
              target
            )
        end

      _ ->
        error_msg = "Context claim or context \"id\" field is missing from current LTI launch"

        observe_redirect_resolution(%{
          outcome: :launch_error,
          reason: :missing_context_id,
          source: source,
          transport_method: transport_method
        })

        Logger.error(error_msg)
        {:error, error_msg}
    end
  end

  defp manages_section?(nil, _section), do: false

  defp manages_section?(user, section) do
    case Sections.get_enrollment(section.slug, user.id) |> Repo.preload(:context_roles) do
      nil ->
        false

      enrollment ->
        roles = enrollment.context_roles
        user = Repo.preload(user, :platform_roles, force: true)
        assigned_roles = MapSet.new(Marshaler.from(roles ++ user.platform_roles))

        !RoleDesignation.facilitator?(section, roles) and
          LtiParams.can_configure_section?(assigned_roles)
    end
  end

  defp section_destination(section, user, context_id, source, transport_method, target) do
    {outcome, path} =
      case direct_page_path(target) do
        {:ok, path} ->
          {:direct_page, path}

        :fallback ->
          if manages_section?(user, section) do
            {:section_manage, ~p"/sections/#{section.slug}/manage"}
          else
            {:section_home, ~p"/sections/#{section.slug}"}
          end
      end

    observe_redirect_resolution(%{
      outcome: outcome,
      context_id: context_id,
      section_id: section.id,
      source: source,
      transport_method: transport_method
    })

    {:redirect, path}
  end

  @doc "Resolves the current launch's direct page once, from authoritative section resources."
  @spec resolve_target(map(), %Sections.Section{} | nil) :: map()
  def resolve_target(claims, section) do
    resource = resolve_resource(claims, section)
    %{section: section, resource: resource}
  end

  defp resolve_resource(
         %{
           "https://purl.imsglobal.org/spec/lti/claim/custom" => %{
             "torus_resource_type" => "page",
             "torus_resource_id" => revision_slug
           }
         },
         %Sections.Section{} = section
       )
       when is_binary(revision_slug) and revision_slug != "" do
    # Only legacy projections need the migration's section-wide lock. Current
    # launches share a read lock on the selected assessment until admission commits.
    case section.section_resource_migration_version == SectionResourceMigration.current_version() do
      true -> :ok
      false -> {:ok, _} = SectionResourceMigration.ensure_current(section.id)
    end

    page_type = Oli.Resources.ResourceType.id_for_page()

    # LMS links may name an older revision. Resolve its resource identity, then
    # select and lock the current section projection rather than the old revision.
    resource_ids =
      from revision in Revision,
        where: revision.slug == ^revision_slug and revision.resource_type_id == ^page_type,
        select: revision.resource_id

    query =
      from sr in SectionResource,
        where:
          sr.section_id == ^section.id and sr.resource_id in subquery(resource_ids) and
            sr.resource_type_id == ^page_type

    query =
      case Repo.in_transaction?() do
        true -> from sr in query, lock: "FOR SHARE"
        false -> query
      end

    Repo.one(query)
  end

  defp resolve_resource(_, _), do: nil

  defp direct_page_path(%{section: section, resource: %SectionResource{revision_slug: slug}}),
    do: {:ok, ~p"/sections/#{section.slug}/page/#{slug}"}

  defp direct_page_path(_), do: :fallback

  @doc "Applies a destination already resolved during successful launch admission."
  def redirect_to_destination(conn, destination), do: apply_destination(conn, destination, [])

  defp apply_destination(conn, {:redirect, path}, _opts), do: redirect(conn, to: path)

  defp apply_destination(conn, :course_not_configured, _opts) do
    conn
    |> put_view(OliWeb.DeliveryView)
    |> render("course_not_configured.html")
  end

  defp apply_destination(conn, {:error, error_msg}, opts) do
    conn
    |> Plug.Conn.put_status(Keyword.get(opts, :error_status, :bad_request))
    |> render("lti_error.html", reason: error_msg)
  end

  defp observe_redirect_resolution(metadata) do
    Logger.info("LTI redirect resolution #{format_metadata(metadata)}")
    :telemetry.execute(@telemetry_prefix ++ [:redirect_resolution], %{count: 1}, metadata)
  end

  defp format_metadata(metadata) do
    metadata
    |> Enum.reject(fn {_key, value} -> is_nil(value) end)
    |> Enum.map_join(" ", fn {key, value} -> "#{key}=#{inspect(value)}" end)
  end
end
