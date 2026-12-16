defmodule Oli.Delivery.Sections.EnrollmentBrowseOptions do
  @moduledoc """
  Params for enrollment browse queries.
  """

  @enforce_keys [
    :is_instructor,
    :is_student,
    :text_search
  ]

  defstruct [
    :require_learner,
    :status,
    :is_instructor,
    :is_student,
    :text_search
  ]

  @type t() :: %__MODULE__{
          status: atom() | nil,
          require_learner: boolean() | nil,
          is_instructor: boolean(),
          is_student: boolean(),
          text_search: String.t()
        }
end
