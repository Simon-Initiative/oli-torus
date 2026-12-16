defmodule OliWeb.Products.ProductsToTransferCodes do
  use OliWeb, :html

  alias Oli.Auditing.Context
  alias Oli.Delivery.Paywall.Audited, as: PaywallAudited
  alias OliWeb.Sections.Mount
  alias Phoenix.LiveView

  @maximum_bigint 9_223_372_036_854_775_807

  @doc """
  Handles a submitted transfer of the socket's product payment codes to the template in
  `params["product_id"]`. It checks again that the current author may manage the product, lets
  `Oli.Delivery.Paywall.Audited.transfer_payment_codes/4` check the templates and the project
  setting and record the transfer, and puts the outcome in the flash, redirecting to the product
  after a successful transfer.
  """
  def submit_transfer(socket, params) do
    product = socket.assigns.product

    with {role, _author, section} when role in [:author, :admin] <-
           Mount.for(product.slug, socket),
         {:ok, target_id} <- parse_id(params["product_id"]),
         {:ok, moved} when moved > 0 <-
           PaywallAudited.transfer_payment_codes(
             Context.for_actor(socket.assigns.current_author, source: :ui),
             product,
             target_id,
             section.base_project_id
           ) do
      socket
      |> LiveView.put_flash(:info, "Payment codes transferred successfully")
      |> LiveView.redirect(to: ~p"/authoring/products/#{product.slug}")
    else
      {:error, :transfer_disabled} ->
        LiveView.put_flash(
          socket,
          :error,
          "Payment code transfers are disabled for this project."
        )

      _ ->
        LiveView.put_flash(socket, :error, "Could not transfer payment codes")
    end
  end

  defp parse_id(value) when is_binary(value) do
    case Integer.parse(value) do
      {id, ""} when id > 0 and id <= @maximum_bigint -> {:ok, id}
      _ -> :error
    end
  end

  defp parse_id(_value), do: :error

  attr(:id, :string, required: true)
  attr(:products_to_transfer, :any, required: true)
  attr(:changeset, :any, required: true)

  def render(assigns) do
    ~H"""
    <div
      class="modal fade fixed top-0 left-0 hidden w-full h-full outline-none overflow-x-hidden overflow-y-auto"
      id={@id}
      tabindex="-1"
      aria-labelledby="exampleModalLgLabel"
      aria-modal="true"
      role="dialog"
      phx-hook="ModalLaunch"
    >
      <div class="modal-dialog modal-dialog-centered modal-md relative w-auto pointer-events-none">
        <div class="modal-content border-none shadow-lg relative flex flex-col w-full pointer-events-auto bg-white bg-clip-padding rounded-md outline-none">
          <div class="modal-header flex flex-shrink-0 items-center justify-between p-4 border-b border-gray-200 rounded-t-md">
            <h5 class="text-xl font-medium leading-normal" id="exampleModalLgLabel">
              Transfer Payment Codes
            </h5>
            <button
              type="button"
              class="btn-close box-content p-1 border-none rounded-none opacity-50 focus:shadow-none focus:outline-none focus:opacity-100 hover:opacity-75 hover:no-underline"
              data-bs-dismiss="modal"
              aria-label="Close"
            >
              <i class="fa-solid fa-xmark fa-xl"></i>
            </button>
          </div>

          <.form for={@changeset} phx-submit="submit_transfer_payment_codes">
            <div class="modal-body relative px-4 py-8 flex flex-col gap-y-4">
              <%= if @products_to_transfer not in [nil, []] do %>
                <h6>Select a template to transfer payment codes from this template.</h6>

                <div class="flex flex-row gap-x-2 items-center">
                  <.input
                    id="product"
                    class="torus-select"
                    aria-describedby="select_product"
                    type="select"
                    placeholder="Select a template"
                    name="product_id"
                    value={fetch_field(@changeset, :id)}
                    options={Enum.map(@products_to_transfer, &{&1.title, &1.id})}
                  />
                </div>
              <% else %>
                <h6>There are no templates available to transfer payment codes.</h6>
              <% end %>
            </div>
            <div class="modal-footer">
              <button type="button" class="btn btn-secondary" data-bs-dismiss="modal">Cancel</button>
              <button type="submit" class="btn btn-success">
                Confirm
              </button>
            </div>
          </.form>
        </div>
      </div>
    </div>
    """
  end
end
