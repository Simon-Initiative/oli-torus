defmodule OliWeb.PaymentsLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Ecto.Query
  import ExUnit.CaptureLog
  import Phoenix.LiveViewTest
  import Oli.Factory

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.{Payment, PaymentCodeBatch, PaymentCodeBatches}
  alias Oli.Repo
  alias Oli.Repo.{Paging, Sorting}
  alias OliWeb.Products.PaymentsView

  @async_timeout 10_000

  defp create_product(_context) do
    product =
      insert(:section,
        type: :blueprint,
        title: "Intro to Gardening",
        requires_payment: true,
        amount: Money.new(10, "USD")
      )

    [product: product]
  end

  defp payments_path(product, params \\ %{}),
    do: ~p"/authoring/products/#{product.slug}/payments?#{params}"

  defp batch_path(product, batch_id, params \\ %{}),
    do: ~p"/authoring/products/#{product.slug}/payments/batches/#{batch_id}?#{params}"

  defp existing_payments_path(product),
    do: ~p"/authoring/products/#{product.slug}/payments/existing"

  defp named_batch(product, admin, quantity, name) do
    {:ok, %{batch: batch}} =
      Paywall.create_named_payment_code_batch(
        {:template, product.id},
        %{"quantity" => quantity, "name" => name},
        admin,
        Ecto.UUID.generate()
      )

    batch
  end

  # The code search's SQL function, renamed for the duration of `fun`, makes every code search fail.
  defp without_code_encoder(fun) do
    Repo.query!(
      "ALTER FUNCTION crockford_base32_encode(bigint) RENAME TO crockford_base32_encode_off"
    )

    try do
      fun.()
    after
      Repo.query!(
        "ALTER FUNCTION crockford_base32_encode_off(bigint) RENAME TO crockford_base32_encode"
      )
    end
  end

  # The live socket of a batch page right after a search event on its codes, before the new codes
  # arrive: the handlers run in the test process, in the order the test gives them.
  defp searching_codes(conn, product, batch, text) do
    {:ok, view, _html} = live(conn, batch_path(product, batch.id))
    render_async(view, @async_timeout)
    socket = :sys.get_state(view.pid).socket
    {:noreply, socket} = PaymentsView.handle_event("search", %{"text_search" => text}, socket)

    {:noreply, socket} =
      PaymentsView.handle_params(
        %{"batch_id" => "#{batch.id}", "text_search" => text},
        "",
        socket
      )

    await_async_task()
    socket
  end

  defp codes_result(socket, batch) do
    %{scope: scope, code_params: params} = socket.assigns

    {:ok,
     PaymentCodeBatches.browse_codes(
       scope,
       batch.id,
       PaymentCodeBatches.search_criteria(params.text_search),
       %Paging{offset: 0, limit: 20},
       %Sorting{field: :code, direction: :asc}
     )}
  end

  # A load started by a handler called in the test process reports to the test process.
  defp await_async_task, do: assert_receive({:phoenix, :async_result, _}, @async_timeout)

  defp insert_code_values(product, batch, encoded_codes) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    for encoded <- encoded_codes do
      Repo.insert!(%Payment{
        type: :deferred,
        code: Base32Crockford.decode!(encoded),
        generation_date: now,
        amount: Money.new(10, "USD"),
        section_id: product.id,
        payment_code_batch_id: batch.id
      })
    end
  end

  defp open_list(conn, product, params \\ %{}) do
    {:ok, view, _html} = live(conn, payments_path(product, params))
    render_async(view, @async_timeout)
    view
  end

  defp batches_of(product),
    do: Repo.all(from b in PaymentCodeBatch, where: b.section_id == ^product.id, order_by: b.id)

  defp code_count(batch),
    do: Repo.aggregate(from(p in Payment, where: p.payment_code_batch_id == ^batch.id), :count)

  defp remove_admin_role(author) do
    author
    |> Ecto.Changeset.change(system_role_id: Oli.Accounts.SystemRole.role_id().author)
    |> Repo.update!()
  end

  defp dialog_attribute(view, attribute) do
    view |> render() |> Floki.parse_document!() |> Floki.attribute("[role=dialog]", attribute)
  end

  defp open_modal(view) do
    view |> element("#create-batch-button") |> render_click()
    assert has_element?(view, "#create-batch-modal-quantity")
  end

  defp submit_batch(view, params) do
    view |> form("#create-batch-modal-form", batch: params) |> render_submit()
  end

  describe "access" do
    setup [:create_product]

    test "a visitor who is not logged in is sent to log in", %{conn: conn, product: product} do
      assert {:error, {:redirect, %{to: "/authors/log_in"}}} = live(conn, payments_path(product))

      assert {:error, {:redirect, %{to: "/authors/log_in"}}} =
               live(conn, batch_path(product, 1))

      assert {:error, {:redirect, %{to: "/authors/log_in"}}} =
               live(conn, existing_payments_path(product))
    end

    test "an author without an admin role is sent away from every payments page", %{
      conn: conn,
      product: product
    } do
      {:ok, logged_in} = author_project_conn(%{conn: conn})
      conn = logged_in[:conn]

      for path <- [
            payments_path(product),
            batch_path(product, 1),
            existing_payments_path(product)
          ] do
        assert {:error,
                {:redirect,
                 %{
                   to: "/workspaces/course_author",
                   flash: %{"error" => "You are not authorized to access this page."}
                 }}} = live(conn, path)
      end

      {:ok, view, _html} = live(conn, ~p"/authoring/projects")

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               live_redirect(view, to: payments_path(product))
    end

    test "content, account and system admins open the page", %{conn: conn, product: product} do
      for log_in_role <- [&content_admin_conn/1, &account_admin_conn/1, &admin_conn/1] do
        {:ok, logged_in} = log_in_role.(%{conn: conn})

        assert {:ok, _view, html} = live(logged_in[:conn], payments_path(product))
        assert html =~ "Create and manage payment code batches for this template."
      end
    end

    test "a section that is not a template is not found", %{conn: conn} do
      {:ok, conn: conn, admin: _} = admin_conn(%{conn: conn})
      course = insert(:section, type: :enrollable)

      assert {:error, {:redirect, %{to: to}}} = live(conn, payments_path(course))
      refute to =~ "/payments"
    end
  end

  describe "the batch list" do
    setup [:admin_conn, :create_product]

    test "shows the loading state, then the empty state", %{conn: conn, product: product} do
      html = conn |> get(payments_path(product)) |> html_response(200)

      assert html =~ "Intro to Gardening Payment Codes"
      assert html =~ "Loading batches…"

      view = open_list(conn, product)

      assert has_element?(view, "#payment-code-batches-empty", "No batches have been created")
      refute has_element?(view, "#payment-code-batches-table")
      assert has_element?(view, "#create-batch-button", "Create New Batch")
    end

    test "lists the template's batches with their metadata, newest first", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      legacy =
        insert(:payment_code_batch,
          section: product,
          name: "Legacy Codes",
          source: :legacy,
          created_at: nil,
          created_by: nil
        )

      named = named_batch(product, admin, 3, "Duquesne University Bookstore")

      other = insert(:section, type: :blueprint, amount: Money.new(1, "USD"))
      foreign = named_batch(other, admin, 1, "Another template's batch")

      view = open_list(conn, product)
      table = view |> element("#payment-code-batches-table") |> render()

      for label <- [
            "Batch Name",
            "Cost",
            "# Codes",
            "# Redeemed",
            "# Unused",
            "Created",
            "Created by",
            "Download"
          ] do
        assert table =~ label
      end

      refute table =~ ">Template<"
      refute table =~ foreign.name

      assert has_element?(view, "#batch-#{named.id}", "Duquesne University Bookstore")
      assert has_element?(view, "#batch-#{named.id}", "$10.00")
      assert has_element?(view, "#batch-#{legacy.id}", "Legacy Codes")
      assert view |> element("#batch-#{legacy.id}") |> render() =~ "Not available"

      [first_row, second_row] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.find("#payment-code-batches-table tbody tr")

      assert Floki.attribute(first_row, "id") == ["batch-#{named.id}"]
      assert Floki.attribute(second_row, "id") == ["batch-#{legacy.id}"]

      list_params = %{
        "batches_offset" => "0",
        "batches_sort_by" => "created_at",
        "batches_sort_order" => "desc",
        "offset" => "0",
        "sort_by" => "code",
        "sort_order" => "asc"
      }

      assert has_element?(
               view,
               ~s(#batch-link-#{named.id}[href="#{batch_path(product, named.id, list_params)}"])
             )

      return = payments_path(product, %{offset: 0, sort_by: :created_at, sort_order: :desc})

      download =
        ~p"/authoring/products/#{product.slug}/payments/batches/#{named.id}/download?#{%{return: return}}"

      assert has_element?(
               view,
               ~s(#download-batch-#{named.id}[href="#{download}"][aria-label="Download Batch: Duquesne University Bookstore"])
             )

      assert has_element?(
               view,
               ~s(#existing-payments a[href="#{existing_payments_path(product)}"]),
               "View Existing Payments"
             )
    end

    test "sorts and pages the batches through the URL", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      for index <- 1..21 do
        named_batch(product, admin, 1, "Batch #{String.pad_leading("#{index}", 2, "0")}")
      end

      view = open_list(conn, product)

      view
      |> element(~s(#payment-code-batches-table button[phx-value-sort_by="name"]))
      |> render_click()

      assert_patch(view, payments_path(product, %{offset: 0, sort_by: "name", sort_order: "asc"}))
      render_async(view, @async_timeout)

      assert view |> element("#payment-code-batches-table tbody tr:first-child") |> render() =~
               "Batch 01"

      render_click(view, "paged_table_page_change", %{"offset" => "20"})

      assert_patch(
        view,
        payments_path(product, %{offset: 20, sort_by: "name", sort_order: "asc"})
      )

      render_async(view, @async_timeout)

      assert view |> element("#payment-code-batches-table tbody") |> render() =~ "Batch 21"
      refute view |> element("#payment-code-batches-table tbody") |> render() =~ "Batch 01"
    end

    test "ignores unknown sort fields and malformed offsets", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      named_batch(product, admin, 1, "Only")

      view = open_list(conn, product, %{sort_by: "cost", sort_order: "sideways", offset: "-3"})

      assert has_element?(view, "#payment-code-batches-table", "Only")
    end

    test "a template that does not require payment explains why no batch can be created", %{
      conn: conn
    } do
      free = insert(:section, type: :blueprint, requires_payment: false)

      view = open_list(conn, free)

      assert has_element?(view, "#payment-codes-requires-payment")
      assert has_element?(view, "#create-batch-button[disabled]")

      render_click(view, "open_create_batch", %{})
      refute has_element?(view, "#create-batch-modal-quantity")
    end

    test "sorting sends away an admin who has lost the admin role", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      named_batch(product, admin, 1, "Only")
      view = open_list(conn, product)
      remove_admin_role(admin)

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               view
               |> element(~s(#payment-code-batches-table button[phx-value-sort_by="name"]))
               |> render_click()
    end
  end

  describe "creating a batch" do
    setup [:admin_conn, :create_product]

    test "keeps a form LiveView can recover the modal into after a reconnect", %{
      conn: conn,
      product: product
    } do
      view = open_list(conn, product)

      # LiveView recovers only forms that the new render contains, so the remounted page, where
      # the modal is closed, must still contain a form with the modal form's id and phx-change.
      assert has_element?(
               view,
               ~s(form#create-batch-modal-form.hidden[phx-change="validate_create_batch"])
             )

      refute has_element?(view, "#create-batch-modal-quantity")

      open_modal(view)

      assert view
             |> render()
             |> Floki.parse_document!()
             |> Floki.find("#create-batch-modal-form")
             |> length() == 1

      refute has_element?(view, "form#create-batch-modal-form.hidden")

      # A recovered stub carries no request id and does not open the modal.
      render_hook(view, "cancel_create_batch", %{})
      render_change(view, "validate_create_batch", %{"_target" => ["batch", "name"]})
      refute has_element?(view, "#create-batch-modal-quantity")
    end

    test "opens a labeled modal whose primary action reflects the quantity", %{
      conn: conn,
      product: product
    } do
      view = open_list(conn, product)
      open_modal(view)

      [labelledby] = dialog_attribute(view, "aria-labelledby")
      [describedby] = dialog_attribute(view, "aria-describedby")

      assert has_element?(view, "h2##{labelledby}", "Create New Batch of Payment Codes")
      assert has_element?(view, "##{describedby}", "Create up to 2,500 codes in one batch.")

      assert has_element?(view, ~s(label[for="create-batch-modal-quantity"]), "Number of codes")
      assert has_element?(view, ~s(label[for="create-batch-modal-name"]), "Batch name")

      assert has_element?(
               view,
               ~s(#create-batch-modal-quantity[aria-describedby="#{describedby}"])
             )

      assert has_element?(view, ~s(input[type="hidden"][name="batch[request_id]"]))
      assert has_element?(view, "#create-batch-modal-submit", "Generate Codes")

      view |> form("#create-batch-modal-form", batch: %{quantity: "100"}) |> render_change()
      assert has_element?(view, "#create-batch-modal-submit", "Generate 100 Codes")

      view |> form("#create-batch-modal-form", batch: %{quantity: "1"}) |> render_change()
      assert has_element?(view, "#create-batch-modal-submit", "Generate 1 Code")

      view |> form("#create-batch-modal-form", batch: %{quantity: "2500"}) |> render_change()
      assert has_element?(view, "#create-batch-modal-submit", "Generate 2,500 Codes")
    end

    test "an invalid submission keeps the values, explains each error and creates nothing", %{
      conn: conn,
      product: product
    } do
      view = open_list(conn, product)
      open_modal(view)

      submit_batch(view, %{quantity: "", name: "   "})

      assert has_element?(
               view,
               "#create-batch-modal-quantity-error",
               "Enter the number of codes to generate."
             )

      assert has_element?(view, "#create-batch-modal-name-error", "Enter a batch name.")
      assert has_element?(view, ~s(#create-batch-modal-quantity[aria-invalid="true"]))

      [describedby] = dialog_attribute(view, "aria-describedby")

      assert has_element?(
               view,
               ~s(#create-batch-modal-quantity[aria-describedby="#{describedby} create-batch-modal-quantity-error"])
             )

      assert view |> element("#create-batch-modal-form span[phx-mounted]") |> render() =~
               "create-batch-modal-quantity"

      submit_batch(view, %{quantity: "2501", name: "Fall 2026"})

      assert has_element?(
               view,
               "#create-batch-modal-quantity-error",
               "Enter a whole number between 1 and 2,500."
             )

      refute has_element?(view, "#create-batch-modal-name-error")
      assert has_element?(view, ~s(#create-batch-modal-quantity[value="2501"]))
      assert has_element?(view, ~s(#create-batch-modal-name[value="Fall 2026"]))

      submit_batch(view, %{quantity: "3", name: String.duplicate("a", 256)})

      assert has_element?(view, "#create-batch-modal-name-error", "255 characters or fewer")

      assert view |> element("#create-batch-modal-form span[phx-mounted]") |> render() =~
               "create-batch-modal-name"

      assert batches_of(product) == []
    end

    test "a valid submission creates the batch, closes the modal and announces it", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      view = open_list(conn, product)
      open_modal(view)

      pending = submit_batch(view, %{quantity: "100", name: "  Fall 2026 Publisher  "})

      assert pending =~ "Generating 100 codes"
      assert pending =~ "Generating 100 Codes"

      render_async(view, @async_timeout)
      render_async(view, @async_timeout)

      refute has_element?(view, "#create-batch-modal-quantity")

      assert has_element?(
               view,
               ~s(#payment-codes-notice[role="status"]),
               "Created batch “Fall 2026 Publisher” with 100 codes."
             )

      assert [%PaymentCodeBatch{name: "Fall 2026 Publisher", source: :admin} = batch] =
               batches_of(product)

      assert batch.created_by_author_id == admin.id
      assert code_count(batch) == 100
      assert has_element?(view, "#batch-#{batch.id}", "Fall 2026 Publisher")
      assert has_element?(view, "#batch-#{batch.id}", "100")

      event =
        assert_audited(:payment_codes_generated,
          actor: admin,
          source: :ui,
          section_id: product.id,
          entity_id: "#{batch.id}"
        )

      assert event.entity_type == :payment_code_batch
      assert event.details == %{"code_count" => 100}
    end

    test "repeated submissions while generating create one batch", %{conn: conn, product: product} do
      view = open_list(conn, product)
      open_modal(view)

      submit_batch(view, %{quantity: "5", name: "Once"})
      render_submit(view, "create_batch", %{"batch" => %{"quantity" => "5", "name" => "Once"}})
      render_async(view, @async_timeout)
      render_async(view, @async_timeout)

      assert [batch] = batches_of(product)
      assert code_count(batch) == 5
    end

    test "retrying a request whose response was lost returns the batch it created", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      view = open_list(conn, product)
      open_modal(view)

      [request_id] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute(~s(input[name="batch[request_id]"]), "value")

      # The first request committed, but the admin never saw its response.
      {:ok, %{batch: committed}} =
        Paywall.create_named_payment_code_batch(
          {:template, product.id},
          %{"quantity" => "4", "name" => "Lost"},
          admin,
          request_id
        )

      submit_batch(view, %{quantity: "4", name: "Lost"})
      render_async(view, @async_timeout)
      render_async(view, @async_timeout)

      assert has_element?(view, "#payment-codes-notice", "Created batch “Lost” with 4 codes.")
      assert [%{id: id}] = batches_of(product)
      assert id == committed.id
      assert code_count(committed) == 4
      assert audit_events(:payment_codes_generated) == []
    end

    test "a form recovered after a reconnect keeps its request id", %{
      conn: conn,
      product: product
    } do
      view = open_list(conn, product)
      request_id = Ecto.UUID.generate()

      render_change(view, "validate_create_batch", %{
        "batch" => %{"quantity" => "7", "name" => "Recovered", "request_id" => request_id}
      })

      assert has_element?(view, ~s(input[name="batch[request_id]"][value="#{request_id}"]))
      assert has_element?(view, "#create-batch-modal-submit", "Generate 7 Codes")
    end

    test "a failure keeps the values and lets the admin retry", %{conn: conn} do
      priceless = insert(:section, type: :blueprint, requires_payment: true, amount: nil)
      view = open_list(conn, priceless)
      open_modal(view)

      submit_batch(view, %{quantity: "3", name: "No price"})
      render_async(view, @async_timeout)

      assert has_element?(
               view,
               ~s(#create-batch-modal-error[role="alert"]),
               "Nothing was created"
             )

      assert has_element?(view, ~s(#create-batch-modal-name[value="No price"]))
      refute has_element?(view, "#create-batch-modal-submit[disabled]")
      assert batches_of(priceless) == []
    end

    test "cancelling dismisses the modal without creating anything", %{
      conn: conn,
      product: product
    } do
      view = open_list(conn, product)
      open_modal(view)

      view
      |> form("#create-batch-modal-form", batch: %{quantity: "3", name: "Never"})
      |> render_change()

      view |> element("#create-batch-modal-form button", "Cancel") |> render_click()

      refute has_element?(view, "#create-batch-modal-quantity")
      assert batches_of(product) == []

      open_modal(view)
      assert view |> element("[role=dialog]") |> render() =~ "phx-window-keydown"
      render_hook(view, "cancel_create_batch", %{})
      refute has_element?(view, "#create-batch-modal-quantity")
    end

    test "submitting after losing the admin role creates nothing and sends the admin away", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      view = open_list(conn, product)
      open_modal(view)
      remove_admin_role(admin)

      submit_batch(view, %{quantity: "3", name: "Forbidden"})

      flash = assert_redirected(view, "/workspaces/course_author")
      assert flash["error"] == "You are not authorized to access this page."
      assert batches_of(product) == []
    end

    test "a forged submission without an open modal creates nothing", %{
      conn: conn,
      product: product
    } do
      view = open_list(conn, product)

      render_hook(view, "create_batch", %{"batch" => %{"quantity" => "3", "name" => "Forged"}})
      render_hook(view, "create_batch", %{"batch" => "not a map"})

      assert batches_of(product) == []
    end
  end

  describe "a batch's codes" do
    setup [:admin_conn, :create_product]

    setup %{admin: admin, product: product} do
      batch = named_batch(product, admin, 3, "Summer Pilot")

      [redeemed, unused, deactivated] =
        Repo.all(from p in Payment, where: p.payment_code_batch_id == ^batch.id, order_by: p.id)

      course = insert(:section, type: :enrollable, title: "Coffee 101_CCAC")
      student = insert(:user, name: "Joe Smith", given_name: "Joe", family_name: "Smith")
      enrollment = insert(:enrollment, section: course, user: student)

      Repo.update_all(from(p in Payment, where: p.id == ^redeemed.id),
        set: [enrollment_id: enrollment.id, application_date: ~U[2026-08-27 15:00:00Z]]
      )

      Repo.update_all(from(p in Payment, where: p.id == ^deactivated.id),
        set: [code_enabled: false]
      )

      %{batch: batch, redeemed: redeemed, unused: unused, course: course, student: student}
    end

    test "opening a batch shows its codes, statuses and redemption links", %{
      conn: conn,
      product: product,
      batch: batch,
      redeemed: redeemed,
      unused: unused,
      course: course,
      student: student
    } do
      view = open_list(conn, product)

      view |> element("#batch-link-#{batch.id}") |> render_click()

      assert_patch(
        view,
        batch_path(product, batch.id, %{
          "batches_offset" => 0,
          "batches_sort_by" => "created_at",
          "batches_sort_order" => "desc",
          "offset" => 0,
          "sort_by" => "code",
          "sort_order" => "asc"
        })
      )

      render_async(view, @async_timeout)

      assert has_element?(view, "h1#batch-heading[phx-mounted]", "Batch: Summer Pilot")

      detail = render(view)
      for label <- ["Template:", "Cost:", "Total codes:"], do: refute(detail =~ label)

      header =
        conn
        |> get(batch_path(product, batch.id))
        |> html_response(200)
        |> Floki.parse_document!()
        |> Floki.find(".workspace-header h3")
        |> Floki.text()
        |> String.trim()

      assert header == "Intro to Gardening Payment Codes"

      table = view |> element("#payment-codes-table") |> render()

      for label <- ["Payment code", "Status", "Redeemed by", "Redeemed for"],
          do: assert(table =~ label)

      assert has_element?(view, "#code-#{redeemed.id}", Payment.to_human_readable(redeemed.code))
      assert has_element?(view, "#code-#{redeemed.id} [data-status=redeemed]", "Redeemed")
      assert has_element?(view, "#payment-codes-table [data-status=unused]", "Unused")
      assert has_element?(view, "#payment-codes-table [data-status=deactivated]", "Deactivated")

      assert has_element?(
               view,
               ~s(#code-#{redeemed.id} a[href="/sections/#{course.slug}/student_dashboard/#{student.id}/content"]),
               "Joe Smith"
             )

      assert has_element?(view, "#code-#{redeemed.id}", "Aug 27, 2026")

      assert has_element?(
               view,
               ~s(#code-#{redeemed.id} a[href="/sections/#{course.slug}/manage"]),
               "Coffee 101_CCAC"
             )

      unused_row = view |> element("#code-#{unused.id}") |> render()

      refute unused_row =~ "<a"

      assert has_element?(
               view,
               "#download-batch[aria-label=\"Download Payment Codes: Summer Pilot\"]",
               "Download Payment Codes"
             )
    end

    test "returning restores the list's page and sort and focuses the batch's link", %{
      conn: conn,
      product: product,
      batch: batch
    } do
      {:ok, view, _html} =
        live(
          conn,
          batch_path(product, batch.id, %{
            batches_offset: 0,
            batches_sort_by: "name",
            batches_sort_order: "asc"
          })
        )

      render_async(view, @async_timeout)

      view |> element("#return-to-batches") |> render_click()

      assert_patch(
        view,
        payments_path(product, %{
          "focus_batch" => batch.id,
          "offset" => 0,
          "sort_by" => "name",
          "sort_order" => "asc"
        })
      )

      render_async(view, @async_timeout)

      assert has_element?(view, "#batch-link-#{batch.id}[phx-mounted]")
    end

    test "a batch of another template is not found", %{conn: conn, admin: admin, product: product} do
      other = insert(:section, type: :blueprint, amount: Money.new(1, "USD"))
      foreign = named_batch(other, admin, 1, "Foreign")

      {:ok, view, _html} = live(conn, batch_path(product, foreign.id))
      render_async(view, @async_timeout)

      assert_patch(
        view,
        payments_path(product, %{offset: 0, sort_by: "created_at", sort_order: "desc"})
      )

      render_async(view, @async_timeout)

      assert has_element?(
               view,
               "#payment-codes-notice",
               "That batch was not found for this template."
             )

      refute render(view) =~ "Foreign"
    end

    test "keeps the page heading while the batch loads", %{
      conn: conn,
      product: product,
      batch: batch
    } do
      html = conn |> get(batch_path(product, batch.id)) |> html_response(200)

      assert html =~ "Payment Code Batch"
      assert html =~ ~s(id="batch-heading")
      assert html =~ "Loading codes…"
    end

    test "a long unbroken batch name can wrap", %{conn: conn, admin: admin, product: product} do
      long = named_batch(product, admin, 1, String.duplicate("A", 255))

      {:ok, view, _html} = live(conn, batch_path(product, long.id))
      render_async(view, @async_timeout)

      assert has_element?(view, "h1#batch-heading[class*=\"overflow-wrap:anywhere\"]")
    end

    test "a malformed batch id is not found", %{conn: conn, product: product} do
      assert {:error, {kind, %{to: to}}} =
               live(conn, ~p"/authoring/products/#{product.slug}/payments/batches/abc")

      assert kind in [:redirect, :live_redirect]
      assert to =~ "/authoring/products/#{product.slug}/payments"
    end

    test "the batch download links to the batch's export", %{
      conn: conn,
      product: product,
      batch: batch
    } do
      {:ok, view, _html} = live(conn, batch_path(product, batch.id))
      render_async(view, @async_timeout)

      [href] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute("#download-batch", "href")

      assert href =~
               "/authoring/products/#{product.slug}/payments/batches/#{batch.id}/download?return="
    end
  end

  describe "searching" do
    setup [:admin_conn, :create_product]

    setup %{admin: admin, product: product} do
      zephyr = named_batch(product, admin, 2, "Zephyr Bookstore 2026")
      [match_a, match_b] = insert_code_values(product, zephyr, ["QP92QTAA", "QP92QTBB"])

      quokka = named_batch(product, admin, 2, "Quokka Pilot")
      name_only = named_batch(product, admin, 1, "Spring QP92QT trial")
      both = named_batch(product, admin, 1, "QP92QT Promo")
      insert_code_values(product, both, ["QP92QTCC"])

      [other_code | _] =
        Repo.all(
          from p in Payment,
            where: p.payment_code_batch_id == ^zephyr.id and p.id not in ^[match_a.id, match_b.id]
        )

      %{
        zephyr: zephyr,
        quokka: quokka,
        name_only: name_only,
        both: both,
        match_a: match_a,
        match_b: match_b,
        other_code: other_code
      }
    end

    defp search(view, form, text),
      do: view |> form("##{form}", %{text_search: text}) |> render_change()

    defp announcement_text(html, region) do
      [element] = html |> Floki.parse_document!() |> Floki.find(region)
      Floki.text(element)
    end

    defp link_query(view, batch) do
      [href] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute("#batch-link-#{batch.id}", "href")

      href |> URI.parse() |> Map.get(:query) |> URI.decode_query()
    end

    test "a search by name lists only the matching batches, from the first page", %{
      conn: conn,
      product: product,
      zephyr: zephyr,
      quokka: quokka
    } do
      view = open_list(conn, product, %{offset: 20, sort_by: "name", sort_order: "asc"})

      assert has_element?(view, "#payment-batches-toolbar #payment-batches-search")

      search(view, "payment-batches-search", " quokka ")

      assert_patch(
        view,
        payments_path(product, %{
          "offset" => 0,
          "sort_by" => "name",
          "sort_order" => "asc",
          "text_search" => "quokka"
        })
      )

      render_async(view, @async_timeout)

      assert has_element?(view, "#batch-#{quokka.id}")
      refute has_element?(view, "#batch-#{zephyr.id}")
      refute has_element?(view, "#batch-#{quokka.id}", "matching code")
      refute Map.has_key?(link_query(view, quokka), "text_search")
      assert link_query(view, quokka)["batches_text_search"] == "quokka"
    end

    test "only a batch found by one of its codes carries the search into its codes", %{
      conn: conn,
      product: product,
      zephyr: zephyr,
      name_only: name_only,
      both: both
    } do
      view = open_list(conn, product, %{text_search: "qp92qt"})

      assert has_element?(view, "#batch-#{zephyr.id}", "2 matching codes")
      assert has_element?(view, "#batch-#{both.id}", "1 matching code")
      refute has_element?(view, "#batch-#{name_only.id}", "matching code")

      assert link_query(view, zephyr)["text_search"] == "qp92qt"
      assert link_query(view, both)["text_search"] == "qp92qt"
      refute Map.has_key?(link_query(view, name_only), "text_search")
    end

    test "opening a batch found by a code shows only its matching codes, highlighted", %{
      conn: conn,
      product: product,
      zephyr: zephyr,
      match_a: match_a,
      match_b: match_b,
      other_code: other_code
    } do
      view = open_list(conn, product, %{text_search: "qp92qt"})
      view |> element("#batch-link-#{zephyr.id}") |> render_click()
      render_async(view, @async_timeout)

      assert has_element?(view, ~s(#payment-codes-search-input[value="qp92qt"]))
      assert has_element?(view, "#code-#{match_a.id} mark", "QP92-QT")
      assert has_element?(view, "#code-#{match_b.id}")
      refute has_element?(view, "#code-#{other_code.id}")
    end

    test "searching a batch's codes filters them, from the first page, and both clear controls bring them back",
         %{conn: conn, product: product, zephyr: zephyr, match_a: match_a, match_b: match_b} do
      {:ok, view, _html} = live(conn, batch_path(product, zephyr.id, %{offset: 20}))
      render_async(view, @async_timeout)

      assert has_element?(view, "#payment-codes-toolbar #payment-codes-search")

      html = search(view, "payment-codes-search", "qp92qtaa")

      assert html =~ ~s(value="qp92qtaa")

      assert_patch(
        view,
        batch_path(product, zephyr.id, %{
          "batches_offset" => 0,
          "batches_sort_by" => "created_at",
          "batches_sort_order" => "desc",
          "offset" => 0,
          "sort_by" => "code",
          "sort_order" => "asc",
          "text_search" => "qp92qtaa"
        })
      )

      render_async(view, @async_timeout)

      assert has_element?(view, "#code-#{match_a.id}")
      refute has_element?(view, "#code-#{match_b.id}")
      assert has_element?(view, "#payment-codes-announcement", "1 code matches “qp92qtaa”.")

      loading = search(view, "payment-codes-search", "zzzz")
      assert announcement_text(loading, "#payment-codes-announcement") == ""
      render_async(view, @async_timeout)

      assert has_element?(view, "#payment-codes-no-match", "No codes in this batch match “zzzz”.")
      view |> element("#payment-codes-no-match button", "Clear Search") |> render_click()
      assert_push_event(view, "js-exec", %{to: "#payment-codes-search-input", attr: "data-focus"})
      render_async(view, @async_timeout)

      assert has_element?(view, ~s(#payment-codes-search-input[value=""]))
      assert has_element?(view, "#code-#{match_b.id}")
      assert has_element?(view, "#payment-codes-announcement", "Showing all 4 codes.")

      search(view, "payment-codes-search", "qp92qtbb")
      render_async(view, @async_timeout)
      view |> element("#payment-codes-search-input-clear") |> render_click()
      assert_push_event(view, "js-exec", %{to: "#payment-codes-search-input", attr: "data-focus"})
      render_async(view, @async_timeout)

      assert has_element?(view, "#code-#{match_a.id}")
      assert has_element?(view, "#code-#{match_b.id}")
    end

    test "the list's no-match state names the search and clears it", %{
      conn: conn,
      product: product,
      quokka: quokka
    } do
      view = open_list(conn, product)

      assert view |> element("#payment-code-batches-announcement") |> render() =~ ~r/>\s*<\/p>/

      search(view, "payment-batches-search", "zzzz")
      render_async(view, @async_timeout)

      assert has_element?(view, "#payment-code-batches-no-match", "No batches match “zzzz”.")
      assert has_element?(view, "#payment-code-batches-announcement", "No batches match “zzzz”.")
      refute has_element?(view, "#payment-code-batches-empty")

      loading =
        view
        |> element("#payment-code-batches-no-match button", "Clear Search")
        |> render_click()

      assert announcement_text(loading, "#payment-code-batches-announcement") == ""

      assert_push_event(view, "js-exec", %{
        to: "#payment-batches-search-input",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)

      assert has_element?(view, "#batch-#{quokka.id}")
      assert has_element?(view, "#payment-code-batches-announcement", "Showing all 4 batches.")
    end

    test "replaying the same search keeps the page and announces nothing", %{
      conn: conn,
      product: product
    } do
      view = open_list(conn, product, %{text_search: "qp92qt", offset: 1, sort_by: "name"})

      assert [_, _] =
               view
               |> render()
               |> Floki.parse_document!()
               |> Floki.find("#payment-code-batches-table tbody tr")

      html = search(view, "payment-batches-search", "qp92qt")
      render_async(view, @async_timeout)

      assert html =~ ~s(value="qp92qt")

      assert [_, _] =
               view
               |> render()
               |> Floki.parse_document!()
               |> Floki.find("#payment-code-batches-table tbody tr")

      assert view |> element("#payment-code-batches-announcement") |> render() =~ ~r/>\s*<\/p>/
    end

    test "returning from a searched batch restores the list's search, page and sort", %{
      conn: conn,
      product: product,
      zephyr: zephyr,
      quokka: quokka
    } do
      {:ok, view, _html} =
        live(
          conn,
          batch_path(product, zephyr.id, %{
            batches_offset: 0,
            batches_sort_by: "name",
            batches_sort_order: "asc",
            batches_text_search: "qp92qt",
            text_search: "qp92qt"
          })
        )

      render_async(view, @async_timeout)
      view |> element("#return-to-batches") |> render_click()

      assert_patch(
        view,
        payments_path(product, %{
          "focus_batch" => zephyr.id,
          "offset" => 0,
          "sort_by" => "name",
          "sort_order" => "asc",
          "text_search" => "qp92qt"
        })
      )

      render_async(view, @async_timeout)

      assert has_element?(view, "#batch-link-#{zephyr.id}[phx-mounted]")
      assert has_element?(view, ~s(#payment-batches-search-input[value="qp92qt"]))
      refute has_element?(view, "#batch-#{quokka.id}")
    end

    test "the downloads keep the whole batch on the list and the search inside a batch", %{
      conn: conn,
      product: product,
      zephyr: zephyr
    } do
      view = open_list(conn, product, %{text_search: "qp92qt"})

      [row_href] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute("#download-batch-#{zephyr.id}", "href")

      row_query = row_href |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      refute Map.has_key?(row_query, "text_search")
      assert row_query["return"] =~ "text_search=qp92qt"

      {:ok, view, _html} =
        live(
          conn,
          batch_path(product, zephyr.id, %{batches_text_search: "zep", text_search: "qp92qt"})
        )

      render_async(view, @async_timeout)

      [detail_href] =
        view |> render() |> Floki.parse_document!() |> Floki.attribute("#download-batch", "href")

      detail_query = detail_href |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert detail_query["text_search"] == "qp92qt"

      return_query =
        detail_query["return"] |> URI.parse() |> Map.get(:query) |> URI.decode_query()

      assert return_query["text_search"] == "qp92qt"
      assert return_query["batches_text_search"] == "zep"
    end

    test "a failed search keeps its text and Retry runs the same search again and announces it",
         %{
           conn: conn,
           product: product,
           zephyr: zephyr,
           both: both,
           match_a: match_a,
           match_b: match_b
         } do
      view = open_list(conn, product)
      {:ok, detail, _html} = live(conn, batch_path(product, zephyr.id))
      render_async(detail, @async_timeout)

      without_code_encoder(fn ->
        capture_log(fn ->
          search(view, "payment-batches-search", "qp92qtc")
          render_async(view, @async_timeout)
          search(detail, "payment-codes-search", "qp92qtaa")
          render_async(detail, @async_timeout)
        end)

        assert has_element?(view, "#payment-code-batches-state", "could not be loaded")
        assert has_element?(view, ~s(#payment-batches-search-input[value="qp92qtc"]))
        assert has_element?(detail, "#payment-codes-state", "could not be loaded")
        assert has_element?(detail, ~s(#payment-codes-search-input[value="qp92qtaa"]))
      end)

      view |> element("#payment-code-batches-state button", "Retry") |> render_click()
      render_async(view, @async_timeout)

      refute has_element?(view, "#payment-code-batches-state", "could not be loaded")
      assert has_element?(view, "#batch-#{both.id}")
      refute has_element?(view, "#batch-#{zephyr.id}")

      assert has_element?(
               view,
               "#payment-code-batches-announcement",
               "1 batch matches “qp92qtc”."
             )

      detail |> element("#payment-codes-state button", "Retry") |> render_click()
      render_async(detail, @async_timeout)

      refute has_element?(detail, "#payment-codes-state", "could not be loaded")
      assert has_element?(detail, "#code-#{match_a.id}")
      refute has_element?(detail, "#code-#{match_b.id}")
      assert has_element?(detail, "#payment-codes-announcement", "1 code matches “qp92qtaa”.")
    end

    test "a list result or failure that arrives during a batch search leaves its announcement alone",
         %{conn: conn, product: product, zephyr: zephyr} do
      for list_result <- [{:ok, %{rows: [], total_count: 0}}, {:exit, :boom}] do
        socket = searching_codes(conn, product, zephyr, "qp92qtaa")

        {{:noreply, socket}, _log} =
          with_log(fn -> PaymentsView.handle_async(:batches, list_result, socket) end)

        assert socket.assigns.announcement == nil

        {:noreply, socket} =
          PaymentsView.handle_async({:detail, zephyr.id}, codes_result(socket, zephyr), socket)

        assert socket.assigns.announcement == "1 code matches “qp92qtaa”."
      end
    end

    test "opening a batch drops the list search's pending announcement", %{
      conn: conn,
      product: product,
      quokka: quokka
    } do
      view = open_list(conn, product)
      socket = :sys.get_state(view.pid).socket

      {:noreply, socket} =
        PaymentsView.handle_event("search", %{"text_search" => "quokka"}, socket)

      {:noreply, socket} = PaymentsView.handle_params(%{"text_search" => "quokka"}, "", socket)
      await_async_task()

      socket = Phoenix.Component.assign(socket, :live_action, :batch)

      {:noreply, socket} =
        PaymentsView.handle_params(%{"batch_id" => "#{quokka.id}"}, "", socket)

      await_async_task()

      list =
        PaymentCodeBatches.browse_batches(
          socket.assigns.scope,
          %{text_search: "quokka"},
          %Paging{offset: 0, limit: 20},
          %Sorting{field: :created_at, direction: :desc}
        )

      {:noreply, socket} = PaymentsView.handle_async(:batches, {:ok, list}, socket)

      assert socket.assigns.announcement == nil
    end

    test "creating a batch during a search shows the default list with the new batch", %{
      conn: conn,
      product: product
    } do
      view = open_list(conn, product, %{text_search: "quokka"})
      open_modal(view)
      submit_batch(view, %{quantity: "1", name: "Brand New"})
      render_async(view, @async_timeout)

      assert_patch(
        view,
        payments_path(product, %{offset: 0, sort_by: "created_at", sort_order: "desc"})
      )

      render_async(view, @async_timeout)
      assert has_element?(view, "#payment-code-batches-table", "Brand New")
    end
  end

  describe "filtering a batch's codes by status" do
    setup [:admin_conn, :create_product]

    setup %{admin: admin, product: product} do
      batch = named_batch(product, admin, 22, "Quokka Status Pilot")

      [deactivated, inconsistent | _] =
        Repo.all(from p in Payment, where: p.payment_code_batch_id == ^batch.id, order_by: p.id)

      [match_unused, match_redeemed, match_deactivated] =
        insert_code_values(product, batch, ["QP92QTAA", "QP92QTBB", "QP92QTCC"])

      enrollment =
        insert(:enrollment, section: insert(:section, type: :enrollable), user: insert(:user))

      Repo.update_all(from(p in Payment, where: p.id in ^[deactivated.id, match_deactivated.id]),
        set: [code_enabled: false]
      )

      Repo.update_all(from(p in Payment, where: p.id == ^match_redeemed.id),
        set: [enrollment_id: enrollment.id, application_date: ~U[2026-08-27 15:00:00Z]]
      )

      Repo.update_all(from(p in Payment, where: p.id == ^inconsistent.id),
        set: [application_date: ~U[2026-08-27 15:00:00Z]]
      )

      unused_ids =
        Repo.all(
          from p in Payment,
            where:
              p.payment_code_batch_id == ^batch.id and
                p.id not in ^[
                  deactivated.id,
                  inconsistent.id,
                  match_redeemed.id,
                  match_deactivated.id
                ],
            select: p.id
        )

      %{
        batch: batch,
        deactivated: deactivated,
        inconsistent: inconsistent,
        match_unused: match_unused,
        match_redeemed: match_redeemed,
        match_deactivated: match_deactivated,
        unused_ids: Enum.sort(unused_ids)
      }
    end

    defp listed_code_ids(view) do
      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.attribute("#payment-codes-table tbody tr", "id")
      |> Enum.map(fn "code-" <> id -> String.to_integer(id) end)
    end

    defp download_href(view) do
      [href] =
        view |> render() |> Floki.parse_document!() |> Floki.attribute("#download-batch", "href")

      href
    end

    defp exported_codes(conn, href) do
      response = get(conn, href)
      assert response.status == 200
      response.resp_body |> NimbleCSV.RFC4180.parse_string() |> Enum.map(&hd/1) |> Enum.sort()
    end

    defp readable_codes(ids) do
      Repo.all(from p in Payment, where: p.id in ^ids, select: p.code)
      |> Enum.map(&Payment.to_human_readable/1)
      |> Enum.sort()
    end

    defp choose_status(view, status) do
      option = if status == "", do: "none", else: status
      view |> element("#payment-codes-status-options-#{option}") |> render_click()
    end

    defp status_text_id(view) do
      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.attribute(
        ~s(#payment-codes-status-trigger [id^="payment-codes-status-text-"]),
        "id"
      )
      |> List.first()
    end

    defp selected_status(view) do
      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.attribute(~s(#payment-codes-status-options [aria-current="true"]), "id")
      |> Enum.map(fn
        "payment-codes-status-options-none" -> ""
        "payment-codes-status-options-" <> status -> status
      end)
    end

    test "a status lists its codes on every page from the first one, and paging keeps it", %{
      conn: conn,
      product: product,
      batch: batch,
      unused_ids: unused_ids
    } do
      assert length(unused_ids) == 21

      {:ok, view, _html} = live(conn, batch_path(product, batch.id, %{offset: 20}))
      render_async(view, @async_timeout)

      assert has_element?(view, "#payment-codes-toolbar #payment-codes-status")
      assert selected_status(view) == [""]

      choose_status(view, "unused")

      assert_patch(
        view,
        batch_path(product, batch.id, %{
          "batches_offset" => 0,
          "batches_sort_by" => "created_at",
          "batches_sort_order" => "desc",
          "offset" => 0,
          "sort_by" => "code",
          "sort_order" => "asc",
          "status" => "unused"
        })
      )

      refute_push_event(view, "js-exec", %{to: "#payment-codes-status-trigger"})
      render_async(view, @async_timeout)

      assert selected_status(view) == ["unused"]

      assert has_element?(
               view,
               "#payment-codes-announcement",
               "21 codes match the current search or filters."
             )

      first_page = listed_code_ids(view)
      assert length(first_page) == 20

      render_click(view, "paged_table_page_change", %{"offset" => "20"})

      assert_patch(
        view,
        batch_path(product, batch.id, %{
          "batches_offset" => 0,
          "batches_sort_by" => "created_at",
          "batches_sort_order" => "desc",
          "offset" => 20,
          "sort_by" => "code",
          "sort_order" => "asc",
          "status" => "unused"
        })
      )

      render_async(view, @async_timeout)

      assert Enum.sort(first_page ++ listed_code_ids(view)) == unused_ids
    end

    test "each mount and each applied status render the Status filter's text in new elements", %{
      conn: conn,
      product: product,
      batch: batch
    } do
      {:ok, view, _html} = live(conn, batch_path(product, batch.id))
      {:ok, other_mount, _html} = live(conn, batch_path(product, batch.id))
      render_async(view, @async_timeout)

      before = status_text_id(view)
      assert before =~ "payment-codes-status-text-"
      assert status_text_id(other_mount) != before

      choose_status(view, "unused")
      render_async(view, @async_timeout)

      assert selected_status(view) == ["unused"]
      assert status_text_id(view) != before
    end

    test "a status and a search must both match, and All keeps the search", %{
      conn: conn,
      product: product,
      batch: batch,
      match_unused: match_unused,
      match_redeemed: match_redeemed,
      match_deactivated: match_deactivated
    } do
      {:ok, view, _html} = live(conn, batch_path(product, batch.id, %{text_search: "qp92qt"}))
      render_async(view, @async_timeout)

      choose_status(view, "unused")
      render_async(view, @async_timeout)

      assert listed_code_ids(view) == [match_unused.id]
      assert has_element?(view, ~s(#payment-codes-search-input[value="qp92qt"]))

      assert has_element?(
               view,
               "#payment-codes-announcement",
               "1 code matches the current search or filters."
             )

      choose_status(view, "")

      assert_patch(
        view,
        batch_path(product, batch.id, %{
          "batches_offset" => 0,
          "batches_sort_by" => "created_at",
          "batches_sort_order" => "desc",
          "offset" => 0,
          "sort_by" => "code",
          "sort_order" => "asc",
          "text_search" => "qp92qt"
        })
      )

      render_async(view, @async_timeout)

      assert Enum.sort(listed_code_ids(view)) ==
               Enum.sort([match_unused.id, match_redeemed.id, match_deactivated.id])

      assert has_element?(view, "#payment-codes-announcement", "3 codes match “qp92qt”.")
    end

    test "an inconsistent code is listed only without a status, and a status a link cannot choose is ignored",
         %{
           conn: conn,
           product: product,
           batch: batch,
           inconsistent: inconsistent,
           deactivated: deactivated,
           match_deactivated: match_deactivated
         } do
      # Sorted by status, the inconsistent code is the last of the 25, on the second page.
      {:ok, view, _html} =
        live(
          conn,
          batch_path(product, batch.id, %{sort_by: "status", offset: 20, status: "inconsistent"})
        )

      render_async(view, @async_timeout)

      listed = listed_code_ids(view)
      assert inconsistent.id in listed
      assert length(listed) == 5
      assert selected_status(view) == [""]

      {:ok, view, _html} = live(conn, batch_path(product, batch.id, %{status: "deactivated"}))
      render_async(view, @async_timeout)

      assert selected_status(view) == ["deactivated"]

      assert Enum.sort(listed_code_ids(view)) ==
               Enum.sort([deactivated.id, match_deactivated.id])
    end

    test "a batch's status is a chip; removing it keeps the search and returns focus to the Status filter",
         %{conn: conn, product: product, batch: batch} do
      {:ok, view, _html} =
        live(
          conn,
          batch_path(product, batch.id, %{offset: 20, text_search: "qp92qt", status: "unused"})
        )

      render_async(view, @async_timeout)

      assert has_element?(view, "#payment-codes-chips-status", "Status: Unused")

      view |> element("#payment-codes-chips-status button") |> render_click()

      assert_patch(
        view,
        batch_path(product, batch.id, %{
          "batches_offset" => 0,
          "batches_sort_by" => "created_at",
          "batches_sort_order" => "desc",
          "offset" => 0,
          "sort_by" => "code",
          "sort_order" => "asc",
          "text_search" => "qp92qt"
        })
      )

      assert_push_event(view, "js-exec", %{
        to: "#payment-codes-status-trigger",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)

      refute has_element?(view, "#payment-codes-chips")
      assert has_element?(view, "#payment-codes-announcement", "3 codes match “qp92qt”.")
    end

    test "Clear All Filters drops the status and keeps the search; Clear Search keeps the status",
         %{conn: conn, product: product, batch: batch} do
      {:ok, view, _html} =
        live(
          conn,
          batch_path(product, batch.id, %{offset: 20, text_search: "qp92qt", status: "unused"})
        )

      render_async(view, @async_timeout)

      view |> element("#payment-codes-clear-filters") |> render_click()

      assert_patch(
        view,
        batch_path(product, batch.id, %{
          "batches_offset" => 0,
          "batches_sort_by" => "created_at",
          "batches_sort_order" => "desc",
          "offset" => 0,
          "sort_by" => "code",
          "sort_order" => "asc",
          "text_search" => "qp92qt"
        })
      )

      assert_push_event(view, "js-exec", %{
        to: "#payment-codes-status-trigger",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)

      assert selected_status(view) == [""]
      assert has_element?(view, "#payment-codes-announcement", "3 codes match “qp92qt”.")
      assert has_element?(view, "#payment-codes-clear-filters[disabled]")

      choose_status(view, "unused")
      render_async(view, @async_timeout)
      refute has_element?(view, "#payment-codes-clear-filters[disabled]")

      view |> element("#payment-codes-search-input-clear") |> render_click()

      assert_patch(
        view,
        batch_path(product, batch.id, %{
          "batches_offset" => 0,
          "batches_sort_by" => "created_at",
          "batches_sort_order" => "desc",
          "offset" => 0,
          "sort_by" => "code",
          "sort_order" => "asc",
          "status" => "unused"
        })
      )

      render_async(view, @async_timeout)

      assert selected_status(view) == ["unused"]

      assert has_element?(
               view,
               "#payment-codes-announcement",
               "21 codes match the current search or filters."
             )
    end

    test "with no code in a status, the page says the criteria match nothing and clears them", %{
      conn: conn,
      product: product,
      batch: batch
    } do
      {:ok, view, _html} = live(conn, batch_path(product, batch.id, %{text_search: "zzzz"}))
      render_async(view, @async_timeout)

      choose_status(view, "unused")
      render_async(view, @async_timeout)

      assert has_element?(
               view,
               "#payment-codes-no-match",
               "No codes match the current search or filters."
             )

      assert has_element?(view, "#payment-codes-no-match button", "Clear Search")

      assert has_element?(
               view,
               "#payment-codes-announcement",
               "No codes match the current search or filters."
             )

      {:ok, view, _html} = live(conn, batch_path(product, batch.id, %{status: "invalidated"}))
      render_async(view, @async_timeout)

      assert has_element?(
               view,
               "#payment-codes-no-match",
               "No codes match the current search or filters."
             )

      refute has_element?(view, "#payment-codes-no-match button", "Clear Search")
      view |> element("#payment-codes-no-match button", "Clear All Filters") |> render_click()

      assert_push_event(view, "js-exec", %{
        to: "#payment-codes-status-trigger",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)

      assert length(listed_code_ids(view)) == 20
      assert has_element?(view, "#payment-codes-announcement", "Showing all 25 codes.")
    end

    test "filtering after losing the admin role sends the admin away", %{
      conn: conn,
      admin: admin,
      product: product,
      batch: batch
    } do
      {:ok, status_view, _html} = live(conn, batch_path(product, batch.id, %{status: "unused"}))
      {:ok, clear_view, _html} = live(conn, batch_path(product, batch.id, %{status: "unused"}))
      render_async(status_view, @async_timeout)
      render_async(clear_view, @async_timeout)
      remove_admin_role(admin)

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               choose_status(status_view, "deactivated")

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               clear_view |> element("#payment-codes-clear-filters") |> render_click()
    end

    test "the batch download exports what the page lists, and its return keeps the criteria", %{
      conn: conn,
      product: product,
      batch: batch,
      match_unused: match_unused,
      unused_ids: unused_ids
    } do
      {:ok, view, _html} =
        live(
          conn,
          batch_path(product, batch.id, %{
            batches_text_search: "quokka",
            text_search: "qp92qt",
            status: "unused"
          })
        )

      render_async(view, @async_timeout)

      href = download_href(view)
      assert exported_codes(conn, href) == readable_codes([match_unused.id])

      query = href |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert query["status"] == "unused"
      assert query["text_search"] == "qp92qt"

      return_query = query["return"] |> URI.parse() |> Map.get(:query) |> URI.decode_query()
      assert return_query["status"] == "unused"
      assert return_query["text_search"] == "qp92qt"
      assert return_query["batches_text_search"] == "quokka"
      refute Map.has_key?(return_query, "batches_status")

      {:ok, view, _html} = live(conn, batch_path(product, batch.id, %{status: "unused"}))
      render_async(view, @async_timeout)

      assert length(listed_code_ids(view)) == 20
      assert exported_codes(conn, download_href(view)) == readable_codes(unused_ids)
    end

    test "choosing the status already applied keeps the page and announces nothing", %{
      conn: conn,
      product: product,
      batch: batch
    } do
      {:ok, view, _html} =
        live(conn, batch_path(product, batch.id, %{status: "unused", offset: 20}))

      render_async(view, @async_timeout)
      assert length(listed_code_ids(view)) == 1

      choose_status(view, "unused")
      refute_push_event(view, "js-exec", %{to: "#payment-codes-status-trigger"})
      render_async(view, @async_timeout)

      assert length(listed_code_ids(view)) == 1
      assert view |> element("#payment-codes-announcement") |> render() =~ ~r/>\s*<\/p>/
    end

    test "the batch list's Apply sent to a batch page changes nothing", %{
      conn: conn,
      product: product,
      batch: batch
    } do
      {:ok, view, _html} = live(conn, batch_path(product, batch.id, %{status: "unused"}))
      render_async(view, @async_timeout)

      render_hook(view, "apply_filters", %{
        "created_after" => "",
        "created_before" => "",
        "created_by" => ""
      })

      refute_patch(view)
      assert has_element?(view, "h1", "Batch: #{batch.name}")
      assert selected_status(view) == ["unused"]
    end
  end

  describe "filtering the batch list" do
    setup [:admin_conn, :create_product]

    setup %{admin: admin, product: product} do
      hal = insert(:author, name: "Hal Turner", given_name: "Hal", family_name: "Turner")
      mia = insert(:author, name: "Mia Bowen", given_name: "Mia", family_name: "Bowen")

      batch = fn name, author, created_at, source ->
        batch = named_batch(product, admin, 1, name)

        Repo.update_all(from(b in PaymentCodeBatch, where: b.id == ^batch.id),
          set: [
            created_by_author_id: author && author.id,
            created_at: created_at,
            source: source
          ]
        )

        batch
      end

      batches = %{
        hal_early: batch.("Hal winter", hal, ~U[2026-02-15 10:00:00Z], :admin),
        hal_spring: batch.("Hal spring", hal, ~U[2026-03-10 10:00:00Z], :admin),
        hal_march: batch.("Hal march", hal, ~U[2026-03-20 10:00:00Z], :admin),
        hal_late: batch.("Hal summer", hal, ~U[2026-04-20 10:00:00Z], :admin),
        mia_spring: batch.("Mia spring", mia, ~U[2026-03-12 10:00:00Z], :admin),
        api_spring: batch.("Api spring", nil, ~U[2026-03-15 10:00:00Z], :api)
      }

      other_template =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

      foreign = insert(:author, name: "Ada Foreign", given_name: "Ada", family_name: "Foreign")

      {:ok, %{batch: foreign_batch}} =
        Paywall.create_named_payment_code_batch(
          {:template, other_template.id},
          %{"quantity" => 1, "name" => "Foreign"},
          foreign,
          Ecto.UUID.generate()
        )

      %{hal: hal, mia: mia, foreign: foreign, foreign_batch: foreign_batch}
      |> Map.merge(batches)
      |> Map.put(:all_ids, batches |> Map.values() |> Enum.map(& &1.id) |> Enum.sort())
    end

    defp listed_batch_ids(view) do
      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.attribute("#payment-code-batches-table tbody tr", "id")
      |> Enum.map(fn "batch-" <> id -> String.to_integer(id) end)
      |> Enum.sort()
    end

    defp ids(batches), do: batches |> Enum.map(& &1.id) |> Enum.sort()

    defp apply_filters(view, params) do
      {chosen, typed} = Map.split(params, [:created_by])

      for {_, creator} <- chosen, creator != "" do
        assert has_element?(view, ~s(#payment-batches-filters-panel [id$="-options-#{creator}"]))
      end

      view |> form("#payment-batches-filters-panel form", typed) |> render_submit(chosen)
    end

    defp shown_creator(view) do
      key = form_key_of(filter_form_id(view))

      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.find("#payment-batches-filters-created_by-#{key}-text > span:not([hidden])")
      |> Enum.map(&Floki.text/1)
    end

    defp filter_form_id(view) do
      [id] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute("#payment-batches-filters-panel form", "id")

      id
    end

    defp form_key_of("payment-batches-filters-form-" <> key), do: key

    defp panel_open?(view),
      do: has_element?(view, ~s(#payment-batches-filters-button[aria-expanded="true"]))

    defp focus_command(view, selector) do
      [command] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute(selector, "data-focus")

      Jason.decode!(command)
    end

    defp return_query(view) do
      [href] =
        view
        |> render()
        |> Floki.parse_document!()
        |> Floki.attribute("#return-to-batches", "href")

      href |> URI.parse() |> Map.get(:query) |> URI.decode_query()
    end

    defp refute_patch(view),
      do:
        assert_raise(ArgumentError, ~r/to patch, but got none/, fn -> assert_patch(view, 100) end)

    @dropped "Some filters in this link were not valid and were not applied."

    test "applied filters list the batches meeting them all, from the first page; each clear keeps the rest",
         %{conn: conn, product: product, hal: hal} = c do
      view =
        open_list(conn, product, %{
          offset: 20,
          sort_by: "name",
          sort_order: "asc",
          text_search: "spring"
        })

      assert has_element?(view, "#payment-batches-toolbar #payment-batches-filters-button")
      refute has_element?(view, "#payment-batches-filters-button [data-filters-applied]")
      assert has_element?(view, "#payment-batches-filters-clear[disabled]")

      view |> element("#payment-batches-filters-button") |> render_click()
      assert panel_open?(view)

      assert_push_event(view, "js-exec", %{
        to: ~s(#payment-batches-filters-panel input[name="created_after"]),
        attr: "data-focus"
      })

      assert focus_command(view, ~s(#payment-batches-filters-panel input[name="created_after"])) ==
               [["focus", %{}]]

      apply_filters(view, %{
        created_after: "2026-03-01T00:00",
        created_before: "2026-03-31T23:59",
        created_by: "author-#{hal.id}"
      })

      assert_patch(
        view,
        payments_path(product, %{
          "created_after" => "2026-03-01T00:00",
          "created_before" => "2026-03-31T23:59",
          "created_by" => "author-#{hal.id}",
          "offset" => 0,
          "sort_by" => "name",
          "sort_order" => "asc",
          "text_search" => "spring"
        })
      )

      assert_push_event(view, "js-exec", %{
        to: "#payment-batches-filters-button",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)

      refute panel_open?(view)
      assert listed_batch_ids(view) == ids([c.hal_spring])

      assert has_element?(
               view,
               "#payment-code-batches-announcement",
               "1 batch matches the current search or filters."
             )

      assert has_element?(view, "#payment-batches-filters-button .sr-only", "3 filters applied")
      refute has_element?(view, "#payment-batches-filters-clear[disabled]")

      view |> element("#payment-batches-search-input-clear") |> render_click()
      render_async(view, @async_timeout)

      assert listed_batch_ids(view) == ids([c.hal_spring, c.hal_march])

      view |> element("#payment-batches-filters-clear") |> render_click()

      assert_patch(
        view,
        payments_path(product, %{"offset" => 0, "sort_by" => "name", "sort_order" => "asc"})
      )

      assert_push_event(view, "js-exec", %{
        to: "#payment-batches-filters-button",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)

      assert listed_batch_ids(view) == c.all_ids
      assert has_element?(view, "#payment-code-batches-announcement", "Showing all 6 batches.")
      assert has_element?(view, "#payment-batches-filters-clear[disabled]")

      view = open_list(conn, product, %{created_by: "author-#{hal.id}", text_search: "spring"})
      assert listed_batch_ids(view) == ids([c.hal_spring])
      view |> element("#payment-batches-filters-clear") |> render_click()

      assert_patch(
        view,
        payments_path(product, %{
          "offset" => 0,
          "sort_by" => "created_at",
          "sort_order" => "desc",
          "text_search" => "spring"
        })
      )

      render_async(view, @async_timeout)
      assert listed_batch_ids(view) == ids([c.hal_spring, c.mia_spring, c.api_spring])
    end

    test "each mount renders its own filter form, so a reconnect does not bring back a draft", %{
      conn: conn,
      product: product
    } do
      assert filter_form_id(open_list(conn, product)) != filter_form_id(open_list(conn, product))
    end

    test "a rejected range keeps the panel open with every typed value and changes nothing; Cancel shows the applied values in a new form",
         %{conn: conn, product: product, hal: hal, mia: mia} = c do
      view = open_list(conn, product, %{created_by: "author-#{hal.id}"})
      hal_ids = ids([c.hal_early, c.hal_spring, c.hal_march, c.hal_late])
      assert listed_batch_ids(view) == hal_ids

      view |> element("#payment-batches-filters-button") |> render_click()
      form_before = filter_form_id(view)

      apply_filters(view, %{
        created_after: "2026-03-15T09:00",
        created_before: "2026-03-05T09:00",
        created_by: "author-#{mia.id}"
      })

      refute_patch(view)
      assert panel_open?(view)

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel input[name="created_before"][aria-invalid="true"])
             )

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel [role="alert"]),
               "The before date must be later than the after date."
             )

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel input[name="created_after"][value="2026-03-15T09:00"])
             )

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel input[name="created_before"][value="2026-03-05T09:00"])
             )

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel input[name="created_by"][value="author-#{mia.id}"])
             )

      assert shown_creator(view) == ["Mia Bowen"]
      assert listed_batch_ids(view) == hal_ids
      assert has_element?(view, "#payment-batches-filters-button .sr-only", "1 filter applied")

      for field <- ["created_by", "created_after", "created_before"] do
        assert has_element?(view, "#payment-batches-filters-#{field}-#{form_key_of(form_before)}")
      end

      view |> element("#payment-batches-filters-panel button", "Cancel") |> render_click()

      assert_push_event(view, "js-exec", %{
        to: "#payment-batches-filters-button",
        attr: "data-focus"
      })

      refute panel_open?(view)
      refute has_element?(view, ~s(#payment-batches-filters-panel [role="alert"]))
      refute filter_form_id(view) == form_before

      for field <- ["created_by", "created_after", "created_before"] do
        refute has_element?(view, "#payment-batches-filters-#{field}-#{form_key_of(form_before)}")

        assert has_element?(
                 view,
                 "#payment-batches-filters-#{field}-#{form_key_of(filter_form_id(view))}"
               )
      end

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel input[name="created_by"][value="author-#{hal.id}"])
             )

      assert shown_creator(view) == ["Hal Turner"]

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel input[name="created_after"][value=""])
             )
    end

    test "each applied filter is a chip; removing one keeps the rest and the search, from the first page, and moves focus to a remaining chip or Filter",
         %{conn: conn, product: product, hal: hal} = c do
      view =
        open_list(conn, product, %{
          offset: 20,
          sort_by: "name",
          sort_order: "asc",
          text_search: "spring",
          created_after: "2026-03-01T00:00",
          created_by: "author-#{hal.id}"
        })

      assert has_element?(
               view,
               "#payment-batches-chips-created_after",
               "After: Mar 1, 2026 12:00 AM"
             )

      assert has_element?(view, "#payment-batches-chips-created_by", "Created by: Hal Turner")
      refute has_element?(view, "#payment-batches-chips-created_before")
      refute has_element?(view, "#payment-batches-chips-text_search")

      view |> element("#payment-batches-chips-created_after button") |> render_click()

      assert_patch(
        view,
        payments_path(product, %{
          "created_by" => "author-#{hal.id}",
          "offset" => 0,
          "sort_by" => "name",
          "sort_order" => "asc",
          "text_search" => "spring"
        })
      )

      assert_push_event(view, "js-exec", %{
        to: "#payment-batches-chips-created_by",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)

      refute has_element?(view, "#payment-batches-chips-created_after")
      assert listed_batch_ids(view) == ids([c.hal_spring])

      assert has_element?(
               view,
               "#payment-code-batches-announcement",
               "1 batch matches the current search or filters."
             )

      view |> element("#payment-batches-chips-created_by button") |> render_click()

      assert_patch(
        view,
        payments_path(product, %{
          "offset" => 0,
          "sort_by" => "name",
          "sort_order" => "asc",
          "text_search" => "spring"
        })
      )

      assert_push_event(view, "js-exec", %{
        to: "#payment-batches-filters-button",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)
      refute has_element?(view, "#payment-batches-chips")

      view =
        open_list(conn, product, %{
          created_after: "2026-03-01T00:00",
          created_before: "2026-03-31T23:59",
          created_by: "author-#{hal.id}"
        })

      assert has_element?(
               view,
               "#payment-batches-chips-created_before",
               "Before: Mar 31, 2026 11:59 PM"
             )

      view |> element("#payment-batches-chips-created_before button") |> render_click()

      assert_patch(
        view,
        payments_path(product, %{
          "created_after" => "2026-03-01T00:00",
          "created_by" => "author-#{hal.id}",
          "offset" => 0,
          "sort_by" => "created_at",
          "sort_order" => "desc"
        })
      )

      assert_push_event(view, "js-exec", %{
        to: "#payment-batches-chips-created_by",
        attr: "data-focus"
      })

      render_async(view, @async_timeout)
      view |> element("#payment-batches-chips-created_by button") |> render_click()

      assert_push_event(view, "js-exec", %{
        to: "#payment-batches-chips-created_after",
        attr: "data-focus"
      })
    end

    test "dates are read in the admin's time zone, from the panel and from a link",
         %{conn: conn, product: product} = c do
      conn = Plug.Test.init_test_session(conn, %{browser_timezone: "America/New_York"})

      # The API batch was created at 10:00 UTC on March 15, 2026: 6:00 AM in New York (EDT).
      view = open_list(conn, product)
      view |> element("#payment-batches-filters-button") |> render_click()

      apply_filters(view, %{
        created_after: "2026-03-15T05:00",
        created_before: "2026-03-15T06:30",
        created_by: ""
      })

      render_async(view, @async_timeout)
      assert listed_batch_ids(view) == ids([c.api_spring])

      view =
        open_list(conn, product, %{
          created_after: "2026-03-15T09:30",
          created_before: "2026-03-15T10:30"
        })

      assert has_element?(view, "#payment-code-batches-no-match")
      assert listed_batch_ids(view) == []
    end

    test "every way of closing the panel cancels it; only a click outside leaves focus where it is",
         %{conn: conn, product: product} do
      view = open_list(conn, product)
      button = element(view, "#payment-batches-filters-button")

      for close <- [
            fn -> render_click(button) end,
            fn ->
              view
              |> element("#payment-batches-filters-panel")
              |> render_keydown(%{"key" => "Escape"})
            end
          ] do
        render_click(button)
        assert panel_open?(view)
        form_before = filter_form_id(view)
        close.()

        refute panel_open?(view)
        refute filter_form_id(view) == form_before

        assert_push_event(view, "js-exec", %{
          to: "#payment-batches-filters-button",
          attr: "data-focus"
        })
      end

      render_click(button)

      assert_push_event(view, "js-exec", %{
        to: ~s(#payment-batches-filters-panel input[name="created_after"])
      })

      render_click(view, "cancel_filters", %{})

      refute panel_open?(view)
      refute_push_event(view, "js-exec", %{to: "#payment-batches-filters-button"})
    end

    test "a link's invalid filters are dropped and named, and the rest applies until a clean URL",
         %{conn: conn, product: product, hal: hal, foreign: foreign} = c do
      hal_ids = ids([c.hal_early, c.hal_spring, c.hal_march, c.hal_late])

      for dates <- [
            %{created_after: "2026-03-15T09:00", created_before: "2026-03-05T09:00"},
            %{created_after: "garbage", created_before: "2026-03-31T23:59"},
            %{created_after: ["2026-03-01T00:00"], created_before: "2026-03-31T23:59"},
            %{created_after: "2026-03-01T00:00", created_before: %{"at" => "2026-03-31T23:59"}}
          ] do
        view = open_list(conn, product, Map.put(dates, :created_by, "author-#{hal.id}"))

        assert has_element?(view, ~s(#payment-batches-dropped[role="status"]), @dropped)
        assert listed_batch_ids(view) == hal_ids
        assert has_element?(view, "#payment-batches-filters-button .sr-only", "1 filter applied")
      end

      for created_by <- ["author-#{foreign.id}", ["author-#{hal.id}"]] do
        view = open_list(conn, product, %{created_by: created_by})
        assert has_element?(view, "#payment-batches-dropped", @dropped)
        assert listed_batch_ids(view) == c.all_ids
        refute has_element?(view, "#payment-batches-filters-button [data-filters-applied]")
      end

      view = open_list(conn, product, %{created_by: "author-#{foreign.id}"})

      # The values applied are those the link already applies: the URL still changes, to drop
      # what it asked for.
      view |> element("#payment-batches-filters-button") |> render_click()
      apply_filters(view, %{created_after: "", created_before: "", created_by: ""})

      assert_patch(
        view,
        payments_path(product, %{offset: 0, sort_by: "created_at", sort_order: "desc"})
      )

      render_async(view, @async_timeout)

      refute has_element?(view, "#payment-batches-dropped", @dropped)
      assert listed_batch_ids(view) == c.all_ids

      view |> element("#payment-batches-filters-button") |> render_click()
      assert panel_open?(view)
      apply_filters(view, %{created_after: "", created_before: "", created_by: ""})
      refute_patch(view)
      refute panel_open?(view)

      {:ok, detail, _html} =
        live(conn, batch_path(product, c.hal_spring.id, %{status: "inconsistent"}))

      render_async(detail, @async_timeout)
      assert has_element?(detail, "#payment-codes-dropped", @dropped)
    end

    test "a batch opened from a filtered list keeps the list's filters for Return, not for its codes",
         %{conn: conn, product: product, hal: hal} = c do
      filters = %{
        created_after: "2026-03-01T00:00",
        created_by: "author-#{hal.id}",
        sort_by: "name",
        sort_order: "asc"
      }

      view = open_list(conn, product, filters)
      assert listed_batch_ids(view) == ids([c.hal_spring, c.hal_march, c.hal_late])

      query = link_query(view, c.hal_spring)
      assert query["batches_created_by"] == "author-#{hal.id}"
      assert query["batches_created_after"] == "2026-03-01T00:00"
      refute Map.has_key?(query, "created_by")
      refute Map.has_key?(query, "created_after")

      view |> element("#batch-link-#{c.hal_spring.id}") |> render_click()
      render_async(view, @async_timeout)
      choose_status(view, "unused")
      render_async(view, @async_timeout)

      view |> element("#return-to-batches") |> render_click()
      render_async(view, @async_timeout)

      assert listed_batch_ids(view) == ids([c.hal_spring, c.hal_march, c.hal_late])
      assert has_element?(view, "#payment-batches-filters-button .sr-only", "2 filters applied")

      view
      |> element(~s(#payment-code-batches-table button[phx-value-sort_by="created_at"]))
      |> render_click()

      kept = %{"created_after" => "2026-03-01T00:00", "created_by" => "author-#{hal.id}"}

      assert_patch(
        view,
        payments_path(
          product,
          Map.merge(kept, %{"offset" => 0, "sort_by" => "created_at", "sort_order" => "asc"})
        )
      )

      render_click(view, "paged_table_page_change", %{"offset" => "20"})

      assert_patch(
        view,
        payments_path(
          product,
          Map.merge(kept, %{"offset" => 20, "sort_by" => "created_at", "sort_order" => "asc"})
        )
      )
    end

    test "a batch page drops the malformed list filters it carries and keeps the rest for Return",
         %{conn: conn, product: product, hal: hal} = c do
      {:ok, detail, _html} =
        live(
          conn,
          batch_path(product, c.hal_spring.id, %{
            batches_created_after: "garbage",
            batches_created_before: "2026-03-31T23:59",
            batches_created_by: "author-#{hal.id}",
            batches_sort_by: "name",
            batches_sort_order: "asc"
          })
        )

      render_async(detail, @async_timeout)

      query = return_query(detail)
      assert query["created_by"] == "author-#{hal.id}"
      assert query["sort_by"] == "name"
      refute Map.has_key?(query, "created_after")
      refute Map.has_key?(query, "created_before")
      assert has_element?(detail, "#payment-codes-dropped", @dropped)

      {:ok, detail, _html} =
        live(conn, batch_path(product, c.hal_spring.id, %{batches_created_by: "someone"}))

      render_async(detail, @async_timeout)

      assert return_query(detail)["sort_by"] == "created_at"
      refute Map.has_key?(return_query(detail), "created_by")
      assert has_element?(detail, "#payment-codes-dropped", @dropped)
    end

    test "Clear All Filters and any navigation close an open panel and discard what it held",
         %{conn: conn, product: product, hal: hal} = c do
      view = open_list(conn, product, %{created_by: "author-#{hal.id}"})
      view |> element("#payment-batches-filters-button") |> render_click()
      form_before = filter_form_id(view)

      apply_filters(view, %{
        created_after: "2026-03-15T09:00",
        created_before: "2026-03-05T09:00",
        created_by: "author-#{hal.id}"
      })

      assert panel_open?(view)
      assert has_element?(view, ~s(#payment-batches-filters-panel [role="alert"]))

      view |> element("#payment-batches-filters-clear") |> render_click()

      assert_patch(
        view,
        payments_path(product, %{offset: 0, sort_by: "created_at", sort_order: "desc"})
      )

      render_async(view, @async_timeout)

      refute panel_open?(view)
      refute filter_form_id(view) == form_before
      refute has_element?(view, ~s(#payment-batches-filters-panel [role="alert"]))

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel input[name="created_after"][value=""])
             )

      view |> element("#payment-batches-filters-button") |> render_click()
      assert panel_open?(view)
      view |> element("#batch-link-#{c.hal_spring.id}") |> render_click()
      render_async(view, @async_timeout)
      view |> element("#return-to-batches") |> render_click()
      render_async(view, @async_timeout)

      refute panel_open?(view)
    end

    test "filters that match nothing say so and offer each clear", %{
      conn: conn,
      product: product,
      mia: mia
    } do
      view =
        open_list(conn, product, %{
          created_by: "author-#{mia.id}",
          created_after: "2026-04-01T00:00"
        })

      assert has_element?(
               view,
               "#payment-code-batches-no-match",
               "No batches match the current search or filters."
             )

      assert has_element?(view, "#payment-code-batches-no-match button", "Clear All Filters")
      refute has_element?(view, "#payment-code-batches-no-match button", "Clear Search")

      view = open_list(conn, product, %{created_by: "author-#{mia.id}", text_search: "zzzz"})
      assert has_element?(view, "#payment-code-batches-no-match button", "Clear All Filters")
      assert has_element?(view, "#payment-code-batches-no-match button", "Clear Search")
    end

    test "every filter control after losing the admin role sends the admin away", %{
      conn: conn,
      admin: admin,
      product: product,
      hal: hal
    } do
      apply_view = open_list(conn, product)
      clear_view = open_list(conn, product, %{created_by: "author-#{hal.id}"})
      toggle_view = open_list(conn, product)
      cancel_view = open_list(conn, product)
      chip_view = open_list(conn, product, %{created_by: "author-#{hal.id}"})
      apply_view |> element("#payment-batches-filters-button") |> render_click()
      cancel_view |> element("#payment-batches-filters-button") |> render_click()
      remove_admin_role(admin)

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               toggle_view |> element("#payment-batches-filters-button") |> render_click()

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               cancel_view
               |> element("#payment-batches-filters-panel")
               |> render_keydown(%{"key" => "Escape"})

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               chip_view |> element("#payment-batches-chips-created_by button") |> render_click()

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               apply_filters(apply_view, %{created_by: "author-#{hal.id}"})

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               clear_view |> element("#payment-batches-filters-clear") |> render_click()
    end

    test "creating a batch while filtered shows the default list and offers its creator", %{
      conn: conn,
      admin: admin,
      product: product,
      hal: hal
    } do
      view = open_list(conn, product, %{created_by: "author-#{hal.id}"})

      refute has_element?(
               view,
               ~s(#payment-batches-filters-panel [id$="-options-author-#{admin.id}"])
             )

      open_modal(view)
      submit_batch(view, %{quantity: "1", name: "Brand New"})
      render_async(view, @async_timeout)

      assert_patch(
        view,
        payments_path(product, %{offset: 0, sort_by: "created_at", sort_order: "desc"})
      )

      render_async(view, @async_timeout)
      assert has_element?(view, "#payment-code-batches-table", "Brand New")

      assert has_element?(
               view,
               ~s(#payment-batches-filters-panel [id$="-options-author-#{admin.id}"])
             )
    end
  end

  describe "the existing payments view" do
    setup [:admin_conn, :create_product]

    defp create_redeemed_code(product, user_attrs) do
      user = insert(:user, user_attrs)
      insert(:enrollment, section: product, user: user)

      {:ok, [payment | _]} = Paywall.create_payment_codes(product.slug, 1)
      Paywall.redeem_code(Payment.to_human_readable(payment.code), user, product.slug)
      {user, payment}
    end

    defp row_code(view, row) do
      view
      |> element("tr:nth-child(#{row}) > td:first-child")
      |> render()
    end

    test "lists the template's payments with links to the student and section", %{
      conn: conn,
      product: product
    } do
      {user, payment} = create_redeemed_code(product, [])

      {:ok, view, _html} = live(conn, existing_payments_path(product))

      assert has_element?(view, "h1", "Intro to Gardening Existing Payments")
      assert has_element?(view, "div", Payment.to_human_readable(payment.code))

      assert has_element?(
               view,
               "a[href=\"/sections/#{product.slug}/instructor_dashboard/overview\"]",
               product.title
             )

      assert has_element?(
               view,
               "a[href=\"/sections/#{product.slug}/student_dashboard/#{user.id}/content\"]",
               "#{user.family_name}, #{user.given_name}"
             )
    end

    test "shows invalidated and bypass payments", %{conn: conn, product: product} do
      {_user, payment} = create_redeemed_code(product, [])
      Repo.update_all(from(p in Payment, where: p.id == ^payment.id), set: [type: :invalidated])

      insert(:payment, type: :bypass, section: product, enrollment: nil)

      {:ok, view, _html} = live(conn, existing_payments_path(product))

      assert has_element?(view, "div", "Invalidated")
      assert has_element?(view, "div", "Bypass")
    end

    test "a page past the last one shows the first page instead of no payments", %{
      conn: conn,
      product: product
    } do
      {_user, payment} = create_redeemed_code(product, [])

      {:ok, view, _html} =
        live(conn, ~p"/authoring/products/#{product.slug}/payments/existing?offset=40")

      assert has_element?(view, "div", Payment.to_human_readable(payment.code))
      refute render(view) =~ "None exist"
    end

    test "searches payments by code", %{conn: conn, product: product} do
      {_, payment1} = create_redeemed_code(product, [])
      {_, payment2} = create_redeemed_code(product, [])

      {:ok, view, _html} = live(conn, existing_payments_path(product))

      code1 = Payment.to_human_readable(payment1.code)
      code2 = Payment.to_human_readable(payment2.code)

      render_hook(view, "text_search_change", %{value: code1})

      assert has_element?(view, "div", code1)
      refute has_element?(view, "div", code2)

      view |> element("button[phx-click='text_search_reset']") |> render_click()

      assert has_element?(view, "div", code1)
      assert has_element?(view, "div", code2)
    end

    test "sorts payments by user", %{conn: conn, product: product} do
      {_, payment1} = create_redeemed_code(product, given_name: "Bob")
      {_, payment2} = create_redeemed_code(product, given_name: "Ann")

      {:ok, view, _html} = live(conn, existing_payments_path(product))

      code1 = Payment.to_human_readable(payment1.code)
      code2 = Payment.to_human_readable(payment2.code)

      sort_by_user = fn ->
        view
        |> element("th[phx-click='paged_table_sort']:first-of-type")
        |> render_click(%{sort_by: "user"})
      end

      sort_by_user.()
      assert row_code(view, 1) =~ code1
      assert row_code(view, 2) =~ code2

      sort_by_user.()
      assert row_code(view, 1) =~ code2
      assert row_code(view, 2) =~ code1
    end
  end
end
