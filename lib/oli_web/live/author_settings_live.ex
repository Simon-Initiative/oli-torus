defmodule OliWeb.AuthorSettingsLive do
  use OliWeb, :live_view

  import Oli.Utils

  alias Oli.Accounts
  alias Oli.Accounts.Author
  alias Oli.AssentAuth.AuthorAssentAuth
  alias Oli.Auditing.Context
  alias OliWeb.Common.Properties.{Groups, Group}

  def render(assigns) do
    ~H"""
    <h2 class="text-3xl mb-8">Author Account Settings</h2>

    <Groups.render>
      <Group.render label="Details" description="View and change your authoring account details">
        <div class="account-section">
          <div class="grid grid-cols-12 my-4">
            <.form
              for={@author_form}
              id="author_form"
              class="col-span-12 flex flex-col gap-2 mb-10"
              phx-submit="update_author"
              phx-change="validate_author"
            >
              <.input
                field={@author_form[:name]}
                type="text"
                label="Full name"
                value={@author_form[:name].value}
                readonly
              />
              <.input field={@author_form[:given_name]} type="text" label="First name" />
              <.input field={@author_form[:family_name]} type="text" label="Last name" />

              <div>
                <.button variant={:primary} phx-disable-with="Saving...">Save</.button>
              </div>
            </.form>

            <.form
              for={@email_form}
              id="email_form"
              class="col-span-12 flex flex-col gap-2 mb-10"
              phx-submit="update_email"
              phx-change="validate_email"
            >
              <.input
                field={@email_form[:email]}
                type="email"
                label="Email"
                required
                readonly={!@has_password}
              />
              <.input
                :if={@has_password}
                field={@email_form[:current_password]}
                id="current_password_for_email"
                type="password"
                label="Current password"
                required
              />

              <div :if={@has_password}>
                <.button variant={:primary} phx-disable-with="Changing...">Change Email</.button>
              </div>
            </.form>

            <.form
              for={@password_form}
              id="password_form"
              class="col-span-12 flex flex-col gap-2 mb-10"
              action={~p"/authors/log_in?_action=password_updated"}
              method="post"
              phx-change="validate_password"
              phx-submit="update_password"
              phx-trigger-action={@trigger_submit}
            >
              <.input
                field={@password_form[:email]}
                type="hidden"
                id="hidden_author_email"
                value={@current_email}
              />
              <.input
                :if={@has_password}
                field={@password_form[:current_password]}
                type="password"
                label="Current password"
                id="current_password_for_password"
                required
              />

              <.input field={@password_form[:password]} type="password" label="New password" required />
              <.input
                field={@password_form[:password_confirmation]}
                type="password"
                label="Confirm new password"
              />

              <div>
                <.button :if={@has_password} variant={:primary} phx-disable-with="Changing...">
                  Change Password
                </.button>
                <.button :if={!@has_password} variant={:primary} phx-disable-with="Creating...">
                  Create Password
                </.button>
              </div>
            </.form>

            <div
              :if={!Enum.empty?(@login_providers)}
              class="col-span-12 lg:col-span-6 flex flex-col gap-3 mb-10"
            >
              <h4 class="mt-3">Third Party Login Providers</h4>

              <%= for {provider, managed?} <- @login_providers do %>
                <%= if managed? do %>
                  <Components.Auth.deauthorization_link
                    provider={provider}
                    href={~p"/authors/auth/#{provider}"}
                    user_return_to={~p"/authors/settings"}
                  />
                <% else %>
                  <Components.Auth.authorization_link
                    provider={provider}
                    user_return_to={~p"/authors/settings"}
                    href={~p"/authors/auth/#{provider}/new"}
                  />
                <% end %>
              <% end %>
            </div>
          </div>
        </div>
      </Group.render>
      <Group.render label="Preferences" description="Adjust your authoring preferences">
        <%!-- A new id after a failed save replaces the controls, so they show the saved values --%>
        <div id={"author_preferences_#{@preferences_version}"}>
          <div class="mt-2">
            <input
              type="checkbox"
              id="show_relative_dates"
              class="form-check-input"
              checked={@show_relative_dates}
              phx-hook="CheckboxListener"
              phx-value-change="update_preference"
            />
            <label for="show_relative_dates" class="form-check-label">
              Show dates formatted as relative to today
            </label>
          </div>

          <div class="mt-8">
            <label for="editor_selector" class="form-select-label block mb-1">
              Default editor
            </label>
            <.input
              type="select"
              id="editor"
              name="editor"
              value={@editor}
              phx-hook="SelectListener"
              phx-change="update_preference"
              options={[
                {"markdown", "Markdown"},
                {"slate", "Rich text editor"}
              ]}
            />
          </div>
        </div>
      </Group.render>
    </Groups.render>
    """
  end

  def mount(%{"token" => token}, _session, socket) do
    socket =
      case Accounts.Audited.confirm_email_change(
             Context.for_actor(socket.assigns.current_author, source: :ui),
             socket.assigns.current_author,
             token
           ) do
        :ok ->
          put_flash(socket, :info, "Email changed successfully.")

        :error ->
          put_flash(socket, :error, "Email change link is invalid or it has expired.")
      end

    {:ok, push_navigate(socket, to: ~p"/authors/settings")}
  end

  def mount(_params, _session, socket) do
    author = socket.assigns.current_author
    author_changeset = Accounts.change_author_details(author)
    email_changeset = Accounts.change_author_email(author)
    password_changeset = Accounts.change_author_password(author)

    editor = Accounts.get_author_preference(author, :editor)
    show_relative_dates = Accounts.get_author_preference(author, :show_relative_dates)

    socket =
      socket
      |> assign(:active_workspace, :course_author)
      |> assign(:current_email, author.email)
      |> assign(:author_form, to_form(author_changeset))
      |> assign(:email_form, to_form(email_changeset))
      |> assign(:password_form, to_form(password_changeset))
      |> assign(:editor, editor)
      |> assign(:show_relative_dates, show_relative_dates)
      |> assign(:preferences_version, 0)
      |> assign(:trigger_submit, false)
      |> assign(:login_providers, login_providers_and_statuses(author))
      |> assign(:has_password, AuthorAssentAuth.has_password?(author))

    {:ok, socket}
  end

  def handle_event("validate_author", %{"author" => author_params}, socket) do
    %{author_form: author_form} = socket.assigns

    author_data = %Author{
      name: input_value(author_form[:name]),
      given_name: input_value(author_form[:given_name]),
      family_name: input_value(author_form[:family_name])
    }

    author_form =
      author_data
      |> Accounts.change_author_details(author_params)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, author_form: author_form) |> clear_flash()}
  end

  def handle_event("update_author", params, socket) do
    %{"author" => author_params} = params
    author = socket.assigns.current_author

    context = Context.for_actor(author, source: :ui)

    case Accounts.Audited.update_own_profile(context, author, author_params) do
      {:ok, author} ->
        author_form =
          author
          |> Accounts.change_author_details(author_params)
          |> to_form()

        {:noreply,
         socket
         |> put_flash(:info, "Account details successfully updated.")
         |> assign(author_form: author_form)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, author_form: to_form(changeset))}

      {:error, _reason} ->
        {:noreply, put_flash(socket, :error, "Account details couldn't be updated.")}
    end
  end

  def handle_event("validate_email", %{"author" => author_params}, socket) do
    email_form =
      socket.assigns.current_author
      |> Accounts.change_author_email(author_params)
      |> to_form(action: :validate)

    {:noreply, assign(socket, email_form: email_form)}
  end

  def handle_event("update_email", params, socket) do
    %{"author" => %{"current_password" => current_password} = author_params} =
      params

    author = socket.assigns.current_author

    case Accounts.apply_author_email(author, current_password, author_params) do
      {:ok, applied_author} ->
        Accounts.deliver_author_update_email_instructions(
          applied_author,
          author.email,
          &url(~p"/authors/settings/confirm_email/#{&1}")
        )

        {:noreply,
         socket
         |> put_flash(
           :info,
           "A link to confirm your email change has been sent to the new address."
         )}

      {:error, changeset} ->
        {:noreply, assign(socket, :email_form, to_form(changeset))}
    end
  end

  def handle_event("validate_password", %{"author" => author_params}, socket) do
    password_form =
      socket.assigns.current_author
      |> Accounts.change_author_password(author_params)
      |> to_form(action: :validate)

    {:noreply, assign(socket, password_form: password_form)}
  end

  def handle_event(
        "update_password",
        %{"author" => %{"current_password" => current_password} = author_params},
        socket
      ) do
    # this handles the case where the author has a password already
    author = socket.assigns.current_author

    case Accounts.Audited.change_password(
           Context.for_actor(author, source: :ui),
           author,
           current_password,
           author_params
         ) do
      {:ok, author} ->
        password_form =
          author
          |> Accounts.change_author_password(author_params)
          |> to_form()

        {:noreply, assign(socket, trigger_submit: true, password_form: password_form)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, password_form: to_form(changeset))}

      {:error, _reason} ->
        {:noreply,
         put_flash(socket, :error, "We couldn't update your password. Please try again.")}
    end
  end

  def handle_event("update_password", %{"author" => author_params}, socket) do
    # this handles the case where the author has no password yet
    author = socket.assigns.current_author

    case Accounts.Audited.create_password(
           Context.for_actor(author, source: :ui),
           author,
           author_params
         ) do
      {:ok, author} ->
        password_form =
          author
          |> Accounts.change_author_password(author_params)
          |> to_form()

        {:noreply,
         assign(socket, trigger_submit: true, password_form: password_form, has_password: true)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, password_form: to_form(changeset))}

      {:error, _reason} ->
        {:noreply,
         put_flash(socket, :error, "We couldn't update your password. Please try again.")}
    end
  end

  def handle_event(
        "update_preference",
        %{"id" => "show_relative_dates", "checked" => checked},
        socket
      ) do
    %{current_author: current_author} = socket.assigns

    case update_preference(current_author, %{show_relative_dates: checked}) do
      {:ok, updated_author} ->
        {:noreply, assign(socket, current_author: updated_author, show_relative_dates: checked)}

      {:error, _reason} ->
        {:noreply, preference_not_saved(socket)}
    end
  end

  def handle_event("update_preference", %{"id" => "editor", "value" => value}, socket) do
    %{current_author: current_author} = socket.assigns

    case update_preference(current_author, %{editor: value}) do
      {:ok, updated_author} ->
        {:noreply, assign(socket, current_author: updated_author, editor: value)}

      {:error, _reason} ->
        {:noreply, preference_not_saved(socket)}
    end
  end

  defp preference_not_saved(socket) do
    socket
    |> update(:preferences_version, &(&1 + 1))
    |> put_flash(:error, "We couldn't update your preference.")
  end

  defp update_preference(author, attrs),
    do: Accounts.Audited.update_preferences(Context.for_actor(author, source: :ui), author, attrs)

  defp login_providers_and_statuses(%Author{} = author) do
    author_identity_providers_map =
      AuthorAssentAuth.list_user_identities(author)
      |> Enum.reduce(%{}, fn identity, acc ->
        Map.put(acc, String.to_existing_atom(identity.provider), true)
      end)

    AuthorAssentAuth.authentication_providers()
    |> Keyword.keys()
    |> Enum.map(&{&1, Map.has_key?(author_identity_providers_map, &1)})
    |> Enum.sort_by(&elem(&1, 1), :desc)
  end
end
