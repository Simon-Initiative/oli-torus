defmodule Oli.Delivery.TemplatePreview do
  @moduledoc """
  Prepares template preview launches for template authors and admins. The preview runs as the
  author's preview user (see `Oli.Delivery.PreviewContext`); no account is logged in.
  """

  alias Oli.Accounts.Author
  alias Oli.Delivery.PreviewContext
  alias Oli.Delivery.Sections.Section

  @doc """
  Establishes the author's preview context for an active template.

  Returns `{:ok, %PreviewContext{}}`, `{:error, :section_unavailable}` when the section is not
  an active template, or the errors of `Oli.Delivery.PreviewContext.establish/2`.
  """
  @spec prepare_launch(Section.t(), Author.t() | nil) ::
          {:ok, PreviewContext.t()}
          | {:error, :section_unavailable | :unauthorized | :provisioning_failed}
  def prepare_launch(%Section{type: :blueprint, status: :active} = section, author),
    do: PreviewContext.establish(author, section)

  def prepare_launch(_section, _author), do: {:error, :section_unavailable}
end
