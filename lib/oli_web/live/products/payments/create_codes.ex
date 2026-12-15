defmodule OliWeb.Products.Payments.CreateCodes do
  use OliWeb, :html
  alias OliWeb.Router.Helpers, as: Routes
  attr(:product_slug, :string, required: true)
  attr(:count, :integer, required: true)
  attr(:create_codes, :any, required: true)
  attr(:change, :any, required: true)
  attr(:disabled, :boolean, required: true)
  attr(:last_batch_id, :integer, default: nil)

  def render(assigns) do
    ~H"""
    <div>
      <%= if @disabled do %>
        <div class="alert alert-info mb-3" role="alert">
          <i class="fas fa-info-circle mr-2" aria-hidden="true"></i>
          Payment code quantity cannot be edited because this template does not require payment. To enable editing, please enable "Requires Payment" in the template settings.
        </div>
      <% end %>

      <div class="d-flex justify-content-between align-items-center">
        <div class="form-inline">
          <p>Download a new batch of payment codes:</p>
          <input
            class="ml-2 form-control form-control-sm"
            disabled={@disabled}
            type="number"
            value={@count}
            style="width: 90px;"
            phx-blur={@change}
            phx-focus={@change}
          />

          <button class="btn btn-primary btn-sm ml-1" phx-click={@create_codes}>Create</button>
        </div>
        <div>
          <a
            class={"btn btn-outline-primary btn-sm ml-1 fs-button-download" <> if @last_batch_id, do: "", else: " disabled"}
            href={route_or_disabled(assigns)}
          >
            Download last created
          </a>
        </div>
      </div>
    </div>
    """
  end

  defp route_or_disabled(%{last_batch_id: nil}), do: "#"

  defp route_or_disabled(assigns) do
    Routes.payment_path(
      OliWeb.Endpoint,
      :download_payment_codes,
      assigns.product_slug,
      batch: assigns.last_batch_id
    )
  end
end
