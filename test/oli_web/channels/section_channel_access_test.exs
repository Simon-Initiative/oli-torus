defmodule OliWeb.SectionChannelAccessTest do
  use Oli.DataCase
  import Oli.Factory
  import Phoenix.ChannelTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections
  alias Oli.Resources.ResourceType
  alias OliWeb.DirectedDiscussionChannel
  alias OliWeb.UserSocket
  alias Phoenix.PubSub

  @endpoint OliWeb.Endpoint

  setup do
    section = insert(:section)
    user = insert(:user, sub: "lms-subject")
    Sections.enroll(user.id, section.id, [ContextRoles.get_role(:context_learner)])

    token = UserSocket.delivery_token(@endpoint, user)
    {:ok, socket} = connect(UserSocket, %{"token" => token})

    %{section: section, user: user, socket: socket}
  end

  test "discussion joins require an accessible page in the section", context do
    %{section: section, socket: socket} = context
    activity = insert(:resource)

    page =
      insert(:section_resource,
        section: section,
        resource_type_id: ResourceType.id_for_page(),
        related_activities: [activity.id],
        hidden: true
      )

    topic = "directed_discussion:#{section.slug}:#{activity.id}"
    assert {:error, %{reason: "unauthorized"}} = subscribe_and_join(socket, topic)

    page |> Ecto.Changeset.change(hidden: false) |> Repo.update!()
    assert {:ok, _, _} = subscribe_and_join(socket, topic)
  end

  test "both delivery channels close on a roster withdrawal", context do
    %{section: section, socket: socket, user: user} = context
    activity = insert(:resource)

    insert(:section_resource,
      section: section,
      resource_type_id: ResourceType.id_for_page(),
      related_activities: [activity.id]
    )

    assert {:ok, _, discussion} =
             subscribe_and_join(socket, "directed_discussion:#{section.slug}:#{activity.id}")

    assert {:ok, _, state} =
             subscribe_and_join(socket, "user_section_state:#{section.slug}:#{user.id}")

    assert_push "state", %{}

    discussion_topic = DirectedDiscussionChannel.collab_space_topic(section.slug, activity.id)
    PubSub.broadcast(Oli.PubSub, discussion_topic, {:post_deleted, 1, user.id})
    PubSub.broadcast(Oli.PubSub, state.topic, {:delta, %{"progress" => 1}})
    assert_push "post_deleted", %{post_id: 1}
    assert_push "delta", %{"progress" => 1}

    discussion_ref = Process.monitor(discussion.channel_pid)
    state_ref = Process.monitor(state.channel_pid)

    enrollment = Sections.get_enrollment(section.slug, user.id)
    assert {:ok, _} = Sections.update_enrollment(enrollment, %{status: :unenrolled})

    PubSub.broadcast(
      Oli.PubSub,
      "roster_access:#{section.id}",
      {:roster_access_changed, MapSet.new([user.id])}
    )

    assert_receive {:DOWN, ^discussion_ref, :process, _, :normal}
    assert_receive {:DOWN, ^state_ref, :process, _, :normal}
  end
end
