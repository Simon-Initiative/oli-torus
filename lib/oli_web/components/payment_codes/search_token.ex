defmodule OliWeb.Components.PaymentCodes.SearchToken do
  @salt "payment code search"
  @max_age 12 * 60 * 60

  @moduledoc """
  The form a payment code search takes in URLs.

  A search can hold a complete redeemable payment code, and URLs end up in browser history,
  copied links and the access logs of the infrastructure in front of Torus. The payment code
  pages and their download therefore never put the search text in a URL: they put a token that
  encrypts it, valid for #{div(@max_age, 3600)} hours and only for the admin and the template
  it was made for. Anyone else holding the URL learns nothing from it, and the admin who made it
  can still go back, reload, drill down and download within that time.

  The text is read back with `decode/2`; a token that is expired, damaged or made for another
  admin or template reads as `:error`.
  """

  @typedoc "The admin and template a token is made for: `{author_id, template_id}`."
  @type owner :: {pos_integer(), pos_integer()}

  @doc """
  A token that stands for the search `text` of the admin and template in `owner`. `opts` go to
  `Phoenix.Token.encrypt/4`; `:signed_at` sets when its lifetime starts.
  """
  @spec encode(String.t(), owner(), keyword()) :: String.t()
  def encode(text, {author_id, template_id}, opts \\ []) when is_binary(text),
    do: Phoenix.Token.encrypt(OliWeb.Endpoint, @salt, {author_id, template_id, text}, opts)

  @doc """
  The search text of `token` when it was made by `encode/2` for `owner` in the last
  #{div(@max_age, 3600)} hours; `:error` otherwise.
  """
  @spec decode(term(), owner()) :: {:ok, String.t()} | :error
  def decode(token, {author_id, template_id}) when is_binary(token) do
    case Phoenix.Token.decrypt(OliWeb.Endpoint, @salt, token, max_age: @max_age) do
      {:ok, {^author_id, ^template_id, text}} when is_binary(text) -> {:ok, text}
      _ -> :error
    end
  end

  def decode(_token, _owner), do: :error
end
