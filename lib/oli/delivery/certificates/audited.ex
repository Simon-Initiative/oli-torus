defmodule Oli.Delivery.Certificates.Audited do
  @moduledoc """
  Application boundary for audited administrative changes to the certificate of a section or
  product: its requirements and its design.

  Each command changes only the certificate of the section it receives, writes the change, and
  records `certificate_settings_changed` in one transaction, so a change is never committed
  without its event. The event carries each changed field before and after; a logo records
  only that it changed, never the image. A save that changes nothing records nothing.

  Turning certificates on or off for a section is a section setting:
  `Oli.Delivery.Sections.Audited.set_certificate_enabled/3`.

  Commands do not authorize the actor: callers keep their existing authorization. The writes
  moved into private modules under this namespace; the Boundary compiler rejects references to
  those modules from outside the facade. It does not detect writes through other public
  functions or the Repo; the caller inventory covers those.
  """

  # This configuration is what makes CI fail when code outside this facade references its
  # private modules.
  # Keep the boundary top-level and never export internal modules. Outgoing checks are off
  # because this boundary calls into Oli, which depends on it; incoming checks stay on.
  use Boundary, top_level?: true, exports: [], check: [out: false]

  alias Oli.Auditing.Context
  alias Oli.Delivery.Certificates.Audited.Settings
  alias Oli.Delivery.Sections.{Certificate, Section}

  @logo_fields [:logo1, :logo2, :logo3]

  @type command_error ::
          :invalid_request
          | :not_found
          | :nested_transaction
          | Ecto.Changeset.t()
          | Oli.Auditing.Error.t()
          | term()

  @doc """
  Creates or updates the certificate of `section` with the keys of `attrs` (atom or string
  keys, as a form submits them) named in `allowed`, the fields the caller's form offers, and
  records `certificate_settings_changed`. Other keys of `attrs`, including a `section_id`, are
  ignored.
  """
  @spec save_certificate_settings(Context.t(), %Section{}, map(), [atom()]) ::
          {:ok, %Certificate{}} | {:error, command_error()}
  def save_certificate_settings(%Context{} = context, %Section{} = section, attrs, allowed)
      when is_map(attrs) and is_list(allowed),
      do: Settings.save(context, section, attrs, allowed)

  def save_certificate_settings(_context, _section, _attrs, _allowed),
    do: {:error, :invalid_request}

  @doc """
  Removes the logo `logo_field` (`:logo1`, `:logo2`, or `:logo3`) from the certificate of
  `section` and records `certificate_settings_changed`. Only that logo is written. A section
  without a certificate is `:not_found`.
  """
  @spec remove_certificate_logo(Context.t(), %Section{}, :logo1 | :logo2 | :logo3) ::
          {:ok, %Certificate{}} | {:error, command_error()}
  def remove_certificate_logo(%Context{} = context, %Section{} = section, logo_field)
      when logo_field in @logo_fields,
      do: Settings.remove_logo(context, section, logo_field)

  def remove_certificate_logo(_context, _section, _logo_field), do: {:error, :invalid_request}
end
