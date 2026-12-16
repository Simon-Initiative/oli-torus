defmodule OliWeb.DirectedDiscussionChannel do
  use Phoenix.Channel
  import Ecto.Query

  alias Oli.Accounts
  alias Oli.Accounts.User
  alias Oli.Delivery.{Gating, Sections}
  alias Oli.Delivery.InstructorCustomizations.ActivityExclusion
  alias Oli.Delivery.Sections.{Section, SectionResource}
  alias Oli.Repo
  alias Oli.Resources.Collaboration.Post
  alias Oli.Resources.ResourceType
  alias OliWeb.Plugs.SecureAssessment
  alias OliWeb.SectionChannelAccess
  alias Phoenix.PubSub

  def join("directed_discussion:" <> target, _, %{assigns: %{user_id: user_id}} = socket) do
    with [slug, id] when byte_size(id) <= 19 <- String.split(target, ":"),
         {resource_id, ""} when resource_id in 1..9_223_372_036_854_775_807 <- Integer.parse(id),
         true <- Integer.to_string(resource_id) == id,
         %Section{} = section <- Sections.get_section_by(slug: slug),
         {:ok, socket} <- SectionChannelAccess.join(socket, section),
         :ok <-
           SecureAssessment.check_if_supported(
             nil,
             OliWeb.Api.DirectedDiscussionController,
             :get_discussion,
             %{"section_slug" => slug, "resource_id" => resource_id}
           ),
         true <- accessible_discussion?(section, user_id, resource_id) do
      PubSub.subscribe(Oli.PubSub, collab_space_topic(slug, resource_id))
      {:ok, socket}
    else
      _ ->
        {:error, %{reason: "unauthorized"}}
    end
  end

  def join(_, _params, _socket) do
    {:error, %{reason: "unauthorized"}}
  end

  def handle_info({:post_created, post, user_id}, socket) do
    SectionChannelAccess.deliver(socket, "post_created", %{
      post: Post.post_response(post),
      user_id: user_id
    })
  end

  def handle_info({:post_deleted, post_id, user_id}, socket) do
    SectionChannelAccess.deliver(socket, "post_deleted", %{post_id: post_id, user_id: user_id})
  end

  def handle_info({:roster_access_changed, users}, socket) do
    SectionChannelAccess.roster_changed(socket, users)
  end

  defp accessible_discussion?(section, user_id, resource_id) do
    page_type = ResourceType.id_for_page()

    excluded =
      from e in ActivityExclusion,
        where:
          e.section_id == ^section.id and e.page_resource_id == parent_as(:page).resource_id and
            e.kind == :embedded_activity and e.excluded_resource_id == ^resource_id

    pages =
      Repo.all(
        from p in SectionResource,
          as: :page,
          where: p.section_id == ^section.id and p.resource_type_id == ^page_type,
          where: fragment("? @> ?::bigint[]", p.related_activities, ^[resource_id]),
          where: not exists(subquery(excluded)),
          select: {p.resource_id, p.hidden}
      )

    with [_ | _] <- pages, %User{} = user <- Accounts.get_user(user_id, preload: []) do
      Oli.Delivery.AuthorizationPolicy.access(user, :read_instructor_content, section) or
        Gating.any_unblocked?(section, user, for({page_id, false} <- pages, do: page_id))
    else
      _ -> false
    end
  end

  @doc "Returns the PubSub topic for a section's discussion activity."
  def collab_space_topic(section_slug, resource_id),
    do: "collab_space_#{section_slug}_#{resource_id}"
end
