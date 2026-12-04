defmodule OliWeb.PaymentsLiveTest do
  use ExUnit.Case, async: true
  use OliWeb.ConnCase

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Oli.Factory

  alias OliWeb.Router.Helpers, as: Routes
  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Delivery.Paywall.PaymentCodeBatch
  alias Oli.Repo

  defp create_product(_conn) do
    product =
      insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

    [product: product]
  end

  defp create_payment_code(product, user_attrs \\ []) do
    user = insert(:user, user_attrs)
    insert(:enrollment, section: product, user: user)

    {:ok, [payment | _]} = Paywall.create_payment_codes(product.slug, 1)
    code_to_test = Payment.to_human_readable(payment.code)

    Paywall.redeem_code(code_to_test, user, product.slug)
    {user, product, payment}
  end

  defp live_view_payments_route(product_slug) do
    Routes.live_path(OliWeb.Endpoint, OliWeb.Products.PaymentsView, product_slug)
  end

  defp sort_by_user(view) do
    view
    |> element("th[phx-click='paged_table_sort']:first-of-type")
    |> render_click(%{sort_by: "user"})
  end

  defp remove_admin_role(author) do
    author
    |> Ecto.Changeset.change(system_role_id: Oli.Accounts.SystemRole.role_id().author)
    |> Repo.update!()
  end

  defp row_code(view, row) do
    view
    |> element("tr:nth-child(#{row}) > td:first-child")
    |> render()
  end

  describe "user cannot access when is not logged in" do
    setup [:create_product]

    test "redirects to new session when accessing the payment view", %{
      conn: conn,
      product: product
    } do
      product_slug = product.slug

      redirect_path =
        "/authors/log_in"

      {:error, {:redirect, %{to: ^redirect_path}}} =
        live(conn, live_view_payments_route(product_slug))
    end
  end

  describe "user cannot access when is logged in as an author without an admin role" do
    setup [:author_project_conn, :create_product]

    test "redirects to the course author workspace with the admin message when opening the payments view",
         %{conn: conn, product: product} do
      assert {:error,
              {:redirect,
               %{
                 to: "/workspaces/course_author",
                 flash: %{"error" => "You are not authorized to access this page."}
               }}} = live(conn, live_view_payments_route(product.slug))
    end

    test "redirects when navigating to the payments view from another live view", %{
      conn: conn,
      product: product
    } do
      {:ok, view, _html} = live(conn, ~p"/authoring/projects")

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} =
               live_redirect(view, to: live_view_payments_route(product.slug))
    end
  end

  describe "content, account and system admins can access" do
    setup [:create_product]

    test "each admin role opens the payments view", %{conn: conn, product: product} do
      for log_in_role <- [&content_admin_conn/1, &account_admin_conn/1, &admin_conn/1] do
        {:ok, logged_in} = log_in_role.(%{conn: conn})

        assert {:ok, _view, html} = live(logged_in[:conn], live_view_payments_route(product.slug))
        assert html =~ "Download a new batch of payment codes:"
      end
    end
  end

  describe "payments" do
    setup [:admin_conn, :create_product, :stub_real_current_time]

    test "loads correctly when there are no payments", %{conn: conn, product: product} do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      refute has_element?(view, ".table .table-striped .table-bordered .table-sm")
    end

    test "download button is disabled if no code has been created", %{
      conn: conn,
      product: product
    } do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      assert has_element?(
               view,
               "a[class*=\"disabled\"]",
               "Download last created"
             )
    end

    test "download button is enabled if any code has been created", %{
      conn: conn,
      product: product
    } do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      view
      |> element("button[phx-click='create']")
      |> render_click()

      refute has_element?(
               view,
               "a[class*=\"disabled\"]",
               "Download last created"
             )
    end

    test "When create codes button is clicked, codes are created and displayed in a table", %{
      conn: conn,
      product: product
    } do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      # Test that before I click the create code button, the table has no rows
      assert has_element?(view, "p", "None exist")

      # Simulate entering a number of payment codes to be created
      view
      |> element("input[phx-blur=\"change_count\"]")
      |> render_blur(%{value: "1"})

      # Simulate clicking on the button to create payment codes
      view
      |> element("button[phx-click='create']")
      |> render_click()

      # Get the payment codes generated for a current product
      [hd | _] = codes = Paywall.list_payments_by_count(product.slug, 1)
      code_to_test = Payment.to_human_readable(hd.code)

      # Test that payment codes were obtained.
      assert length(codes) == 1

      # Test that the table contains at least one code
      assert view
             |> element("tr:first-child > td:first-child > div")
             |> render() =~ "Code: <code>#{code_to_test}</code>"
    end

    test "Create stores the codes in a batch made by the logged-in admin", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      view
      |> element("button[phx-click='create']")
      |> render_click()

      assert [%PaymentCodeBatch{source: :admin, created_by_author_id: creator_id}] =
               Repo.all(from b in PaymentCodeBatch, where: b.section_id == ^product.id)

      assert creator_id == admin.id
    end

    test "Create makes no codes once the admin has lost the admin role, and sends them away", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      remove_admin_role(admin)

      view
      |> element("button[phx-click='create']")
      |> render_click()

      flash = assert_redirected(view, "/workspaces/course_author")
      assert flash["error"] == "You are not authorized to access this page."
      assert Repo.all(from b in PaymentCodeBatch, where: b.section_id == ^product.id) == []
    end

    test "Create makes no codes once the admin's session was revoked, and sends them to log in",
         %{
           conn: conn,
           admin: admin,
           product: product
         } do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      Repo.delete_all(Oli.Accounts.AuthorToken.author_and_contexts_query(admin, :all))

      view
      |> element("button[phx-click='create']")
      |> render_click()

      flash = assert_redirected(view, "/authors/log_in")
      assert flash["error"] == "You must log in to access this page."
      assert Repo.all(from b in PaymentCodeBatch, where: b.section_id == ^product.id) == []
    end

    test "sorting the codes table sends away an admin who has lost the admin role", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      {:ok, _} = Paywall.create_payment_code_batch(product.slug, 1)
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      assert has_element?(view, "th[phx-click='paged_table_sort']")

      remove_admin_role(admin)

      assert {:error, {:redirect, %{to: "/workspaces/course_author"}}} = sort_by_user(view)
    end

    test "Download last created links to the batch Create made until the count changes", %{
      conn: conn,
      product: product
    } do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      view
      |> element("button[phx-click='create']")
      |> render_click()

      [batch] = Repo.all(from b in PaymentCodeBatch, where: b.section_id == ^product.id)

      batch_download =
        ~p"/authoring/products/#{product.slug}/payments/download_codes?batch=#{batch.id}"

      assert has_element?(view, ~s(a[href="#{batch_download}"]), "Download last created")

      view
      |> element("input[phx-blur=\"change_count\"]")
      |> render_blur(%{value: "3"})

      refute has_element?(view, ~s(a[href="#{batch_download}"]))
      assert has_element?(view, ~s(a.disabled[href="#"]), "Download last created")
    end

    test "a count that is not a whole number keeps the page working and Create makes no codes",
         %{conn: conn, product: product} do
      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))
      count_input = element(view, "input[phx-blur=\"change_count\"]")

      for params <- [
            %{"value" => ""},
            %{"value" => "1.5"},
            %{"value" => "1x"},
            %{"value" => nil},
            %{"value" => 1.5},
            %{},
            [1.5]
          ] do
        render_blur(count_input, %{value: "2"})
        render_hook(view, "change_count", params)

        view
        |> element("button[phx-click='create']")
        |> render_click()
      end

      assert Repo.aggregate(from(p in Payment, where: p.section_id == ^product.id), :count) == 0

      render_blur(count_input, %{value: "2"})

      view
      |> element("button[phx-click='create']")
      |> render_click()

      assert Repo.aggregate(from(p in Payment, where: p.section_id == ^product.id), :count) == 2
    end

    test "section title is a link to the instructor dashboard", %{conn: conn, product: product} do
      {user, product, _} = create_payment_code(product)

      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      assert has_element?(
               view,
               "a[href=\"/sections/#{product.slug}/instructor_dashboard/overview\"]",
               "#{product.title}"
             )

      assert has_element?(
               view,
               "a[href=\"/sections/#{product.slug}/student_dashboard/#{user.id}/content\"]",
               "#{user.family_name}, #{user.given_name}"
             )
    end

    test "The username is a link to the student details view for that student in that section",
         %{conn: conn, product: product} do
      {user, product, _} = create_payment_code(product)

      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      assert has_element?(
               view,
               "a[href=\"/sections/#{product.slug}/instructor_dashboard/overview\"]",
               "#{product.title}"
             )

      assert has_element?(
               view,
               "a[href=\"/sections/#{product.slug}/student_dashboard/#{user.id}/content\"]",
               "#{user.family_name}, #{user.given_name}"
             )
    end

    test "search payment by code", %{conn: conn, product: product} do
      {_, product, payment1} = create_payment_code(product)
      {_, product, payment2} = create_payment_code(product)

      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      code1 = Paywall.Payment.to_human_readable(payment1.code)
      code2 = Paywall.Payment.to_human_readable(payment2.code)

      assert has_element?(view, "div", code1)
      assert has_element?(view, "div", code2)

      render_hook(view, "text_search_change", %{value: code1})

      assert has_element?(view, "div", code1)
      refute has_element?(view, "div", code2)

      view
      |> element("button[phx-click='text_search_reset']")
      |> render_click()

      assert has_element?(view, "div", code1)
      assert has_element?(view, "div", code2)
    end

    test "search payment by section title", %{conn: conn, product: product} do
      {_, _product, _payment1} = create_payment_code(product)
      {_, _product, _payment2} = create_payment_code(product)

      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      assert has_element?(view, "div", product.title)
      assert has_element?(view, "div", product.title)

      render_hook(view, "text_search_change", %{value: product.title})

      assert has_element?(view, "div", product.title)
      assert has_element?(view, "div", product.title)
    end

    test "applies sorting", %{conn: conn, product: product} do
      {_, _product, payment1} = create_payment_code(product, given_name: "Bob")
      {_, _product, payment2} = create_payment_code(product, given_name: "Ann")

      {:ok, view, _html} = live(conn, live_view_payments_route(product.slug))

      code1 = Paywall.Payment.to_human_readable(payment1.code)
      code2 = Paywall.Payment.to_human_readable(payment2.code)

      sort_by_user(view)

      assert row_code(view, 1) =~ code1
      assert row_code(view, 2) =~ code2

      sort_by_user(view)

      assert row_code(view, 1) =~ code2
      assert row_code(view, 2) =~ code1
    end
  end
end
