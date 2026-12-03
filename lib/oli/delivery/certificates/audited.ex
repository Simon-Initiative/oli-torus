defmodule Oli.Delivery.Certificates.Audited do
  @moduledoc """
  Application boundary for audited administrative changes to the certificate of a section or
  product, its requirements and its design, and to instructor decisions on a student's
  certificate.

  Each command changes only the certificate of the section it receives, writes the change, and
  records its event in one transaction, so a change is never committed without its event:
  `certificate_settings_changed` for settings and `certificate_decision_changed` for
  decisions. The event carries each changed field before and after; a logo records only that it
  changed, never the image. A command that changes no recorded field records nothing.
  Certificates granted automatically when a student qualifies record nothing.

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
  alias Oli.Delivery.Certificates.Audited.{Decisions, Settings}
  alias Oli.Delivery.Sections.{Certificate, GrantedCertificate, Section}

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

  @doc """
  Approves (`:earned`) or denies (`:denied`) the certificate of `student_id` in `section` and
  records `certificate_decision_changed` with the student as affected person. `branch` is the
  write the caller makes:

    * `:create` creates the certificate of a student without one, issued by the actor, and
      schedules its PDF when approved.
    * `:edit` changes a certificate's state with a new GUID, no URL, and the email marked as not
      sent, which invalidates its earlier PDF, and schedules a new PDF when approved, unless
      `generate_pdf?: false`.
    * `:pending` approves or denies a pending certificate, changing only its state, and
      schedules its PDF when approved; a certificate that is not pending is `:invalid_request`.

  PDFs are scheduled in the same transaction, without email. A section without a certificate,
  or a student without one for `:edit` or `:pending`, is `:not_found`.
  """
  @spec decide_certificate(
          Context.t(),
          %Section{},
          pos_integer(),
          :create | :edit | :pending,
          :earned | :denied,
          keyword()
        ) :: {:ok, %GrantedCertificate{}} | {:error, command_error()}
  def decide_certificate(context, section, student_id, branch, required_state, opts \\ [])

  def decide_certificate(
        %Context{actor_type: actor_type} = context,
        %Section{} = section,
        student_id,
        branch,
        required_state,
        opts
      )
      when actor_type in [:user, :author] and is_integer(student_id) and student_id > 0 and
             branch in [:create, :edit, :pending] and required_state in [:earned, :denied] and
             is_list(opts),
      do: Decisions.decide(context, section, student_id, branch, required_state, opts)

  def decide_certificate(_context, _section, _student_id, _branch, _required_state, _opts),
    do: {:error, :invalid_request}
end
