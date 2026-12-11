defmodule Oli.GenAI.ProviderTest do
  # Not async: other GenAI tests change :genai_max_completion_tokens_hosts.
  use ExUnit.Case, async: false

  alias Oli.GenAI.Provider
  alias Oli.GenAI.Completions.RegisteredModel

  @model %RegisteredModel{model: "gpt-5"}

  describe "token_limit_parameter/2" do
    test "OpenAI's own API host selects max_completion_tokens, whatever the case, port or path" do
      for url <- ["https://api.openai.com", "HTTPS://API.OpenAI.COM:443/v1?api-version=1"] do
        assert Provider.token_limit_parameter(provider(url), @model) == :max_completion_tokens
      end
    end

    test "every other or unreadable endpoint keeps max_tokens" do
      for url <- [
            "http://localhost:11434",
            "https://gateway.example.com/openai",
            "https://api.openai.com.gateway.example.com",
            "not a url",
            nil
          ] do
        assert Provider.token_limit_parameter(provider(url), @model) == :max_tokens
      end
    end
  end

  describe "safe_url/3" do
    test "masks a key that contains the other key whole" do
      url = "https://provider.example/abcdef?short=abc"

      assert Provider.safe_url(url, ["abc", "abcdef"]) ==
               "https://provider.example/:secondary_api_key?short=:api_key"

      assert Provider.safe_url(url, ["abcdef", "abc"]) ==
               "https://provider.example/:api_key?short=:secondary_api_key"
    end

    test "masks the keys being replaced as well as the current ones" do
      url = "https://provider.example/old-key?organization=new-organization"

      assert Provider.safe_url(url, ["new-key", "new-organization"], ["old-key", nil]) ==
               "https://provider.example/:api_key?organization=:secondary_api_key"
    end

    test "ignores empty keys and a missing URL" do
      assert Provider.safe_url("https://provider.example/", ["", nil]) ==
               "https://provider.example/"

      assert Provider.safe_url(nil, ["key"]) == nil
    end
  end

  defp provider(url), do: %Provider{base_url: url, api_key: "key", organization_key: nil}
end
