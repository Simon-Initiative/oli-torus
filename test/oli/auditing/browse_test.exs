defmodule Oli.Auditing.BrowseTest do
  @moduledoc """
  The Audit Log list and search queries. Rows are inserted in 2027, after anything the
  factories record, and every query is bounded to that year unless a test sets its own dates.
  """

  use Oli.DataCase

  import Oli.Factory

  alias Oli.Auditing
  alias Oli.Auditing.{BrowseOptions, Context, EventExamples, LogEvent}
  alias Oli.Auditing.Browse.{Display, TextQuery}
  alias Oli.Delivery.Depot
  alias Oli.Delivery.Sections.{SectionResource, SectionResourceDepot}
  alias Oli.Repo.Paging
  alias Oli.Resources.ResourceType

  @page %Paging{offset: 0, limit: 25}
  @scope_fields [
    :user_id,
    :author_id,
    :affected_user_id,
    :affected_author_id,
    :project_id,
    :section_id,
    :resource_id,
    :entity_type,
    :entity_id,
    :entity_snapshot,
    :refs
  ]

  describe "TextQuery" do
    test "keeps prefix search, emails, and slugs" do
      assert TextQuery.parse("Jane  jane@School.edu") == {:ok, "jane:* & jane@school.edu:*"}
      assert TextQuery.parse("intro-bio_2027") == {:ok, "intro-bio_2027:*"}
      assert TextQuery.parse("   ") == :empty
      assert TextQuery.parse(nil) == :empty
    end

    test "splits words on the punctuation PostgreSQL splits on" do
      assert TextQuery.tokens("O'Brien jane+test@school.edu Bio/Chem") ==
               ["o", "brien", "jane", "test@school.edu", "bio", "chem"]
    end

    test "keeps at most 8 tokens of the first 200 characters" do
      assert TextQuery.tokens(Enum.map_join(1..20, " ", &"t#{&1}")) ==
               Enum.map(1..8, &"t#{&1}")

      assert TextQuery.tokens(String.duplicate("a", 300)) == [String.duplicate("a", 200)]
    end

    test "hostile input never makes PostgreSQL raise" do
      for input <- [
            "foo(",
            "a <-> b",
            "!!!",
            "'quoted' \"double\"",
            "a & | ! b",
            "x:* y:A",
            "back\\slash",
            "😀 émile",
            "---",
            "a:*:*",
            "(a | b) & !c"
          ] do
        assert is_list(Auditing.browse_events(options(text_search: input), @page)),
               "raised for #{inspect(input)}"
      end
    end
  end

  describe "browse_events/2 filters" do
    test "orders by time, then by ID, in either direction" do
      at = ~U[2027-03-01 10:00:00.000000Z]
      [a, b] = insert_rows([[inserted_at: at], [inserted_at: at]])
      c = insert_row(inserted_at: ~U[2027-03-02 10:00:00.000000Z])

      assert ids(options(), @page) == [c.id, b.id, a.id]
      assert ids(options(direction: :asc), @page) == [a.id, b.id, c.id]
    end

    test "pages with offset and limit" do
      rows = for day <- 1..5, do: insert_row(inserted_at: at_day(day))
      newest_first = rows |> Enum.reverse() |> Enum.map(& &1.id)

      assert ids(options(), %Paging{offset: 1, limit: 2}) == Enum.slice(newest_first, 1, 2)
    end

    test "filters by family and by event" do
      published = insert_row(event_type: :project_published)
      deleted = insert_row(event_type: :user_deleted)

      assert ids(options(families: [:account]), @page) == [deleted.id]
      assert ids(options(event_type: :project_published), @page) == [published.id]

      assert ids(options(families: [:account, :project]), @page) == [deleted.id, published.id]
      assert ids(options(families: [:account], event_type: :user_deleted), @page) == [deleted.id]
      assert ids(options(families: [:account], event_type: :project_published), @page) == []
    end

    test "filters by actor type, actor, and affected account" do
      by_user = insert_row(user_id: 701, affected_user_id: 702)
      by_author = insert_row(author_id: 801, affected_author_id: 802)

      assert ids(options(actor_type: :user), @page) == [by_user.id]
      assert ids(options(actor_type: :author), @page) == [by_author.id]
      assert ids(options(actor: {:user, 701}), @page) == [by_user.id]
      assert ids(options(actor: {:author, 801}), @page) == [by_author.id]
      assert ids(options(affected: {:user, 702}), @page) == [by_user.id]
      assert ids(options(affected: {:author, 802}), @page) == [by_author.id]
      assert ids(options(actor: {:user, 702}), @page) == []
    end

    test "filters system actors" do
      system = insert_v2_system_event()
      insert_row(user_id: 701)

      assert ids(options(actor_type: :system), @page) == [system.id]
    end

    test "filters by project and section" do
      in_project = insert_row(project_id: 11)
      in_section = insert_row(section_id: 21)

      assert ids(options(project_id: 11), @page) == [in_project.id]
      assert ids(options(section_id: 21), @page) == [in_section.id]
    end

    test "date bounds are inclusive UTC days across a partition boundary" do
      before = insert_row(inserted_at: ~U[2027-06-29 23:59:59.999999Z])
      first = insert_row(inserted_at: ~U[2027-06-30 00:00:00.000000Z])
      last = insert_row(inserted_at: ~U[2027-07-01 23:59:59.999999Z])
      after_range = insert_row(inserted_at: ~U[2027-07-02 00:00:00.000000Z])

      range = options(date_from: ~D[2027-06-30], date_to: ~D[2027-07-01])
      assert ids(range, @page) == [last.id, first.id]

      refute before.id in ids(options(date_from: ~D[2027-06-30]), @page)
      refute after_range.id in ids(options(date_to: ~D[2027-07-01]), @page)
    end

    test "a year boundary is a partition boundary too" do
      old = insert_row(inserted_at: ~U[2026-12-31 23:59:59.999999Z])
      new = insert_row(inserted_at: ~U[2027-01-01 00:00:00.000000Z])

      assert ids(options(date_from: ~D[2027-01-01], date_to: ~D[2027-01-01]), @page) == [new.id]
      assert ids(options(date_from: ~D[2026-12-31], date_to: ~D[2026-12-31]), @page) == [old.id]
    end
  end

  describe "browse_events/2 text search" do
    test "search_identities marks a kind as capped only when more than 200 match" do
      insert_list(200, :section, title: "Xylophonics Seminar")

      assert %{sections: sections, capped: []} = Auditing.search_identities("xylophonics")
      assert length(sections) == 200

      insert(:section, title: "Xylophonics Seminar")

      assert %{sections: sections, capped: [:sections]} =
               Auditing.search_identities("xylophonics")

      assert length(sections) == 200
    end

    test "matches the stored search text by word prefix" do
      match = insert_row(search_text: "Quizzical Zebrafish quiz")
      insert_row(search_text: "Other words")

      assert ids(options(text_search: "zebra"), @page) == [match.id]
      assert [%{search_text: ""}] = Auditing.browse_events(options(text_search: "zebra"), @page)
      assert ids(options(text_search: "QUIZZ zebrafish"), @page) == [match.id]
      assert ids(options(text_search: "zebra nomatch"), @page) == []
    end

    test "finds a name with an apostrophe" do
      match = insert_row(search_text: "Siobhan O'Brien")
      user = insert(:user, name: "Declan O'Rourke")
      by_user = insert_row(user_id: user.id)

      assert ids(options(text_search: "o'brien"), @page) == [match.id]
      assert ids(options(text_search: "O'Rourke"), @page) == [by_user.id]
    end

    test "finds a deleted account by the snapshot stored with its event" do
      admin = insert(:author)
      deleted = insert(:user, name: "Ottoline Quernby", email: "quernby@example.edu")
      {:ok, event} = user_deleted_event(admin, deleted)
      Repo.delete!(deleted)

      assert event.id in ids(options(text_search: "quernby", date_from: nil), @page)

      assert event.id in ids(
               options(text_search: "quernby@example.edu", date_from: nil),
               @page
             )
    end

    test "finds migrated rows without stored text through the current account" do
      user = insert(:user, name: "Wilbur Plimsoll")
      v1 = insert_row(user_id: user.id)
      affected = insert_row(affected_user_id: user.id)
      insert_row(user_id: user.id + 100_000)

      assert ids(options(text_search: "plimsoll"), @page) == [affected.id, v1.id]
    end

    test "finds events through the current email, author, project, and section" do
      user = insert(:user, email: "marisol.ventura@school.edu")
      author = insert(:author, name: "Augustin Pelletier")
      project = insert(:project, title: "Thermodynamics Primer", slug: "thermo-primer")
      section = insert(:section, title: "Herpetology Fall", slug: "herp-fall")

      by_email = insert_row(user_id: user.id)
      by_author = insert_row(author_id: author.id)
      in_project = insert_row(project_id: project.id)
      in_section = insert_row(section_id: section.id)

      assert ids(options(text_search: "marisol.ventura@"), @page) == [by_email.id]
      assert ids(options(text_search: "pelletier"), @page) == [by_author.id]
      assert ids(options(text_search: "thermodynamics"), @page) == [in_project.id]
      assert ids(options(text_search: "thermo-primer"), @page) == [in_project.id]
      assert ids(options(text_search: "herpetology"), @page) == [in_section.id]
      assert ids(options(text_search: "herp-fall"), @page) == [in_section.id]
    end

    test "finds an account while its email is still being typed" do
      user = insert(:user, email: "quintessa@school.edu")
      author = insert(:author, email: "rutherford@school.edu")
      by_user = insert_row(user_id: user.id)
      by_author = insert_row(author_id: author.id)

      assert ids(options(text_search: "quintessa@s"), @page) == [by_user.id]
      assert ids(options(text_search: "rutherford@s"), @page) == [by_author.id]
    end

    test "with more words, an email or a slug must match them all" do
      user = insert(:user, email: "theodosia@school.edu")
      section = insert(:section, title: "Herpetology Spring", slug: "herp-spring")
      insert_row(user_id: user.id)
      insert_row(section_id: section.id)

      assert ids(options(text_search: "theodosia@s thermodynamics"), @page) == []
      assert ids(options(text_search: "herp-spring thermodynamics"), @page) == []
    end

    test "a row matched by several branches appears once, and other filters still apply" do
      user = insert(:user, name: "Quillon Abernathy")

      both =
        insert_row(user_id: user.id, search_text: "Quillon Abernathy", event_type: :user_deleted)

      insert_row(user_id: user.id, event_type: :project_published)

      assert ids(options(text_search: "abernathy", event_type: :user_deleted), @page) ==
               [both.id]
    end

    test "pages a search that merges branches" do
      user = insert(:user, name: "Philippa Grantham")

      rows =
        for day <- 1..6 do
          case rem(day, 2) do
            0 -> insert_row(inserted_at: at_day(day), user_id: user.id)
            1 -> insert_row(inserted_at: at_day(day), search_text: "grantham")
          end
        end

      newest_first = rows |> Enum.reverse() |> Enum.map(& &1.id)
      search = options(text_search: "grantham")

      assert ids(search, %Paging{offset: 0, limit: 3}) == Enum.slice(newest_first, 0, 3)
      assert ids(search, %Paging{offset: 3, limit: 3}) == Enum.slice(newest_first, 3, 3)

      assert ids(%{search | direction: :asc}, %Paging{offset: 1, limit: 2}) ==
               newest_first |> Enum.reverse() |> Enum.slice(1, 2)
    end

    test "returns full rows" do
      row = insert_row(search_text: "Bartholomew", project_id: 31)

      assert [%LogEvent{id: id, project_id: 31, event_type: :project_published}] =
               Auditing.browse_events(options(text_search: "bartholomew"), @page)

      assert id == row.id
    end
  end

  describe "operations" do
    test "filters by operation and counts only the operations that recorded more than one event" do
      bulk = Ecto.UUID.generate()
      single = Ecto.UUID.generate()
      [a, b] = insert_rows([[operation_id: bulk], [operation_id: bulk]])
      c = insert_row(operation_id: single)
      insert_row([])

      assert ids(options(operation_id: bulk), @page) == [b.id, a.id]
      assert ids(options(operation_id: single), @page) == [c.id]
      assert Auditing.count_events(options(operation_id: bulk), 10) == {:exact, 2}

      assert Auditing.operation_sizes([bulk, single, bulk, Ecto.UUID.generate()]) == %{bulk => 2}
      assert Auditing.operation_sizes([]) == %{}
    end
  end

  describe "count_events/2" do
    test "counts exactly up to the cap and reports the cap past it" do
      for day <- 1..4, do: insert_row(inserted_at: at_day(day), search_text: "countable")

      assert Auditing.count_events(options(), 10) == {:exact, 4}
      assert Auditing.count_events(options(), 3) == {:at_least, 3}
      assert Auditing.count_events(options(), 4) == {:exact, 4}
      assert Auditing.count_events(options(text_search: "countable"), 2) == {:at_least, 2}
      assert Auditing.count_events(options(text_search: "countable"), 10) == {:exact, 4}
      assert Auditing.count_events(options(text_search: "nothing"), 10) == {:exact, 0}
    end

    test "counts the events found through current identities" do
      user = insert(:user, name: "Evangeline Truscott")
      insert_row(user_id: user.id)
      insert_row(search_text: "truscott")

      assert Auditing.count_events(options(text_search: "truscott"), 10) == {:exact, 2}
    end
  end

  describe "Display.load/1" do
    test "loads the live records on the page and leaves out deleted ones" do
      user = insert(:user)
      author = insert(:author)
      project = insert(:project)
      section = insert(:section)

      events = [
        insert_row(user_id: user.id, affected_user_id: 999_999, section_id: section.id),
        insert_row(author_id: author.id, project_id: project.id)
      ]

      display = Display.load(events)

      assert Map.keys(display.users) == [user.id]
      assert display.authors[author.id].id == author.id
      assert display.projects[project.id].id == project.id
      assert display.sections[section.id].id == section.id
    end

    test "takes a resource title from the event, then from the depot it holds, then from the database" do
      section = insert(:section)
      page = ResourceType.id_for_page()

      [carried, by_ref, warm, cold] =
        for title <- ["Carried", "By ref", "Warm", "Cold"] do
          insert(:section_resource, section: section, title: title, resource_type_id: page)
        end

      events = [
        insert_row(
          section_id: section.id,
          resource_id: carried.resource_id,
          entity_type: :resource,
          entity_id: to_string(carried.resource_id),
          entity_snapshot: %{"title" => "Carried"}
        ),
        insert_row(
          section_id: section.id,
          resource_id: by_ref.resource_id,
          refs: [
            %{
              "role" => "source",
              "type" => "resource",
              "id" => by_ref.resource_id,
              "label" => "By ref"
            }
          ]
        ),
        insert_row(section_id: section.id, resource_id: cold.resource_id)
      ]

      # Not in the depot: read from the database, and the depot stays empty.
      assert Display.load(events).resource_titles == %{{section.id, cold.resource_id} => "Cold"}
      refute Depot.table_exists?(SectionResourceDepot.depot_desc(), section.id)

      # In the depot: its copy wins over a database title changed behind its back.
      SectionResourceDepot.get_resources_by_ids(section.id, [warm.resource_id])
      Repo.update_all(where(SectionResource, id: ^warm.id), set: [title: "Changed"])

      warm_event = insert_row(section_id: section.id, resource_id: warm.resource_id)

      assert Display.load([warm_event]).resource_titles == %{
               {section.id, warm.resource_id} => "Warm"
             }
    end

    test "looks up no title an event carries as a page reference, and does for an empty title" do
      section = insert(:section)
      page = ResourceType.id_for_page()

      [named, unnamed] =
        for _ <- 1..2,
            do:
              insert(:section_resource, section: section, title: "Stored", resource_type_id: page)

      by_page_ref =
        insert_row(
          section_id: section.id,
          resource_id: named.resource_id,
          refs: [%{"type" => "page", "id" => named.resource_id, "label" => "Carried page"}]
        )

      empty_title =
        insert_row(
          section_id: section.id,
          resource_id: unnamed.resource_id,
          entity_type: :resource,
          entity_id: to_string(unnamed.resource_id),
          entity_snapshot: %{"title" => ""}
        )

      assert Display.event_resource_label(by_page_ref) == "Carried page"

      assert Display.load([by_page_ref, empty_title]).resource_titles ==
               %{{section.id, unnamed.resource_id} => "Stored"}
    end

    test "keeps only the shown fields of each record" do
      user = insert(:user, name: "Shown Name", email: "shown@example.edu")
      section = insert(:section, title: "Shown Section", status: :deleted)

      display = Display.load([insert_row(user_id: user.id, section_id: section.id)])

      assert display.users[user.id] == %{
               id: user.id,
               name: "Shown Name",
               email: "shown@example.edu"
             }

      assert display.sections[section.id] == %{
               id: section.id,
               title: "Shown Section",
               slug: section.slug,
               status: :deleted
             }
    end

    test "runs no query for an empty page" do
      assert Display.load([]) == %{
               users: %{},
               authors: %{},
               projects: %{},
               sections: %{},
               resource_titles: %{}
             }
    end
  end

  defp options(fields \\ []) do
    struct!(BrowseOptions, Keyword.merge([date_from: ~D[2027-01-01]], fields))
  end

  defp ids(options, paging), do: options |> Auditing.browse_events(paging) |> Enum.map(& &1.id)

  defp at_day(day), do: DateTime.add(~U[2027-02-01 12:00:00.000000Z], day, :day)

  defp insert_row(fields), do: [fields] |> insert_rows() |> hd()

  # Migrated (version 1) rows: only provenance is required, so each test sets just the columns
  # it filters on.
  defp insert_rows(rows) do
    entries =
      Enum.map(rows, fn fields ->
        Map.merge(
          %{
            inserted_at: ~U[2027-02-01 00:00:00.000000Z],
            schema_version: 1,
            event_type: :project_published,
            legacy_source: :audit_log_events,
            legacy_id: System.unique_integer([:positive])
          },
          Map.new(fields)
        )
      end)

    {_, inserted} =
      Repo.insert_all(LogEvent, entries,
        returning: [:id, :inserted_at, :event_type] ++ @scope_fields
      )

    inserted
  end

  defp user_deleted_event(actor, deleted) do
    {:ok, changeset} =
      Auditing.build(Context.for_actor(actor, source: :ui), %{
        event_type: :user_deleted,
        entity: {:user, deleted.id, deleted},
        affected: {:user, deleted.id},
        event_key: "account:primary:deleted",
        details: %{"email" => deleted.email, "name" => deleted.name}
      })

    Auditing.insert(changeset)
  end

  defp insert_v2_system_event do
    %LogEvent{}
    |> LogEvent.v2_changeset(%{
      EventExamples.example(:account_created)
      | inserted_at: ~U[2027-02-01 00:00:00.000000Z]
    })
    |> Repo.insert!()
  end
end
