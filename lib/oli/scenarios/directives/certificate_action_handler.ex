defmodule Oli.Scenarios.Directives.CertificateActionHandler do
  @moduledoc """
  Applies instructor certificate approve or deny actions below the UI boundary.
  """

  alias Oli.Auditing.Context
  alias Oli.Delivery.Certificates
  alias Oli.Delivery.Certificates.Audited, as: CertificatesAudited
  alias Oli.Delivery.Sections.GrantedCertificate
  alias Oli.Scenarios.DirectiveTypes.{CertificateActionDirective, ExecutionState}
  alias Oli.Scenarios.Engine
  alias Oli.Repo

  def handle(
        %CertificateActionDirective{
          instructor: instructor_name,
          section: section_name,
          student: student_name,
          action: action
        },
        %ExecutionState{} = state
      ) do
    with {:ok, instructor} <- fetch_user(state, instructor_name),
         {:ok, student} <- fetch_user(state, student_name),
         {:ok, section} <- fetch_section(state, section_name),
         certificate when not is_nil(certificate) <-
           Certificates.get_certificate_by(%{section_id: section.id}),
         {:ok, _granted_certificate} <-
           apply_action(section, certificate, student, instructor, action) do
      {:ok, state}
    else
      nil ->
        {:error, "Certificate not found for section '#{section_name}'"}

      {:error, reason} ->
        {:error, "Failed to apply certificate action: #{inspect(reason)}"}
    end
  end

  defp apply_action(section, certificate, student, instructor, action) do
    required_state = if action == :approve, do: :earned, else: :denied

    existing =
      Repo.get_by(GrantedCertificate,
        certificate_id: certificate.id,
        user_id: student.id
      )

    context = Context.for_actor(instructor, source: :scenario)

    case existing do
      nil ->
        CertificatesAudited.decide_certificate(
          context,
          section,
          student.id,
          :create,
          required_state
        )

      _granted_certificate ->
        CertificatesAudited.decide_certificate(
          context,
          section,
          student.id,
          :edit,
          required_state,
          generate_pdf?: false
        )
    end
  end

  defp fetch_user(state, name) do
    case Engine.get_user(state, name) do
      nil -> {:error, "User '#{name}' not found"}
      user -> {:ok, user}
    end
  end

  defp fetch_section(state, name) do
    case Engine.get_section(state, name) do
      nil -> {:error, "Section '#{name}' not found"}
      section -> {:ok, section}
    end
  end
end
