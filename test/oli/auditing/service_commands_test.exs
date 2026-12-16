defmodule Oli.Auditing.ServiceCommandsTest do
  # The audit failure test adds a trigger to the audit table, which locks it until the test ends.
  use Oli.DataCase, async: false

  import ExUnit.CaptureLog
  import Oli.Factory

  alias Oli.Auditing.{Changes, Context, Error, LogEvent}
  alias Oli.GenAI.{Audited, Configuration, Provider, TestProviders}
  alias Oli.ScopedFeatureFlags

  setup do
    admin = insert(:author)
    %{admin: admin, context: Context.for_actor(admin, source: :ui)}
  end

  describe "AI services" do
    test "Provider creation, updates, and deletion record settings and redact credentials", %{
      admin: admin,
      context: context
    } do
      {:ok, provider} =
        Audited.create(context, :provider, %{
          name: "Audited Provider",
          adapter: :open_ai,
          base_url:
            "https://old.example/MARKER-OLD-API-KEY?organization=MARKER-OLD-ORGANIZATION-KEY",
          api_key: "MARKER-OLD-API-KEY",
          organization_key: "MARKER-OLD-ORGANIZATION-KEY"
        })

      attrs = %{
        base_url:
          "https://new.example/MARKER-NEW-API-KEY?organization=MARKER-NEW-ORGANIZATION-KEY",
        api_key: "MARKER-NEW-API-KEY",
        organization_key: "MARKER-NEW-ORGANIZATION-KEY",
        enabled: false,
        probe_interval_ms: 60_000,
        probe_failure_interval_ms: 10_000,
        probe_deadline_ms: 5_000,
        failure_threshold: 4,
        recovery_threshold: 3
      }

      assert {:ok, _} = Audited.update(context, :provider, provider.id, attrs)

      unchanged_context = Context.for_actor(admin, source: :ui)
      assert {:ok, _} = Audited.update(unchanged_context, :provider, provider.id, attrs)
      assert {:ok, _} = Audited.delete(context, :provider, provider.id)

      assert [created, updated, deleted] = events(:ai_service_settings_changed)

      for {event, operation} <- [{created, :created}, {updated, :updated}, {deleted, :deleted}] do
        assert event.entity_id == "provider:#{provider.id}"
        assert event.entity_snapshot == %{"id" => provider.id, "label" => provider.name}
        assert event.event_key == "ai_service:provider:#{provider.id}:#{operation}"
        assert event.author_id == admin.id and event.source == :ui
        assert event.changes["api_key"] == Changes.secret_record()
        assert event.changes["organization_key"] == Changes.secret_record()
      end

      assert created.changes["adapter"] == %{"operation" => "set", "after" => "open_ai"}

      assert updated.changes["enabled"] == %{
               "operation" => "set",
               "before" => true,
               "after" => false
             }

      for field <- ~w(probe_interval_ms probe_failure_interval_ms probe_deadline_ms
                         failure_threshold recovery_threshold)a do
        assert updated.changes[to_string(field)] == %{
                 "operation" => "set",
                 "before" => nil,
                 "after" => Map.fetch!(attrs, field)
               }
      end

      assert deleted.changes["enabled"] == %{"operation" => "set", "before" => false}
      refute Map.has_key?(updated.changes, "config_version")

      refute inspect(stored_audit_fields([created, updated, deleted]), limit: :infinity) =~
               "MARKER-"

      assert Enum.map([created, updated, deleted], & &1.changes["base_url"]) ==
               List.duplicate(Changes.secret_record(), 3)

      assert Enum.map([created, updated, deleted], & &1.changes["base_url_host"]) == [
               %{"operation" => "set", "after" => "https://old.example"},
               %{
                 "operation" => "set",
                 "before" => "https://old.example",
                 "after" => "https://new.example"
               },
               %{"operation" => "set", "before" => "https://new.example"}
             ]
    end

    test "a Provider URL with a query token is never stored", %{context: context} do
      {:ok, provider} =
        Audited.create(context, :provider, %{
          name: "Token Provider",
          adapter: :open_ai,
          base_url: "https://gateway.example/v1?token=MARKER-QUERY-TOKEN",
          api_key: "key"
        })

      assert {:ok, _} =
               Audited.update(context, :provider, provider.id, %{
                 base_url: "https://gateway.example/v1?token=MARKER-ROTATED-QUERY-TOKEN"
               })

      assert {:ok, _} = Audited.delete(context, :provider, provider.id)

      events = events(:ai_service_settings_changed)
      assert length(events) == 3
      refute inspect(stored_audit_fields(events), limit: :infinity) =~ "MARKER-"
    end

    test "a Provider URL change that keeps the host records only the redacted URL", %{
      context: context
    } do
      {:ok, provider} =
        Audited.create(context, :provider, %{
          name: "Same host Provider",
          adapter: :open_ai,
          base_url: "https://gateway.example/v1?token=first",
          api_key: "key"
        })

      assert {:ok, _} =
               Audited.update(context, :provider, provider.id, %{
                 base_url: "https://gateway.example/v2?token=second"
               })

      assert [_created, updated] = events(:ai_service_settings_changed)
      assert updated.changes == %{"base_url" => Changes.secret_record()}
    end

    test "a Provider records its URL host on creation and both hosts when the host changes", %{
      context: context
    } do
      {:ok, provider} =
        Audited.create(context, :provider, %{
          name: "Host Provider",
          adapter: :open_ai,
          base_url: "https://API.Example.com:443/v1/chat#section",
          api_key: "key"
        })

      assert {:ok, _} =
               Audited.update(context, :provider, provider.id, %{
                 base_url: "http://localhost:11434/v1"
               })

      assert [created, updated] = events(:ai_service_settings_changed)

      assert created.changes["base_url_host"] == %{
               "operation" => "set",
               "after" => "https://api.example.com"
             }

      assert updated.changes["base_url_host"] == %{
               "operation" => "set",
               "before" => "https://api.example.com",
               "after" => "http://localhost:11434"
             }

      assert updated.changes["base_url"] == Changes.secret_record()
    end

    test "credentials in the userinfo of a disabled Provider URL are never stored", %{
      context: context
    } do
      {:ok, provider} =
        Audited.create(context, :provider, %{
          name: "Userinfo Provider",
          adapter: :open_ai,
          base_url: "https://gateway.example/v1",
          api_key: "key"
        })

      assert {:ok, _} =
               Audited.update(context, :provider, provider.id, %{
                 enabled: false,
                 base_url: "https://admin:MARKER-USERINFO-PASSWORD@gateway.example/v1"
               })

      assert [_created, updated] = events(:ai_service_settings_changed)
      assert updated.changes["base_url"] == Changes.secret_record()

      # A URL with userinfo has no valid origin, so no host is recorded for it.
      assert updated.changes["base_url_host"] == %{
               "operation" => "set",
               "before" => "https://gateway.example",
               "after" => nil
             }

      refute inspect(stored_audit_fields([updated]), limit: :infinity) =~ "MARKER-"
    end

    test "a saved Provider publishes the configuration change", %{context: context} do
      {:ok, provider} = TestProviders.create(%{name: "Broadcast Provider", adapter: :null})
      Phoenix.PubSub.subscribe(Oli.PubSub, Configuration.topic())

      assert {:ok, _} = Audited.update(context, :provider, provider.id, %{enabled: false})

      assert_received :genai_configuration_changed
    end

    test "a failing Provider audit insert rolls back the settings and probe generation", %{
      context: context
    } do
      {:ok, provider} = TestProviders.create(%{name: "Rollback Provider", adapter: :null})
      Phoenix.PubSub.subscribe(Oli.PubSub, Configuration.topic())
      reject_audit_inserts()

      capture_log(fn ->
        assert {:error, %Error{code: :insert_failed}} =
                 Audited.update(context, :provider, provider.id, %{enabled: false})
      end)

      assert Repo.get!(Provider, provider.id) == provider
      refute_received :genai_configuration_changed
    end

    test "model settings are recorded and provider credentials never are", %{context: context} do
      {:ok, provider} =
        TestProviders.create(%{
          name: "Audited provider",
          adapter: :null,
          api_key: "MARKER-AI-KEY"
        })

      {:ok, model} =
        Oli.GenAI.Audited.create(context, :registered_model, %{
          name: "Audited model",
          provider_id: provider.id,
          model: "gpt-test",
          timeout: 8000,
          recv_timeout: 60000
        })

      {:ok, _} =
        Oli.GenAI.Audited.update(context, :registered_model, model.id, %{timeout: 9000})

      assert [created, updated] = events(:ai_service_settings_changed)
      assert created.entity_id == "registered_model:#{model.id}"
      assert created.changes["provider_id"]["after"] == provider.id

      assert updated.changes == %{
               "timeout" => %{"operation" => "set", "before" => 8000, "after" => 9000}
             }

      refute inspect(stored_audit_fields([created, updated])) =~ "MARKER-AI-KEY"
    end
  end

  describe "API keys" do
    test "lifecycle and settings are recorded without the key", %{context: context} do
      code = "MARKER-API-KEY-#{System.unique_integer([:positive])}"
      {:ok, key} = Oli.Interop.Audited.create_key(context, code, "Partner integration")

      {:ok, _} =
        Oli.Interop.Audited.update_key_settings(context, key.id, %{"payments_enabled" => false})

      {:ok, _} = Oli.Interop.Audited.set_key_status(context, key.id, :disabled)

      assert [created, settings, disabled] = events(:credential_lifecycle_changed)
      assert created.changes["lifecycle"] == %{"operation" => "set", "after" => "created"}
      assert created.details == %{"hint" => "Partner integration"}
      assert settings.changes["payments_enabled"]["after"] == false
      refute Map.has_key?(settings.changes, "lifecycle")
      assert disabled.changes["lifecycle"]["after"] == "disabled"
      refute inspect(stored_audit_fields([created, settings, disabled])) =~ code
      refute inspect(stored_audit_fields(created)) =~ key.hash
    end

    test "fields outside the settings form are rejected", %{context: context} do
      {:ok, key} = Oli.Interop.Audited.create_key(context, Ecto.UUID.generate(), "hint")

      assert {:error, :protected} =
               Oli.Interop.Audited.update_key_settings(context, key.id, %{
                 "hash" => "x",
                 "payments_enabled" => false
               })
    end
  end

  describe "MCP tokens" do
    test "creation, rotation, disabling, and revocation without the token" do
      author = insert(:author)
      project = insert(:project, authors: [author])
      context = Context.for_actor(author, source: :ui)

      {:ok, {token, plaintext}} = Oli.MCP.Audited.create_token(context, author.id, project.id)
      {:ok, {_token, rotated}} = Oli.MCP.Audited.regenerate_token(context, author.id, project.id)
      {:ok, _} = Oli.MCP.Audited.set_token_status(context, token.id, :disabled)
      {:ok, _} = Oli.MCP.Audited.set_token_status(context, token.id, :disabled)
      {:ok, _} = Oli.MCP.Audited.revoke_token(context, token.id)

      events = events(:credential_lifecycle_changed)

      assert Enum.map(events, & &1.changes["lifecycle"]["after"]) ==
               ["created", "rotated", "disabled", "revoked"]

      assert Enum.all?(
               events,
               &(&1.affected_author_id == author.id and &1.project_id == project.id)
             )

      refute inspect(stored_audit_fields(events)) =~ plaintext
      refute inspect(stored_audit_fields(events)) =~ rotated
      refute inspect(stored_audit_fields(events)) =~ token.hint
    end

    test "rotation checks project access before the token status" do
      author = insert(:author)
      project = insert(:project, authors: [author])
      context = Context.for_actor(author, source: :ui)

      {:ok, {token, _plaintext}} = Oli.MCP.Audited.create_token(context, author.id, project.id)
      {:ok, _} = Oli.MCP.Audited.set_token_status(context, token.id, :disabled)

      assert {:error, :token_disabled} =
               Oli.MCP.Audited.regenerate_token(context, author.id, project.id)

      Repo.delete_all(
        from(ap in Oli.Authoring.Authors.AuthorProject, where: ap.author_id == ^author.id)
      )

      assert {:error, :unauthorized_project_access} =
               Oli.MCP.Audited.regenerate_token(context, author.id, project.id)
    end

    test "an author who no longer collaborates cannot create a token" do
      author = insert(:author)
      project = insert(:project)
      context = Context.for_actor(author, source: :ui)

      assert {:error, :unauthorized_project_access} =
               Oli.MCP.Audited.create_token(context, author.id, project.id)

      assert events(:credential_lifecycle_changed) == []
    end
  end

  describe "feature flags and rollouts" do
    test "enabling an enabled flag records nothing", %{context: context} do
      project = insert(:project)

      {:ok, _} = ScopedFeatureFlags.Audited.enable_feature(context, :mcp_authoring, project)
      {:ok, _} = ScopedFeatureFlags.Audited.enable_feature(context, :mcp_authoring, project)

      assert [event] = events(:feature_flag_enabled)
      assert event.project_id == project.id
      assert event.event_key == "flag:mcp_authoring:project_#{project.id}:feature_flag_enabled"
    end

    test "a failing audit insert rolls the flag back", %{context: context} do
      project = insert(:project)
      reject_audit_inserts()

      capture_log(fn ->
        assert {:error, %Error{code: :insert_failed}} =
                 ScopedFeatureFlags.Audited.enable_feature(context, :mcp_authoring, project)
      end)

      refute ScopedFeatureFlags.enabled?(:mcp_authoring, project)
    end

    test "setting the current rollout stage again records nothing", %{context: context} do
      {:ok, _} =
        ScopedFeatureFlags.Audited.upsert_rollout(
          context,
          :canary_test_feature,
          :global,
          nil,
          :five_percent
        )

      {:ok, _} =
        ScopedFeatureFlags.Audited.upsert_rollout(
          context,
          :canary_test_feature,
          :global,
          nil,
          :five_percent
        )

      {:ok, _} =
        ScopedFeatureFlags.Audited.upsert_rollout(
          context,
          :canary_test_feature,
          :global,
          nil,
          :full
        )

      assert [first, second] = events(:feature_rollout_stage_changed)
      assert first.details["stage"] == "five_percent"
      assert second.details["previous"] == %{"stage" => "five_percent", "effect" => nil}
    end
  end

  defp events(event_type),
    do: Repo.all(from(e in LogEvent, where: e.event_type == ^event_type, order_by: e.id))
end
