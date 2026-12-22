defmodule OliWeb.UserSocketTest do
  use Oli.DataCase

  import Oli.Factory
  import Phoenix.ChannelTest

  alias Oli.Accounts
  alias Oli.Accounts.Audited, as: AccountsAudited
  alias Oli.Accounts.SystemRole
  alias Oli.Auditing.Context, as: AuditContext
  alias Oli.Delivery.PreviewContext, as: Context
  alias OliWeb.PreviewContext
  alias OliWeb.UserSocket

  @endpoint OliWeb.Endpoint

  setup do
    admin = insert(:author, system_role_id: SystemRole.role_id().content_admin)
    section = insert(:section, type: :enrollable)
    {:ok, context} = Context.establish(admin, section)

    %{admin: admin, preview_user: context.preview_user, token: PreviewContext.sign(context)}
  end

  defp session_of(author),
    do: %{session: %{"author_token" => Accounts.generate_author_session_token(author)}}

  test "a valid preview token connects as the preview user for its author", %{
    admin: admin,
    preview_user: preview_user,
    token: token
  } do
    assert {:ok, socket} =
             connect(UserSocket, %{"token" => token}, connect_info: session_of(admin))

    assert socket.assigns.user == preview_user.sub
  end

  test "a preview token is rejected without the author's session", %{admin: admin, token: token} do
    assert :error = connect(UserSocket, %{"token" => token}, connect_info: %{})

    assert :error =
             connect(UserSocket, %{"token" => token}, connect_info: session_of(insert(:author)))

    assert :error =
             connect(UserSocket, %{"token" => token <> "x"}, connect_info: session_of(admin))
  end

  test "a preview token is rejected after a reset", %{admin: admin, token: token} do
    {:ok, _new_user} =
      AccountsAudited.reset_preview_user(AuditContext.for_actor(admin, source: :ui), admin)

    assert :error = connect(UserSocket, %{"token" => token}, connect_info: session_of(admin))
  end

  test "a preview token is rejected after the author loses access to its section", %{
    admin: admin,
    token: token
  } do
    demoted =
      admin
      |> Ecto.Changeset.change(system_role_id: SystemRole.role_id().author)
      |> Repo.update!()

    assert :error = connect(UserSocket, %{"token" => token}, connect_info: session_of(demoted))
  end

  test "a user token still connects as that user" do
    user = insert(:user)
    token = Phoenix.Token.sign(OliWeb.Endpoint, "user socket", user.sub)

    assert {:ok, socket} = connect(UserSocket, %{"token" => token}, connect_info: %{})
    assert socket.assigns.user == user.sub
  end
end
