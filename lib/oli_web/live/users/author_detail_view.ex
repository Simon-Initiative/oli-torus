defmodule OliWeb.Users.AuthorsDetailView do
  use OliWeb, :live_view
  use OliWeb.Common.Modal

  require Logger

  import OliWeb.Common.Utils

  alias Oli.Accounts
  alias Oli.Accounts.{Author, SystemRole}
  alias Oli.Auditing.Context
  alias Oli.Repo
  alias OliWeb.Users.DetailViewHelpers

  alias OliWeb.Accounts.Modals.{
    LockAccountModal,
    UnlockAccountModal,
    DeleteAccountModal,
    ConfirmEmailModal
  }

  alias OliWeb.Common.Breadcrumb
  alias OliWeb.Common.Properties.{Groups, ReadOnly}
  alias OliWeb.Icons
  alias OliWeb.Router.Helpers, as: Routes
  alias OliWeb.Users.Actions

  on_mount {OliWeb.AuthorAuth, :ensure_authenticated}
  on_mount OliWeb.LiveSessionPlugs.SetCtx

  defp set_breadcrumbs(author) do
    OliWeb.Admin.AdminView.breadcrumb()
    |> OliWeb.Users.AuthorsView.breadcrumb()
    |> breadcrumb(author)
  end

  def breadcrumb(previous, %Author{id: id} = author) do
    name = name(author.name, author.given_name, author.family_name)

    previous ++
      [
        Breadcrumb.new(%{
          full_title: name,
          link: Routes.live_path(OliWeb.Endpoint, __MODULE__, id)
        })
      ]
  end

  def mount(
        %{"author_id" => author_id},
        _session,
        socket
      ) do
    case Accounts.get_author(author_id) do
      nil ->
        {:ok,
         socket
         |> put_flash(:error, "Author not found")
         |> redirect(to: ~p"/admin/authors")}

      author ->
        author = Repo.preload(author, :user_identities)
        has_google = DetailViewHelpers.credentials_has_google?(author.user_identities)

        {:ok,
         assign(socket,
           current_author: socket.assigns.current_author,
           breadcrumbs: set_breadcrumbs(author),
           author: author,
           disabled_edit: true,
           author_roles: SystemRole.role_id(),
           credentials_has_google: has_google,
           credentials_label: DetailViewHelpers.credentials_label(author, has_google),
           decline_invitation_id: nil,
           password_reset_link: "",
           author_name: author.name,
           author_header_name: DetailViewHelpers.formatted_header_name(author),
           form: author_form(author)
         )
         |> assign_async(:pending_invitations, fn ->
           {:ok, %{pending_invitations: pending_invitations(author.id)}}
         end)}
    end
  end

  attr(:current_author, Author, required: true)
  attr(:breadcrumbs, :any)
  attr(:title, :string, default: "Author Details")
  attr(:author, Author, required: true)
  attr(:modal, :any, default: nil)
  attr(:disabled_edit, :boolean, default: true)
  attr(:disabled_submit, :boolean, default: false)
  attr(:author_roles, :map, default: %{})
  attr(:password_reset_link, :string)
  attr(:author_name, :string)
  attr(:author_header_name, :string)
  attr(:form, :map)
  attr(:credentials_has_google, :boolean)
  attr(:credentials_label, :string)

  def render(assigns) do
    ~H"""
    <div>
      {render_modal(assigns)}

      <Groups.render>
        <div class="pt-6 pb-2">
          <h2 class="text-Text-text-high text-2xl font-semibold leading-8">
            {if @author_header_name == "", do: "Unnamed author", else: @author_header_name}
          </h2>
        </div>
        <div class="flex flex-col py-5 border-b border-Border-border-subtle">
          <h4>Projects</h4>
          <div class="text-Text-text-low-alpha">
            Projects that the Author has either created or is a collaborator within
          </div>
          <div class="mt-4">
            <.live_component
              module={OliWeb.Users.AuthorProjects}
              id="author_projects"
              user={@author}
              ctx={@ctx}
            />
          </div>
        </div>

        <div class="grid grid-cols-1 gap-8 py-5 border-b border-Border-border-subtle lg:grid-cols-2">
          <div class="flex flex-col">
            <h4>Details</h4>
            <div class="text-Text-text-low-alpha">User details</div>
            <div class="mt-4">
              <.form
                id="edit_author"
                for={@form}
                phx-change="change"
                phx-submit="submit"
                autocomplete="off"
              >
                <div class="flex flex-col gap-4">
                  <ReadOnly.render label="Name" value={@author_name} />
                  <div class="form-group">
                    <label for="given_name">First Name</label>
                    <.input
                      field={@form[:given_name]}
                      id="given_name"
                      class="form-control"
                      disabled={@disabled_edit}
                      error_position={:bottom}
                    />
                  </div>
                  <div class="form-group">
                    <label for="family_name">Last Name</label>
                    <.input
                      field={@form[:family_name]}
                      id="family_name"
                      class="form-control"
                      disabled={@disabled_edit}
                      error_position={:bottom}
                    />
                  </div>
                  <div class="form-group">
                    <label for="email">Email</label>
                    <.input
                      field={@form[:email]}
                      id="email"
                      class="form-control"
                      disabled={@disabled_edit}
                      error_position={:bottom}
                    />
                  </div>
                  <div class="form-group">
                    <label for="role">Role</label>
                    <.input
                      type="select"
                      class="form-control"
                      field={@form[:system_role_id]}
                      options={
                        Enum.map(@author_roles, fn {_type, id} ->
                          {role(id), id}
                        end)
                      }
                      disabled={@disabled_edit or not Accounts.is_system_admin?(@current_author)}
                    />
                  </div>
                  <%= if Accounts.is_system_admin?(@current_author) do %>
                    <div class="form-control">
                      <.input
                        type="checkbox"
                        field={@form[:is_internal]}
                        label="Internal staff"
                        class="form-check-input"
                        disabled={@disabled_edit}
                      />
                      <p class="mt-1 text-xs text-Text-text-low-alpha">
                        Internal actors gain early access to internal-only and canary features.
                      </p>
                    </div>
                  <% else %>
                    <ReadOnly.render
                      label="Internal actor"
                      value={if(@author.is_internal, do: "Yes", else: "No")}
                    />
                  <% end %>
                  <div class="form-group">
                    <span class="form-label">Credentials Managed By</span>
                    <div class="mt-2 flex flex-col gap-2 text-Text-text-low-alpha">
                      <%= if @credentials_has_google do %>
                        <div class="flex flex-col items-start gap-1">
                          <Icons.google />
                          <span class="text-[11px] uppercase tracking-wide text-Text-text-low-alpha">
                            Google
                          </span>
                        </div>
                      <% end %>
                      <%= if @credentials_label do %>
                        <span class="text-sm font-semibold text-Text-text-high">
                          {@credentials_label}
                        </span>
                      <% end %>
                      <%= if !@credentials_has_google && is_nil(@credentials_label) do %>
                        <span class="text-sm text-Text-text-low-alpha">None</span>
                      <% end %>
                    </div>
                  </div>
                </div>
                <%= unless @disabled_edit do %>
                  <div class="mt-4 flex justify-end">
                    <.button
                      variant={:primary}
                      type="submit"
                      size={:sm}
                      class="!bg-Fill-Buttons-fill-primary hover:!bg-Fill-Buttons-fill-primary-hover"
                      disabled={@disabled_submit}
                    >
                      Save
                    </.button>
                  </div>
                <% end %>
              </.form>
              <%= if @disabled_edit do %>
                <div class="mt-4 flex justify-end">
                  <.button
                    variant={:primary}
                    size={:sm}
                    class="!bg-Fill-Buttons-fill-primary hover:!bg-Fill-Buttons-fill-primary-hover"
                    phx-click="start_edit"
                  >
                    Edit
                  </.button>
                </div>
              <% end %>
            </div>
          </div>
          <div class="flex flex-col">
            <h4>Actions</h4>
            <div class="text-Text-text-low-alpha">Actions that can be taken for this author</div>
            <div class="mt-4 w-full max-w-[644px]">
              <%= if @author.id != @current_author.id and @author.email != System.get_env("ADMIN_EMAIL", "admin@example.edu") do %>
                <Actions.render
                  user_id={@author.id}
                  account_locked={!is_nil(@author.locked_at)}
                  email_confirmation_pending={Accounts.author_confirmation_pending?(@author)}
                  password_reset_link={@password_reset_link}
                >
                  <:pending_invitations>
                    <.async_result :let={invitations} assign={@pending_invitations}>
                      <:loading>
                        <div role="status" aria-live="polite">Loading pending invitations...</div>
                      </:loading>
                      <:failed :let={_reason}>
                        <div role="status" aria-live="polite">
                          Unable to load pending invitations.
                        </div>
                      </:failed>
                      <OliWeb.Users.PendingInvitations.render
                        invitations={invitations}
                        id="author_pending_invitations"
                        decline_invitation_id={@decline_invitation_id}
                      />
                    </.async_result>
                  </:pending_invitations>
                </Actions.render>
              <% else %>
                <.async_result :let={invitations} assign={@pending_invitations}>
                  <:loading>
                    <div role="status" aria-live="polite">Loading pending invitations...</div>
                  </:loading>
                  <:failed :let={_reason}>
                    <div role="status" aria-live="polite">
                      Unable to load pending invitations.
                    </div>
                  </:failed>
                  <OliWeb.Users.PendingInvitations.render
                    invitations={invitations}
                    id="author_pending_invitations"
                    decline_invitation_id={@decline_invitation_id}
                  />
                </.async_result>
              <% end %>
            </div>
          </div>
        </div>
      </Groups.render>
    </div>
    """
  end

  def handle_event("generate_reset_password_link", %{"id" => id}, socket) do
    author = Accounts.get_author!(id)

    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.request_recovery(context, {:author, author}, :admin_reset_link) do
      {:ok, encoded_token} ->
        password_reset_link = url(~p"/authors/reset_password/#{encoded_token}")
        {:noreply, assign(socket, password_reset_link: password_reset_link)}

      {:error, _reason} ->
        {:noreply,
         put_flash(socket, :error, "We couldn't generate the reset link. Please try again.")}
    end
  end

  def handle_event("accept_invitation", %{"id" => id}, socket) do
    case parse_id(id) do
      {project_id, ""} ->
        context = Context.for_actor(socket.assigns.current_author, source: :ui)

        case Accounts.Audited.admin_respond_to_project_invitation(
               context,
               socket.assigns.author.id,
               project_id,
               :accepted
             ) do
          {:ok, _author_project} ->
            {:noreply,
             socket
             |> refresh_pending_invitations()
             |> put_flash(:info, "Invitation accepted.")}

          _ ->
            {:noreply, put_flash(socket, :error, "Invitation could not be accepted.")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Invitation could not be accepted.")}
    end
  end

  def handle_event("show_decline_invitation_modal", %{"id" => id}, socket) do
    case parse_id(id) do
      {project_id, ""} -> {:noreply, assign(socket, :decline_invitation_id, project_id)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel_decline_invitation", _params, socket) do
    {:noreply, assign(socket, :decline_invitation_id, nil)}
  end

  def handle_event("decline_invitation", %{"id" => id}, socket) do
    case parse_id(id) do
      {project_id, ""} ->
        context = Context.for_actor(socket.assigns.current_author, source: :ui)

        case Accounts.Audited.admin_respond_to_project_invitation(
               context,
               socket.assigns.author.id,
               project_id,
               :rejected
             ) do
          {:ok, _author_project} ->
            {:noreply,
             socket
             |> refresh_pending_invitations()
             |> assign(:decline_invitation_id, nil)
             |> put_flash(:info, "Invitation declined.")}

          _ ->
            {:noreply, put_flash(socket, :error, "Invitation could not be declined.")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Invitation could not be declined.")}
    end
  end

  def handle_event("show_confirm_email_modal", _, socket) do
    modal_assigns = %{
      author: socket.assigns.author
    }

    modal = fn assigns ->
      ~H"""
      <ConfirmEmailModal.render id="confirm_email" user={@author} />
      """
    end

    {:noreply, show_modal(socket, modal, modal_assigns: modal_assigns)}
  end

  def handle_event(
        "confirm_email",
        _,
        socket
      ) do
    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.admin_confirm_email(context, {:author, socket.assigns.author.id}) do
      {:ok, author} ->
        {:noreply,
         socket
         |> assign(author: author)
         |> hide_modal(modal_assigns: nil)}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "Error confirming author's email")}
    end
  end

  def handle_event("resend_confirmation_link", %{"id" => id}, socket) do
    author = Accounts.get_author!(id)

    case Accounts.deliver_author_confirmation_instructions(
           Context.for_actor(socket.assigns.current_author, source: :ui),
           author,
           &url(~p"/authors/confirm/#{&1}")
         ) do
      {:ok, _} ->
        {:noreply, put_flash(socket, :info, "Confirmation link sent.")}

      {:error, :already_confirmed} ->
        {:noreply, put_flash(socket, :info, "Email is already confirmed.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Error sending confirmation link.")}
    end
  end

  def handle_event("send_reset_password_link", %{"id" => id}, socket) do
    author = Accounts.get_author!(id)

    case Accounts.deliver_author_reset_password_instructions(
           Context.for_actor(socket.assigns.current_author, source: :ui),
           author,
           &url(~p"/authors/reset_password/#{&1}")
         ) do
      {:ok, _} ->
        {:noreply, put_flash(socket, :info, "Password reset link sent.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Error sending password reset link.")}
    end
  end

  def handle_event("show_lock_account_modal", _, socket) do
    modal_assigns = %{
      author: socket.assigns.author
    }

    modal = fn assigns ->
      ~H"""
      <LockAccountModal.render id="lock_account" user={@author} />
      """
    end

    {:noreply, show_modal(socket, modal, modal_assigns: modal_assigns)}
  end

  def handle_event(
        "lock_account",
        %{"id" => id},
        socket
      ) do
    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.lock_account(context, :author, String.to_integer(id)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(author: Accounts.get_author!(id))
         |> hide_modal(modal_assigns: nil)}

      {:error, _error} ->
        {:noreply,
         put_flash(socket, :error, "Failed to lock author account.")
         |> hide_modal(modal_assigns: nil)}
    end
  end

  def handle_event("show_unlock_account_modal", _, socket) do
    modal_assigns = %{
      author: socket.assigns.author
    }

    modal = fn assigns ->
      ~H"""
      <UnlockAccountModal.render id="unlock_account" user={@author} />
      """
    end

    {:noreply, show_modal(socket, modal, modal_assigns: modal_assigns)}
  end

  def handle_event(
        "unlock_account",
        %{"id" => id},
        socket
      ) do
    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.unlock_account(context, :author, String.to_integer(id)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(author: Accounts.get_author!(id))
         |> hide_modal(modal_assigns: nil)}

      {:error, _error} ->
        {:noreply,
         put_flash(socket, :error, "Failed to unlock author account.")
         |> hide_modal(modal_assigns: nil)}
    end
  end

  def handle_event("show_delete_account_modal", _, socket) do
    modal_assigns = %{
      author: socket.assigns.author
    }

    modal = fn assigns ->
      ~H"""
      <DeleteAccountModal.render id="delete_account" user={@author} />
      """
    end

    {:noreply, show_modal(socket, modal, modal_assigns: modal_assigns)}
  end

  def handle_event(
        "delete_account",
        %{"id" => id},
        socket
      ) do
    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.delete_author(context, String.to_integer(id)) do
      {:ok, _result} ->
        {:noreply,
         socket
         |> hide_modal(modal_assigns: nil)
         |> put_flash(:info, "Author successfully deleted.")
         |> push_navigate(to: Routes.live_path(OliWeb.Endpoint, OliWeb.Users.AuthorsView))}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "Author couldn't be deleted.")}
    end
  end

  def handle_event("change", %{"author" => params}, socket) do
    form = author_form(socket.assigns.author, params)

    author_name = combined_name_from_form(form, socket.assigns.author)
    author_header_name = combined_header_name_from_form(form, socket.assigns.author)

    socket =
      socket
      |> assign(form: form)
      |> assign(disabled_submit: !Enum.empty?(form.errors))
      |> assign(author_name: author_name)
      |> assign(author_header_name: author_header_name)

    {:noreply, socket}
  end

  def handle_event("submit", %{"author" => params}, socket) do
    admin? = Accounts.is_system_admin?(socket.assigns.current_author)

    filtered_params =
      case admin? do
        true -> params
        false -> Map.drop(params, ["is_internal", "system_role_id"])
      end

    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.admin_update_author(context, socket.assigns.author.id, filtered_params) do
      {:ok, author} ->
        updated_form = author_form(author, params)

        {:noreply,
         socket
         |> put_flash(:info, "Author successfully updated.")
         |> assign(
           author: author,
           form: updated_form,
           disabled_edit: true,
           author_name: combined_name_from_form(updated_form, author),
           author_header_name: combined_header_name_from_form(updated_form, author)
         )}

      {:error, %Ecto.Changeset{} = error} ->
        form = to_form(error)

        {:noreply,
         socket
         |> assign(form: form)
         |> assign(disabled_submit: !Enum.empty?(form.errors))
         |> put_flash(:error, "Author couldn't be updated.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Author couldn't be updated.")}
    end
  end

  def handle_event("start_edit", _, socket) do
    {:noreply, socket |> assign(disabled_edit: false)}
  end

  @impl Phoenix.LiveView
  def handle_event(event, params, socket) do
    # Catch-all for UI-only events from functional components
    # that don't need handling (like dropdown toggles)
    Logger.warning("Unhandled event in AuthorDetailView: #{inspect(event)}, #{inspect(params)}")
    {:noreply, socket}
  end

  defp parse_id(id) when is_integer(id), do: {id, ""}
  defp parse_id(id) when is_binary(id), do: Integer.parse(id)
  defp parse_id(_id), do: :error

  defp pending_invitations(author_id) do
    Accounts.list_pending_author_invitations(author_id)
    |> Enum.map(fn invitation ->
      Map.put(
        invitation,
        :path,
        ~p"/workspaces/course_author/#{invitation.project_slug}/overview"
      )
    end)
  end

  defp refresh_pending_invitations(socket) do
    author_id = socket.assigns.author.id

    assign_async(socket, :pending_invitations, fn ->
      {:ok, %{pending_invitations: pending_invitations(author_id)}}
    end)
  end

  defp combined_name_from_form(form, fallback_author) do
    given = form[:given_name].value || fallback_author.given_name || ""
    family = form[:family_name].value || fallback_author.family_name || ""

    [given, family]
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.join(" ")
    |> case do
      "" -> fallback_author.name || ""
      name -> name
    end
  end

  defp combined_header_name_from_form(form, fallback_author) do
    given = form[:given_name].value || fallback_author.given_name || ""
    family = form[:family_name].value || fallback_author.family_name || ""

    case {String.trim(family), String.trim(given)} do
      {"", ""} -> fallback_author.name || ""
      {family, ""} -> family
      {"", given} -> given
      {family, given} -> "#{family}, #{given}"
    end
  end

  defp author_form(author, attrs \\ %{}) do
    author
    |> Author.noauth_changeset(attrs)
    |> Map.put(:action, :update)
    |> to_form()
  end

  defp role(system_role_id), do: SystemRole.label(system_role_id)
end
