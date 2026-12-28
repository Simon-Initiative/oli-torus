defmodule OliWeb.Components.Delivery.Students.Certificates.StateApprovalComponent do
  use OliWeb, :live_component

  alias Oli.Auditing.Context
  alias Oli.Delivery.Certificates.Audited, as: CertificatesAudited
  alias Oli.Delivery.GrantedCertificates

  alias OliWeb.Components.Delivery.Students.Certificates.{
    BulkCertificateStatusEmail,
    EmailNotificationModals,
    PendingApprovalComponent
  }

  alias OliWeb.Components.Modal
  alias OliWeb.Icons

  def mount(socket) do
    {:ok, assign(socket, %{is_editing: false})}
  end

  def render(
        %{requires_instructor_approval: true, certificate_status: :pending, is_editing: false} =
          assigns
      ) do
    ~H"""
    <div role="instructor pending approval status">
      <.approve_or_deny_buttons
        target={@myself}
        current_state={@certificate_status}
        show_modal?={true}
      />
    </div>
    """
  end

  def render(%{is_editing: true} = assigns) do
    ~H"""
    <div role="editing status">
      <.approve_or_deny_buttons target={@myself} current_state={@certificate_status} />
    </div>
    """
  end

  def render(%{certificate_status: nil} = assigns) do
    # edge case where the granted certificate is not yet created
    # (the student has not yet met all of the thresholds)
    ~H"""
    <div role="in progress status" class="flex w-full justify-between px-6">
      <span class="text-Text-text-low text-sm font-bold font-['Open Sans']">
        In Progress
      </span>
      <button phx-click="edit_certificate_status" phx-target={@myself}>
        <Icons.edit />
      </button>
    </div>
    """
  end

  def render(%{certificate_status: :earned} = assigns) do
    ~H"""
    <div role="approved status" class="flex w-full justify-between px-6">
      <span class="text-[#0165da] text-sm font-bold">
        Approved
      </span>
      <button phx-click="edit_certificate_status" phx-target={@myself}>
        <Icons.edit />
      </button>
    </div>
    """
  end

  def render(%{certificate_status: :denied} = assigns) do
    ~H"""
    <div role="denied status" class="flex w-full justify-between px-6">
      <span class="text-[#c03a2b] text-sm font-bold">
        Denied
      </span>
      <button phx-click="edit_certificate_status" phx-target={@myself}>
        <Icons.edit />
      </button>
    </div>
    """
  end

  attr :target, Phoenix.LiveComponent.CID, required: true
  attr :current_state, :string, required: true

  attr :show_modal?, :boolean,
    default: false,
    doc:
      "Whether to show the email notification modal after the instructor approves or denies the certificate"

  def approve_or_deny_buttons(assigns) do
    ~H"""
    <div role="approve or deny buttons" class="flex w-full justify-center gap-2 px-1">
      <button
        phx-click={
          if @show_modal?,
            do: JS.push("update_certificate") |> Modal.show_modal("certificate_modal"),
            else: JS.push("update_certificate")
        }
        phx-target={@target}
        phx-value-required_state="earned"
        phx-value-current_state={@current_state || "new_certificate_required"}
        class="px-3 rounded-md text-white text-xs font-normal h-[26px] bg-blue-500"
      >
        Approve
      </button>
      <button
        phx-click={
          if @show_modal?,
            do: JS.push("update_certificate") |> Modal.show_modal("certificate_modal"),
            else: JS.push("update_certificate")
        }
        phx-target={@target}
        phx-value-required_state="denied"
        phx-value-current_state={@current_state || "new_certificate_required"}
        class="px-3 rounded-md h-[26px] w-[71px] border border-[#c03a2b] text-[#c03a2b] text-xs font-normal"
      >
        Deny
      </button>
    </div>
    """
  end

  def handle_event(
        "edit_certificate_status",
        _,
        socket
      ) do
    {:noreply, assign(socket, :is_editing, true)}
  end

  # this handles the case where a student certificate is "in progress"
  # and the instructor approves or denies it
  def handle_event(
        "update_certificate",
        %{"required_state" => required_state, "current_state" => "new_certificate_required"},
        socket
      ) do
    required_state = String.to_existing_atom(required_state)

    case CertificatesAudited.decide_certificate(
           audit_context(socket),
           socket.assigns.section,
           socket.assigns.student.id,
           :create,
           required_state
         ) do
      {:ok, granted_certificate} ->
        # show the bulk email notification component
        # (when manually granting a certificate, no email is sent to that student)
        send_update(BulkCertificateStatusEmail,
          id: "bulk_email_certificate_status_component",
          show_component: true
        )

        {:noreply,
         assign(socket,
           is_editing: false,
           certificate_status: required_state,
           granted_certificate_id: granted_certificate.id
         )}

      {:error, _reason} ->
        send(self(), {:flash_message, {:error, "Could not update certificate status"}})
        {:noreply, assign(socket, is_editing: false)}
    end
  end

  # this handles the case where an instructor edits the status of a student certificate
  # but ends up selecting the same status as the current one
  def handle_event(
        "update_certificate",
        %{"required_state" => required_state, "current_state" => current_state},
        %{assigns: %{is_editing: true}} = socket
      )
      when required_state == current_state do
    {:noreply, assign(socket, is_editing: false)}
  end

  # this handles the case where an instructor edits the status of a student certificate
  def handle_event(
        "update_certificate",
        %{"required_state" => required_state},
        %{assigns: %{is_editing: true}} = socket
      ) do
    required_state = String.to_existing_atom(required_state)

    case CertificatesAudited.decide_certificate(
           audit_context(socket),
           socket.assigns.section,
           socket.assigns.student.id,
           :edit,
           required_state
         ) do
      {:ok, _gc} ->
        # show the bulk email notification component
        send_update(BulkCertificateStatusEmail,
          id: "bulk_email_certificate_status_component",
          show_component: true
        )

        {:noreply, assign(socket, certificate_status: required_state, is_editing: false)}

      _ ->
        send(self(), {:flash_message, {:error, "Could not update certificate status"}})
        {:noreply, assign(socket, is_editing: false)}
    end
  end

  # this handles the case where an instrutor is requested to approve or deny a certificate
  def handle_event(
        "update_certificate",
        %{"required_state" => required_state, "current_state" => "pending"},
        %{assigns: %{is_editing: false}} = socket
      ) do
    required_state =
      String.to_existing_atom(required_state)

    case CertificatesAudited.decide_certificate(
           audit_context(socket),
           socket.assigns.section,
           socket.assigns.student.id,
           :pending,
           required_state
         ) do
      {:ok, gc} ->
        # decrease the number of pending approvals
        send_update(PendingApprovalComponent,
          id: "certificate_pending_approval_count_badge",
          change_pending_approvals: -1
        )

        # show the corresponding email notification modal
        send_update(EmailNotificationModals,
          id: "certificate_email_notification_modals",
          selected_student: socket.assigns.student,
          selected_modal: if(required_state == :earned, do: :approve, else: :deny),
          granted_certificate_guid: gc.guid,
          certificate_label: GrantedCertificates.certificate_label(gc.with_distinction)
        )

        {:noreply, assign(socket, certificate_status: required_state, is_editing: false)}

      _ ->
        send(self(), {:flash_message, {:error, "Could not update certificate status"}})
        {:noreply, assign(socket, is_editing: false)}
    end
  end

  defp audit_context(socket), do: Context.for_actor(socket.assigns.actor, source: :ui)
end
