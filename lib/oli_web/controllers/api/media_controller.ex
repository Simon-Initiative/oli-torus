defmodule OliWeb.Api.MediaController do
  @moduledoc tags: ["Media Library Service"]

  @moduledoc """
  The media library service allows operations on a project by project
  basis to create (upload) and access media items.
  """

  alias OpenApiSpex.Schema

  alias Oli.Authoring.MediaLibrary.{Curriculum, MediaItem, ItemOptions}
  alias Oli.Authoring.MediaLibrary
  import OliWeb.ProjectPlugs

  use OliWeb, :controller
  use OpenApiSpex.Controller

  plug(:fetch_project_api when action in [:curriculum, :curriculum_items])
  plug(:authorize_project_api when action in [:curriculum, :curriculum_items])

  defmodule MediaItemUpload do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Media Item Upload",
      description: "An uploaded media item",
      type: :object,
      properties: %{
        file: %Schema{type: :string, description: "Base 64 encoded content of the file"},
        name: %Schema{type: :string, description: "The file name"}
      },
      required: [:file, :name],
      example: %{
        "file" => "QSBob2xsb3cgdm9pY2Ugc2F5cyBQbHVnaCE=",
        "name" => "untitled.jpg"
      }
    })
  end

  defmodule MediaItemsDelete do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Media Items Delete",
      description: "Deleted media items",
      type: :object,
      properties: %{
        mediaItemIds: %Schema{type: :list, description: "The media items ids"}
      },
      required: [:mediaItemIds],
      example: %{
        "mediaItemIds" => [1, 2, 3]
      }
    })
  end

  defmodule MediaItemsDeleteResponse do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Media Items Delete Response",
      description: "Deleted media items response",
      type: :object,
      properties: %{
        type: %Schema{type: :string, description: "Success"},
        count: %Schema{type: :integer, description: "Count of media deleted"}
      },
      required: [:result],
      example: %{
        "result" => "success"
      }
    })
  end

  defmodule MediaItemUploadResponse do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Media Item Upload Response",
      description: "An uploaded media item response",
      type: :object,
      properties: %{
        url: %Schema{type: :string, description: "The URL of the item in the media library"},
        duplicate: %Schema{type: :boolean, description: "Was this a duplicate file?"},
        filename: %Schema{
          type: :string,
          description: "Name of the file (may differ from requested if there was a duplicate)"
        }
      },
      required: [:file, :name],
      example: %{
        "url" => "https://torus-media.s3-amazon.com/asdfljk/test.png"
      }
    })
  end

  defmodule MediaItemPageSchema do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Media Item Page",
      description: "A page of items in the media library",
      type: :object,
      properties: %{
        offset: %Schema{type: :integer, description: "The offset setting applied"},
        limit: %Schema{type: :integer, description: "The limit setting applied"},
        order: %Schema{type: :string, description: "The sort order direction applied"},
        orderBy: %Schema{type: :string, description: "The sort order field applied"},
        numResults: %Schema{type: :integer, description: "Number of results in this page"},
        totalResults: %Schema{
          type: :integer,
          description: "Total number of results across all pages"
        },
        results: %Schema{type: :list, description: "Array of media item results"}
      },
      required: [],
      example: %{
        "offset" => 60,
        "limit" => 40,
        "order" => "asc",
        "orderBy" => "fileName",
        "numResults" => 40,
        "totalResults" => 200,
        "results" => [
          %{
            "url" => "https://torus-media.amazon-s3.com/asdloi/untitled.png",
            "dateCreated" => 1_503_368_342,
            "dateUpdated" => 1_606_768_149,
            "guid" => "b89c2272-725c-4cca-bc71-8f37dfe6dbec",
            "fileName" => "untitled.png",
            "mimeType" => "image/png",
            "fileSize" => 129_342
          }
        ]
      }
    })
  end

  defmodule CurriculumSchema do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Media Curriculum",
      type: :object,
      required: [:containers],
      properties: %{
        containers: %Schema{
          type: :array,
          items: %Schema{
            type: :object,
            required: [:id, :label, :level],
            properties: %{
              id: %Schema{type: :integer, format: :int64},
              label: %Schema{type: :string},
              level: %Schema{type: :integer, enum: [1, 2]}
            }
          }
        }
      }
    })
  end

  defmodule CurriculumItemsSchema do
    require OpenApiSpex

    OpenApiSpex.schema(%{
      title: "Curriculum Media Items",
      type: :object,
      required: [:items],
      properties: %{
        items: %Schema{
          type: :array,
          items: %Schema{
            type: :object,
            required: [
              :rev,
              :dateCreated,
              :dateUpdated,
              :guid,
              :url,
              :fileName,
              :mimeType,
              :fileSize
            ],
            properties: %{
              rev: %Schema{type: :integer},
              dateCreated: %Schema{type: :string, format: :"date-time"},
              dateUpdated: %Schema{type: :string, format: :"date-time"},
              guid: %Schema{type: :string},
              url: %Schema{type: :string},
              fileName: %Schema{type: :string},
              mimeType: %Schema{type: :string},
              fileSize: %Schema{type: :integer}
            }
          }
        }
      }
    })
  end

  @doc """
  List a page of media items from the media library.
  """
  @doc parameters: [
         offset: [
           in: :query,
           schema: %OpenApiSpex.Schema{type: :integer},
           required: false,
           description: "Index offset into the results"
         ],
         limit: [
           in: :query,
           schema: %OpenApiSpex.Schema{type: :integer},
           required: false,
           description: "Limit of the number of results"
         ],
         mime_filter: [
           in: :query,
           schema: %OpenApiSpex.Schema{type: :string},
           required: false,
           description: "Mime filter to apply"
         ],
         url_filter: [
           in: :query,
           schema: %OpenApiSpex.Schema{type: :string},
           required: false,
           description: "URL filter to apply"
         ],
         search_text: [
           in: :query,
           schema: %OpenApiSpex.Schema{type: :string},
           required: false,
           description: "Search text to apply"
         ],
         order: [
           in: :query,
           schema: %OpenApiSpex.Schema{type: :string},
           required: false,
           description: "Sort order to apply, asc or desc"
         ],
         order_field: [
           in: :query,
           schema: %OpenApiSpex.Schema{type: :string},
           required: false,
           description: "Sort field"
         ]
       ],
       responses: %{
         200 =>
           {"Media Item Page", "application/json", OliWeb.Api.MediaController.MediaItemPageSchema}
       }
  def index(conn, %{"project" => project_slug} = params) do
    options = ItemOptions.from_client_options(params)

    case MediaLibrary.items(project_slug, options) do
      {:ok, {items, count}} -> json(conn, to_paginated_response(options, items, count))
    end
  end

  @doc """
  Lists the current draft Units and Modules available in the media picker.
  """
  @doc parameters: [
         project: [in: :path, schema: %Schema{type: :string}, required: true]
       ],
       responses: %{
         200 => {"Draft curriculum", "application/json", CurriculumSchema},
         403 => "Project access denied",
         404 => "Project not found"
       }
  def curriculum(conn, _params) do
    json(conn, %{containers: Curriculum.options(conn.assigns.project)})
  end

  @doc """
  Lists all project library items referenced in a selectable container's saved draft pages.
  """
  @doc parameters: [
         project: [in: :path, schema: %Schema{type: :string}, required: true],
         container_id: [
           in: :path,
           schema: %Schema{type: :integer, format: :int64},
           required: true
         ]
       ],
       responses: %{
         200 => {"Matched media", "application/json", CurriculumItemsSchema},
         403 => "Project access denied",
         404 => "Project or container not found",
         503 => "Media lookup unavailable"
       }
  def curriculum_items(conn, %{"container_id" => container_id}) do
    with {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 <- Integer.parse(container_id),
         {:ok, items} <- Curriculum.items(conn.assigns.project, id) do
      json(conn, %{items: Enum.map(items, &to_client_media_item/1)})
    else
      {:error, :unavailable} ->
        conn |> put_status(:service_unavailable) |> json(%{message: "Could not load media"})

      _ ->
        conn |> put_status(:not_found) |> json(%{message: "Curriculum container not found"})
    end
  end

  # changing this structure requires updating the definition
  # of PaginatedResponse type in the client codebase
  defp to_paginated_response(options, items, total) do
    %{
      type: "success",
      offset: options.offset,
      limit: options.limit,
      order: options.order,
      orderBy: options.order_field,
      numResults: length(items),
      totalResults: total,
      results: Enum.map(items, fn i -> to_client_media_item(i) end)
    }
  end

  defp to_client_media_item(%MediaItem{} = item) do
    %{
      rev: 1,
      dateCreated: item.inserted_at,
      dateUpdated: item.updated_at,
      guid: Integer.to_string(item.id),
      url: item.url,
      fileName: item.file_name,
      mimeType: item.mime_type,
      fileSize: item.file_size
    }
  end

  @doc """
  Create a new media library entry by uploading the encoded media file to an Amazon S3 storage bucket.
  """
  @doc parameters: [
         project: [
           in: :url,
           schema: %OpenApiSpex.Schema{type: :string},
           required: true,
           description: "The project id"
         ]
       ],
       request_body:
         {"Request body to add a media library item", "application/json",
          OliWeb.Api.MediaController.MediaItemUpload, required: true},
       responses: %{
         200 =>
           {"Media Item Upload Response", "application/json",
            OliWeb.Api.MediaController.MediaItemUploadResponse}
       }
  def create(conn, %{"project" => project_slug, "file" => file, "name" => name}) do
    case Base.decode64(file) do
      {:ok, contents} ->
        case MediaLibrary.add(project_slug, name, contents) do
          {:ok, %MediaItem{} = item} ->
            json(conn, %{type: "success", url: item.url, duplicate: false, filename: name})

          {:duplicate, %MediaItem{} = item} ->
            json(conn, %{
              type: "success",
              url: item.url,
              duplicate: true,
              filename: item.file_name
            })

          {:error, error} ->
            {_id, err_msg} = Oli.Utils.log_error("failed to add media", error)
            error(conn, 400, err_msg)
        end

      _ ->
        error(conn, 400, "invalid encoded file")
    end
  end

  @doc """
  Mark a list of media items as deleted.
  """
  @doc parameters: [
         project: [
           in: :url,
           schema: %OpenApiSpex.Schema{type: :string},
           required: true,
           description: "The project id"
         ]
       ],
       request_body:
         {"Request body to delete a list of media items", "application/json",
          OliWeb.Api.MediaController.MediaItemsDelete, required: true},
       responses: %{
         200 =>
           {"Media Items Delete Response", "application/json",
            OliWeb.Api.MediaController.MediaItemsDeleteResponse}
       }
  def delete(conn, %{"project" => project_slug, "mediaItemIds" => media_item_ids}) do
    context = Oli.Auditing.Context.for_actor(conn.assigns[:current_author], source: :api)

    case Oli.Authoring.Audited.delete_media(context, project_slug, media_item_ids) do
      {:ok, count} ->
        json(conn, %{type: "success", count: count})

      {:error, err_msg} ->
        error(conn, 400, err_msg)
    end
  end

  defp error(conn, code, reason) do
    conn
    |> send_resp(code, prettify_error(reason))
    |> halt()
  end

  # Match on MediaLibrary.add error reasons
  defp prettify_error(reason) do
    case reason do
      {:file_exists} ->
        "A file with that name already exists. Please rename your file or use the existing file."

      {:persistence} ->
        "The file could not be uploaded. Please try again or contact support."

      {:not_found} ->
        "The project you are trying to upload to could not be found."

      %Ecto.Changeset{} = _changeset ->
        "The file metadata could not be read. Please make sure the file is valid or contact support."

      _ ->
        "An unexpected error has occurred. Please try again or contact support."
    end
  end
end
