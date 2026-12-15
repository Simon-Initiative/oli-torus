defmodule OliWeb.AuthorSettingsLiveTest do
  use OliWeb.ConnCase

  import Ecto.Query, only: [from: 2]
  import ExUnit.CaptureLog, only: [with_log: 1]
  import Phoenix.LiveViewTest

  alias Oli.Accounts
  alias Oli.Accounts.{PreviewUsers, SystemRole, User}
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

    test "creating a password on an account that already has one shows an error", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/authors/settings")

      html =
        render_hook(lv, "update_password", %{
          "author" => %{
            "password" => "another valid password",
            "password_confirmation" => "another valid password"
          }
        })

      assert html =~ "We couldn&#39;t update your password. Please try again."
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

    test "saves trimmed first and last names and derives the full name", %{conn: conn} do
      author = author_fixture(%{given_name: "John", family_name: "Doe"})

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      params = %{"author" => %{"given_name" => "  Jane ", "family_name" => " Smith  "}}

      lv |> element("#author_form") |> render_change(params)
      result = lv |> form("#author_form", params) |> render_submit()

      assert result =~ "Account details successfully updated."

      saved = Accounts.get_author!(author.id)
      assert saved.given_name == "Jane"
      assert saved.family_name == "Smith"
      assert saved.name == "Jane Smith"
    end

    test "an unchanged submission keeps the display name of an author without first and last name",
         %{conn: conn} do
      author =
        author_fixture()
        |> Ecto.Changeset.change(given_name: nil, family_name: nil, name: "Dr. Ada Lovelace")
        |> Repo.update!()

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      lv |> form("#author_form") |> render_submit()

      saved = Accounts.get_author!(author.id)
      assert saved.name == "Dr. Ada Lovelace"
      assert saved.given_name == nil
      assert saved.family_name == nil
    end
  end

  describe "update_author event" do
    test "refuses a submission that names any other author field and saves nothing", %{conn: conn} do
      author = author_fixture(%{given_name: "John", family_name: "Doe"})

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      name_fields = %{"given_name" => "Grace", "family_name" => "Hopper"}

      system_admin_role_id = SystemRole.role_id().system_admin
      attacker_email = "attacker#{System.unique_integer([:positive])}@example.com"

      protected_fields = %{
        "name" => "Someone Else",
        "system_role_id" => Integer.to_string(system_admin_role_id),
        "email" => attacker_email,
        "locked_at" => "2026-12-01T00:00:00Z",
        "email_confirmed_at" => "2020-01-01T00:00:00Z",
        "is_internal" => "true",
        "picture" => "https://example.com/attacker.png",
        "preferences" => %{"editor" => "markdown"}
      }

      render_submit(lv, "update_author", %{"author" => Map.merge(name_fields, protected_fields)})

      saved = Accounts.get_author!(author.id)
      assert saved.given_name == "John"
      assert saved.family_name == "Doe"

      assert saved.system_role_id == author.system_role_id
      assert saved.email == author.email
      assert saved.locked_at == author.locked_at
      assert saved.email_confirmed_at == author.email_confirmed_at
      assert saved.is_internal == author.is_internal
      assert saved.picture == author.picture
      assert saved.preferences == author.preferences
      assert saved.name == author.name
      assert audit_events(:account_updated) == []

      refute lv |> element("#author_form input[name='author[name]']") |> render() =~
               "Someone Else"

      # The form itself submits only the names and the read-only full name
      render_submit(lv, "update_author", %{"author" => Map.put(name_fields, "name", author.name)})

      saved = Accounts.get_author!(author.id)

      assert {saved.given_name, saved.family_name, saved.name} ==
               {"Grace", "Hopper", "Grace Hopper"}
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

      event = assert_audited(:preview_user_reset, actor: author, source: :ui)
      assert event.affected_author_id == author.id

      assert event.details == %{
               "previous_preview_user_id" => old_user.id,
               "preview_user_id" => new_user.id
             }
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

      assert audit_events(:preview_user_reset) == []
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

  describe "preferences" do
    test "records the author's editor and relative dates changes", %{conn: conn} do
      author = author_fixture()

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      render_hook(lv, "update_preference", %{"id" => "editor", "value" => "markdown"})

      render_hook(lv, "update_preference", %{
        "id" => "show_relative_dates",
        "checked" => false
      })

      assert Accounts.get_author_preference(author.id, :editor) == "markdown"
      refute Accounts.get_author_preference(author.id, :show_relative_dates)

      events = audit_events(:preferences_changed, actor: author, source: :ui)

      assert Enum.map(events, &Map.keys(&1.changes)) == [
               ["editor"],
               ["show_relative_dates"]
             ]
    end
  end

  describe "a preference that cannot be saved" do
    test "shows an error and renders the saved values again", %{conn: conn} do
      author = author_fixture()

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      assert has_element?(lv, "#author_preferences_0 #show_relative_dates[checked]")
      reject_audit_inserts()

      html =
        render_hook(lv, "update_preference", %{"id" => "show_relative_dates", "checked" => false})

      assert html =~ "We couldn&#39;t update your preference."
      assert has_element?(lv, "#author_preferences_1 #show_relative_dates[checked]")
      assert Accounts.get_author_preference(author.id, :show_relative_dates)
    end
  end

  describe "audited name update" do
    test "records the author's own name change", %{conn: conn} do
      author = author_fixture(%{given_name: "John", family_name: "Doe"})

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      lv
      |> form("#author_form", %{"author" => %{"given_name" => "Jane", "family_name" => "Doe"}})
      |> render_submit()

      assert Accounts.get_author!(author.id).given_name == "Jane"

      assert [event] = Oli.Auditing.list_events(event_type: :account_updated)
      assert event.author_id == author.id
      assert event.affected_author_id == author.id
    end

    test "a submitted protected field changes nothing", %{conn: conn} do
      author = author_fixture(%{given_name: "John", family_name: "Doe"})
      system_admin = Accounts.SystemRole.role_id().system_admin

      {:ok, lv, _html} =
        conn
        |> log_in_author(author)
        |> live(~p"/authors/settings")

      render_hook(lv, "update_author", %{
        "author" => %{
          "given_name" => "John",
          "family_name" => "Doe",
          "system_role_id" => to_string(system_admin),
          "is_internal" => "true"
        }
      })

      reloaded = Accounts.get_author!(author.id)
      assert reloaded.system_role_id == author.system_role_id
      refute reloaded.is_internal
      assert Oli.Auditing.list_events(event_type: :account_updated) == []
    end
  end
end
