defmodule OliWeb.PaymentCodeBatchDownloadTest do
  use OliWeb.ConnCase

  import Ecto.Query
  import Oli.Factory

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Repo
  alias OliWeb.Components.PaymentCodes
  alias OliWeb.Components.PaymentCodes.SearchToken
  alias NimbleCSV.RFC4180, as: CSVParser

  setup [:setup_tags]

  setup do
    template =
      insert(:section,
        type: :blueprint,
        title: "Intro to Gardening",
        requires_payment: true,
        amount: Money.new(10, "USD")
      )

    %{template: template}
  end

  defp create_batch(template, admin, quantity, name) do
    {:ok, %{batch: batch}} =
      Paywall.create_named_payment_code_batch(
        {:template, template.id},
        %{"quantity" => quantity, "name" => name},
        admin,
        Ecto.UUID.generate()
      )

    batch
  end

  defp creator_name(%{given_name: given, family_name: family})
       when is_binary(given) and given != "" and is_binary(family) and family != "",
       do: "#{given} #{family}"

  defp creator_name(author), do: author.name

  defp download_path(template, batch_id, params \\ %{}),
    do: ~p"/authoring/products/#{template.slug}/payments/batches/#{batch_id}/download?#{params}"

  describe "an admin downloading a batch" do
    @describetag isolation: "repeatable read"

    setup [:admin_conn]

    test "receives every code of the batch as CSV named after the template and batch", %{
      conn: conn,
      admin: admin,
      template: template
    } do
      batch = create_batch(template, admin, 3, "Fall 2026: Bookstore / East")
      other = create_batch(template, admin, 2, "Other")

      response = get(conn, download_path(template, batch.id))

      assert response.status == 200
      assert ["text/csv" <> _] = get_resp_header(response, "content-type")

      assert get_resp_header(response, "content-disposition") == [
               ~s(attachment; filename="payment-codes-#{template.slug}-batch-#{batch.id}-fall-2026-bookstore-east.csv")
             ]

      [headers | rows] = CSVParser.parse_string(response.resp_body, skip_headers: false)

      assert headers == Oli.Delivery.Paywall.PaymentCodeBatches.csv_headers()
      assert length(rows) == 3

      expected_codes =
        Repo.all(from p in Payment, where: p.payment_code_batch_id == ^batch.id, select: p.code)
        |> Enum.map(&Payment.to_human_readable/1)
        |> Enum.sort()

      assert rows |> Enum.map(&hd/1) |> Enum.sort() == expected_codes

      for [_code, status, template_title, batch_id, name, created, created_by | _] <- rows do
        assert status == "Unused"
        assert template_title == "Intro to Gardening"
        assert batch_id == Integer.to_string(batch.id)
        assert name == "Fall 2026: Bookstore / East"
        assert created =~ ~r/^\d{4}-\d{2}-\d{2}T/
        assert created_by == creator_name(admin)
      end

      other_codes =
        Repo.all(from p in Payment, where: p.payment_code_batch_id == ^other.id, select: p.code)
        |> Enum.map(&Payment.to_human_readable/1)

      for code <- other_codes, do: refute(code in expected_codes)
    end

    test "a batch name that a spreadsheet would run as a formula is written as text", %{
      conn: conn,
      admin: admin,
      template: template
    } do
      batch = create_batch(template, admin, 1, "=1+1")

      response = get(conn, download_path(template, batch.id))
      [_headers, row] = CSVParser.parse_string(response.resp_body, skip_headers: false)

      assert Enum.at(row, 4) == "'=1+1"
    end

    test "a batch of another template or a malformed id sends the admin back to retry", %{
      conn: conn,
      admin: admin,
      template: template
    } do
      other_template =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(5, "USD"))

      foreign = create_batch(other_template, admin, 1, "Foreign")

      return =
        "/authoring/products/#{template.slug}/payments?offset=20&sort_by=name&sort_order=asc"

      for batch_id <- [foreign.id, "abc", "#{foreign.id}x", 0] do
        response = get(conn, download_path(template, batch_id, %{return: return}))

        assert redirected_to(response) == return

        assert Phoenix.Flash.get(response.assigns.flash, :error) ==
                 "The batch could not be downloaded. Try again."
      end
    end

    test "only returns to a local page of the same template's payments", %{
      conn: conn,
      template: template
    } do
      base = "/authoring/products/#{template.slug}/payments"

      for return <- [
            "https://evil.example/authoring/products/#{template.slug}/payments",
            "//evil.example#{base}",
            "/authoring/products/other/payments",
            "#{base}/../../../admin",
            "#{base}/batches/1/..",
            "#{base}/%2e%2e/%2e%2e/admin",
            "#{base}/batches/%2e%2e",
            "#{base}/existing",
            "#{base}x/batches/1",
            "/batches/1",
            "/authoring/products/other/payments/batches/1",
            "javascript:alert(1)",
            "/\\evil.example"
          ] do
        response = get(conn, download_path(template, 0, %{return: return}))
        assert redirected_to(response) == base
      end

      response = get(conn, download_path(template, 0, %{return: "#{base}/batches/7?offset=0"}))
      assert redirected_to(response) == "#{base}/batches/7?offset=0"
    end

    test "an export that fails while writing the file sends the admin back to retry", %{
      conn: conn,
      admin: admin,
      template: template
    } do
      batch = create_batch(template, admin, 2, "Broken")
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      # A member without a code cannot be written, so the export fails after it has started.
      Repo.insert!(%Payment{
        type: :deferred,
        generation_date: now,
        amount: Money.new(10, "USD"),
        section_id: template.id,
        payment_code_batch_id: batch.id
      })

      return = "/authoring/products/#{template.slug}/payments/batches/#{batch.id}?offset=0"

      response =
        ExUnit.CaptureLog.with_log(fn ->
          get(conn, download_path(template, batch.id, %{return: return}))
        end)
        |> then(fn {response, log} ->
          assert log =~ "Payment code batch export failed"
          response
        end)

      assert redirected_to(response) == return
      assert get_resp_header(response, "content-disposition") == []

      assert Phoenix.Flash.get(response.assigns.flash, :error) ==
               "The batch could not be downloaded. Try again."
    end

    test "a download with a text search exports exactly the matching codes", %{
      conn: conn,
      admin: admin,
      template: template
    } do
      batch = create_batch(template, admin, 25, "Searched")
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      matches =
        for encoded <- ["EF92QTAA", "EF92QTBB", "EF92QTCC"] do
          Repo.insert!(%Payment{
            type: :deferred,
            code: Base32Crockford.decode!(encoded),
            generation_date: now,
            amount: Money.new(10, "USD"),
            section_id: template.id,
            payment_code_batch_id: batch.id
          })
        end

      search = SearchToken.encode(" ef92-qt ", {admin.id, template.id})
      response = get(conn, download_path(template, batch.id, %{payment_code_search: search}))

      assert response.status == 200
      [_headers | rows] = CSVParser.parse_string(response.resp_body, skip_headers: false)

      assert rows |> Enum.map(&hd/1) |> Enum.sort() ==
               matches |> Enum.map(&Payment.to_human_readable(&1.code)) |> Enum.sort()

      for no_search <- [%{}, %{payment_code_search: ""}] do
        unfiltered = get(conn, download_path(template, batch.id, no_search))
        assert length(CSVParser.parse_string(unfiltered.resp_body)) == 28
      end
    end

    test "a search that does not read back exports nothing and asks to search again", %{
      conn: conn,
      admin: admin,
      template: template
    } do
      batch = create_batch(template, admin, 3, "Expired")
      other_admin = insert(:author)
      other_template = insert(:section, type: :blueprint, amount: Money.new(1, "USD"))
      day_ago = System.system_time(:second) - 24 * 60 * 60
      return = "/authoring/products/#{template.slug}/payments/batches/#{batch.id}"

      for search <- [
            SearchToken.encode("ef92", {admin.id, template.id}, signed_at: day_ago),
            SearchToken.encode("ef92", {other_admin.id, template.id}),
            SearchToken.encode("ef92", {admin.id, other_template.id}),
            # A link from before searches were tokens: the text itself.
            "ef92"
          ] do
        response =
          get(
            conn,
            download_path(template, batch.id, %{payment_code_search: search, return: return})
          )

        assert redirected_to(response) == return

        assert Phoenix.Flash.get(response.assigns.flash, :error) ==
                 "That download link has expired. Search again to download its codes."
      end
    end

    test "a section that is not a template is not found", %{conn: conn, admin: admin} do
      course = insert(:section, type: :enrollable)
      template = insert(:section, type: :blueprint, amount: Money.new(1, "USD"))
      batch = create_batch(template, admin, 1, "A")

      response =
        get(conn, ~p"/authoring/products/#{course.slug}/payments/batches/#{batch.id}/download")

      assert redirected_to(response) == "/authoring/products/#{course.slug}/payments"
    end
  end

  test "an author without an admin role cannot download a batch", %{
    conn: conn,
    template: template
  } do
    admin = insert(:author)
    batch = create_batch(template, admin, 1, "A")
    {:ok, conn: conn, author: _author} = author_conn(%{conn: conn})

    response = get(conn, download_path(template, batch.id))

    assert redirected_to(response) == "/workspaces/course_author"
  end

  test "a visitor who is not logged in is sent to log in", %{conn: conn, template: template} do
    admin = insert(:author)
    batch = create_batch(template, admin, 1, "A")

    response = get(conn, download_path(template, batch.id))

    assert redirected_to(response) =~ "/authors/log_in"
  end

  test "request and LiveView logs redact payment code searches only, also inside a return path" do
    code = "QP92-QTAA-ZA11"
    search = PaymentCodes.search_param()

    assert Phoenix.Logger.filter_values(%{
             search => code,
             ("batches_" <> search) => code,
             "return" => "/authoring/products/t/payments?batches_#{search}=#{code}",
             "url" =>
               "https://torus.test/authoring/products/t/payments/batches/1?#{search}=#{code}"
           }) == %{
             search => "[FILTERED]",
             ("batches_" <> search) => "[FILTERED]",
             "return" => "[FILTERED]",
             "url" => "[FILTERED]"
           }

    # Other pages' searches stay readable in the logs.
    other = %{
      "text_search" => "fall 2026",
      "url" => "https://torus.test/sections?text_search=fall"
    }

    assert Phoenix.Logger.filter_values(other) == other
  end
end
