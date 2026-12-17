defmodule OliWeb.UserLoginLiveTest do
  use OliWeb.ConnCase

  import Phoenix.LiveViewTest
  import Oli.Factory

  describe "Log in page" do
    test "renders log in page", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/users/log_in")

      assert html =~ "Sign in"
      assert html =~ "Create an account"
      assert html =~ "Forgot password?"
      refute html =~ "timezone world icon"
    end

    test "redirects if already logged in", %{conn: conn} do
      result =
        conn
        |> log_in_user(Oli.Utils.Seeder.AccountsFixtures.user_fixture())
        |> live(~p"/users/log_in")
        |> follow_redirect(conn, "/workspaces/student")

      assert {:ok, _conn} = result
    end

    test "renders log in page with section parameter from invitation link", %{conn: conn} do
      section = insert(:section)

      path =
        "/users/log_in?section=#{section.slug}&from_invitation_link%3F=true&request_path=%2Fsections%2F#{section.slug}%2Fenroll"

      # This would have caused BadMapError before the fix because section was a string instead of a struct
      {:ok, _lv, html} = live(conn, path)

      assert html =~ "Sign in"
      assert html =~ "Create an account"
      # Verify the section slug is in the hidden input field
      assert html =~ "value=\"#{section.slug}\""
    end
  end

  describe "user login" do
    test "redirects if user login with valid credentials", %{conn: conn} do
      password = "123456789abcd"
      user = Oli.Utils.Seeder.AccountsFixtures.user_fixture(%{password: password})

      {:ok, lv, _html} = live(conn, ~p"/users/log_in")

      form =
        form(lv, "#login_form", user: %{email: user.email, password: password, remember_me: true})

      conn = submit_form(form, conn)

      assert redirected_to(conn) == ~p"/workspaces/student"
    end

    test "redirects to login page with a flash error if there are no valid credentials", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/users/log_in")

      form =
        form(lv, "#login_form",
          user: %{email: "test@email.com", password: "123456", remember_me: true}
        )

      conn = submit_form(form, conn)

      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"

      assert redirected_to(conn) == "/users/log_in"
    end
  end

  describe "login navigation" do
    test "redirects to registration page when the Register button is clicked", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/log_in")

      {:ok, conn} =
        lv
        |> element("a", "Create an account")
        |> render_click()
        |> follow_redirect(conn, ~p"/users/register")

      assert html_response(conn, 200) =~ "Create account"
    end

    test "redirects to forgot password page when the Forgot Password button is clicked", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/users/log_in")

      {:ok, conn} =
        lv
        |> element("a", "Forgot password?")
        |> render_click()
        |> follow_redirect(conn, ~p"/users/reset_password")

      assert conn.resp_body =~ "Forgot your password?"
    end
  end
end
