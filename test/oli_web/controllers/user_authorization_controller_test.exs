defmodule OliWeb.UserAuthorizationControllerTest do
  # The tests replace the application's user SSO providers.
  use OliWeb.ConnCase, async: false

  import Oli.Factory

  alias Lti_1p3.Roles.ContextRoles
  alias Oli.Accounts.UserToken
  alias Oli.AssentAuth.UserIdentity
  alias Oli.Delivery.Sections
  alias Oli.Repo

  defmodule FakeStrategy do
    @moduledoc false

    def authorize_url(_config), do: {:ok, %{url: "https://sso.example.edu", session_params: %{}}}

    def callback(config, _params), do: {:ok, %{user: Keyword.fetch!(config, :user), token: %{}}}
  end

  @provider :fake_sso

  setup do
    previous = Application.get_env(:oli, :user_auth_providers)
    on_exit(fn -> Application.put_env(:oli, :user_auth_providers, previous) end)

    %{section: insert(:section, open_and_free: true, registration_open: true)}
  end

  describe "SSO callback with a pending section invitation" do
    test "an existing SSO user signing in accepts the invitation", %{conn: conn, section: section} do
      user = user_fixture(independent_learner: true)
      Repo.insert!(%UserIdentity{user_id: user.id, provider: "#{@provider}", uid: "sso-existing"})
      invitation = invite(user, section)

      conn = sso_callback(conn, invitation, %{"sub" => "sso-existing", "email" => user.email})

      assert redirected_to(conn)
      assert Sections.get_enrollment(section.slug, user.id).status == :enrolled

      assert_audited(:invitation_accepted,
        section_id: section.id,
        affected_user_id: user.id,
        actor: user,
        source: :ui
      )
    end

    test "an invited user without a password links SSO and accepts the invitation", %{
      conn: conn,
      section: section
    } do
      user = insert(:user, password_hash: nil, independent_learner: true)
      invitation = invite(user, section)

      conn = sso_callback(conn, invitation, %{"sub" => "sso-invited", "email" => user.email})

      assert redirected_to(conn)
      assert Sections.get_enrollment(section.slug, user.id).status == :enrolled

      assert_audited(:invitation_accepted,
        section_id: section.id,
        affected_user_id: user.id,
        actor: user,
        source: :ui
      )

      assert_audited(:account_updated, affected_user_id: user.id, actor: user)
    end
  end

  defp invite(user, section) do
    {:ok, _} =
      Sections.enroll(
        user.id,
        section.id,
        [ContextRoles.get_role(:context_learner)],
        :pending_confirmation
      )

    {encoded, token} = UserToken.build_email_token(user, "enrollment_invitation:#{section.slug}")
    Repo.insert!(token)

    %{token: encoded, section_slug: section.slug}
  end

  defp sso_callback(conn, invitation, user_params) do
    Application.put_env(:oli, :user_auth_providers, [
      {@provider, [strategy: FakeStrategy, user: user_params]}
    ])

    conn
    |> Plug.Test.init_test_session(%{
      invitation_token: invitation.token,
      pending_section_enrollment: invitation.section_slug
    })
    |> get(~p"/users/auth/#{@provider}/callback")
  end
end
