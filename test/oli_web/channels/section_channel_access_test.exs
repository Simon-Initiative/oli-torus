defmodule OliWeb.SectionChannelAccessTest do
  use Oli.DataCase
  import Oli.Factory
  import Phoenix.ChannelTest

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Delivery.Sections
  alias Oli.Delivery.InstructorCustomizations.ActivityExclusion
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

    page = page |> Ecto.Changeset.change(hidden: false) |> Repo.update!()
    assert {:ok, _, channel} = subscribe_and_join(socket, topic)
    ref = Process.monitor(channel.channel_pid)
    page |> Ecto.Changeset.change(hidden: true) |> Repo.update!()

    PubSub.broadcast(
      Oli.PubSub,
      DirectedDiscussionChannel.collab_space_topic(section.slug, activity.id),
      {:post_deleted, 1, context.user.id},
      DirectedDiscussionChannel
    )

    assert_receive {:DOWN, ^ref, :process, _, :normal}
    refute_push "post_deleted", _
  end

  test "locked accounts lose the section channel on the next push", %{
    socket: socket,
    section: section,
    user: user
  } do
    assert {:ok, _, state} =
             subscribe_and_join(socket, "user_section_state:#{section.slug}:#{user.id}")

    assert_push "state", %{}
    ref = Process.monitor(state.channel_pid)

    user
    |> Ecto.Changeset.change(locked_at: DateTime.utc_now() |> DateTime.truncate(:second))
    |> Repo.update!()

    PubSub.broadcast(Oli.PubSub, state.topic, {:delta, %{"progress" => 1}})
    assert_receive {:DOWN, ^ref, :process, _, :normal}
    refute_push "delta", _
  end

  test "a discussion on multiple pages requires at least one unblocked, included page", context do
    %{section: section, socket: socket} = context
    activity = insert(:resource)

    pages =
      for _ <- 1..2 do
        insert(:section_resource,
          section: section,
          resource_type_id: ResourceType.id_for_page(),
          related_activities: [activity.id]
        )
      end

    [gated, other] = pages

    assert {:ok, _} =
             Oli.TestHelpers.create_gating_condition_fixture(%{
               section_id: section.id,
               resource_id: gated.resource_id,
               type: :schedule,
               data: %{start_datetime: DateTime.add(DateTime.utc_now(), 1, :day)}
             })

    assert {:ok, _} =
             Oli.TestHelpers.create_gating_condition_fixture(%{
               section_id: section.id,
               resource_id: other.resource_id,
               type: :always_open
             })

    assert {:ok, _} =
             Sections.update_section(section, %{
               resource_gating_index: %{
                 to_string(gated.resource_id) => [gated.resource_id],
                 to_string(other.resource_id) => [other.resource_id]
               }
             })

    exclusion =
      %ActivityExclusion{}
      |> ActivityExclusion.changeset(section.id, other.resource_id, %{
        kind: :embedded_activity,
        excluded_resource_id: activity.id
      })
      |> Repo.insert!()

    topic = "directed_discussion:#{section.slug}:#{activity.id}"
    assert {:error, %{reason: "unauthorized"}} = subscribe_and_join(socket, topic)

    Repo.delete!(exclusion)
    assert {:ok, _, _} = subscribe_and_join(socket, topic)
  end

  test "a newly effective Mentor cannot receive the next state update or rejoin", %{
    section: section,
    user: user,
    socket: socket
  } do
    topic = "user_section_state:#{section.slug}:#{user.id}"
    assert {:ok, _, state} = subscribe_and_join(socket, topic)
    assert_push "state", %{}
    ref = Process.monitor(state.channel_pid)
    roles = Enum.map([:context_mentor, :context_learner], &ContextRoles.get_role/1)
    Sections.enroll(user.id, section.id, roles)
    section |> Ecto.Changeset.change(uses_facilitator: true) |> Repo.update!()

    PubSub.broadcast(Oli.PubSub, topic, {:delta, %{"progress" => 1}})
    assert_receive {:DOWN, ^ref, :process, _, :normal}
    refute_push "delta", _
    assert {:error, %{reason: "unauthorized"}} = subscribe_and_join(socket, topic)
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

    {1, _} =
      Oli.TestHelpers.put_enrollment_status_fixture(
        enrollment.section_id,
        [enrollment.user_id],
        :unenrolled
      )

    PubSub.broadcast(
      Oli.PubSub,
      "roster_access:#{section.id}",
      {:roster_access_changed, MapSet.new([user.id])}
    )

    assert_receive {:DOWN, ^discussion_ref, :process, _, :normal}
    assert_receive {:DOWN, ^state_ref, :process, _, :normal}
  end
end
