defmodule Oli.Analytics.ClickhouseAnalyticsTest do
  use ExUnit.Case, async: false

  import Mox

  alias Oli.Analytics.ClickhouseAnalytics
  alias Oli.Experiments.ClickHouseAnalytics, as: ExperimentClickHouseAnalytics
  alias Oli.Experiments.Scope
  alias Oli.Test.MockHTTP

  setup :verify_on_exit!

  setup do
    original_http = Application.get_env(:oli, :http_client)
    original_clickhouse = Application.get_env(:oli, :clickhouse)

    Application.put_env(:oli, :http_client, MockHTTP)

    Application.put_env(:oli, :clickhouse, %{
      host: "http://localhost",
      http_port: 8123,
      native_port: 9000,
      query_user: "test",
      query_password: "secret",
      admin_user: "admin",
      admin_password: "admin-secret",
      database: "analytics"
    })

    on_exit(fn ->
      if original_http do
        Application.put_env(:oli, :http_client, original_http)
      else
        Application.delete_env(:oli, :http_client)
      end

      if original_clickhouse do
        Application.put_env(:oli, :clickhouse, original_clickhouse)
      else
        Application.delete_env(:oli, :clickhouse)
      end
    end)

    :ok
  end

  describe "execute_query/3 error handling" do
    test "uses query credentials by default" do
      expect(MockHTTP, :post, fn url, _body, headers, _opts ->
        assert url == "http://localhost:8123/?database=analytics"
        assert {"X-ClickHouse-User", "test"} in headers
        assert {"X-ClickHouse-Key", "secret"} in headers
        refute {"X-ClickHouse-User", "admin"} in headers
        {:ok, %{status_code: 200, body: ~s({"data":[]})}}
      end)

      assert {:ok, _response} = ClickhouseAnalytics.execute_query("SELECT 1", "test query creds")
    end

    test "uses HTTPS and preserves query parameters in secure mode" do
      config = Application.fetch_env!(:oli, :clickhouse)

      Application.put_env(
        :oli,
        :clickhouse,
        Map.merge(config, %{host: "clickhouse.test", http_port: 8443, secure: true})
      )

      expect(MockHTTP, :post, fn url, _body, _headers, _opts ->
        assert %URI{scheme: "https", host: "clickhouse.test", port: 8443, query: params} =
                 URI.parse(url)

        assert URI.decode_query(params) == %{"database" => "analytics", "query_id" => "test/id"}
        {:ok, %{status_code: 200, body: ~s({"data":[]})}}
      end)

      assert {:ok, _response} =
               ClickhouseAnalytics.execute_query("SELECT 1", "secure query",
                 query_params: %{query_id: "test/id"}
               )
    end

    test "uses admin credentials only when explicitly requested" do
      expect(MockHTTP, :post, fn _url, _body, headers, _opts ->
        assert {"X-ClickHouse-User", "admin"} in headers
        assert {"X-ClickHouse-Key", "admin-secret"} in headers
        refute {"X-ClickHouse-User", "test"} in headers
        {:ok, %{status_code: 200, body: ~s({"data":[]})}}
      end)

      assert {:ok, _response} =
               ClickhouseAnalytics.execute_query("SELECT 1", "test admin creds",
                 credential: :admin
               )
    end

    test "can execute a server-level query without selecting the configured database" do
      expect(MockHTTP, :post, fn url, _body, _headers, _opts ->
        refute URI.parse(url).query |> URI.decode_query() |> Map.has_key?("database")
        {:ok, %{status_code: 200, body: ~s({"data":[]})}}
      end)

      assert {:ok, _response} =
               ClickhouseAnalytics.execute_query("SELECT 1", "test server query",
                 credential: :admin,
                 database: false
               )
    end

    test "returns an error when ClickHouse responds with a non-200 status" do
      expect(MockHTTP, :post, fn _url, _body, _headers, _opts ->
        {:ok, %{status_code: 500, body: "boom"}}
      end)

      assert {:error, message} =
               ClickhouseAnalytics.execute_query("SELECT 1", "test non-200")

      assert message =~ "status 500"
      assert message =~ "boom"
    end

    test "returns an error when the HTTP client fails" do
      expect(MockHTTP, :post, fn _url, _body, _headers, _opts ->
        {:error, :timeout}
      end)

      assert {:error, message} =
               ClickhouseAnalytics.execute_query("SELECT 1", "test timeout")

      assert message =~ "HTTP request"
      assert message =~ "timeout"
    end

    test "returns an error for empty queries" do
      assert {:error, "Empty query"} = ClickhouseAnalytics.execute_query("")
    end

    test "returns an error when query credentials are not configured" do
      Application.put_env(:oli, :clickhouse, %{
        host: "http://localhost",
        http_port: 8123,
        native_port: 9000,
        query_user: nil,
        query_password: nil,
        admin_user: "admin",
        admin_password: "admin-secret",
        database: "analytics"
      })

      assert {:error, message} =
               ClickhouseAnalytics.execute_query("SELECT 1", "test missing query creds")

      assert message =~ "ClickHouse query credentials are not configured"
      assert message =~ "CLICKHOUSE_QUERY_USER"
    end

    test "returns an error when admin credentials are not configured" do
      Application.put_env(:oli, :clickhouse, %{
        host: "http://localhost",
        http_port: 8123,
        native_port: 9000,
        query_user: "test",
        query_password: "secret",
        admin_user: nil,
        admin_password: nil,
        database: "analytics"
      })

      assert {:error, message} =
               ClickhouseAnalytics.execute_query("SELECT 1", "test missing admin creds",
                 credential: :admin
               )

      assert message =~ "ClickHouse admin credentials are not configured"
      assert message =~ "CLICKHOUSE_ADMIN_USER"
    end
  end

  describe "pending_migration_count/2" do
    test "counts only versions newer than the applied version" do
      versions = [20_260_326_213_833, 20_260_714_120_000, 20_260_811_190_000]

      assert ClickhouseAnalytics.pending_migration_count(versions, 0) == 3
      assert ClickhouseAnalytics.pending_migration_count(versions, 20_260_326_213_833) == 2
      assert ClickhouseAnalytics.pending_migration_count(versions, 20_260_811_190_000) == 0
    end
  end

  describe "experiment query contracts" do
    test "event counts use scoped attribution columns and distinct attribution identities" do
      expect(MockHTTP, :post, fn _url, query, _headers, _opts ->
        assert query =~ "experiment_attributions"
        assert query =~ "project_id = 10"
        assert query =~ "section_id = 20"
        assert query =~ "publication_id = 30"
        assert query =~ "experiment_id = 40"
        assert query =~ "experiment_uuid"
        assert query =~ "experiment_uuid = '11111111-2222-3333-4444-555555555555'"
        assert query =~ "attribution_type"
        assert query =~ "attribution_type = 'outcome'"
        assert query =~ "raw_event_type = 'activity_attempt'"
        assert query =~ "assignment_scope = 'section_enrollment'"
        assert query =~ "countDistinct(attribution_hash)"
        {:ok, %{status_code: 200, body: ~s({"data":[]})}}
      end)

      assert {:ok, _response} =
               ExperimentClickHouseAnalytics.experiment_event_counts(
                 %Scope{project_id: 10, section_id: 20, publication_id: 30},
                 %{
                   experiment_id: 40,
                   experiment_uuid: "11111111-2222-3333-4444-555555555555",
                   attribution_type: "outcome",
                   raw_event_type: "activity_attempt",
                   assignment_scope: :section_enrollment
                 }
               )
    end

    test "invalid assignment scope filters cannot be interpolated into ClickHouse SQL" do
      injection = "section_enrollment\\' OR 1 = 1 --"

      expect(MockHTTP, :post, fn _url, query, _headers, _opts ->
        assert query =~ "false"
        refute query =~ injection
        {:ok, %{status_code: 200, body: ~s({"data":[]})}}
      end)

      assert {:ok, _response} =
               ExperimentClickHouseAnalytics.experiment_event_counts(
                 %Scope{project_id: 10, section_id: 20, publication_id: 30},
                 %{assignment_scope: injection}
               )
    end
  end
end
