defmodule Oli.Auditing.BrowseOptions do
  @moduledoc """
  Filters for browsing audit log events. Every set filter narrows the result (they combine
  with AND); `nil` or `[]` means no filter.

    * `text_search` - search input, parsed by `Oli.Auditing.Browse.TextQuery`.
    * `families` - catalog families; events of any of them match.
    * `event_type` - one catalog event name.
    * `actor_type` - `:user`, `:author`, or `:system`.
    * `date_from`, `date_to` - UTC days, both inclusive.
    * `project_id`, `section_id` - the event's scope columns.
    * `actor`, `affected` - `{:user | :author, id}`: who acted, and who the action was done to.
    * `operation_id` - the UUID shared by the events one operation records.
    * `direction` - `:desc` (newest first, the default) or `:asc`.
  """

  defstruct text_search: nil,
            families: [],
            event_type: nil,
            actor_type: nil,
            date_from: nil,
            date_to: nil,
            project_id: nil,
            section_id: nil,
            actor: nil,
            affected: nil,
            operation_id: nil,
            direction: :desc

  @type account :: {:user | :author, pos_integer()}

  @type t() :: %__MODULE__{
          text_search: String.t() | nil,
          families: [atom()],
          event_type: atom() | nil,
          actor_type: :user | :author | :system | nil,
          date_from: Date.t() | nil,
          date_to: Date.t() | nil,
          project_id: pos_integer() | nil,
          section_id: pos_integer() | nil,
          actor: account() | nil,
          affected: account() | nil,
          operation_id: Ecto.UUID.t() | nil,
          direction: :asc | :desc
        }
end
