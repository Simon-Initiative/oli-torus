defmodule Oli.Delivery.Certificates.Audited.Settings do
  @moduledoc false
  # Certificate settings of a section or product for `Oli.Delivery.Certificates.Audited`. The
  # writes moved here from `OliWeb.Certificates.Components.ThresholdsTab` ("save_certificate"),
  # `OliWeb.Certificates.Components.DesignTab` ("save" and "remove_logo"), and the Scenario
  # certificate directive. The certificate is the one of the section received, never one named
  # by the client, and a logo removal writes only that logo.

  import Ecto.Query, only: [from: 2]
  import Oli.Delivery.Certificates.Audited.Support, only: [record: 2, transaction: 1, scope: 1]

  alias Oli.Auditing.{Changes, Context}
  alias Oli.Auditing.EventCatalog.Fields
  alias Oli.Delivery.Sections.{Certificate, Section}
  alias Oli.Repo

  def save(%Context{} = context, %Section{} = section, attrs, allowed) do
    transaction(fn ->
      with :ok <- lock_section(section),
           before = certificate_of(section),
           {:ok, certificate} <-
             (before || %Certificate{})
             |> Certificate.changeset(certificate_attrs(section, attrs, allowed))
             |> Repo.insert_or_update(),
           :ok <- record_settings(context, section, before, certificate) do
        {:ok, certificate}
      end
    end)
  end

  def remove_logo(%Context{} = context, %Section{} = section, logo_field) do
    transaction(fn ->
      with :ok <- lock_section(section),
           %Certificate{} = before <- certificate_of(section) || {:error, :not_found},
           {:ok, certificate} <-
             before
             |> Certificate.changeset(%{logo_field => nil})
             |> Repo.update(),
           :ok <- record_settings(context, section, before, certificate) do
        {:ok, certificate}
      end
    end)
  end

  # Only the fields the caller's form offers, with string keys, for the section received
  defp certificate_attrs(section, attrs, allowed) do
    allowed = MapSet.new(allowed, &Atom.to_string/1)

    attrs
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
    |> Map.filter(fn {key, _value} -> MapSet.member?(allowed, key) end)
    |> Map.put("section_id", section.id)
  end

  # The section row serializes the writers of its certificate, which has no unique index
  defp lock_section(section) do
    from(s in Section, where: s.id == ^section.id, select: s.id, lock: "FOR NO KEY UPDATE")
    |> Repo.one()
    |> case do
      nil -> {:error, :not_found}
      _id -> :ok
    end
  end

  defp certificate_of(section) do
    from(c in Certificate, where: c.section_id == ^section.id, order_by: [asc: c.id], limit: 1)
    |> Repo.one()
  end

  defp record_settings(context, section, before, certificate) do
    record(context, %{
      event_type: :certificate_settings_changed,
      entity: {:certificate, certificate.id, %{title: certificate.title}},
      scope: scope(section),
      event_key: "certificate:#{certificate.id}:settings_changed",
      changes:
        Changes.diff(
          before,
          certificate,
          Map.delete(Fields.certificate_settings(), :certificate_enabled)
        )
    })
  end
end
