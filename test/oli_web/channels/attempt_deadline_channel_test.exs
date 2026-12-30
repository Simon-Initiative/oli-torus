defmodule OliWeb.AttemptDeadlineChannelTest do
  use OliWeb.ChannelCase

  import Oli.Factory

  alias Oli.Accounts
  alias Oli.Delivery.SecureAssessments.Scope
  alias Oli.Delivery.Settings.InProgressDeadlines
  alias OliWeb.{AttemptDeadlineChannel, DeadlineSocket}

  setup do
    student = insert(:user)
    section = insert(:section)

    revision =
      insert(:revision, graded: true, resource_type_id: Oli.Resources.ResourceType.id_for_page())

    deadline = DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.add(1, :hour)

    section_resource =
      insert(:section_resource,
        section: section,
        resource_id: revision.resource_id,
        resource_type_id: Oli.Resources.ResourceType.id_for_page(),
        graded: true,
        end_date: deadline,
        scheduling_type: :due_by,
        late_submit: :disallow
      )

    access =
      insert(:resource_access,
        user: student,
        section: section,
        resource: revision.resource
      )

    attempt =
      insert(:resource_attempt,
        resource_access: access,
        revision: revision,
        lifecycle_state: :active
      )

    %{
      student: student,
      section: section,
      revision: revision,
      section_resource: section_resource,
      attempt: attempt,
      deadline: deadline
    }
  end

  describe "connect" do
    test "uses the browser session and its socket id, so signing out disconnects it", c do
      {token, socket} = connect_as(c.student)

      assert DeadlineSocket.id(socket) == "users_sessions:#{Base.url_encode64(token)}"
    end

    test "rejects a connection without a valid session" do
      assert :error = connect(DeadlineSocket, %{}, connect_info: %{session: %{}})

      assert :error =
               connect(DeadlineSocket, %{},
                 connect_info: %{session: %{"user_token" => "not-a-token"}}
               )
    end
  end

  describe "join" do
    test "sends the current deadline of the student's own open attempt", c do
      {_token, socket} = connect_as(c.student)

      assert {:ok, _, _} = join_attempt(socket, c.attempt)

      expected = DateTime.to_unix(c.deadline, :millisecond)
      assert_push "deadline_changed", %{deadline: ^expected, autoSubmit: true, serverTime: _}
    end

    test "listens to the attempt's deadline changes through a single subscription", c do
      {_token, socket} = connect_as(c.student)
      {:ok, _, channel} = join_attempt(socket, c.attempt)
      assert_push "deadline_changed", _snapshot

      # Phoenix also subscribes a channel to its own topic; a shared name would deliver twice.
      subscriptions =
        Registry.lookup(Oli.PubSub, "attempt_deadline:#{c.attempt.attempt_guid}")
        |> Enum.count(fn {pid, _} -> pid == channel.channel_pid end)

      assert subscriptions == 1
    end

    test "forwards a later deadline change and ignores an older one", c do
      {_token, socket} = connect_as(c.student)
      {:ok, _, _} = join_attempt(socket, c.attempt)
      assert_push "deadline_changed", _snapshot

      later = DateTime.add(c.deadline, 30, :minute)
      earlier = DateTime.add(c.deadline, 15, :minute)
      broadcast_change(c.attempt, later, 5)
      broadcast_change(c.attempt, earlier, 4)

      expected = DateTime.to_unix(later, :millisecond)
      stale = DateTime.to_unix(earlier, :millisecond)
      assert_push "deadline_changed", %{deadline: ^expected, autoSubmit: true}
      refute_push "deadline_changed", %{deadline: ^stale}
    end

    test "rejects another student's attempt", c do
      {_token, socket} = connect_as(insert(:user))

      assert {:error, %{reason: "unauthorized"}} = join_attempt(socket, c.attempt)
    end

    test "rejects a submitted attempt", c do
      attempt = Oli.Repo.update!(Ecto.Changeset.change(c.attempt, lifecycle_state: :evaluated))
      {_token, socket} = connect_as(c.student)

      assert {:error, %{reason: "unauthorized"}} = join_attempt(socket, attempt)
    end

    test "rejects an ungraded attempt", c do
      Oli.Repo.update!(Ecto.Changeset.change(c.revision, graded: false))
      {_token, socket} = connect_as(c.student)

      assert {:error, %{reason: "unauthorized"}} = join_attempt(socket, c.attempt)
    end

    test "rejects an unknown attempt", c do
      {_token, socket} = connect_as(c.student)

      assert {:error, %{reason: "unauthorized"}} =
               subscribe_and_join(socket, AttemptDeadlineChannel, "deadline:missing")
    end
  end

  describe "session checks" do
    test "rejects a join once the session was revoked", c do
      {token, socket} = connect_as(c.student)
      Accounts.Audited.revoke_session(:user, token)

      assert {:error, %{reason: "unauthorized"}} = join_attempt(socket, c.attempt)
    end

    test "stops instead of forwarding a change after the session was revoked", c do
      {token, socket} = connect_as(c.student)
      {:ok, _, channel} = join_attempt(socket, c.attempt)
      assert_push "deadline_changed", _snapshot
      ref = Process.monitor(channel.channel_pid)

      Accounts.Audited.revoke_session(:user, token)
      broadcast_change(c.attempt, DateTime.add(c.deadline, 30, :minute), 5)

      assert_receive {:DOWN, ^ref, :process, _, _}
      refute_push "deadline_changed", _
    end

    test "stops instead of sending the snapshot after the session was revoked", c do
      {token, socket} = connect_as(c.student)
      {:ok, _, channel} = join_attempt(socket, c.attempt)
      assert_push "deadline_changed", _snapshot
      ref = Process.monitor(channel.channel_pid)

      Accounts.Audited.revoke_session(:user, token)
      send(channel.channel_pid, {:snapshot, c.attempt})

      assert_receive {:DOWN, ^ref, :process, _, _}
      refute_push "deadline_changed", _
    end

    test "stops instead of forwarding a change once the exam became secure", c do
      {_token, socket} = connect_as(c.student)
      {:ok, _, channel} = join_attempt(socket, c.attempt)
      assert_push "deadline_changed", _snapshot
      ref = Process.monitor(channel.channel_pid)

      Oli.Repo.update!(Ecto.Changeset.change(c.section_resource, secure_delivery: true))
      broadcast_change(c.attempt, DateTime.add(c.deadline, 30, :minute), 5)

      assert_receive {:DOWN, ^ref, :process, _, _}
      refute_push "deadline_changed", _
    end
  end

  describe "secure assessments" do
    setup c do
      Oli.Repo.update!(Ecto.Changeset.change(c.section_resource, secure_delivery: true))
      :ok
    end

    test "a session scoped to the exam receives its deadline", c do
      {_token, socket} = connect_as(c.student, scope(c.section, c.revision.resource_id))

      assert {:ok, _, _} = join_attempt(socket, c.attempt)
      assert_push "deadline_changed", %{autoSubmit: true}
    end

    test "a session scoped to another exam is rejected", c do
      other = insert(:revision, graded: true)
      {_token, socket} = connect_as(c.student, scope(c.section, other.resource_id))

      assert {:error, %{reason: "unauthorized"}} = join_attempt(socket, c.attempt)
    end

    test "an ordinary session cannot watch a secure exam", c do
      {_token, socket} = connect_as(c.student)

      assert {:error, %{reason: "unauthorized"}} = join_attempt(socket, c.attempt)
    end
  end

  test "ignores anything the browser sends", c do
    {_token, socket} = connect_as(c.student)
    {:ok, _, channel} = join_attempt(socket, c.attempt)

    ref = push(channel, "deadline_changed", %{"deadline" => 0})

    refute_reply ref, _status
    assert Process.alive?(channel.channel_pid)
  end

  defp connect_as(user, scope \\ nil) do
    token =
      case scope do
        nil -> Accounts.generate_user_session_token(user)
        scope -> Accounts.generate_user_session_token(user, scope: scope)
      end

    session = %{
      "user_token" => token,
      "user_live_socket_id" => "users_sessions:#{Base.url_encode64(token)}"
    }

    {:ok, socket} = connect(DeadlineSocket, %{}, connect_info: %{session: session})
    {token, socket}
  end

  defp scope(section, resource_id), do: %Scope{section_id: section.id, resource_id: resource_id}

  defp join_attempt(socket, attempt),
    do:
      subscribe_and_join(
        socket,
        AttemptDeadlineChannel,
        "deadline:#{attempt.attempt_guid}"
      )

  defp broadcast_change(attempt, deadline, version) do
    InProgressDeadlines.broadcast(%{
      version: version,
      attempts: [
        %{
          notify: true,
          attempt_guid: attempt.attempt_guid,
          deadline: deadline,
          auto_submit: true,
          time_limit: 0,
          grace_period: 0
        }
      ]
    })
  end
end
