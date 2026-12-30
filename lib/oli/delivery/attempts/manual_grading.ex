defmodule Oli.Delivery.Attempts.ManualGrading do
  import Ecto.Query, warn: false
  import Oli.Accounts.SyntheticUsers, only: [is_synthetic: 1]

  @moduledoc """
  Manual activity grading.

  Attempts of synthetic users (see `Oli.Accounts.SyntheticUsers`) are never offered for grading.
  """

  alias Oli.Repo
  alias Oli.Repo.{Paging, Sorting}
  alias Oli.Delivery.Sections.{Enrollment, Section}
  alias Oli.Publishing.DeliveryResolver
  alias Oli.Activities.AdaptiveParts
  alias Oli.Delivery.Attempts.ManualGrading.BrowseOptions
  alias Oli.Resources.Revision

  alias Oli.Delivery.Attempts.Core.{
    ResourceAccess,
    ResourceAttempt,
    ActivityAttempt
  }

  def has_submitted_attempts(%Section{id: section_id}) do
    query =
      ActivityAttempt
      |> join(:left, [aa], resource_attempt in ResourceAttempt,
        on: aa.resource_attempt_id == resource_attempt.id
      )
      |> join(:left, [_, resource_attempt], ra in ResourceAccess,
        on: resource_attempt.resource_access_id == ra.id
      )
      |> join(:inner, [_, _, ra], u in assoc(ra, :user))
      |> where(
        [aa, _resource_attempt, resource_access],
        resource_access.section_id == ^section_id and aa.lifecycle_state == :submitted
      )
      |> where([_aa, _resource_attempt, _resource_access, user], not is_synthetic(user))

    Repo.exists?(query)
  end

  @unfiltered %BrowseOptions{
    user_ids: [],
    activity_ids: [],
    page_ids: [],
    graded: nil,
    text_search: ""
  }

  @doc """
  Browsing-based query support for activity attempts that require manual grading.

  Rows are ordered by the requested sort key and then by attempt id in the same direction, so
  paging and the Previous/Next navigation see the same order for tied rows.
  """
  def browse_submitted_attempts(
        %Section{id: section_id},
        %Paging{limit: limit, offset: offset},
        %Sorting{} = sorting,
        %BrowseOptions{} = options
      ) do
    section_id
    |> submitted_attempts_query(options)
    |> order_by(^order_by_sorting(sorting))
    |> limit(^limit)
    |> offset(^offset)
    |> select_browse_fields()
    |> select_merge([aa], %{total_count: fragment("count(*) OVER()")})
    |> Repo.all()
  end

  @doc """
  Loads one attempt awaiting manual scoring, scoped to the section, with the same fields as the
  rows of `browse_submitted_attempts/4`. Returns `nil` when the attempt is not pending, belongs to
  another section, or does not exist.
  """
  def fetch_submitted_attempt(%Section{id: section_id}, attempt_id) do
    section_id
    |> submitted_attempts_query(@unfiltered)
    |> where([aa], aa.id == ^attempt_id)
    |> select_browse_fields()
    |> Repo.one()
  end

  defp select_browse_fields(query) do
    query
    |> select([aa, _, _, _, _, _], aa)
    |> select_merge(
      [aa, resource_attempt, resource_access, user, activity_revision, resource_revision],
      %{
        activity_type_id: activity_revision.activity_type_id,
        activity_title: activity_revision.title,
        page_title: resource_revision.title,
        page_id: resource_revision.resource_id,
        resource_attempt_number: resource_attempt.attempt_number,
        graded: resource_revision.graded,
        user: user,
        revision: activity_revision,
        resource_attempt_guid: resource_attempt.attempt_guid,
        resource_access_id: resource_access.id
      }
    )
  end

  @doc """
  Counts the attempts of the section that await manual scoring, applying the same filters as
  `browse_submitted_attempts/4`. Without options, counts the whole section.
  """
  def count_submitted_attempts(
        %Section{id: section_id},
        %BrowseOptions{} = options \\ @unfiltered
      ) do
    section_id
    |> submitted_attempts_query(options)
    |> select([aa], count(aa.id))
    |> Repo.one()
  end

  @doc """
  Returns the values the table filters can offer: one entry per student, activity resource and
  page resource with at least one attempt awaiting scoring in the section, each list sorted by
  id. Activity and page titles come from the most recently submitted pending attempt of that
  resource. The database returns one row per value, not one per pending attempt.
  """
  def filter_options(%Section{id: section_id}) do
    latest_first =
      section_id
      |> submitted_attempts_query(@unfiltered)
      |> order_by([aa], desc_nulls_last: aa.date_submitted, desc: aa.id)

    users =
      latest_first
      |> distinct([_aa, _ra, _rac, user], asc: user.id)
      |> select(
        [_aa, _ra, _rac, user],
        struct(user, [:id, :guest, :name, :given_name, :family_name])
      )
      |> Repo.all()

    activities =
      latest_first
      |> distinct([_aa, _ra, _rac, _u, activity_revision], asc: activity_revision.resource_id)
      |> select([_aa, _ra, _rac, _u, activity_revision], %{
        id: activity_revision.resource_id,
        title: activity_revision.title
      })
      |> Repo.all()

    pages =
      latest_first
      |> distinct([_aa, _ra, resource_access], asc: resource_access.resource_id)
      |> select([_aa, _ra, resource_access, _u, _ar, resource_revision], %{
        id: resource_access.resource_id,
        title: resource_revision.title
      })
      |> Repo.all()

    %{users: users, activities: activities, pages: pages}
  end

  @doc """
  Labels for filter values that no longer have pending submissions, looked up only inside the
  section: users enrolled in it, and resources of its publications. Ids that do not belong to
  the section are absent from the result.
  """
  def filter_value_labels(%Section{id: section_id, slug: slug}, %{
        user_ids: user_ids,
        activity_ids: activity_ids,
        page_ids: page_ids
      }) do
    users =
      case user_ids do
        [] ->
          %{}

        ids ->
          from(e in Enrollment,
            join: u in assoc(e, :user),
            where: e.section_id == ^section_id and u.id in ^ids,
            select: u
          )
          |> Repo.all()
          |> Map.new(&{&1.id, &1})
      end

    %{
      users: users,
      activities: resource_titles(slug, activity_ids),
      pages: resource_titles(slug, page_ids)
    }
  end

  defp resource_titles(_slug, []), do: %{}

  defp resource_titles(slug, ids) do
    slug
    |> DeliveryResolver.from_resource_id(ids)
    |> Enum.reject(&is_nil/1)
    |> Map.new(&{&1.resource_id, &1.title})
  end

  @doc """
  Returns the value of `field`'s sort key in a row of `browse_submitted_attempts/4`, captured as
  the navigation anchor for `submission_position/4`.
  """
  def sort_key_value(row, :user), do: row.user.family_name
  def sort_key_value(row, field), do: Map.fetch!(row, field)

  @doc """
  Locates the anchor attempt inside the filtered, sorted set of attempts awaiting scoring.

  The anchor is `%{id: id, key: value}` captured with `sort_key_value/2` when the attempt was
  opened. When the anchor is still in the set, its real row is used and `position` is its
  1-based index; when it left the set (scored, or excluded by the filters), a virtual row with
  the captured key takes its place, `position` is `nil` and the neighbours are the attempts
  around that place. `total` counts the eligible attempts only.
  """
  def submission_position(
        %Section{id: section_id},
        %Sorting{field: field, direction: direction},
        %BrowseOptions{} = options,
        %{id: anchor_id, key: anchor_key}
      ) do
    key = sort_key(field)

    eligible =
      section_id
      |> submitted_attempts_query(options)
      |> select([aa], %{id: aa.id, eligible: true})
      |> select_merge(^%{key: key})

    # Only asks whether the anchor is in the queue; the window query reads the whole queue.
    anchor_in_queue =
      section_id
      |> submitted_attempts_query(options)
      |> where([aa], aa.id == ^anchor_id)
      |> select([aa], aa.id)

    virtual_key = typed_anchor_key(anchor_key, sort_key_type(field))

    virtual =
      from(v in fragment("SELECT ?::bigint AS id", ^anchor_id),
        where: v.id not in subquery(anchor_in_queue),
        select: %{id: v.id, eligible: false}
      )
      |> select_merge(^%{key: virtual_key})

    union = union_all(eligible, ^virtual)

    windowed =
      case direction do
        :asc ->
          from(s in subquery(union),
            windows: [w: [order_by: [asc: s.key, asc: s.id]]],
            select: %{
              id: s.id,
              eligible: s.eligible,
              previous_id: s.id |> lag() |> over(:w),
              next_id: s.id |> lead() |> over(:w),
              position: s.id |> count() |> over(:w),
              total: fragment("count(*) FILTER (WHERE ?) OVER ()", s.eligible)
            }
          )

        :desc ->
          from(s in subquery(union),
            windows: [w: [order_by: [desc: s.key, desc: s.id]]],
            select: %{
              id: s.id,
              eligible: s.eligible,
              previous_id: s.id |> lag() |> over(:w),
              next_id: s.id |> lead() |> over(:w),
              position: s.id |> count() |> over(:w),
              total: fragment("count(*) FILTER (WHERE ?) OVER ()", s.eligible)
            }
          )
      end

    from(r in subquery(windowed), where: r.id == ^anchor_id)
    |> Repo.one()
    |> case do
      %{eligible: true} = row ->
        %{
          position: row.position,
          total: row.total,
          previous_id: row.previous_id,
          next_id: row.next_id,
          anchor_eligible?: true
        }

      %{eligible: false} = row ->
        %{
          position: nil,
          total: row.total,
          previous_id: row.previous_id,
          next_id: row.next_id,
          anchor_eligible?: false
        }
    end
  end

  defp typed_anchor_key(value, :string), do: dynamic(type(^value, :string))
  defp typed_anchor_key(value, :integer), do: dynamic(type(^value, :integer))
  defp typed_anchor_key(value, :boolean), do: dynamic(type(^value, :boolean))
  defp typed_anchor_key(value, :utc_datetime), do: dynamic(type(^value, :utc_datetime))

  defp sort_key_type(field) when field in [:user, :activity_title, :page_title], do: :string

  defp sort_key_type(field) when field in [:resource_attempt_number, :activity_type_id],
    do: :integer

  defp sort_key_type(:graded), do: :boolean
  defp sort_key_type(field), do: ActivityAttempt.__schema__(:type, field)

  defp submitted_attempts_query(section_id, %BrowseOptions{} = options) do
    filter_by_user =
      case options.user_ids do
        [] -> true
        ids -> dynamic([_aa, _ra, _rac, user, _ar, _rr], user.id in ^ids)
      end

    filter_by_graded =
      if is_nil(options.graded) do
        true
      else
        dynamic(
          [
            _aa,
            _resource_attempt,
            _resource_access,
            _user,
            _activity_revision,
            resource_revision
          ],
          resource_revision.graded == ^options.graded
        )
      end

    filter_by_activity =
      case options.activity_ids do
        [] ->
          true

        ids ->
          dynamic(
            [_aa, _ra, _rac, _u, activity_revision, _rr],
            activity_revision.resource_id in ^ids
          )
      end

    filter_by_page =
      case options.page_ids do
        [] ->
          true

        ids ->
          dynamic([_aa, _ra, resource_access, _u, _ar, _rr], resource_access.resource_id in ^ids)
      end

    filter_by_text =
      if options.text_search == "" or is_nil(options.text_search) do
        true
      else
        dynamic(
          [_aa, _resource_attempt, _resource_access, user, activity_revision, resource_revision],
          ilike(user.name, ^"%#{options.text_search}%") or
            ilike(user.email, ^"%#{options.text_search}%") or
            ilike(user.given_name, ^"%#{options.text_search}%") or
            ilike(user.family_name, ^"%#{options.text_search}%") or
            ilike(user.name, ^"#{options.text_search}") or
            ilike(user.email, ^"#{options.text_search}") or
            ilike(user.given_name, ^"#{options.text_search}") or
            ilike(user.family_name, ^"#{options.text_search}") or
            ilike(resource_revision.title, ^"%#{options.text_search}%") or
            ilike(activity_revision.title, ^"%#{options.text_search}%")
        )
      end

    ActivityAttempt
    |> join(:left, [aa], resource_attempt in ResourceAttempt,
      on: aa.resource_attempt_id == resource_attempt.id
    )
    |> join(:left, [_, resource_attempt], ra in ResourceAccess,
      on: resource_attempt.resource_access_id == ra.id
    )
    |> join(:left, [_, _, ra], a in assoc(ra, :user))
    |> join(:left, [aa, _, _, _], activity_revision in Revision,
      on: activity_revision.id == aa.revision_id
    )
    |> join(:left, [_, resource_attempt, _, _, _], resource_revision in Revision,
      on: resource_revision.id == resource_attempt.revision_id
    )
    |> where(^filter_by_user)
    |> where(^filter_by_activity)
    |> where(^filter_by_page)
    |> where(^filter_by_graded)
    |> where(^filter_by_text)
    |> where([_aa, _ra, _rac, user], not is_synthetic(user))
    |> where(
      [aa, _resource_attempt, resource_access, _u, _activity_revision, _resource_revision],
      resource_access.section_id == ^section_id and aa.lifecycle_state == :submitted
    )
  end

  defp order_by_sorting(%Sorting{field: field, direction: direction}) do
    [{direction, sort_key(field)}, {direction, dynamic([aa], aa.id)}]
  end

  defp sort_key(:activity_type_id),
    do: dynamic([_aa, _ra, _rac, _u, activity_revision, _rr], activity_revision.activity_type_id)

  defp sort_key(:activity_title),
    do: dynamic([_aa, _ra, _rac, _u, activity_revision, _rr], activity_revision.title)

  defp sort_key(:page_title),
    do: dynamic([_aa, _ra, _rac, _u, _ar, resource_revision], resource_revision.title)

  defp sort_key(:resource_attempt_number),
    do: dynamic([_aa, resource_attempt, _rac, _u, _ar, _rr], resource_attempt.attempt_number)

  defp sort_key(:graded),
    do: dynamic([_aa, _ra, _rac, _u, _ar, resource_revision], resource_revision.graded)

  defp sort_key(:user), do: dynamic([_aa, _ra, _rac, user, _ar, _rr], user.family_name)

  defp sort_key(field), do: dynamic([aa], field(aa, ^field))

  @doc """
  Keeps the part attempts manual scoring works on: an adaptive activity keeps only the parts
  `AdaptiveParts.manual_gradeable_part_ids/1` allows; any other activity keeps every part.
  """
  def filter_part_attempts_for_manual_grading(
        part_attempts,
        %{activity_type_id: activity_type_id, revision: revision}
      ) do
    if AdaptiveParts.adaptive_activity?(%{activity_type_id: activity_type_id}) do
      allowed_part_ids = AdaptiveParts.manual_gradeable_part_ids(revision.content)
      Enum.filter(part_attempts, &MapSet.member?(allowed_part_ids, &1.part_id))
    else
      part_attempts
    end
  end
end
