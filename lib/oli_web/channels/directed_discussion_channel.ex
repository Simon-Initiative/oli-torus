defmodule OliWeb.DirectedDiscussionChannel do
  use Phoenix.Channel
  import Ecto.Query

  alias Oli.Delivery.{AuthorizationPolicy, Gating, Sections}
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
         true <- MapSet.member?(recipients(section, resource_id, [user_id]), user_id) do
      PubSub.subscribe(Oli.PubSub, collab_space_topic(slug, resource_id),
        metadata: {:discussion, slug, resource_id, user_id}
      )

      {:ok, assign(socket, :resource_id, resource_id)}
    else
      _ ->
        {:error, %{reason: "unauthorized"}}
    end
  end

  def join(_, _params, _socket) do
    {:error, %{reason: "unauthorized"}}
  end

  # Producers use this dispatcher to share the resource and membership lookups
  # across local subscribers. Non-channel subscribers keep their ordinary message.
  @doc false
  def dispatch(entries, from, message) do
    {channels, others} =
      Enum.split_with(entries, fn {_, meta} -> match?({:discussion, _, _, _}, meta) end)

    PubSub.dispatch(others, from, message)

    channels
    |> Enum.group_by(fn {_, {:discussion, slug, resource_id, _}} -> {slug, resource_id} end)
    |> Enum.each(fn {{slug, resource_id}, subscribers} ->
      ids = Enum.map(subscribers, fn {_, {_, _, _, id}} -> id end)
      allowed = recipients(Sections.get_section_by(slug: slug), resource_id, ids)

      for {pid, {_, _, _, id}} <- subscribers, pid != from do
        send(
          pid,
          if(MapSet.member?(allowed, id),
            do: {:authorized_discussion, message},
            else: :discussion_revoked
          )
        )
      end
    end)
  end

  def handle_info(:discussion_revoked, socket), do: {:stop, :normal, socket}
  def handle_info({:authorized_discussion, message}, socket), do: deliver(message, socket)

  def handle_info({event, _, _} = message, socket) when event in [:post_created, :post_deleted] do
    %{section_slug: slug, resource_id: resource_id, user_id: id} = socket.assigns
    allowed = recipients(Sections.get_section_by(slug: slug), resource_id, [id])
    if MapSet.member?(allowed, id), do: deliver(message, socket), else: {:stop, :normal, socket}
  end

  def handle_info({:roster_access_changed, users}, socket) do
    SectionChannelAccess.roster_changed(socket, users)
  end

  defp deliver({:post_created, post, user_id}, socket) do
    push(socket, "post_created", %{post: Post.post_response(post), user_id: user_id})
    {:noreply, socket}
  end

  defp deliver({:post_deleted, id, user_id}, socket) do
    push(socket, "post_deleted", %{post_id: id, user_id: user_id})
    {:noreply, socket}
  end

  defp recipients(%Section{status: :active} = section, resource_id, ids) do
    params = %{"section_slug" => section.slug, "resource_id" => resource_id}

    case SecureAssessment.check_if_supported(
           nil,
           OliWeb.Api.DirectedDiscussionController,
           :get_discussion,
           params
         ) do
      :ok -> accessible_recipients(section, resource_id, ids)
      _ -> MapSet.new()
    end
  end

  defp recipients(_, _, _), do: MapSet.new()

  defp accessible_recipients(section, resource_id, ids) do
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

    visible = for {id, false} <- pages, do: id

    {staff, learners} =
      AuthorizationPolicy.discussion_permissions(section, ids)
      |> Enum.filter(fn {_, permissions} ->
        pages != [] and AuthorizationPolicy.allowed?(permissions, :read_section_state)
      end)
      |> Enum.split_with(fn {_, permissions} ->
        AuthorizationPolicy.allowed?(permissions, :read_instructor_content)
      end)

    allowed = Gating.unblocked_users(section, Enum.map(learners, &elem(&1, 0)), visible)
    MapSet.union(allowed, MapSet.new(staff, &elem(&1, 0)))
  end

  @doc "Returns the PubSub topic for a section's discussion activity."
  def collab_space_topic(section_slug, resource_id),
    do: "collab_space_#{section_slug}_#{resource_id}"
end
