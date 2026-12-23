defmodule OliWeb.Components.Delivery.Actions do
  use OliWeb, :live_component
  use OliWeb.Common.Modal

  alias Oli.Auditing.Context
  alias Oli.Delivery.Paywall.Audited, as: PaywallAudited
  alias Oli.Delivery.Sections.Audited, as: SectionsAudited
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Sections
  alias Oli.Delivery.Sections.{Enrollment, RoleDesignation}
  alias Oli.Repo
  alias OliWeb.Common.Confirm
  alias OliWeb.Components.DesignTokens.Primitives.Button
  alias OliWeb.Components.Modal
  alias Phoenix.LiveView.JS

  def update(assigns, socket) do
    {:ok,
     socket
     |> assign(
       Map.take(assigns, [
         :section,
         :user,
         :actor,
         :role_editor_actor,
         :bypassed_by_user_id,
         :is_admin
       ])
     )
     |> assign_new(:pending_role, fn -> nil end)
     |> assign_new(:payment_status_uuid, fn -> UUID.uuid4() end)
     |> refresh_enrollment()}
  end

  defp refresh_enrollment(socket) do
    %{section: section, user: user, is_admin: is_admin} = socket.assigns
    section = Sections.get_section!(section.id)

    enrollment =
      Sections.get_enrollment(section.slug, user.id) |> Repo.preload(:context_roles)

    role_id = enrollment && RoleDesignation.selected_role_id(section, enrollment.context_roles)
    suspended? = is_nil(enrollment)
    payment_scope = {is_admin, section.id, user.id, enrollment && enrollment.id, suspended?}

    socket
    |> assign(
      section: section,
      enrollment: enrollment,
      user_role_id: role_id,
      user_role_data: RoleDesignation.options(section),
      can_manage_role: RoleDesignation.can_manage?(socket.assigns[:role_editor_actor], section),
      is_suspended?: suspended?
    )
    |> maybe_load_payment_details(payment_scope)
  end

  defp maybe_load_payment_details(%{assigns: %{payment_scope: scope}} = socket, scope),
    do: socket

  defp maybe_load_payment_details(socket, scope) do
    socket
    |> assign(:payment_scope, scope)
    |> load_payment_details()
  end

  defp load_payment_details(%{assigns: %{is_admin: true, enrollment: nil}} = socket) do
    %{section: section, user: student} = socket.assigns

    details =
      case Sections.get_enrollment(section.slug, student.id, filter_by_status: false) do
        %Enrollment{status: :suspended} = enrollment ->
          Paywall.get_enrollment_payment_details(enrollment, section)

        _ ->
          :missing_enrollment
      end

    assign(socket, payment_details: details, has_payment: false)
  end

  defp load_payment_details(%{assigns: %{is_admin: true}} = socket) do
    %{enrollment: enrollment, section: section} = socket.assigns
    details = Paywall.get_enrollment_payment_details(enrollment, section)
    assign(socket, payment_details: details, has_payment: match?({:ok, %{}}, details))
  end

  defp load_payment_details(socket) do
    assign(socket, payment_details: nil, has_payment: false)
  end

  attr(:section, :map, required: true)
  attr(:user, :map, required: true)

  def render(assigns) do
    ~H"""
    <div id="student_actions">
      <div id="modals">
        <Modal.modal
          :if={is_tuple(@pending_role) and @can_manage_role}
          id="change_role_modal"
          show
          on_cancel={JS.push("cancel_role_change", target: @myself)}
          on_confirm={JS.push("change_user_role", target: @myself)}
        >
          <:title>Change role</:title>
          Change the role for {@user.name} to {elem(@pending_role, 0)}?
          <span :if={RoleDesignation.lti?(@section)}>
            This overrides the role supplied by the LMS.
          </span>
          <:cancel>Cancel</:cancel>
          <:confirm>Change role</:confirm>
        </Modal.modal>
        <Modal.modal
          :if={@pending_role == :clear_override and @can_manage_role}
          id="clear_role_override_modal"
          show
          on_cancel={JS.push("cancel_role_change", target: @myself)}
          on_confirm={JS.push("change_user_role", target: @myself)}
        >
          <:title>Clear role override?</:title>
          The current role will stay in place. The next LMS launch or roster sync can update it.
          <:cancel>Cancel</:cancel>
          <:confirm>Clear role override</:confirm>
        </Modal.modal>
        <Modal.modal
          id="unenroll_user_modal"
          class="w-5/6"
          on_confirm={JS.push("unenroll", target: @myself) |> Modal.hide_modal("unenroll_user_modal")}
        >
          <:title>Unenroll student</:title>
          {"Are you sure you want to unenroll #{@user.name} from the course #{@section.title}"}
          <:confirm>Confirm</:confirm>
        </Modal.modal>

        <Modal.modal
          id="re_enroll_user_modal"
          class="w-5/6"
          on_confirm={
            JS.push("re_enroll", target: @myself) |> Modal.hide_modal("re_enroll_user_modal")
          }
        >
          <:title>Re-enroll student</:title>
          {"Are you sure you want to re-enroll #{@user.name} in the course #{@section.title}"}
          <:confirm>Confirm</:confirm>
        </Modal.modal>

        <Modal.modal
          :if={@section.requires_payment and @is_admin and !@is_suspended?}
          id="payment_status_modal"
          class="w-5/6"
          on_confirm={
            JS.push("invalidate_payment", target: @myself)
            |> Modal.hide_modal("payment_status_modal")
          }
          on_cancel={
            JS.push("force_reset_payment_status", target: @myself)
            |> Modal.hide_modal("payment_status_modal")
          }
        >
          <:title>Update payment status</:title>
          {"Are you sure you want to change the payment status of #{@user.name} in the course #{@section.title} to NOT PAID?"}
          <:cancel>Cancel</:cancel>
          <:confirm>Confirm</:confirm>
        </Modal.modal>
      </div>
      <div class="mx-3 mb-10 bg-white dark:bg-gray-800 shadow-sm px-4 py-7 flex flex-col gap-6 sm:mx-10 sm:px-14">
        <%= if @is_suspended? do %>
          <div id="unenrolled_student_actions" class="flex flex-col gap-6">
            <.payment_row :if={@is_admin} {assigns} />
            <div class="ml-auto">
              <button phx-click={Modal.show_modal("re_enroll_user_modal")} class="btn btn-primary">
                Re-enroll
              </button>
            </div>
          </div>
        <% else %>
          <div id="enrolled_student_actions" class="flex flex-col gap-6">
            <div class="flex flex-col sm:flex-row sm:items-end instructor_dashboard_table">
              <h4 class="torus-h4 !py-0 mr-auto dark:text-white">Actions</h4>
            </div>

            <div :if={@can_manage_role} class="flex flex-wrap justify-between items-center gap-3">
              <div class="flex flex-col">
                <label for="enrollment-role" class="dark:text-white">Change enrolled user role</label>
                <span :if={RoleDesignation.lti?(@section) and @enrollment.role_overridden}>
                  Role override active
                </span>
              </div>
              <form
                id={"role-editor-#{if @pending_role, do: "pending", else: "saved"}"}
                phx-change="display_confirm_modal"
                phx-target={@myself}
              >
                <select id="enrollment-role" class="torus-select pr-32" name="filter_by_role_id">
                  <option :if={is_nil(@user_role_id)} selected disabled value="">
                    Select a role
                  </option>
                  <option
                    :for={{label, role} <- @user_role_data}
                    selected={role.id == @user_role_id}
                    value={role.id}
                  >
                    {label}
                  </option>
                </select>
              </form>
              <button
                :if={RoleDesignation.lti?(@section) and @enrollment.role_overridden}
                type="button"
                class="btn btn-secondary"
                phx-click="confirm_clear_override"
                phx-target={@myself}
              >
                Clear role override
              </button>
              <button
                :if={
                  RoleDesignation.lti?(@section) and !@enrollment.role_overridden and @user_role_id
                }
                type="button"
                class="btn btn-secondary"
                phx-click="display_confirm_modal"
                phx-value-filter_by_role_id={@user_role_id}
                phx-target={@myself}
              >
                Override current role
              </button>
            </div>
            <.payment_row :if={@is_admin} {assigns} />
            <%= if @section.requires_payment and @is_admin do %>
              <div :if={@has_payment} class="flex justify-between items-center">
                <div class="flex flex-col">
                  <span class="dark:text-white">Update payment status</span>
                </div>
                <form
                  id={"payment_status_form_#{@payment_status_uuid}"}
                  phx-change={Modal.show_modal("payment_status_modal")}
                >
                  <select class="torus-select pr-32" name="payment_status">
                    <option selected={true} value={:paid}>
                      Paid
                    </option>
                    <option selected={false} value={:unpaid}>
                      Unpaid
                    </option>
                  </select>
                </form>
              </div>
            <% end %>

            <%= if @is_admin do %>
              <.live_component
                id="transfer_enrollment"
                module={OliWeb.Delivery.Actions.TransferEnrollment}
                section={@section}
                user={@user}
                actor={@actor}
              />
            <% end %>

            <div class="ml-auto">
              <button phx-click={Modal.show_modal("unenroll_user_modal")} class="btn btn-danger">
                Unenroll
              </button>
            </div>
          </div>
        <% end %>
      </div>
    </div>
    """
  end

  defp payment_row(assigns) do
    ~H"""
    <section
      id="student-payment-details"
      aria-labelledby="student-payment-heading"
      class="grid grid-cols-1 gap-3 border-y border-Border-border-default py-4 md:grid-cols-[minmax(0,1fr)_minmax(0,2fr)] md:items-center md:gap-2 md:py-[29px] xl:grid-cols-[25.75rem_minmax(0,1fr)]"
    >
      <div>
        <h5 id="student-payment-heading" class="text-base font-bold leading-4 text-Text-text-high">
          Payment
        </h5>
        <p
          :if={@section.requires_payment and !@is_suspended?}
          class="mt-2 text-sm font-semibold leading-4 text-Text-text-medium md:mt-3"
        >
          Bypass payment or view student payment details
        </p>
      </div>
      <div class="flex min-w-0 flex-col items-start gap-2">
        <div aria-live="polite" aria-atomic="true" class="w-full">
          <dl class="flex flex-col gap-2 text-sm font-semibold leading-4 text-Text-text-high">
            <div class="py-1">
              <dt class="inline font-bold">Course Fee:</dt>
              <dd class="inline">{payment_fee(@section)}</dd>
            </div>
            <div :if={match?({:ok, _}, @payment_details)} class="py-1">
              <dt class="inline font-bold">Payment Method:</dt>
              <dd class="inline [overflow-wrap:anywhere]">
                {payment_method(@payment_details, @section)}
                <span :if={reference = payment_reference(@payment_details)}>({reference})</span>
              </dd>
            </div>
          </dl>
          <p :if={@payment_details == :missing_enrollment} class="mt-2 text-xs text-Text-text-medium">
            No active enrollment for this section.
          </p>
          <p :if={match?({:error, _}, @payment_details)} class="mt-2 text-xs text-Text-text-danger">
            Could not load payment details.
          </p>
        </div>
        <Button.button
          :if={@section.requires_payment and !@is_suspended?}
          variant={:primary}
          size={:sm}
          text_behavior={:wrap}
          width="w-fit max-w-full"
          class="min-h-[2rem] disabled:bg-Fill-Buttons-fill-muted-hover disabled:text-Text-text-white"
          disabled={@has_payment or match?({:error, _}, @payment_details)}
          phx-click="display_bypass_modal"
          phx-target={@myself}
        >
          Apply Bypass Payment
        </Button.button>
      </div>
    </section>
    """
  end

  defp payment_fee(section) do
    {:ok, amount} = Paywall.section_cost_from_product(section, nil)
    Money.to_string!(amount || Money.new(0, "USD"))
  end

  defp payment_method({:ok, nil}, %{requires_payment: false}), do: "No fee"
  defp payment_method({:ok, nil}, %{pay_by_institution: true}), do: "Paid by institution"
  defp payment_method({:ok, nil}, %{amount: nil}), do: "No fee"

  defp payment_method({:ok, nil}, %{amount: amount}) do
    if Money.zero?(amount), do: "No fee", else: "Not paid"
  end

  defp payment_method({:ok, %{method: :code}}, _section), do: "Code"
  defp payment_method({:ok, %{method: :cashnet}}, _section), do: "Card (CASHNet)"
  defp payment_method({:ok, %{method: :stripe}}, _section), do: "Card (Stripe)"
  defp payment_method({:ok, %{method: :card}}, _section), do: "Card"
  defp payment_method({:ok, %{method: :bypassed}}, _section), do: "Bypassed"

  defp payment_reference({:ok, %{method: method, reference: reference}}) when method != :bypassed,
    do: reference || "Unavailable"

  defp payment_reference(_payment_details), do: nil

  def handle_event("force_reset_payment_status", _params, socket) do
    {:noreply, assign(socket, payment_status_uuid: UUID.uuid4())}
  end

  def handle_event("invalidate_payment", _params, socket) do
    %{section: section, enrollment: enrollment, bypassed_by_user_id: by_user_id} = socket.assigns

    case PaywallAudited.invalidate_payment(
           audit_context(socket),
           section,
           enrollment && enrollment.id,
           by_user_id
         ) do
      {:ok, _updated_payment} ->
        {:noreply, load_payment_details(socket)}

      {:error, _reason} ->
        send(
          self(),
          {:put_flash, :error, "Could not update payment status."}
        )

        {:noreply, socket}
    end
  end

  def handle_event("unenroll", _params, socket) do
    %{section: section, user: user} = socket.assigns

    case SectionsAudited.suspend_enrollment(audit_context(socket), section, user.id) do
      {:ok, _} ->
        {:noreply,
         redirect(socket,
           to: ~p"/sections/#{socket.assigns.section.slug}/manage"
         )}

      {:error, _reason} ->
        send(self(), {:put_flash, :error, "Could not unenroll the student."})
        {:noreply, socket}
    end
  end

  def handle_event("re_enroll", _params, socket) do
    %{section: section, user: user} = socket.assigns

    case SectionsAudited.reinstate_enrollment(audit_context(socket), section, user.id) do
      {:ok, _} ->
        {:noreply,
         redirect(socket,
           to: ~p"/sections/#{section.slug}/manage"
         )}

      {:error, :not_found} ->
        send(
          self(),
          {:put_flash, :info,
           "Could not re-enroll the student. Previous enrollment was not found."}
        )

        {:noreply, socket}

      {:error, _reason} ->
        send(self(), {:put_flash, :error, "Could not re-enroll the student."})
        {:noreply, socket}
    end
  end

  def handle_event("display_confirm_modal", %{"filter_by_role_id" => id}, socket) do
    choice =
      Enum.find(socket.assigns.user_role_data, fn {_label, role} -> to_string(role.id) == id end)

    {:noreply, assign(socket, :pending_role, choice)}
  end

  def handle_event("cancel_role_change", _, socket),
    do: {:noreply, assign(socket, :pending_role, nil)}

  def handle_event("change_user_role", _, %{assigns: %{pending_role: {_label, role}}} = socket),
    do: save_role(socket, role.id)

  def handle_event("change_user_role", _, %{assigns: %{pending_role: :clear_override}} = socket),
    do: save_role(socket, :clear_override)

  def handle_event("change_user_role", _, socket), do: {:noreply, socket}

  def handle_event("confirm_clear_override", _, socket) do
    %{enrollment: enrollment, section: section, can_manage_role: allowed?} = socket.assigns

    case allowed? and RoleDesignation.lti?(section) and
           match?(%{role_overridden: true}, enrollment) do
      true -> {:noreply, assign(socket, :pending_role, :clear_override)}
      false -> {:noreply, socket}
    end
  end

  # Bypass payment

  def handle_event("bypass_payment", _params, socket) do
    %{section: section, enrollment: enrollment, bypassed_by_user_id: by_user_id} = socket.assigns

    case PaywallAudited.bypass_payment(
           audit_context(socket),
           section,
           enrollment && enrollment.id,
           by_user_id
         ) do
      {:ok, _payment} ->
        {:noreply, load_payment_details(socket)}

      {:error, _reason} ->
        send(self(), {:put_flash, :error, "Could not bypass the payment."})
        {:noreply, socket}
    end
  end

  def handle_event("display_bypass_modal", _params, socket) do
    modal_assigns = %{
      title: "Bypass payment",
      id: "bypass_payment_modal",
      ok: JS.push("bypass_payment", target: socket.assigns.myself),
      cancel:
        JS.push("cancel_confirm_modal",
          target: socket.assigns.myself
        ),
      myself: socket.assigns.myself
    }

    modal = fn assigns ->
      assigns =
        Map.merge(assigns, %{
          given_name: socket.assigns.user.given_name,
          family_name: socket.assigns.user.family_name
        })

      ~H"""
      <Confirm.render
        title={@modal_assigns.title}
        ok={@modal_assigns.ok}
        cancel={@modal_assigns.cancel}
        id={@modal_assigns.id}
      >
        {"Are you sure you want to bypass payment for #{@given_name} #{@family_name}?"}
      </Confirm.render>
      """
    end

    send(self(), {:show_modal, modal, modal_assigns})
    {:noreply, socket}
  end

  def handle_event("cancel_confirm_modal", _params, socket) do
    send(self(), {:hide_modal})

    {:noreply, socket}
  end

  defp save_role(socket, choice) do
    %{role_editor_actor: actor, section: section, user: user} = socket.assigns

    case RoleDesignation.change_role(actor, section.id, user.id, choice) do
      {:ok, _} ->
        :ok

      {:error, :invalid_role} ->
        send(self(), {:put_flash, :error, "This role is no longer available in this section."})

      {:error, _} ->
        send(self(), {:put_flash, :error, "Could not update this enrollment's role."})
    end

    {:noreply, socket |> assign(:pending_role, nil) |> refresh_enrollment()}
  end

  defp audit_context(socket), do: Context.for_actor(socket.assigns.actor, source: :ui)
end
