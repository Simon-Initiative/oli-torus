defmodule Oli.Delivery.Certificates.Audited.Decisions do
  @moduledoc false
  # Instructor decisions on a student's certificate for `Oli.Delivery.Certificates.Audited`. The
  # writes moved here from `OliWeb.Components.Delivery.Students.Certificates.StateApprovalComponent`
  # ("update_certificate") and the Scenario certificate action directive. Each caller names the
  # branch it takes; the pending branch requires a persisted pending certificate.

  import Ecto.Query, only: [from: 2]

  import Oli.Delivery.Certificates.Audited.Support,
    only: [record: 2, transaction: 1, scope: 1, certificate_of: 1]

  alias Oli.Auditing.{Changes, Context}
  alias Oli.Auditing.EventCatalog.Fields
  alias Oli.Delivery.GrantedCertificates
  alias Oli.Delivery.Sections.{Certificate, GrantedCertificate, Section}
  alias Oli.Delivery.Sections.Certificates.Workers.GeneratePdf
  alias Oli.Repo

  def decide(%Context{} = context, %Section{} = section, student_id, branch, required_state, opts) do
    transaction(fn ->
      with %Certificate{} = certificate <- certificate_of(section) || {:error, :not_found},
           {:ok, before} <- before(branch, certificate, student_id),
           {:ok, granted_certificate} <-
             write(branch, context, certificate, student_id, before, required_state, opts),
           :ok <- record_decision(context, section, before, granted_certificate) do
        {:ok, granted_certificate}
      end
    end)
  end

  defp before(:create, _certificate, _student_id), do: {:ok, nil}

  defp before(_branch, certificate, student_id) do
    case lock_granted_certificate(certificate, student_id) do
      nil -> {:error, :not_found}
      gc -> {:ok, gc}
    end
  end

  # the student's certificate is "in progress" (there is no granted certificate yet)
  defp write(:create, context, certificate, student_id, nil, required_state, _opts) do
    GrantedCertificates.create_granted_certificate(
      %{
        user_id: student_id,
        certificate_id: certificate.id,
        state: required_state,
        with_distinction: false,
        guid: UUID.uuid4(),
        issued_by: issued_by(context),
        issued_by_type: context.actor_type,
        issued_at: DateTime.utc_now(),
        # the url will be provided later once the .pdf is generated
        # (in case the certificate has an :earned state)
        url: nil
      },
      send_email?: false
    )
  end

  # an instructor edits the status of a student certificate
  defp write(:edit, _context, _certificate, _student_id, gc, required_state, opts) do
    # we set the url to nil and change the guid to invalidate any previous .pdf (if any)
    # and mark email as not sent
    case update(gc, %{
           state: required_state,
           url: nil,
           student_email_sent: false,
           guid: UUID.uuid4()
         }) do
      {:ok, gc} ->
        if required_state == :earned and Keyword.get(opts, :generate_pdf?, true) do
          # we create the pdf certificate but do not send email
          # when editing the status the email has to be triggered from the "bulk send email"
          GeneratePdf.new(%{granted_certificate_id: gc.id, send_email?: false})
          |> Oban.insert()
        end

        {:ok, gc}

      error ->
        error
    end
  end

  # an instructor is requested to approve or deny a pending certificate
  defp write(:pending, _context, _certificate, _student_id, gc, required_state, _opts) do
    case gc do
      %GrantedCertificate{state: :pending} ->
        case update(gc, %{state: required_state}) do
          {:ok, gc} ->
            if required_state == :earned do
              # we create the pdf certificate
              # we still do not know if we need to trigger the email (since that will be decided in the modal)
              GeneratePdf.new(%{granted_certificate_id: gc.id, send_email?: false})
              |> Oban.insert()
            end

            {:ok, gc}

          error ->
            error
        end

      # a decided certificate is edited, never approved or denied as pending
      _decided ->
        {:error, :invalid_request}
    end
  end

  defp update(gc, attrs), do: gc |> GrantedCertificate.changeset(attrs) |> Repo.update()

  defp issued_by(%Context{actor_type: :author, author_id: id}), do: id
  defp issued_by(%Context{actor_type: :user, user_id: id}), do: id

  defp lock_granted_certificate(certificate, student_id) do
    from(gc in GrantedCertificate,
      where: gc.certificate_id == ^certificate.id and gc.user_id == ^student_id,
      lock: "FOR UPDATE"
    )
    |> Repo.one()
  end

  defp record_decision(context, section, before, granted_certificate) do
    record(context, %{
      event_type: :certificate_decision_changed,
      entity: {:granted_certificate, granted_certificate.id, %{}},
      scope: scope(section),
      affected: {:user, granted_certificate.user_id},
      event_key: "granted_certificate:#{granted_certificate.id}:decision_changed",
      changes: Changes.diff(before, granted_certificate, Fields.certificate_decision())
    })
  end
end
