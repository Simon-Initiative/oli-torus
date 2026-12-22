defmodule OliWeb.PaymentControllerTest do
  use OliWeb.ConnCase

  import Ecto.Query
  import Oli.Factory

  alias Oli.Delivery.Paywall
  alias Oli.Delivery.Paywall.Payment
  alias Oli.Delivery.Paywall.PaymentCodeBatch
  alias Oli.Repo
  alias Oli.VendorProperties

  describe "guard action" do
    setup do
      load_stripe_config()
      on_exit(fn -> reset_test_payment_config() end)

      user = insert(:user)

      section =
        insert(:section, %{
          type: :enrollable,
          open_and_free: true,
          requires_enrollment: true,
          requires_payment: true,
          payment_options: :direct,
          amount: Money.new(100, "USD")
        })

      insert(:enrollment, %{user: user, section: section})

      conn = log_in_user(build_conn(), user)

      {:ok, conn: conn, user: user, section: section}
    end

    test "displays default billing descriptor message when pay by card is enabled and billing_descriptor is not set",
         %{
           conn: conn,
           section: section
         } do
      conn = get(conn, ~p"/sections/#{section.slug}/payment")

      html = html_response(conn, 200)

      # Assert that the billing descriptor message appears
      assert html =~ "This charge will appear as"
      assert html =~ "CARNEGIE MELLON UNI"
      assert html =~ "on your statement"

      # Assert that the default billing descriptor is in bold (strong tag)
      assert html =~ "<strong>CARNEGIE MELLON UNI</strong>"

      # Assert that the "Pay by credit card" button appears
      assert html =~ "Pay by credit card"
    end

    test "displays custom billing descriptor when configured", %{
      conn: conn,
      section: section
    } do
      # Set a custom billing descriptor
      original_vendor_property = Application.get_env(:oli, :vendor_property)

      Application.put_env(
        :oli,
        :vendor_property,
        Keyword.merge(Application.get_env(:oli, :vendor_property, []),
          billing_descriptor: "CUSTOM UNIVERSITY"
        )
      )

      on_exit(fn ->
        if is_nil(original_vendor_property) do
          Application.delete_env(:oli, :vendor_property)
        else
          Application.put_env(:oli, :vendor_property, original_vendor_property)
        end
      end)

      conn = get(conn, ~p"/sections/#{section.slug}/payment")

      html = html_response(conn, 200)

      # Assert that the custom billing descriptor appears
      assert html =~ "This charge will appear as"
      assert html =~ "CUSTOM UNIVERSITY"
      assert html =~ "<strong>CUSTOM UNIVERSITY</strong>"
    end

    test "does not display billing descriptor when pay by card is disabled", %{
      conn: conn,
      section: section
    } do
      {:ok, section} =
        put_section_fields(section, %{
          payment_options: :deferred
        })

      conn = get(conn, ~p"/sections/#{section.slug}/payment")

      html = html_response(conn, 200)

      # Assert that the billing descriptor message does not appear
      refute html =~ "This charge will appear as"
      refute html =~ "CARNEGIE MELLON UNI"

      # Assert that payment code form appears instead
      assert html =~ "Pay using a Payment Code"
    end

    test "displays billing descriptor when both payment options are enabled", %{
      conn: conn,
      section: section
    } do
      billing_descriptor = VendorProperties.billing_descriptor()

      {:ok, section} =
        put_section_fields(section, %{
          payment_options: :direct_and_deferred
        })

      conn = get(conn, ~p"/sections/#{section.slug}/payment")

      html = html_response(conn, 200)

      # Assert that the billing descriptor message appears
      assert html =~ "This charge will appear as"
      assert html =~ "<strong>#{billing_descriptor}</strong>"
      assert html =~ "on your statement"

      # Assert that both payment options are available
      assert html =~ "Pay by credit card"
      assert html =~ "Pay using a Payment Code"
    end

    test "redirects to login when user is not authenticated", %{section: section} do
      conn = build_conn() |> get(~p"/sections/#{section.slug}/payment")

      assert html_response(conn, 302) =~
               "You are being <a href=\"/users/log_in\">redirected"
    end

    test "displays not enrolled message when user is not enrolled", %{section: section} do
      other_user = insert(:user)
      conn = log_in_user(build_conn(), other_user)

      conn = get(conn, ~p"/sections/#{section.slug}/payment")

      assert html_response(conn, 200) =~ "You are not enrolled in this course section"
    end

    test "displays require account page with correct login link for guest users", %{
      section: section
    } do
      guest_user = insert(:user, guest: true)
      insert(:enrollment, %{user: guest_user, section: section})

      conn = log_in_user(build_conn(), guest_user)
      conn = get(conn, ~p"/sections/#{section.slug}/payment")

      html = html_response(conn, 200)

      # Assert that the require account page is displayed
      assert html =~ "Payment and Account Required"
      assert html =~ "You are currently accessing the system as a guest"

      # Assert that the login link redirects to enrollment page, not payment page
      assert html =~ "/users/log_in?"
      assert html =~ URI.encode_query(%{request_path: "/sections/#{section.slug}/enroll"})
      assert html =~ "Sign in / Create an account"
    end

    test "guest user can sign in and be redirected to enrollment page", %{section: section} do
      # Create a regular (non-guest) user who will sign in
      regular_user = user_fixture()

      # Create a guest user and access the payment page as guest
      guest_user = insert(:user, guest: true)
      insert(:enrollment, %{user: guest_user, section: section})

      conn = log_in_user(build_conn(), guest_user)
      conn = get(conn, ~p"/sections/#{section.slug}/payment")

      # Extract the login link from the page
      html = html_response(conn, 200)
      assert html =~ "/users/log_in?request_path="

      # Now sign in as a regular user
      conn = build_conn()

      conn =
        post(conn, ~p"/users/log_in", %{
          "user" => %{
            "email" => regular_user.email,
            "password" => valid_user_password()
          },
          "request_path" => "/sections/#{section.slug}/enroll"
        })

      # Should redirect to the enrollment page
      assert redirected_to(conn) == "/sections/#{section.slug}/enroll"
    end
  end

  describe "request_path validation for open redirect prevention" do
    setup do
      {:ok, user: user_fixture()}
    end

    test "prevents open redirect attacks via absolute URLs", %{user: user} do
      conn =
        post(build_conn(), ~p"/users/log_in", %{
          "user" => %{
            "email" => user.email,
            "password" => valid_user_password()
          },
          "request_path" => "https://evil.com/phishing"
        })

      # Should NOT redirect to the malicious URL, should go to default (student workspace)
      assert redirected_to(conn) == ~p"/workspaces/student"
    end

    test "prevents protocol-relative URL attacks", %{user: user} do
      conn =
        post(build_conn(), ~p"/users/log_in", %{
          "user" => %{
            "email" => user.email,
            "password" => valid_user_password()
          },
          "request_path" => "//evil.com/phishing"
        })

      # Should NOT redirect to the protocol-relative URL
      assert redirected_to(conn) == ~p"/workspaces/student"
    end

    test "rejects paths with leading whitespace as suspicious", %{user: user} do
      conn =
        post(build_conn(), ~p"/users/log_in", %{
          "user" => %{
            "email" => user.email,
            "password" => valid_user_password()
          },
          "request_path" => " /sections/some-section/enroll"
        })

      # Should reject the path with whitespace and use default redirect
      assert redirected_to(conn) == ~p"/workspaces/student"
    end

    test "allows valid internal paths", %{user: user} do
      conn =
        post(build_conn(), ~p"/users/log_in", %{
          "user" => %{
            "email" => user.email,
            "password" => valid_user_password()
          },
          "request_path" => "/sections/test-section/enroll"
        })

      # Should redirect to the valid internal path
      assert redirected_to(conn) == "/sections/test-section/enroll"
    end
  end

  describe "payment code downloads require an admin" do
    setup do
      product =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

      {:ok, product: product}
    end

    test "an author without an admin role is redirected and no codes are created", %{
      conn: conn,
      product: product
    } do
      {:ok, conn: conn, author: _author} = author_conn(%{conn: conn})

      for path <- [
            ~p"/authoring/products/#{product.slug}/payments/download_codes?count=2",
            ~p"/authoring/products/#{product.slug}/payments/3"
          ] do
        response = get(conn, path)

        assert redirected_to(response) == "/workspaces/course_author"

        assert Phoenix.Flash.get(response.assigns.flash, :error) ==
                 "You are not authorized to access this page."
      end

      assert Repo.aggregate(Payment, :count) == 0
    end

    test "content, account and system admins download and create codes", %{
      conn: conn,
      product: product
    } do
      for log_in_role <- [&content_admin_conn/1, &account_admin_conn/1, &admin_conn/1] do
        {:ok, logged_in} = log_in_role.(%{conn: conn})

        for path <- [
              ~p"/authoring/products/#{product.slug}/payments/1",
              ~p"/authoring/products/#{product.slug}/payments/download_codes?count=1"
            ] do
          response = get(logged_in[:conn], path)

          assert response.status == 200

          assert get_resp_header(response, "content-disposition") == [
                   ~s(attachment; filename="codes_#{product.slug}.txt")
                 ]
        end
      end

      assert Repo.aggregate(Payment, :count) == 3
    end
  end

  describe "the create and download route" do
    setup [:admin_conn]

    setup do
      product =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

      {:ok, product: product}
    end

    test "stores one batch made by the logged-in admin and downloads exactly its codes", %{
      conn: conn,
      admin: admin,
      product: product
    } do
      response = get(conn, ~p"/authoring/products/#{product.slug}/payments/3")

      assert response.status == 200

      assert [%PaymentCodeBatch{source: :admin} = batch] =
               Repo.all(from b in PaymentCodeBatch, where: b.section_id == ^product.id)

      assert batch.created_by_author_id == admin.id

      batch_codes =
        Repo.all(from p in Payment, where: p.payment_code_batch_id == ^batch.id, select: p.code)

      assert length(batch_codes) == 3

      assert response.resp_body |> String.split("\n") |> Enum.sort() ==
               batch_codes |> Enum.map(&Payment.to_human_readable/1) |> Enum.sort()

      event =
        assert_audited(:payment_codes_generated,
          actor: admin,
          source: :ui,
          section_id: product.id,
          entity_id: "#{batch.id}"
        )

      assert event.entity_type == :payment_code_batch
      assert event.details == %{"code_count" => 3}
    end

    test "a count that is not a whole number from 1 to 500 downloads the error file and stores nothing",
         %{conn: conn, product: product} do
      for count <- ["abc", "1.5", "0", "501"] do
        response = get(conn, ~p"/authoring/products/#{product.slug}/payments/#{count}")

        assert response.status == 200

        assert get_resp_header(response, "content-disposition") == [
                 ~s(attachment; filename="ERROR_codes_#{product.slug}.txt")
               ]

        assert response.resp_body == "Error in generating codes"
      end

      assert Repo.aggregate(PaymentCodeBatch, :count) == 0
      assert audit_events(:payment_codes_generated) == []
    end
  end

  describe "downloading a batch" do
    setup [:admin_conn]

    setup do
      product =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

      {:ok, product: product}
    end

    test "serves every code of that batch and no other code, even after newer codes were created",
         %{conn: conn, product: product} do
      {:ok, %{batch: batch, payments: [moved | _] = payments}} =
        Paywall.create_payment_code_batch(product.slug, 3)

      {:ok, %{payments: newer}} = Paywall.create_payment_code_batch(product.slug, 2)

      Repo.update_all(from(p in Payment, where: p.id == ^moved.id),
        set: [section_id: insert(:section).id]
      )

      response =
        get(
          conn,
          ~p"/authoring/products/#{product.slug}/payments/download_codes?batch=#{batch.id}"
        )

      assert get_resp_header(response, "content-disposition") == [
               ~s(attachment; filename="codes_#{product.slug}.txt")
             ]

      downloaded = String.split(response.resp_body, "\n")

      assert Enum.sort(downloaded) ==
               payments |> Enum.map(&Payment.to_human_readable(&1.code)) |> Enum.sort()

      for payment <- newer do
        refute Payment.to_human_readable(payment.code) in downloaded
      end
    end

    test "a batch of another product downloads the error file", %{conn: conn, product: product} do
      other_product =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(10, "USD"))

      {:ok, %{batch: other_batch}} = Paywall.create_payment_code_batch(other_product.slug, 2)

      from_its_product =
        get(
          conn,
          ~p"/authoring/products/#{other_product.slug}/payments/download_codes?batch=#{other_batch.id}"
        )

      assert from_its_product.resp_body |> String.split("\n") |> length() == 2

      response =
        get(
          conn,
          ~p"/authoring/products/#{product.slug}/payments/download_codes?batch=#{other_batch.id}"
        )

      assert_download_error_file(response, product)
    end

    test "a batch parameter that names no batch of the product downloads the error file", %{
      conn: conn,
      product: product
    } do
      {:ok, %{batch: batch}} = Paywall.create_payment_code_batch(product.slug, 1)

      for value <- [
            "abc",
            "1.5",
            "#{batch.id}x",
            "",
            "-1",
            "0",
            "#{batch.id + 1000}",
            "9223372036854775808",
            ["#{batch.id}"],
            %{"id" => "#{batch.id}"}
          ] do
        response =
          get(
            conn,
            ~p"/authoring/products/#{product.slug}/payments/download_codes?#{%{batch: value}}"
          )

        assert_download_error_file(response, product)
      end
    end
  end

  describe "applying a payment code" do
    setup do
      stub_recaptcha()

      user = insert(:user)

      product =
        insert(:section, type: :blueprint, requires_payment: true, amount: Money.new(100, "USD"))

      section =
        insert(:section,
          type: :enrollable,
          open_and_free: true,
          requires_enrollment: true,
          requires_payment: true,
          amount: Money.new(100, "USD")
        )

      insert(:enrollment, %{user: user, section: section})

      {:ok, %{payments: [disabled, enabled]}} =
        Paywall.create_payment_code_batch(product.slug, 2)

      Repo.update_all(from(p in Payment, where: p.id == ^disabled.id), set: [code_enabled: false])

      {:ok,
       conn: log_in_user(build_conn(), user),
       section: section,
       disabled: Repo.get!(Payment, disabled.id),
       enabled: enabled}
    end

    test "a disabled code shows the invalid-code page and stays unused; an enabled one applies",
         %{conn: conn, section: section, disabled: disabled, enabled: enabled} do
      response = apply_code(conn, section, disabled)

      assert html_response(response, 200) =~ "This is an invalid code"
      assert Repo.get!(Payment, disabled.id) == disabled

      response = apply_code(conn, section, enabled)

      assert html_response(response, 200) =~ "Your payment code was applied successfully."
    end
  end

  defp apply_code(conn, section, payment) do
    post(conn, ~p"/sections/#{section.slug}/payment/code", %{
      "code" => %{"value" => Payment.to_human_readable(payment.code)},
      "g-recaptcha-response" => "token"
    })
  end

  defp assert_download_error_file(response, product) do
    assert response.status == 200

    assert get_resp_header(response, "content-disposition") == [
             ~s(attachment; filename="ERROR_codes_#{product.slug}.txt")
           ]

    assert response.resp_body == "Error in generating codes"
  end
end
