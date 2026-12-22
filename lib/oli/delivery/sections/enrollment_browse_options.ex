defmodule Oli.Delivery.Sections.EnrollmentBrowseOptions do
  @moduledoc """
  Params for enrollment browse queries.

  `exclude_hidden: true` leaves out hidden users (the legacy shared hidden instructors) and
  preview users before paging, so a page is never short of real enrollments.
  """

  @enforce_keys [
    :is_instructor,
    :is_student,
    :text_search
  ]

  defstruct [
    :is_instructor,
    :is_student,
    :text_search,
    exclude_hidden: false
  ]

  @type t() :: %__MODULE__{
          is_instructor: boolean(),
          is_student: boolean(),
          text_search: String.t(),
          exclude_hidden: boolean()
        }
end
