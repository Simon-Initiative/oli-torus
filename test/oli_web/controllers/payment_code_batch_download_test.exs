defmodule OliWeb.PaymentCodeBatchDownloadTest do
  use OliWeb.ConnCase

  import Ecto.Query
  import Oli.Factory

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Repo
  alias NimbleCSV.RFC4180, as: CSVParser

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

      response = get(conn, download_path(template, batch.id, %{text_search: " ef92-qt "}))

      assert response.status == 200
      [_headers | rows] = CSVParser.parse_string(response.resp_body, skip_headers: false)

      assert rows |> Enum.map(&hd/1) |> Enum.sort() ==
               matches |> Enum.map(&Payment.to_human_readable(&1.code)) |> Enum.sort()

      unfiltered = get(conn, download_path(template, batch.id, %{text_search: "  "}))
      assert length(CSVParser.parse_string(unfiltered.resp_body)) == 28
    end

    test "a download with a status exports exactly the codes in it that match the search", %{
      conn: conn,
      admin: admin,
      template: template
    } do
      batch = create_batch(template, admin, 25, "Filtered")
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      [match_unused, match_deactivated] =
        for encoded <- ["EF92QTAA", "EF92QTBB"] do
          Repo.insert!(%Payment{
            type: :deferred,
            code: Base32Crockford.decode!(encoded),
            generation_date: now,
            amount: Money.new(10, "USD"),
            section_id: template.id,
            payment_code_batch_id: batch.id
          })
        end

      [deactivated | _] =
        Repo.all(
          from p in Payment,
            where: p.payment_code_batch_id == ^batch.id and p.id != ^match_unused.id,
            order_by: p.id
        )

      Repo.update_all(
        from(p in Payment, where: p.id in ^[deactivated.id, match_deactivated.id]),
        set: [code_enabled: false]
      )

      exported_codes = fn params ->
        response = get(conn, download_path(template, batch.id, params))
        assert response.status == 200
        response.resp_body |> CSVParser.parse_string() |> Enum.map(&hd/1) |> Enum.sort()
      end

      readable = fn payments ->
        payments |> Enum.map(&Payment.to_human_readable(&1.code)) |> Enum.sort()
      end

      assert exported_codes.(%{status: "unused", text_search: "ef92qt"}) ==
               readable.([match_unused])

      assert exported_codes.(%{status: "deactivated"}) ==
               readable.([deactivated, match_deactivated])

      all_codes = Repo.all(from p in Payment, where: p.payment_code_batch_id == ^batch.id)

      assert exported_codes.(%{status: "unused"}) ==
               readable.(
                 Enum.reject(all_codes, &(&1.id in [deactivated.id, match_deactivated.id]))
               )

      assert exported_codes.(%{status: "inconsistent"}) == readable.(all_codes)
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
end
