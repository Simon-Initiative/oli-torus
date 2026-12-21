defmodule OliWeb.InviteController do
  use OliWeb, :controller
  plug OliWeb.Plugs.DeliveryAccess, :invite when action == :create_bulk

  alias Oli.Accounts
  alias Oli.Accounts.AuthorToken
  alias Oli.Auditing.Context
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.InvitePartitioner
  alias Oli.{Email, Mailer}
  alias OliWeb.UserSessionController
  alias OliWeb.AuthorSessionController

  def index(conn, _params) do
    render_invite_page(conn, "index.html", title: "Invite")
  end

  @doc "Invites an author after verifying the submitted captcha response."
  def create(conn, %{"email" => email} = params) do
    g_recaptcha_response = Map.get(params, "g-recaptcha-response", "")

    case Oli.Recaptcha.verify(g_recaptcha_response) do
      {:success, true} ->
        if is_nil(Accounts.get_author_by_email(email)) do
          invite_author(conn, email)
        else
          conn
          |> put_flash(:error, "Author with email #{email} already exists.")
          |> redirect(to: Routes.invite_path(conn, :index))
        end

      {:success, false} ->
        conn
        |> put_flash(:error, "reCaptcha failed, please try again")
        |> redirect(to: Routes.invite_path(conn, :index))
    end
  end

  @doc """
  After a user accepts an intivation we log the user in and redirects him to the section.
  """
  def accept_user_invitation(conn, %{"email" => email, "section_slug" => section_slug} = params) do
    params =
      params
      |> put_in(["user", "email"], email)
      |> put_in(["user", "request_path"], ~p"/sections/#{section_slug}")

    UserSessionController.create(conn, params, flash_message: nil)
  end

  @doc """
  After an author accepts a collaboration intivation we log the author in and redirect him to the project.
  """
  def accept_collaborator_invitation(
        conn,
        %{"email" => email, "project_slug" => project_slug} = params
      ) do
    params =
      params
      |> put_in(["author", "email"], email)
      |> put_in(
        ["author", "request_path"],
        ~p"/workspaces/course_author/#{project_slug}/overview"
      )

    AuthorSessionController.create(conn, params, flash_message: nil)
  end

  @doc """
  After an author accepts an intivation we log the author in and redirect him to admin page.
  """
  def accept_author_invitation(conn, %{"email" => email} = params) do
    params =
      params
      |> put_in(["author", "email"], email)
      |> put_in(["author", "request_path"], ~p"/workspaces/course_author/")

    AuthorSessionController.create(conn, params, flash_message: nil)
  end

  @doc """
  Invites a list of emails to a section with one role, through
  `Oli.Delivery.Sections.Audited.invite_to_section/4`:

  - Users that are not in the system: create them, enroll them as pending, and send an invitation
  - Users that are in the system but not enrolled: enroll them as pending and send an invitation
  - Users whose enrollment is pending, rejected, or suspended: set it back to pending, replace
    their invitation token (which invalidates earlier invitation emails), and send an invitation

  The emails are partitioned again from the database inside the command, so stale form params
  cannot misclassify anyone. Invitation emails are sent after the commit.
  """
  def create_bulk(conn, %{
        "non_existing_users_emails" => non_existing_users_emails,
        "not_enrolled_users_emails" => not_enrolled_users_emails,
        "not_active_enrolled_users_emails" => not_active_enrolled_users_emails,
        "role" => role,
        "section_slug" => section_slug,
        "inviter" => inviter
      }) do
    emails =
      [non_existing_users_emails, not_enrolled_users_emails, not_active_enrolled_users_emails]
      |> Enum.flat_map(&Jason.decode!/1)
      |> InvitePartitioner.normalize_emails()

    section = Sections.get_section_by_slug(section_slug)

    inviter_struct = inviter_identity(conn, inviter)

    case Sections.Audited.invite_to_section(
           Context.for_actor(inviter_struct, source: :ui),
           section,
           emails,
           invitation_role(role)
         ) do
      {:ok, email_data} ->
        send_email_invitations(
          email_data,
          inviter_struct.name,
          inviter_struct.email,
          role,
          section.title
        )

        conn
        |> put_flash(:info, "Users were invited successfully")
        |> redirect(
          to:
            ~p"/sections/#{section_slug}/instructor_dashboard/overview/students?filter_by=pending_confirmation"
        )

      {:error, _} ->
        conn
        |> put_flash(:error, "An error occurred while inviting users")
        |> redirect(to: ~p"/sections/#{section_slug}/instructor_dashboard/overview/students")
    end
  end

  defp invitation_role("instructor"), do: :instructor
  defp invitation_role(_role), do: :student

  defp send_email_invitations(email_data, inviter_name, inviter_email, role, section_title) do
    Enum.each(email_data, fn data ->
      Email.create_email(
        data.sent_to,
        "You were invited as #{if role == "instructor", do: "an instructor", else: "a student"} to \"#{section_title}\"",
        :enrollment_invitation,
        %{
          inviter: inviter_name,
          url: url(OliWeb.Endpoint, ~p"/users/invite/#{data.token}"),
          role: role,
          section_title: section_title,
          button_label: "Go to invitation"
        }
      )
      |> Email.maybe_reply_to({inviter_name, inviter_email})
      |> Mailer.deliver()
    end)
  end

  # The form lets someone logged in as both an author and a user choose which identity signs
  # the invitation. Only identities present in the session are used, so the request cannot
  # name an inviter that is not logged in.
  defp inviter_identity(conn, inviter) do
    case {inviter, conn.assigns[:current_author], conn.assigns[:current_user]} do
      {"author", %_{} = author, _user} -> author
      {_inviter, _author, %_{} = user} -> user
      {_inviter, author, nil} -> author
    end
  end

  defp render_invite_page(conn, page, keywords) do
    render(conn, page, Keyword.put_new(keywords, :active, :invite))
  end

  defp invite_author(conn, email) do
    context = Context.for_actor(conn.assigns.current_author, source: :ui)

    with {:ok, author} <- Accounts.Audited.invite_author(context, email),
         {:ok, email_data} <- create_author_invitation_token(author),
         {:ok, _mail} <-
           deliver_author_invitation_email(email_data, conn.assigns.current_author.name) do
      conn
      |> put_flash(:info, "Author invitation sent successfully.")
      |> redirect(to: Routes.invite_path(conn, :index))
    else
      {:error, message} ->
        conn
        |> put_flash(:error, "We couldn't invite #{email}. #{message}")
        |> redirect(to: Routes.invite_path(conn, :index))
    end
  end

  defp create_author_invitation_token(author) do
    {non_hashed_token, author_token} =
      AuthorToken.build_email_token(author, "author_invitation")

    Oli.Repo.insert!(author_token)

    {:ok, %{sent_to: author_token.sent_to, token: non_hashed_token}}
  end

  defp deliver_author_invitation_email(email_data, invited_by) do
    Email.create_email(
      email_data.sent_to,
      "You were invited to create an authoring account",
      :author_invitation,
      %{
        url: url(OliWeb.Endpoint, ~p"/authors/invite/#{email_data.token}"),
        invited_by: invited_by
      }
    )
    |> Mailer.deliver()
  end
end
