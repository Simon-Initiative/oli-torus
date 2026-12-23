defmodule OliWeb.Components.Delivery.InstructorPreviewNoteTest do
  use ExUnit.Case, async: true

  import Phoenix.Component
  import Phoenix.LiveViewTest

  alias OliWeb.Components.Delivery.InstructorPreviewNote

  describe "note/1" do
    test "labels the note with its visible label" do
      html =
        render_component(&InstructorPreviewNote.note/1,
          id: "note-1",
          title: "Activity bank selection",
          message: "This is one example."
        )

      [note] = html |> Floki.parse_fragment!() |> Floki.find("#note-1")

      assert Floki.attribute(note, "role") == ["note"]
      assert Floki.attribute(note, "aria-labelledby") == ["note-1-label"]
      assert Floki.attribute(note, "aria-describedby") == []

      assert note |> Floki.find("#note-1-label") |> Floki.text(sep: " ") =~
               ~r/Activity bank selection\s+·\s+Instructor preview note/

      assert note |> Floki.find("#note-1-label [aria-hidden=true]") |> Floki.text() == "·"
      assert note |> Floki.find("#note-1-message") |> Floki.text() == "This is one example."
    end

    test "static notes do not take focus or announce themselves" do
      html =
        render_component(&InstructorPreviewNote.note/1,
          id: "note-1",
          title: "Activity bank selection",
          message: "This is one example."
        )

      fragment = Floki.parse_fragment!(html)

      assert Floki.find(fragment, "[tabindex]") == []
      assert Floki.find(fragment, "[aria-live]") == []
      assert Floki.find(fragment, "[role=alert]") == []
      assert Floki.find(fragment, "button, a") == []
    end

    test "renders actions passed in the actions slot" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <InstructorPreviewNote.note id="note-1" title="Access conditions" message="Bypassed.">
          <:actions>
            <button id="show-restricted-view" type="button">Show restricted view</button>
          </:actions>
        </InstructorPreviewNote.note>
        """)

      assert html
             |> Floki.parse_fragment!()
             |> Floki.find("#note-1 button#show-restricted-view")
             |> Floki.text() == "Show restricted view"
    end
  end

  describe "note/1 message content and preview label" do
    test "renders the message_content slot instead of the message attr" do
      assigns = %{}

      html =
        rendered_to_string(~H"""
        <InstructorPreviewNote.note id="note-1" title="Page Access Conditions" message="Plain.">
          <:message_content>Rich <a href="/somewhere">link</a>.</:message_content>
        </InstructorPreviewNote.note>
        """)

      message = html |> Floki.parse_fragment!() |> Floki.find("#note-1-message")

      assert Floki.text(message) =~ "Rich link."
      refute Floki.text(message) =~ "Plain."
      assert Floki.attribute(message, "a", "href") == ["/somewhere"]
    end

    test "hides the instructor preview note suffix when preview_label is false" do
      html =
        render_component(&InstructorPreviewNote.note/1,
          id: "note-1",
          title: "Page Access Conditions",
          message: "Gated.",
          preview_label: false
        )

      label = html |> Floki.parse_fragment!() |> Floki.find("#note-1-label") |> Floki.text()

      assert label =~ "Page Access Conditions"
      refute label =~ "Instructor preview note"
    end
  end

  describe "note_html/4" do
    test "renders the same note as iodata with placement classes" do
      html =
        InstructorPreviewNote.note_html(
          "note-1",
          "Activity bank selection",
          "One example.",
          "mb-3"
        )
        |> IO.iodata_to_binary()

      [note] = html |> Floki.parse_fragment!() |> Floki.find("#note-1[role=note]")

      assert note |> Floki.attribute("class") |> hd() =~ "mb-3"
      assert note |> Floki.find("#note-1-message") |> Floki.text() == "One example."
    end
  end
end
