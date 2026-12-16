defmodule Oli.Authoring.MediaLibrary.Curriculum do
  @moduledoc """
  Lists selectable curriculum containers and finds library items used in their saved draft pages.
  """

  alias Oli.Authoring.Course.Project
  alias Oli.Authoring.MediaLibrary.MediaItem
  alias Oli.Branding.CustomLabels
  alias Oli.Publishing.AuthoringResolver
  alias Oli.Repo
  alias Oli.Resources.{Numbering, ResourceType}

  @container_type ResourceType.id_for_container()
  @page_type ResourceType.id_for_page()
  @lookup_timeout_ms 10_000

  @doc """
  Returns Units and Modules in draft curriculum order with their authoring labels and numbers.
  """
  def options(%Project{} = project) do
    case AuthoringResolver.curriculum_outline(project) do
      %{children: children} ->
        Enum.flat_map(children, &unit_options/1)

      nil ->
        []
    end
  end

  defp unit_options(unit) do
    case container_option(unit) do
      [] -> []
      option -> option ++ Enum.flat_map(unit.children, &container_option/1)
    end
  end

  defp container_option(%{
         resource_id: id,
         numbering: numbering,
         revision: %{resource_type_id: @container_type, deleted: false, title: title}
       }) do
    default = Numbering.container_type_label(%{numbering | labels: CustomLabels.default_map()})
    label = Numbering.container_type_label(numbering)
    label = if label in [nil, ""], do: default, else: label

    [%{id: id, level: numbering.level, label: "#{label} #{numbering.index} · #{title}"}]
  end

  defp container_option(_node), do: []

  # Each matched node is visited once. Optional fields are extracted from that node below.
  @media_nodes """
  strict $.** ? (exists(@.type) && (
    @.type == "img" || @.type == "img_inline" || @.type == "audio" ||
    @.type == "pronunciation" || @.type == "video" || @.type == "dialog" ||
    @.type == "tc" || @.type == "popup" || @.type == "a" || @.type == "iframe"
  ))
  """

  # Keep the working tree narrow. Pull page JSON only after walking the selected subtree.
  # A left join distinguishes a valid empty scope from an invalid container ID in one snapshot.
  @items_query """
  WITH RECURSIVE publication AS (
    SELECT id, root_resource_id FROM publications
    WHERE project_id = $1 AND published IS NULL
  ),
  working AS NOT MATERIALIZED (
    SELECT mapping.resource_id, revision.id AS revision_id, revision.children, revision.resource_type_id
    FROM publication
    JOIN published_resources mapping ON mapping.publication_id = publication.id
    JOIN revisions revision ON revision.id = mapping.revision_id AND revision.deleted IS FALSE
    WHERE revision.resource_type_id IN ($3, $4) AND revision.resource_scope = 'project'
  ),
  units AS (
    SELECT unit.resource_id, unit.children
    FROM publication
    JOIN working root ON root.resource_id = publication.root_resource_id AND root.resource_type_id = $3
    JOIN working unit ON unit.resource_id = ANY(root.children) AND unit.resource_type_id = $3
  ),
  selected AS (
    SELECT resource_id FROM units WHERE resource_id = $2
    UNION
    SELECT module.resource_id FROM units
    JOIN working module ON module.resource_id = ANY(units.children) AND module.resource_type_id = $3
    WHERE module.resource_id = $2
  ),
  subtree AS (
    SELECT resource_id FROM selected
    UNION
    SELECT child.resource_id FROM subtree
    JOIN working parent ON parent.resource_id = subtree.resource_id AND parent.resource_type_id = $3
    JOIN working child ON child.resource_id = ANY(parent.children)
  ),
  urls AS (
    SELECT DISTINCT url.value #>> '{}' AS value
    FROM subtree
    JOIN working page ON page.resource_id = subtree.resource_id AND page.resource_type_id = $4
    JOIN revisions revision ON revision.id = page.revision_id
    CROSS JOIN LATERAL jsonb_path_query(revision.content, $5::text::jsonpath) AS node(value)
    CROSS JOIN LATERAL jsonb_array_elements(
      CASE node.value->>'type'
        WHEN 'video' THEN
          jsonb_build_array(node.value->'poster') ||
          jsonb_path_query_array(node.value, '$.captions[*].src') ||
          CASE jsonb_typeof(node.value->'src')
            WHEN 'string' THEN jsonb_build_array(node.value->'src')
            ELSE jsonb_path_query_array(node.value, '$.src[*].url')
          END
        WHEN 'dialog' THEN jsonb_path_query_array(node.value, '$.speakers[*].image')
        WHEN 'tc' THEN jsonb_build_array(node.value->'audioSrc')
        WHEN 'popup' THEN jsonb_build_array(node.value->'audioSrc')
        WHEN 'a' THEN jsonb_build_array(node.value->'href')
        ELSE jsonb_build_array(node.value->'src')
      END
    ) AS url(value)
    WHERE jsonb_typeof(url.value) = 'string' AND url.value #>> '{}' <> ''
  )
  SELECT media.id, media.url, media.file_name, media.mime_type, media.file_size,
         media.inserted_at, media.updated_at
  FROM selected
  LEFT JOIN (
    SELECT item.* FROM urls
    JOIN media_items item ON md5(item.url) = md5(urls.value) AND item.url = urls.value
      AND item.project_id = $1 AND item.deleted IS FALSE
  ) media ON TRUE
  """

  @doc """
  Returns the live project media items referenced by saved pages in a selectable container.
  Returns `{:error, :not_found}` when the container is outside the project's selectable draft tree.
  Returns `{:error, :unavailable}` when the lookup cannot complete within its database budget.
  """
  def items(%Project{id: project_id}, container_id) do
    params = [project_id, container_id, @container_type, @page_type, @media_nodes]

    case Repo.query(@items_query, params, timeout: @lookup_timeout_ms) do
      {:ok, %{rows: []}} ->
        {:error, :not_found}

      {:ok, %{rows: [[nil | _]]}} ->
        {:ok, []}

      {:ok, %{columns: columns, rows: rows}} ->
        {:ok, Enum.map(rows, &Repo.load(MediaItem, {columns, &1}))}

      {:error, _error} ->
        {:error, :unavailable}
    end
  end
end
