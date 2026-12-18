defmodule Oli.Delivery.AuthorizationPolicy do
  @moduledoc "Resolves current Delivery privileges against the owning section."
  import Ecto.Query
  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts
  alias Oli.Accounts.{Author, User}
  alias Oli.Delivery.{Capabilities, Sections}
  alias Oli.Delivery.Sections.{Enrollment, RoleDesignation, Section}
  alias Oli.Repo

  defstruct [:user_id, :slug, :status, roles: [], platform_admin?: false, preview?: false]

  @roles %{
    ContextRoles.get_role(:context_instructor).id => :instructor,
    ContextRoles.get_role(:context_content_developer).id => :content_developer,
    ContextRoles.get_role(:context_administrator).id => :section_admin,
    ContextRoles.get_role(:context_learner).id => :student
  }

  @doc "Checks the requested operation for a user, author, or authenticated session assigns."
  def access(%User{can_create_sections: allowed}, :create_section, :direct), do: allowed == true
  def access(%Author{} = author, :create_section, _), do: Accounts.is_admin?(author)

  def access(%{current_user: user} = session, action, section) do
    access(session[:current_author], action, section) or access(user, action, section)
  end

  def access(%{current_author: author}, action, section), do: access(author, action, section)

  def access(%Author{} = author, action, section), do: allowed?(resolve(author, section), action)

  # The roster query preloads all memberships in one batch. Only use this
  # projection for payment summaries, never for a subsequent mutation.
  def access(
        %Enrollment{user: %User{} = user, context_roles: roles, section_id: id} = e,
        :bypass_paywall,
        %Section{id: id, lti_1p3_deployment: deployment} = section
      )
      when is_list(roles) do
    effective =
      if e.status == :enrolled, do: resolve_roles(section.uses_facilitator, roles), else: []

    :facilitator not in effective and
      (Enum.any?(effective, &Capabilities.allows?(&1, :bypass_paywall)) or
         (match?(%{institution_id: inst} when inst == user.lti_institution_id, deployment) and
            Sections.is_institution_admin?(user)))
  end

  def access(%User{} = user, action, section), do: allowed?(resolve(user, section), action)

  def access(_, _, _), do: false

  @doc "Returns the same decision as access/3 for use in with chains."
  def authorize(actor, action, target) do
    case access(actor, action, target) do
      true -> :ok
      false -> {:error, :forbidden}
    end
  end

  @doc "Resolves an actor once for a request or event. Never reuse this value to authorize a later write."
  def resolve(%{current_user: _} = assigns, section), do: session_permissions(assigns, section)
  def resolve(%{current_author: _} = assigns, section), do: session_permissions(assigns, section)

  def resolve(%Author{} = author, _) do
    role =
      cond do
        Accounts.is_system_admin?(author) -> :system_admin
        Accounts.at_least_content_admin?(author) -> :content_admin
        true -> nil
      end

    %__MODULE__{roles: List.wrap(role)}
  end

  def resolve(%User{} = user, %{slug: slug}), do: resolve(user, slug)

  def resolve(%User{id: id} = user, slug) when is_integer(id) and is_binary(slug) do
    admin = Sections.platform_admin_query(id, slug)

    rows =
      Repo.all(
        from(s in Section,
          join: account in User,
          on: account.id == ^id and is_nil(account.locked_at),
          left_join: e in Enrollment,
          on: e.section_id == s.id and e.user_id == ^id and s.status == :active,
          left_join: role in assoc(e, :context_roles),
          where: s.slug == ^slug,
          order_by: role.id,
          select: {e.status, s.uses_facilitator, role, exists(subquery(admin))}
        ),
        telemetry_options: [operation: :resolve_delivery_permissions]
      )

    permissions = %__MODULE__{user_id: id, slug: slug, preview?: user.is_preview}

    case rows do
      [] ->
        permissions

      [{status, enabled, _, admin?} | _] ->
        roles = for {_, _, role, _} <- rows, role != nil, do: role
        effective = if status == :enrolled, do: resolve_roles(enabled, roles), else: []

        %{
          permissions
          | status: status,
            roles: effective,
            platform_admin?: admin? and :facilitator not in effective
        }
    end
  end

  def resolve(_, _), do: %__MODULE__{}

  @doc "Resolves active, unlocked discussion subscribers together for one broadcast."
  def discussion_permissions(section, ids) do
    Repo.all(
      from e in Enrollment,
        join: u in assoc(e, :user),
        join: role in assoc(e, :context_roles),
        where:
          e.section_id == ^section.id and e.status == :enrolled and is_nil(u.locked_at) and
            e.user_id in ^ids,
        select: {e.user_id, role}
    )
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Map.new(fn {id, roles} ->
      {id,
       %__MODULE__{
         user_id: id,
         slug: section.slug,
         status: :enrolled,
         roles: resolve_roles(section.uses_facilitator, roles)
       }}
    end)
  end

  @doc "Checks a resolved capability without querying the database."
  def allowed?(%__MODULE__{preview?: true}, :designate_section_role), do: false

  def allowed?(%__MODULE__{} = permissions, action) do
    Enum.any?(permissions.roles, &Capabilities.allows?(&1, action)) or
      (permissions.platform_admin? and
         (action != :manage_lti_section or permissions.status == :enrolled) and
         Capabilities.allows?(:section_admin, action))
  end

  @doc "Reuses a delivery user snapshot only for the same user and section."
  def user_permissions(assigns, %{slug: slug}), do: user_permissions(assigns, slug)

  def user_permissions(
        %{
          current_user: %User{id: id, is_preview: preview},
          delivery_permissions:
            %__MODULE__{user_id: id, slug: slug, preview?: preview} = permissions
        },
        slug
      ),
      do: permissions

  def user_permissions(assigns, slug), do: resolve(assigns[:current_user], slug)

  defp session_permissions(assigns, section) do
    user = user_permissions(assigns, section)

    case resolve(assigns[:current_author], section) do
      %{roles: []} -> user
      author -> %{user | roles: author.roles ++ user.roles, preview?: false}
    end
  end

  @doc "Rechecks a signed-in actor at a mutation boundary, including author role changes."
  def authorize_current(%{current_author: %Author{} = author} = session, action, section) do
    case authorize_current(author, action, section) do
      :ok -> :ok
      _ -> authorize_current(session[:current_user], action, section)
    end
  end

  def authorize_current(%{current_user: user}, action, section),
    do: authorize_current(user, action, section)

  def authorize_current(%Author{id: id}, action, section) when is_integer(id) do
    case Repo.get(Author, id) do
      %Author{locked_at: nil} = author -> authorize(author, action, section)
      _ -> {:error, :forbidden}
    end
  end

  def authorize_current(%User{is_preview: false} = actor, action, section),
    do: authorize(actor, action, section)

  def authorize_current(_, _, _), do: {:error, :forbidden}

  @doc "Selects the read-only dashboard for an active Mentor, including mixed roles."
  def facilitator?(%User{} = user, section), do: resolve(user, section).roles == [:facilitator]
  def facilitator?(_, _), do: false

  @doc "Returns current membership for connected session invalidation and display flags."
  def membership(user_id, slug) do
    resolve(%User{id: user_id}, slug) |> Map.take([:status, :roles])
  end

  # Direct payment can precede assignment of a context role.
  defp resolve_roles(_, []), do: [:enrolled]

  defp resolve_roles(enabled, roles) do
    case RoleDesignation.facilitator?(%{uses_facilitator: enabled}, roles) do
      true -> [:facilitator]
      false -> Enum.map(roles, &Map.get(@roles, &1.id))
    end
  end
end
