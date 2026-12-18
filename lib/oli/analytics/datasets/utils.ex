defmodule Oli.Analytics.Datasets.Utils do
  alias Oli.Repo
  import Ecto.Query
  alias Lti_1p3.Roles.ContextRoles

  @student_role ContextRoles.get_role(:context_learner).id

  @doc """
  Determines the chunk size for a dataset job based on the fields that are excluded from the dataset.
  The rationale here is that we can choose larger chunk sizes when certain, large content fields are
  excluded from the dataset, as the total size of the chunk will be smaller.
  """
  def determine_chunk_size(excluded_fields) do
    excluded_set = MapSet.new(excluded_fields)

    # Count the number of "large content" fields that are included
    large_content_included_count =
      Enum.filter([:response, :feedback, :hints], fn field ->
        !MapSet.member?(excluded_set, field)
      end)
      |> Enum.count()

    # Set the chunk size based on the number of large content fields included
    # which attempts to balace the total size of a chunk across all dataset jobs
    case large_content_included_count do
      0 -> 50_000
      1 -> 25_000
      2 -> 15_000
      3 -> 10_000
    end
  end

  @doc """
  Selects the dataset's learner cohort and always applies current research exclusions.
  By default this includes historical participation with a retained learner role.
  An explicit timestamp selects active learners with recorded role evidence at that time.
  Unrecorded periods before lifecycle tracking are excluded from an as-of cohort.
  """
  def determine_ignored_student_ids(section_ids, as_of \\ nil) do
    all = from e in Oli.Delivery.Sections.Enrollment, where: e.section_id in ^section_ids

    eligible =
      from e in all,
        as: :enrollment,
        join: u in assoc(e, :user),
        where: not u.research_opt_out or is_nil(u.research_opt_out)

    learners =
      case as_of do
        nil ->
          from e in eligible,
            join: role in assoc(e, :context_roles),
            where: role.id == ^@student_role

        %DateTime{} = time ->
          latest =
            from t in "enrollment_transitions",
              where: t.enrollment_id == parent_as(:enrollment).id and t.inserted_at <= ^time,
              order_by: [desc: t.inserted_at, desc: t.id],
              limit: 1,
              select: %{facts: t.after}

          from e in eligible,
            inner_lateral_join: t in subquery(latest),
            on: true,
            where:
              fragment(
                "? @> ?",
                t.facts,
                type(^%{"status" => "enrolled", "roles" => [@student_role]}, :map)
              )
      end

    # Each enrollment is unique to a section and user. The EMR job accepts only a
    # global exclusion list, so a disallowed enrollment must veto that user.
    excluded =
      from e in all,
        where: e.id not in subquery(from l in learners, select: l.id),
        distinct: true,
        select: e.user_id

    Repo.all(excluded)
  end

  def context_sql(section_ids, include_users? \\ true) do
    section_ids = Enum.join(section_ids, ", ")

    users_fragment =
      if include_users? do
        """
           'users', (
                SELECT jsonb_object_agg(subquery.id::text, jsonb_build_object(
                          'email', subquery.email
                        ))
                FROM (
                      SELECT DISTINCT ON (u.id) u.id, u.email
                      FROM users u
                      JOIN enrollments e ON e.user_id = u.id
                      WHERE e.section_id in (#{section_ids}) AND NOT (u.id = ANY($5::bigint[]))
                ) AS subquery
           ),
        """
      else
        ""
      end

    """
    SELECT jsonb_build_object(
           #{users_fragment}
           'dataset_name', (SELECT slug FROM projects WHERE id = $1) || '-' || substring(md5(random()::text) from 1 for 10),
           'sections', (
               SELECT jsonb_object_agg(s.id::text, jsonb_build_object(
                          'title', s.title,
                          'slug', s.slug
                      ))
               FROM sections s
               WHERE s.id in (#{section_ids})
           ),
           'skill_titles', (
               SELECT jsonb_object_agg(r.resource_id::text, r.title)
               FROM published_resources pr
               JOIN publications pub ON pub.id = pr.publication_id
               JOIN projects p ON p.id = pub.project_id
               JOIN revisions r ON r.id = pr.revision_id
               WHERE p.id = $2 AND pub.published IS NULL AND r.resource_type_id = 4
           ),
           'hierarchy', (
               SELECT jsonb_object_agg(r.resource_id::text, jsonb_build_object(
                          'title', r.title,
                          'graded', r.graded,
                          'children', r.children
                      ))
               FROM published_resources pr
               JOIN publications pub ON pub.id = pr.publication_id
               JOIN projects p ON p.id = pub.project_id
               JOIN revisions r ON r.id = pr.revision_id
               WHERE p.id = $3 AND pub.published IS NULL AND (r.resource_type_id = 1 OR r.resource_type_id = 2)
           ),
           'activities', (
               SELECT jsonb_object_agg(r.resource_id::text, jsonb_build_object(
                          'choices', r.content->'choices',
                          'items', r.content->'items',
                          'stem', r.content->'stem',
                          'type', a.slug,
                          'parts', (
                              SELECT jsonb_agg(
                                         jsonb_build_object(
                                             'id', part->>'id',
                                             'hints', part->'hints'
                                         )
                                     )
                              FROM jsonb_array_elements(r.content->'authoring'->'parts') AS part
                          )
                      ))
               FROM published_resources pr
               JOIN publications pub ON pub.id = pr.publication_id
               JOIN projects p ON p.id = pub.project_id
               JOIN revisions r ON r.id = pr.revision_id
               JOIN activity_registrations a ON a.id = r.activity_type_id
               WHERE p.id = $4 AND pub.published IS NULL AND r.resource_type_id = 3
           )
       ) AS result;
    """
  end
end
