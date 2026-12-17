defmodule OliWeb.Api.MediaControllerTest do
  use OliWeb.ConnCase

  import Oli.Factory

  alias Oli.Authoring.MediaLibrary
  alias Oli.Branding.CustomLabels
  alias Oli.Resources
  alias Oli.Resources.ResourceType

  setup :author_conn

  setup %{author: author} do
    project = insert(:project, authors: [author], customizations: %CustomLabels{unit: "Topic"})
    root = insert(:resource)

    draft = insert(:publication, project: project, published: nil, root_resource_id: root.id)

    published =
      insert(:publication,
        project: project,
        published: DateTime.utc_now() |> DateTime.truncate(:second),
        root_resource_id: root.id
      )

    activity = revision(draft, :activity, %{content: %{"model" => [image("activity.png")]}})

    page =
      revision(draft, :page, %{
        activity_refs: [activity.resource_id],
        content: %{
          "model" => [
            %{"type" => "activity-reference", "activity_id" => activity.resource_id},
            %{
              "type" => "group",
              "children" => [
                image("draft.png"),
                %{"type" => "img_inline", "src" => "draft.png"},
                %{"type" => "img"},
                %{"type" => "audio", "src" => "audio.mp3"},
                %{"type" => "pronunciation", "src" => "pronunciation.mp3"},
                %{
                  "type" => "video",
                  "src" => [%{"url" => "video.mp4"}, %{"url" => "video.webm"}],
                  "poster" => "poster.png",
                  "captions" => [%{"src" => "captions.vtt"}]
                },
                %{"type" => "video", "src" => "legacy.mp4"},
                %{"type" => "a", "href" => "handout.pdf"},
                %{"type" => "iframe", "srcType" => "url", "src" => "embed.html"},
                %{"type" => "dialog", "speakers" => [%{"image" => "portrait.png"}]},
                %{"type" => "tc", "audioSrc" => "conjugation.mp3"},
                %{"type" => "popup", "audioSrc" => "popup.mp3"},
                image("archived.png"),
                image("https://example.org/external.png")
              ]
            }
          ]
        }
      })

    revision(published, :page, %{
      resource: page.resource,
      content: %{"model" => [image("published.png")]}
    })

    deleted_page =
      revision(draft, :page, %{deleted: true, content: %{"model" => [image("deleted.png")]}})

    section = container(draft, "Section", [page, deleted_page])
    module = container(draft, "Draft Module", [section])
    unit = container(draft, "Draft Unit", [module])
    sibling_page = revision(draft, :page, %{content: %{"model" => [image("sibling.png")]}})
    empty_module = container(draft, "Empty Module", [])
    sibling_unit = container(draft, "Sibling", [sibling_page, empty_module])
    container(draft, "Root", [sibling_unit, unit], %{resource: root})

    revision(published, :container, %{resource: root, children: [unit.resource_id]})

    revision(published, :container, %{
      resource: unit.resource,
      title: "Published Unit",
      children: [page.resource_id]
    })

    expected_files =
      ~w(audio.mp3 captions.vtt conjugation.mp3 draft.png embed.html handout.pdf legacy.mp4 popup.mp3 portrait.png poster.png pronunciation.mp3 video.mp4 video.webm)

    Enum.each(
      expected_files ++ ~w(activity.png deleted.png published.png sibling.png),
      &media(project, &1)
    )

    media(project, "archived.png", true)
    media(insert(:project), "draft.png")

    %{
      project: project,
      path: "/api/v1/media/project/#{project.slug}/curriculum",
      unit: unit,
      module: module,
      section: section,
      sibling_unit: sibling_unit,
      sibling_page: sibling_page,
      empty_module: empty_module,
      expected_files: expected_files
    }
  end

  test "lists ordered draft units and modules with customized and default labels", ctx do
    %{
      conn: conn,
      path: path,
      unit: unit,
      module: module,
      sibling_unit: sibling,
      empty_module: empty
    } = ctx

    assert json_response(get(conn, path), 200) == %{
             "containers" => [
               %{"id" => sibling.resource_id, "level" => 1, "label" => "Topic 1 · Sibling"},
               %{"id" => empty.resource_id, "level" => 2, "label" => "Module 1 · Empty Module"},
               %{"id" => unit.resource_id, "level" => 1, "label" => "Topic 2 · Draft Unit"},
               %{"id" => module.resource_id, "level" => 2, "label" => "Module 2 · Draft Module"}
             ]
           }
  end

  test "returns distinct library items from saved descendant pages and excludes activity media",
       ctx do
    %{conn: conn, path: path, unit: unit, module: module, expected_files: expected_files} = ctx

    for scope <- [unit, module] do
      assert %{"items" => items} = json_response(get(conn, "#{path}/#{scope.resource_id}"), 200)
      assert items |> Enum.map(& &1["fileName"]) |> Enum.sort() == expected_files
    end
  end

  test "reflects page moves in the draft without publishing", ctx do
    %{
      conn: conn,
      author: author,
      path: path,
      unit: unit,
      section: section,
      sibling_unit: sibling,
      sibling_page: page,
      expected_files: files
    } = ctx

    moved_children = [page.resource_id | section.children]

    {:ok, _section} =
      Resources.update_revision(section, %{children: moved_children, author_id: author.id})

    {:ok, _sibling} =
      Resources.update_revision(sibling, %{
        children: sibling.children -- [page.resource_id],
        author_id: author.id
      })

    assert %{"items" => items} = json_response(get(conn, "#{path}/#{unit.resource_id}"), 200)

    assert items |> Enum.map(& &1["fileName"]) |> Enum.sort() ==
             Enum.sort(["sibling.png" | files])

    assert %{"items" => []} = json_response(get(conn, "#{path}/#{sibling.resource_id}"), 200)
  end

  test "distinguishes empty scopes from invalid, deeper, and unauthorized scopes", ctx do
    %{conn: conn, path: path, empty_module: empty, section: section, unit: unit} = ctx
    private_project = insert(:project)
    private_path = "/api/v1/media/project/#{private_project.slug}/curriculum"

    assert %{"items" => []} = json_response(get(conn, "#{path}/#{empty.resource_id}"), 200)
    assert response(get(conn, "#{path}/#{section.resource_id}"), 404)
    assert response(get(conn, "#{path}/abc"), 404)
    assert response(get(conn, "#{path}/9223372036854775808"), 404)
    assert response(get(conn, private_path), 403)
    assert response(get(conn, "#{private_path}/#{unit.resource_id}"), 403)
  end

  test "deleting media items records each deleted item for the author", ctx do
    %{conn: conn, author: author, project: project} = ctx

    {:ok, item} =
      MediaLibrary.create_media_item(%{
        project_id: project.id,
        url: "https://example.com/photo.png",
        file_name: "photo.png",
        mime_type: "image/png",
        file_size: 10,
        md5_hash: "photo-hash",
        deleted: false
      })

    conn =
      post(conn, "/api/v1/media/project/#{project.slug}/delete", %{"mediaItemIds" => [item.id]})

    assert %{"type" => "success", "count" => 1} = json_response(conn, 200)

    event =
      assert_audited(:media_deleted, project_id: project.id, actor: author, source: :api)

    assert event.entity_id == to_string(item.id)
    assert event.details == %{"file_name" => "photo.png", "mime_type" => "image/png"}
  end

  defp image(src), do: %{"type" => "img", "src" => src}

  defp container(publication, title, children, attrs \\ %{}) do
    revision(
      publication,
      :container,
      Map.merge(%{title: title, children: Enum.map(children, & &1.resource_id)}, attrs)
    )
  end

  defp revision(publication, kind, attrs) do
    type_id = kind |> Atom.to_string() |> ResourceType.get_id_by_type()
    revision = insert(:revision, Map.merge(%{resource_type_id: type_id, deleted: false}, attrs))

    insert(:published_resource,
      publication: publication,
      resource: revision.resource,
      revision: revision
    )

    revision
  end

  defp media(project, url, deleted \\ false) do
    {:ok, _item} =
      MediaLibrary.create_media_item(%{
        project_id: project.id,
        url: url,
        file_name: url,
        mime_type: MIME.from_path(url),
        file_size: 100,
        md5_hash: url,
        deleted: deleted
      })
  end
end
