defmodule OliWeb.StaticPageControllerTest do
  use OliWeb.ConnCase

  import Oli.Factory

  alias Oli.Accounts

  test "GET /", %{conn: conn} do
    conn = get(conn, "/")

    assert html_response(conn, 200) =~ "Welcome to"
    assert html_response(conn, 200) =~ "For Instructors"
    assert html_response(conn, 200) =~ "For Course Authors"
  end

  # @ac "AC-015" Static syntax page loads at /help/math-syntax.
  # @ac "AC-016" Static page covers supported syntax categories.
  # @ac "AC-017" Static page uses headings, examples, tables, lists, and code formatting.
  # @ac "AC-018" Static page avoids implementation-facing terminology.
  # @ac "AC-034" Static page heading structure is covered.
  # @ac "AC-035" Route tests confirm the syntax documentation page loads.
  describe "math syntax help" do
    test "loads the public math syntax documentation page", %{conn: conn} do
      conn = get(conn, Routes.static_page_path(conn, :math_syntax))
      response = html_response(conn, 200)

      assert response =~ "Math Expression Syntax"
      assert response =~ "calculator-style typing"
      assert response =~ "Quick Examples"
      assert response =~ "Common Mistakes"
    end

    test "includes supported syntax categories and examples", %{conn: conn} do
      conn = get(conn, Routes.static_page_path(conn, :math_syntax))
      document = conn |> html_response(200) |> Floki.parse_document!()
      text = Floki.text(document)

      for heading <- [
            "Arithmetic",
            "Multiplication",
            "Parentheses",
            "Fractions And Division",
            "Functions",
            "Constants",
            "Absolute Value",
            "Factorial",
            "Scientific Notation",
            "Variables",
            "Units"
          ] do
        assert text =~ heading
      end

      for example <- [
            "2x + 6",
            "2(x + 3)",
            "sqrt(2)/2",
            "x^2",
            "1.2e-3",
            "abs(x - 2)",
            "sin(x)",
            "pi",
            "9.8 m/s^2",
            "1,000"
          ] do
        assert text =~ example
      end
    end

    test "uses scannable structure without implementation-facing wording", %{conn: conn} do
      conn = get(conn, Routes.static_page_path(conn, :math_syntax))
      document = conn |> html_response(200) |> Floki.parse_document!()

      assert document |> Floki.find("main h1") |> Floki.text() =~ "Math Expression Syntax"
      assert document |> Floki.find("h2") |> length() >= 12
      assert document |> Floki.find("table") |> length() >= 2
      assert document |> Floki.find("code") |> length() >= 20

      page_text = document |> Floki.text() |> String.downcase()

      for internal_term <- ["ast", "parser", "normalization", "sampling", "equivalence"] do
        refute page_text =~ internal_term
      end
    end
  end

  describe "set_session" do
    test "stores the message id correctly when the session value is not set", %{conn: conn} do
      conn = post(conn, Routes.static_page_path(conn, :set_session), dismissed_message: "1")

      assert get_session(conn, :dismissed_messages) == [1]
    end

    test "stores the message id correctly when the session value is not empty", %{conn: conn} do
      conn = Plug.Test.init_test_session(conn, %{dismissed_messages: [2]})

      conn = post(conn, Routes.static_page_path(conn, :set_session), dismissed_message: "1")

      assert get_session(conn, :dismissed_messages) == [1, 2]
    end
  end

  describe "local timezone" do
    test "loads timezone script when local timezone is not set", %{conn: conn} do
      conn = get(conn, "/")

      assert html_response(conn, 200) =~ "/js/timezone.js"
    end

    test "does not load timezone script when local timezone is set", context do
      {:ok, conn: conn, ctx: _} = set_timezone(context)

      conn = get(conn, "/")

      refute html_response(conn, 200) =~ "/js/timezone.js"
    end
  end

  describe "POST /timezone" do
    for content_type <- ["application/json", "application/x-www-form-urlencoded"] do
      test "rejects an empty #{content_type} body without changing the session", %{conn: conn} do
        conn =
          conn
          |> Plug.Test.init_test_session(%{browser_timezone: "America/New_York"})
          |> put_req_header("content-type", unquote(content_type))
          |> post(
            ~p"/timezone",
            unquote(if content_type == "application/json", do: "{}", else: "")
          )

        assert response(conn, 422) == "Invalid browser timezone"
        assert get_session(conn, :browser_timezone) == "America/New_York"
      end
    end

    for timezone <- [nil, "", "Unknown/Timezone", "browser", 42, true, [], %{}],
        existing_timezone <- [nil, "America/New_York"] do
      test "rejects #{inspect(timezone)} with existing timezone #{inspect(existing_timezone)}", %{
        conn: conn
      } do
        conn =
          conn
          |> Plug.Test.init_test_session(%{browser_timezone: unquote(existing_timezone)})
          |> put_req_header("content-type", "application/json")
          |> post(
            ~p"/timezone",
            Jason.encode!(%{browser_timezone: unquote(Macro.escape(timezone))})
          )

        assert response(conn, 422) == "Invalid browser timezone"
        assert get_session(conn, :browser_timezone) == unquote(existing_timezone)
      end
    end

    for timezone <- ["America/Montevideo", "UTC", "Etc/UTC", "US/Eastern"] do
      test "stores supported timezone #{timezone}", %{conn: conn} do
        conn =
          conn
          |> Plug.Test.init_test_session(%{browser_timezone: "America/New_York"})
          |> post(~p"/timezone", %{browser_timezone: unquote(timezone)})

        assert response(conn, 200) == "Ok"
        assert get_session(conn, :browser_timezone) == unquote(timezone)
      end
    end
  end

  describe "update_timezone" do
    test "updates the author timezone preference and redirects correctly", context do
      {:ok, conn: conn, author: author} = author_conn(context)
      new_timezone = "America/Montevideo"
      redirect_to = Routes.live_path(OliWeb.Endpoint, OliWeb.Projects.ProjectsLive)

      conn =
        post(conn, Routes.static_page_path(conn, :update_timezone), %{
          timezone: %{
            timezone: new_timezone,
            redirect_to: redirect_to
          }
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "Timezone updated successfully."

      assert Accounts.get_author_preference(author.id, :timezone) == new_timezone
      assert redirected_to(conn, 302) == redirect_to

      event = assert_audited(:preferences_changed, actor: author, source: :ui)
      assert event.changes["timezone"]["after"] == new_timezone
    end

    test "updates the user timezone preference and redirects correctly", context do
      {:ok, conn: conn, user: user} = user_conn(context)
      new_timezone = "America/Montevideo"
      redirect_to = ~p"/workspaces/student"

      conn =
        post(conn, Routes.static_page_path(conn, :update_timezone), %{
          timezone: %{
            timezone: new_timezone,
            redirect_to: redirect_to
          }
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "Timezone updated successfully."

      assert Accounts.get_user_preference(user.id, :timezone) == new_timezone
      assert redirected_to(conn, 302) == redirect_to

      event = assert_audited(:preferences_changed, actor: user, source: :ui)
      assert event.changes["timezone"]["after"] == new_timezone
    end

    test "updates the user timezone preference and redirects to the index page when the path is invalid",
         context do
      {:ok, conn: conn, user: user} = user_conn(context)
      new_timezone = "America/Montevideo"

      conn =
        post(conn, Routes.static_page_path(conn, :update_timezone), %{
          timezone: %{
            timezone: new_timezone,
            redirect_to: "invalid_path"
          }
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "Timezone updated successfully."

      assert Accounts.get_user_preference(user.id, :timezone) == new_timezone
      assert redirected_to(conn, 302) == Routes.static_page_path(conn, :index)
    end
  end

  describe "update_user_preference" do
    test "updates the user math preview preference and redirects correctly", context do
      {:ok, conn: conn, user: user} = user_conn(context)
      redirect_to = ~p"/workspaces/student"

      conn =
        post(conn, Routes.static_page_path(conn, :update_user_preference), %{
          user_preference: %{
            key: "show_math_previews?",
            value: "false",
            redirect_to: redirect_to
          }
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "Preference updated successfully."

      refute Accounts.get_user_preference(user.id, :show_math_previews?)
      assert redirected_to(conn, 302) == redirect_to

      event = assert_audited(:preferences_changed, actor: user, source: :ui)
      assert event.changes["show_math_previews?"]["after"] == false
    end

    test "redirects to the index page when the preference redirect path is invalid", context do
      {:ok, conn: conn, user: user} = user_conn(context)

      conn =
        post(conn, Routes.static_page_path(conn, :update_user_preference), %{
          user_preference: %{
            key: "show_math_previews?",
            value: "true",
            redirect_to: "https://example.com"
          }
        })

      assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
               "Preference updated successfully."

      assert Accounts.get_user_preference(user.id, :show_math_previews?)
      assert redirected_to(conn, 302) == Routes.static_page_path(conn, :index)
    end
  end

  describe "student login" do
    test "shows student login view", %{conn: conn} do
      conn = get(conn, Routes.static_page_path(conn, :index))

      assert response(conn, 200) =~ "OLI Torus"

      assert response(conn, 200) =~ "Easily access and participate in your enrolled courses"
      assert response(conn, 200) =~ "Need an account?"
    end

    test "shows 'access my courses' link if user is logged in and is an independent learner",
         conn do
      {:ok, conn: conn, user: _user} = user_conn(conn)

      conn = get(conn, Routes.static_page_path(conn, :index))

      assert response(conn, 200) =~ "Access my courses"
    end

    test "shows informative text if user is logged in and is an LMS user", %{conn: conn} do
      {:ok, conn: conn, user: user} =
        user_conn(%{conn: conn}, %{name: "Kevin Durant", independent_learner: false})

      insert(:lti_params, user_id: user.id)

      conn = get(conn, Routes.static_page_path(conn, :index))

      assert response(conn, 200) =~
               "Navigate to your institution’s Learning Management System to access your online course."
    end
  end

  describe "enrollment info" do
    test "shows enrollment info in students login", %{conn: conn} do
      conn = get(conn, Routes.static_page_path(conn, :index))

      assert response(conn, 200) =~ "Course Enrollment"
      assert response(conn, 200) =~ "Locate your Enrollment Link"

      assert response(conn, 200) =~
               "Your instructor will provide an enrollment link to sign up and access your course. Please contact your instructor if you have not received this link or have misplaced it."

      assert response(conn, 200) =~ "Create an Account"

      assert response(conn, 200) =~
               "Follow your enrollment link to the account creation page where you will create a user ID and password."

      assert response(conn, 200) =~ "Still need an account?"

      assert response(conn, 200) =~
               "Visit our FAQs document"

      assert response(conn, 200) =~
               "for help enrolling or setting up your Torus student account. If you require further assistance, please"

      assert response(conn, 200) =~ "contact our support team."
    end
  end

  describe "index" do
    setup [:admin_conn]

    test "does not allow access to the index page when logged in as an admin", %{
      conn: conn
    } do
      conn = get(conn, Routes.static_page_path(conn, :index))

      assert html_response(conn, 302) =~
               "You are being <a href=\"/workspaces/course_author\">redirected"
    end
  end

  describe "enrollment link" do
    test "displays 'Create an account' link if from_invitation_link?", %{conn: conn} do
      conn = get(conn, ~p"/users/log_in?#{[from_invitation_link?: true]}")

      assert html_response(conn, 200) =~
               "<a href=\"/users/register?from_invitation_link%3F=true\""

      assert html_response(conn, 200) =~
               "Create an account"
    end
  end
end
