defmodule OliWeb.Users.UsersDetailView do
  use OliWeb, :live_view
  use OliWeb.Common.Modal

  import OliWeb.Common.Properties.Utils
  import OliWeb.Common.Utils

  alias Oli.Accounts
  alias Oli.Accounts.User
  alias Oli.Auditing.Context
  alias Oli.Delivery.{Metrics, Paywall, Sections}
  alias Oli.Institutions
  alias Oli.Lti.LtiParams
  alias OliWeb.Users.DetailViewHelpers

  alias OliWeb.Accounts.Modals.{
    LockAccountModal,
    UnlockAccountModal,
    DeleteAccountModal,
    ConfirmEmailModal
  }

  alias OliWeb.Common.Breadcrumb
  alias OliWeb.Live.Components.Communities.CommunitiesSelectComponent
  alias OliWeb.Common.Properties.{Groups, Group, ReadOnly}
  alias OliWeb.Icons
  alias OliWeb.Router.Helpers, as: Routes
  alias OliWeb.Users.Actions

  on_mount {OliWeb.AuthorAuth, :ensure_authenticated}
  on_mount OliWeb.LiveSessionPlugs.SetCtx

  defp set_breadcrumbs(user) do
    OliWeb.Admin.AdminView.breadcrumb()
    |> OliWeb.Users.UsersView.breadcrumb()
    |> breadcrumb(user)
  end

  def breadcrumb(previous, %User{id: id} = user) do
    previous ++
      [
        Breadcrumb.new(%{
          full_title: name(user.name, user.given_name, user.family_name),
          link: Routes.live_path(OliWeb.Endpoint, __MODULE__, id)
        })
      ]
  end

  @impl true
  def mount(
        %{"user_id" => user_id},
        _session,
        socket
      ) do
    user = user_with_preloaded_fields(user_id)

    case user do
      nil ->
        {:ok, redirect(socket, to: Routes.static_page_path(OliWeb.Endpoint, :not_found))}

      user ->
        enrolled_sections =
          Sections.list_user_enrolled_sections(user)
          |> add_necessary_information(user)

        institution = Institutions.get_institution_by_lti_user(user)
        has_google = DetailViewHelpers.credentials_has_google?(user.user_identities)

        {:ok,
         assign(socket,
           current_author: socket.assigns.current_author,
           breadcrumbs: set_breadcrumbs(user),
           user: user,
           form: user_form(user),
           user_lti_params: LtiParams.all_user_lti_params(user.id),
           enrolled_sections: enrolled_sections,
           decline_invitation_id: nil,
           institution: institution,
           credentials_has_google: has_google,
           credentials_label: DetailViewHelpers.credentials_label(user, has_google),
           disabled_edit: true,
           user_name: user.name,
           user_header_name: DetailViewHelpers.formatted_header_name(user),
           password_reset_link: ""
         )
         |> assign_async(:pending_invitations, fn ->
           {:ok, %{pending_invitations: pending_invitations(user.id)}}
         end)}
    end
  end

  attr(:breadcrumbs, :any)
  attr(:form, :map)
  attr(:csrf_token, :any)
  attr(:modal, :any, default: nil)
  attr(:title, :string, default: "User Details")
  attr(:user, User, required: true)
  attr(:institution, :any, default: nil)
  attr(:disabled_edit, :boolean, default: true)
  attr(:disabled_submit, :boolean, default: false)
  attr(:user_name, :string)
  attr(:user_header_name, :string)
  attr(:password_reset_link, :string)
  attr(:credentials_has_google, :boolean)
  attr(:credentials_label, :string)

  def render(assigns) do
    ~H"""
    <div>
      {render_modal(assigns)}
      <Groups.render>
        <div class="pt-6 pb-2">
          <h2 class="text-Text-text-high text-2xl font-semibold leading-8">
            {if @user_header_name == "", do: "Unnamed user", else: @user_header_name}
          </h2>
        </div>
        <div class="flex flex-col py-5 border-b border-Border-border-subtle">
          <h4>Enrolled Sections</h4>
          <div class="text-Text-text-low-alpha">Course sections to which the user is enrolled.</div>
          <div class="mt-4">
            <.live_component
              module={OliWeb.Users.UserEnrolledSections}
              id="user_enrolled_sections"
              user={@user}
              params={@params}
              ctx={@ctx}
              enrolled_sections={@enrolled_sections}
            />
          </div>
        </div>
        <div class="flex flex-col py-5 border-b border-Border-border-subtle">
          <h4>Details</h4>
          <div class="text-Text-text-low-alpha">User details</div>
          <div class="mt-4">
            <.form for={@form} phx-change="change" phx-submit="submit" autocomplete="off">
              <div class="grid grid-cols-1 gap-6 lg:grid-cols-2 lg:gap-x-10">
                <div class="flex flex-col gap-4">
                  <ReadOnly.render label="Sub" value={@user.sub} />
                  <ReadOnly.render label="Name" value={@user_name} />
                  <div class="form-group">
                    <.input
                      field={@form[:given_name]}
                      label="Given Name"
                      class="form-control"
                      disabled={@disabled_edit}
                      error_position={:top}
                    />
                  </div>
                  <div class="form-group">
                    <.input
                      field={@form[:family_name]}
                      label="Last Name"
                      class="form-control"
                      disabled={@disabled_edit}
                      error_position={:top}
                    />
                  </div>
                  <div class="form-group">
                    <.input
                      field={@form[:email]}
                      label="Email"
                      class="form-control"
                      disabled={@disabled_edit}
                      error_position={:top}
                    />
                  </div>
                  <.institution_field institution={@institution} />
                  <div class="form-group">
                    <label>Communities</label>
                    <.live_component
                      module={CommunitiesSelectComponent}
                      id={"communities-user-#{@user.id}"}
                      user_id={@user.id}
                      current_author={@current_author}
                      institution={@institution}
                      disabled_edit={@disabled_edit}
                    />
                  </div>
                  <%= if Application.fetch_env!(:oli, :age_verification)[:is_enabled] == "true" do %>
                    <ReadOnly.render
                      label="Confirmed is 13 or older on creation"
                      value={boolean(@user.age_verified)}
                    />
                  <% end %>
                </div>
                <div class="flex flex-col gap-4">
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
                  <%= if @user.independent_learner do %>
                    <section class="mb-2">
                      <heading>
                        <p>Enable Independent Section Creation</p>
                        <small>
                          Allow this user to create "Independent" sections and enroll students via invitation link without an LMS
                        </small>
                      </heading>
                      <div class="form-control">
                        <.input
                          field={@form[:can_create_sections]}
                          type="checkbox"
                          label="Can Create Sections"
                          class="form-check-input"
                          disabled={@disabled_edit}
                        />
                      </div>
                    </section>
                  <% end %>
                  <%= if Accounts.is_system_admin?(@current_author) do %>
                    <div class="form-control mb-3">
                      <.input
                        field={@form[:is_internal]}
                        type="checkbox"
                        label="Internal staff"
                        class="form-check-input"
                        disabled={@disabled_edit}
                      />
                      <p class="mt-1 text-xs text-Text-text-low-alpha">
                        Internal users gain early access to internal-only and canary features.
                      </p>
                    </div>
                  <% else %>
                    <ReadOnly.render
                      label="Internal actor"
                      value={if(@user.is_internal, do: "Yes", else: "No")}
                    />
                  <% end %>
                  <ReadOnly.render label="Guest" value={boolean(@user.guest)} />
                  <ReadOnly.render
                    label="Independent Learner"
                    value={boolean(@user.independent_learner)}
                  />
                  <ReadOnly.render label="Research Opt Out" value={boolean(@user.research_opt_out)} />
                  <ReadOnly.render
                    label="Email Confirmed"
                    value={render_date(@user, :email_confirmed_at, @ctx)}
                  />
                  <ReadOnly.render label="Created" value={render_date(@user, :inserted_at, @ctx)} />
                  <ReadOnly.render label="Last Updated" value={render_date(@user, :updated_at, @ctx)} />
                </div>
              </div>
              <%= unless @disabled_edit do %>
                <.button
                  variant={:primary}
                  type="submit"
                  size={:sm}
                  class="float-right mt-4 !bg-Fill-Buttons-fill-primary hover:!bg-Fill-Buttons-fill-primary-hover"
                  disabled={@disabled_submit}
                >
                  Save
                </.button>
              <% end %>
            </.form>
            <%= if @disabled_edit do %>
              <.button
                variant={:primary}
                size={:sm}
                class="float-right mt-4 !bg-Fill-Buttons-fill-primary hover:!bg-Fill-Buttons-fill-primary-hover"
                phx-click="start_edit"
              >
                Edit
              </.button>
            <% end %>
          </div>
        </div>
        <%= if !Enum.empty?(@user_lti_params) do %>
          <Group.render label="LTI Details" description="LTI 1.3 details provided by an LMS">
            <ul class="list-group">
              <li :for={lti_params <- @user_lti_params} class="list-group-item">
                <div class="d-flex pb-2 mb-2 border-b">
                  <div class="flex-grow-1">{lti_params.issuer}</div>
                  <div>Last Updated: {render_date(lti_params, :updated_at, @ctx)}</div>
                </div>
                <div style="max-height: 400px; overflow: scroll;">
                  <pre> <code
                    id="lit_params_#{lti_params.id}" class="lti-params language-json" phx-update="ignore"><%= Jason.encode!(lti_params.params) |> Jason.Formatter.pretty_print() %></code>
                  </pre>
                </div>
              </li>
            </ul>
          </Group.render>
        <% end %>
        <div class="flex flex-col py-5 border-b border-Border-border-subtle">
          <h4>Actions</h4>
          <div class="text-Text-text-low-alpha">Actions that can be taken for this user</div>
          <div class="mt-4 w-full max-w-[535px]">
            <div class="mb-4">
              <.async_result :let={invitations} assign={@pending_invitations}>
                <:loading>
                  <div role="status" aria-live="polite">Loading pending invitations...</div>
                </:loading>
                <:failed :let={_reason}>
                  <div role="status" aria-live="polite">Unable to load pending invitations.</div>
                </:failed>
                <OliWeb.Users.PendingInvitations.render
                  invitations={invitations}
                  id="user_pending_invitations"
                  decline_invitation_id={@decline_invitation_id}
                />
              </.async_result>
            </div>
            <%= if @user.independent_learner do %>
              <Actions.render
                user_id={@user.id}
                account_locked={!is_nil(@user.locked_at)}
                email_confirmation_pending={Accounts.user_confirmation_pending?(@user)}
                password_reset_link={@password_reset_link}
              />
            <% else %>
              <div>No actions available</div>
              <div class="text-Text-text-low-alpha">LTI users are managed by their LMS</div>
            <% end %>
          </div>
        </div>
      </Groups.render>
    </div>
    """
  end

  @impl Phoenix.LiveView
  def handle_params(params, _, socket) do
    socket =
      socket
      |> assign(params: params)

    {:noreply, socket}
  end

  def handle_event("generate_reset_password_link", %{"id" => id}, socket) do
    user = user_with_preloaded_fields(id)

    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.request_recovery(context, {:user, user}, :admin_reset_link) do
      {:ok, encoded_token} ->
        password_reset_link = url(~p"/users/reset_password/#{encoded_token}")
        {:noreply, assign(socket, password_reset_link: password_reset_link)}

      {:error, _reason} ->
        {:noreply,
         put_flash(socket, :error, "We couldn't generate the reset link. Please try again.")}
    end
  end

  def handle_event("accept_invitation", %{"id" => id}, socket) do
    case parse_id(id) do
      {enrollment_id, ""} ->
        context = Context.for_actor(socket.assigns.current_author, source: :ui)

        case Accounts.Audited.admin_accept_user_invitation(
               context,
               socket.assigns.user.id,
               enrollment_id
             ) do
          {:ok, _enrollment} ->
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
      {enrollment_id, ""} -> {:noreply, assign(socket, :decline_invitation_id, enrollment_id)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel_decline_invitation", _params, socket) do
    {:noreply, assign(socket, :decline_invitation_id, nil)}
  end

  def handle_event("decline_invitation", %{"id" => id}, socket) do
    case parse_id(id) do
      {enrollment_id, ""} ->
        context = Context.for_actor(socket.assigns.current_author, source: :ui)

        case Accounts.Audited.admin_decline_user_invitation(
               context,
               socket.assigns.user.id,
               enrollment_id
             ) do
          {:ok, _enrollment} ->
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
      user: socket.assigns.user
    }

    modal = fn assigns ->
      ~H"""
      <ConfirmEmailModal.render id="confirm_email" user={@user} />
      """
    end

    {:noreply, show_modal(socket, modal, modal_assigns: modal_assigns)}
  end

  def handle_event("confirm_email", _, socket) do
    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.admin_confirm_email(context, {:user, socket.assigns.user.id}) do
      {:ok, _user} ->
        {:noreply,
         socket
         |> assign(user: user_with_preloaded_fields(socket.assigns.user.id))
         |> hide_modal(modal_assigns: nil)}

      {:error, _error} ->
        {:noreply, put_flash(socket, :error, "Error confirming user's email")}
    end
  end

  def handle_event("resend_confirmation_link", %{"id" => id}, socket) do
    user = user_with_preloaded_fields(id)

    case Accounts.deliver_user_confirmation_instructions(
           Context.for_actor(socket.assigns.current_author, source: :ui),
           user,
           &url(~p"/users/confirm/#{&1}")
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
    user = user_with_preloaded_fields(id)

    case Accounts.deliver_user_reset_password_instructions(
           Context.for_actor(socket.assigns.current_author, source: :ui),
           user,
           &url(~p"/users/reset_password/#{&1}")
         ) do
      {:ok, _} ->
        {:noreply, put_flash(socket, :info, "Password reset link sent.")}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Error sending password reset link.")}
    end
  end

  def handle_event("show_lock_account_modal", _, socket) do
    modal_assigns = %{user: socket.assigns.user}

    modal = fn assigns ->
      ~H"""
      <LockAccountModal.render id="lock_account" user={assigns.modal_assigns.user} />
      """
    end

    {:noreply, show_modal(socket, modal, modal_assigns: modal_assigns)}
  end

  def handle_event("lock_account", %{"id" => id}, socket) do
    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.lock_account(context, :user, String.to_integer(id)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(user: user_with_preloaded_fields(id))
         |> hide_modal(modal_assigns: nil)}

      {:error, _error} ->
        {:noreply,
         put_flash(socket, :error, "Failed to lock user account.")
         |> hide_modal(modal_assigns: nil)}
    end
  end

  def handle_event("show_unlock_account_modal", _, socket) do
    modal_assigns = %{
      id: "unlock_account",
      user: socket.assigns.user
    }

    modal = fn assigns ->
      ~H"""
      <UnlockAccountModal.render id="unlock_account" user={assigns.modal_assigns.user} />
      """
    end

    {:noreply, show_modal(socket, modal, modal_assigns: modal_assigns)}
  end

  def handle_event("unlock_account", %{"id" => id}, socket) do
    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.unlock_account(context, :user, String.to_integer(id)) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(user: user_with_preloaded_fields(id))
         |> hide_modal(modal_assigns: nil)}

      {:error, _error} ->
        {:noreply,
         put_flash(socket, :error, "Failed to unlock user account.")
         |> hide_modal(modal_assigns: nil)}
    end
  end

  def handle_event("show_delete_account_modal", _, socket) do
    modal_assigns = %{
      id: "delete_account",
      user: socket.assigns.user
    }

    modal = fn assigns ->
      ~H"""
      <DeleteAccountModal.render id="delete_account" user={assigns.modal_assigns.user} />
      """
    end

    {:noreply, show_modal(socket, modal, modal_assigns: modal_assigns)}
  end

  def handle_event("delete_account", %{"id" => id}, socket) do
    with true <- id == to_string(socket.assigns.user.id),
         context = Context.for_actor(socket.assigns.current_author, source: :ui),
         {:ok, _result} <- Accounts.Audited.delete_user(context, socket.assigns.user.id) do
      {:noreply,
       socket
       |> put_flash(:info, "User successfully deleted.")
       |> push_navigate(to: Routes.live_path(OliWeb.Endpoint, OliWeb.Users.UsersView))}
    else
      _error -> {:noreply, put_flash(socket, :error, "User couldn't be deleted.")}
    end
  end

  def handle_event("change", %{"user" => params}, socket) do
    form = user_form(socket.assigns.user, params)

    user_name = combined_user_name(form, socket.assigns.user)
    user_header_name = combined_header_name_from_form(form, socket.assigns.user)

    socket =
      socket
      |> assign(form: form)
      |> assign(disabled_submit: !Enum.empty?(form.errors))
      |> assign(user_name: user_name)
      |> assign(user_header_name: user_header_name)

    {:noreply, socket}
  end

  def handle_event("submit", %{"user" => params}, socket) do
    admin? = Accounts.is_system_admin?(socket.assigns.current_author)
    filtered_params = if admin?, do: params, else: Map.delete(params, "is_internal")
    context = Context.for_actor(socket.assigns.current_author, source: :ui)

    case Accounts.Audited.admin_update_user(context, socket.assigns.user.id, filtered_params) do
      {:ok, _user} ->
        user = user_with_preloaded_fields(socket.assigns.user.id)
        updated_form = user_form(user, params)

        {:noreply,
         socket
         |> put_flash(:info, "User successfully updated.")
         |> assign(user: user)
         |> assign(form: updated_form)
         |> assign(disabled_edit: true)
         |> assign(user_name: combined_user_name(updated_form, user))
         |> assign(user_header_name: combined_header_name_from_form(updated_form, user))}

      {:error, %Ecto.Changeset{} = error} ->
        form = to_form(error)

        {:noreply,
         socket
         |> assign(form: form)
         |> assign(disabled_submit: !Enum.empty?(form.errors))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "User couldn't be updated.")}
    end
  end

  def handle_event("start_edit", _, socket) do
    {:noreply, socket |> assign(disabled_edit: false)}
  end

  defp combined_user_name(form, fallback_user) do
    given = form[:given_name].value || fallback_user.given_name || ""
    family = form[:family_name].value || fallback_user.family_name || ""

    [given, family]
    |> Enum.reject(&(is_nil(&1) or &1 == ""))
    |> Enum.join(" ")
    |> case do
      "" -> fallback_user.name || ""
      name -> name
    end
  end

  defp combined_header_name_from_form(form, fallback_user) do
    given = form[:given_name].value || fallback_user.given_name || ""
    family = form[:family_name].value || fallback_user.family_name || ""

    case {String.trim(family), String.trim(given)} do
      {"", ""} -> fallback_user.name || ""
      {family, ""} -> family
      {"", given} -> given
      {family, given} -> "#{family}, #{given}"
    end
  end

  defp user_with_preloaded_fields(id) do
    Accounts.get_user(id, preload: [:platform_roles, :user_identities])
  end

  defp parse_id(id) when is_integer(id), do: {id, ""}
  defp parse_id(id) when is_binary(id), do: Integer.parse(id)
  defp parse_id(_id), do: :error

  defp pending_invitations(user_id) do
    Accounts.list_pending_user_invitations(user_id)
    |> Enum.map(fn invitation ->
      Map.put(
        invitation,
        :path,
        Routes.live_path(
          OliWeb.Endpoint,
          OliWeb.Delivery.StudentDashboard.StudentDashboardLive,
          invitation.section_slug,
          user_id,
          :content
        )
      )
    end)
  end

  defp refresh_pending_invitations(socket) do
    user_id = socket.assigns.user.id

    assign_async(socket, :pending_invitations, fn ->
      {:ok, %{pending_invitations: pending_invitations(user_id)}}
    end)
  end

  defp user_form(user, attrs \\ %{}) do
    user
    |> User.noauth_changeset(attrs)
    |> Map.put(:action, :update)
    |> to_form()
  end

  defp add_necessary_information(sections, user) do
    Enum.map(sections, fn section ->
      Map.merge(
        section,
        %{
          enrollment_status:
            if(Sections.is_enrolled?(user.id, section.slug), do: "Enrolled", else: "Suspended"),
          enrollment_role:
            if(Sections.is_instructor?(user, section.slug), do: "Instructor", else: "Student"),
          payment_status: Paywall.summarize_access(user, section).reason,
          last_accessed: Metrics.get_last_access_for_user_in_a_section(user.id, section.id)
        }
      )
    end)
  end

  attr :institution, :any, required: true

  defp institution_field(assigns) do
    ~H"""
    <div class="form-group">
      <label>Institution</label>
      <div>
        <%= if @institution do %>
          <.link
            href={Routes.institution_path(OliWeb.Endpoint, :show, @institution.id)}
            class="justify-start text-Text-text-button text-base font-medium"
          >
            {@institution.name}
          </.link>
        <% else %>
          <span>Direct Delivery</span>
        <% end %>
      </div>
    </div>
    """
  end
end
