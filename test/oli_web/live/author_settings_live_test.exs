defmodule OliWeb.AuthorSettingsLiveTest do
  use OliWeb.ConnCase

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog, only: [with_log: 1]
  import Phoenix.LiveViewTest

  alias Oli.Accounts
  alias Oli.Accounts.{PreviewUsers, User}
  alias Oli.Repo

  describe "Settings page" do
    test "renders settings page", %{conn: conn} do
      {:ok, _lv, html} =
        conn
        |> log_in_author(author_fixture())
        |> live(~p"/authors/settings")

      assert html =~ "Change Email"
      assert html =~ "Change Password"
    end

    test "redirects if author is not logged in", %{conn: conn} do
      assert {:error, redirect} = live(conn, ~p"/authors/settings")

      assert {:redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/authors/log_in"
      assert %{"error" => "You must log in to access this page."} = flash
    end
  end

  describe "update email form" do
    setup %{conn: conn} do
      password = valid_author_password()
      author = author_fixture(%{password: password})
      %{conn: log_in_author(conn, author), author: author, password: password}
    end

    test "updates the author email", %{conn: conn, password: password, author: author} do
      new_email = unique_author_email()

      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      result =
        lv
        |> form("#email_form", %{
          "author" => %{"email" => new_email, "current_password" => password}
        })
        |> render_submit()

      assert result =~ "A link to confirm your email"
      assert Accounts.get_author_by_email(author.email)
    end

    test "renders errors with invalid data (phx-change)", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      result =
        lv
        |> element("#email_form")
        |> render_change(%{
          "author" => %{"current_password" => "invalid", "email" => "invalid@email"}
        })

      assert result =~ "Change Email"
      assert result =~ "must be a valid email address"
      # password validation is triggered on submit, not on change
      refute result =~ "is not valid"
    end

    test "renders errors with invalid data (phx-submit)", %{conn: conn, author: author} do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      result =
        lv
        |> form("#email_form", %{
          "author" => %{"email" => author.email, "current_password" => "invalid"}
        })
        |> render_submit()

      assert result =~ "Change Email"
      assert result =~ "did not change"
      # password validation is triggered on submit, not on change
      assert result =~ "is not valid"
    end
  end

  describe "update password form" do
    setup %{conn: conn} do
      password = valid_author_password()
      author = author_fixture(%{password: password})
      %{conn: log_in_author(conn, author), author: author, password: password}
    end

    test "updates the author password", %{conn: conn, author: author, password: password} do
      new_password = valid_author_password()

      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      form =
        form(lv, "#password_form", %{
          "author" => %{
            "current_password" => password,
            "email" => author.email,
            "password" => new_password,
            "password_confirmation" => new_password
          }
        })

      render_submit(form)

      new_password_conn = follow_trigger_action(form, conn)

      assert redirected_to(new_password_conn) == ~p"/authors/settings"

      assert get_session(new_password_conn, :author_token) != get_session(conn, :author_token)

      assert Phoenix.Flash.get(new_password_conn.assigns.flash, :info) =~
               "Password updated successfully"

      assert Accounts.get_author_by_email_and_password(author.email, new_password)
    end

    test "renders errors with invalid data (phx-change)", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      result =
        lv
        |> element("#password_form")
        |> render_change(%{
          "author" => %{
            "current_password" => "invalid",
            "password" => "too short",
            "password_confirmation" => "does not match"
          }
        })

      assert result =~ "Change Password"
      assert result =~ "should be at least 12 character(s)"
      assert result =~ "does not match new password"
    end

    test "renders errors with invalid data (phx-submit)", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      result =
        lv
        |> form("#password_form", %{
          "author" => %{
            "current_password" => "invalid",
            "password" => "too short",
            "password_confirmation" => "does not match"
          }
        })
        |> render_submit()

      assert result =~ "Change Password"
      assert result =~ "should be at least 12 character(s)"
      assert result =~ "does not match new password"
      assert result =~ "is not valid"
    end
  end

  describe "confirm email" do
    setup %{conn: conn} do
      author = author_fixture()
      email = unique_author_email()

      token =
        extract_user_token(fn url ->
          Accounts.deliver_author_update_email_instructions(
            %{author | email: email},
            author.email,
            url
          )
        end)

      %{conn: log_in_author(conn, author), token: token, email: email, author: author}
    end

    test "updates the author email once", %{
      conn: conn,
      author: author,
      token: token,
      email: email
    } do
      {:error, redirect} = live(conn, ~p"/authors/settings/confirm_email/#{token}")

      assert {:live_redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/authors/settings"
      assert %{"info" => message} = flash
      assert message == "Email changed successfully."
      refute Accounts.get_author_by_email(author.email)
      assert Accounts.get_author_by_email(email)

      # use confirm token again
      {:error, redirect} = live(conn, ~p"/authors/settings/confirm_email/#{token}")
      assert {:live_redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/authors/settings"
      assert %{"error" => message} = flash
      assert message == "Email change link is invalid or it has expired."
    end

    test "does not update email with invalid token", %{conn: conn, author: author} do
      {:error, redirect} = live(conn, ~p"/authors/settings/confirm_email/oops")
      assert {:live_redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/authors/settings"
      assert %{"error" => message} = flash
      assert message == "Email change link is invalid or it has expired."
      assert Accounts.get_author_by_email(author.email)
    end

    test "redirects if author is not logged in", %{token: token} do
      conn = build_conn()
      {:error, redirect} = live(conn, ~p"/authors/settings/confirm_email/#{token}")
      assert {:redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/authors/log_in"
      assert %{"error" => message} = flash
      assert message == "You must log in to access this page."
    end
  end

  describe "update name form" do
    test "shows error message when First Name is empty", %{conn: conn} do
      author = author_fixture()

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      result =
        lv
        |> element("#author_form")
        |> render_change(%{
          "author" => %{
            "given_name" => "",
            "family_name" => "Doe"
          }
        })

      assert result =~ "Please enter a First Name."
    end

    test "shows error message when Last Name is less than two characters", %{conn: conn} do
      author = author_fixture()

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      result =
        lv
        |> element("#author_form")
        |> render_change(%{
          "author" => %{
            "given_name" => "John",
            "family_name" => ""
          }
        })

      assert result =~ "Please enter a Last Name"
    end

    test "shows both error messages when First Name is empty and Last Name has less than 2 characters on form submit",
         %{conn: conn} do
      author = author_fixture(%{given_name: "John", family_name: "Doe"})

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      invalid_params = %{
        "given_name" => "",
        "family_name" => ""
      }

      result =
        lv
        |> form("#author_form", %{"author" => invalid_params})
        |> render_submit()

      assert result =~ "Please enter a First Name."
      assert result =~ "Please enter a Last Name"
    end

    test "shows correct full name when first name or last name change", %{conn: conn} do
      author = author_fixture(%{given_name: "John", family_name: "Doe"})

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      # Simulate author changing first name
      result =
        lv
        |> element("#author_form")
        |> render_change(%{"author" => %{"given_name" => "Jane", "family_name" => "Doe"}})

      assert result =~ "Full name"
      assert result =~ "Jane Doe"

      # Simulate author changing last name
      result =
        lv
        |> element("#author_form")
        |> render_change(%{"author" => %{"given_name" => "Jane", "family_name" => "Smith"}})

      assert result =~ "Full name"
      assert result =~ "Jane Smith"
    end

    test "shows flash message when first name or last name are successfully updated", %{
      conn: conn
    } do
      author = author_fixture(%{given_name: "John", family_name: "Doe"})

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      updated_params = %{
        "given_name" => "Jane",
        "family_name" => "Smith"
      }

      result =
        lv
        |> form("#author_form", %{"author" => updated_params})
        |> render_submit()

      assert result =~ "Account details successfully updated."
    end
  end

  describe "reset preview user" do
    setup %{conn: conn} do
      author = author_fixture()
      %{conn: log_in_author(conn, author), author: author}
    end

    test "renders the reset action and its confirmation dialog", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      assert has_element?(
               lv,
               "button#reset_preview_user_button[type=button][aria-describedby=reset_preview_user_description]",
               "Reset Preview User"
             )

      assert has_element?(lv, "#reset_preview_user_description")

      assert has_element?(
               lv,
               "#reset_preview_user_modal [role=dialog][aria-labelledby=reset_preview_user_modal-title]"
             )

      assert has_element?(lv, "h2#reset_preview_user_modal-title", "Reset Preview User")
      assert has_element?(lv, "#reset_preview_user_modal-confirm", "Reset Preview User")
    end

    test "replaces the author's preview user and shows a success message", %{
      conn: conn,
      author: author
    } do
      {:ok, old_user} = PreviewUsers.resolve_preview_user(author)
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      assert has_element?(lv, "#reset_preview_user_result[role=status][aria-live=polite]")
      refute has_element?(lv, "#reset_preview_user_result p")

      lv |> element("#reset_preview_user_modal-confirm") |> render_click()

      assert has_element?(
               lv,
               "#reset_preview_user_result",
               "Preview user reset. Your next preview will use a new preview user."
             )

      {:ok, new_user} = PreviewUsers.resolve_preview_user(author)
      refute new_user.id == old_user.id
      refute is_nil(Repo.get!(User, old_user.id).preview_superseded_at)
    end

    test "ignores ids sent by the client and resets only the signed-in author's preview user", %{
      conn: conn,
      author: author
    } do
      other_author = author_fixture()
      {:ok, other_user} = PreviewUsers.resolve_preview_user(other_author)
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      render_click(lv, "reset_preview_user", %{"author_id" => other_author.id})

      assert {:ok, ^other_user} = PreviewUsers.resolve_preview_user(other_author)

      assert Repo.exists?(
               from u in User,
                 where:
                   u.preview_owner_author_id == ^author.id and is_nil(u.preview_superseded_at)
             )
    end

    test "shows an error message when the reset fails", %{conn: conn, author: author} do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")
      Repo.delete!(author)

      {_html, log} =
        with_log(fn -> lv |> element("#reset_preview_user_modal-confirm") |> render_click() end)

      assert has_element?(
               lv,
               "#reset_preview_user_result",
               "Couldn't reset your preview user. Please try again."
             )

      assert log =~ "Preview user reset failed for author #{author.id}: :author_not_found"

      refute Repo.exists?(
               from u in User, where: u.is_preview and u.preview_owner_author_id == ^author.id
             )
    end

    test "keeps the email change notice visible when the reset succeeds", %{conn: conn} do
      password = valid_author_password()
      author = author_fixture(%{password: password})
      {:ok, lv, _html} = conn |> log_in_author(author) |> live(~p"/authors/settings")
      email_notice = "A link to confirm your email change has been sent to the new address."

      lv
      |> form("#email_form", %{
        "author" => %{"email" => unique_author_email(), "current_password" => password}
      })
      |> render_submit()

      lv |> element("#reset_preview_user_button") |> render_click()
      html = lv |> element("#reset_preview_user_modal-confirm") |> render_click()

      assert html =~ email_notice

      assert has_element?(
               lv,
               "#reset_preview_user_result",
               "Preview user reset. Your next preview will use a new preview user."
             )
    end

    test "opening the reset dialog clears the previous reset result", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")
      lv |> element("#reset_preview_user_modal-confirm") |> render_click()

      lv |> element("#reset_preview_user_button") |> render_click()

      refute has_element?(lv, "#reset_preview_user_result p")
    end

    test "replaces an earlier error message with the success message", %{
      conn: conn,
      author: author
    } do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")
      Repo.delete!(author)
      with_log(fn -> lv |> element("#reset_preview_user_modal-confirm") |> render_click() end)
      Repo.insert!(author |> Ecto.put_meta(state: :built))

      lv |> element("#reset_preview_user_modal-confirm") |> render_click()

      assert has_element?(lv, "#reset_preview_user_result", "Preview user reset.")
      refute has_element?(lv, "#reset_preview_user_result", "Couldn't reset")
    end
  end
end
