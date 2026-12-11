defmodule Oli do
  # Incoming legacy calls stay unrestricted. Never disable outgoing checks: they keep
  # the internals of audited boundaries private.
  use Boundary,
    deps: [
      Oli.Accounts.Audited,
      Oli.Activities.Audited,
      Oli.Clickhouse.Audited,
      Oli.Analytics.Backfill.Audited,
      Oli.Authoring.Audited,
      Oli.Delivery.Attempts.Audited,
      Oli.Delivery.Certificates.Audited,
      Oli.Delivery.Sections.Audited,
      Oli.Delivery.Gating.Audited,
      Oli.Delivery.Paywall.Audited,
      Oli.Delivery.Settings.Audited,
      Oli.Experiments.Audited,
      Oli.GenAI.Audited,
      Oli.Groups.Audited,
      Oli.Institutions.Audited,
      Oli.Interop.Audited,
      Oli.Inventories.Audited,
      Oli.Lti.Audited,
      Oli.MCP.Audited,
      Oli.Publishing.Audited,
      Oli.Resources.Collaboration.Audited,
      Oli.ScopedFeatureFlags.Audited
    ],
    check: [in: false]

  @moduledoc """
  Oli keeps the contexts that define your domain
  and business logic.

  Contexts are also responsible for managing your data, regardless
  if it comes from the database, an external API or others.
  """
end
