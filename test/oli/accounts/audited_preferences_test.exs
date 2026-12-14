defmodule Oli.Accounts.AuditedPreferencesTest do
  # The audit failure test adds a trigger to the audit table, which locks it until the test ends.
  use Oli.DataCase, async: false

  import Oli.Factory

  alias Oli.Accounts.{Audited, Author, AuthorPreferences, User, UserPreferences}
  alias Oli.Auditing.Context

  describe "update_preferences/3" do
    test "applies the submitted keys to the persisted preferences and records the changes" do
      author =
        insert(:author,
          preferences: %AuthorPreferences{editor: "slate", show_relative_dates: false}
        )

      context = Context.for_actor(author, source: :ui)

      # A stale struct does not overwrite what is persisted
      stale = %{author | preferences: %AuthorPreferences{show_relative_dates: true}}

      assert {:ok, %Author{} = updated} =
               Audited.update_preferences(context, stale, %{"editor" => "markdown"})

      assert updated.preferences.editor == "markdown"
      assert updated.preferences.show_relative_dates == false

      event =
        assert_audited(:preferences_changed,
          actor: author,
          source: :ui,
          entity_type: :author,
          entity_id: to_string(author.id),
          affected_author_id: author.id,
          event_key: "account:primary:preferences_changed"
        )

      assert event.changes == %{
               "editor" => %{"operation" => "set", "before" => "slate", "after" => "markdown"}
             }
    end

    test "records nothing when the value does not change" do
      user = insert(:user, preferences: %UserPreferences{page_outline_panel_active?: true})
      context = Context.for_actor(user, source: :ui)

      assert {:ok, %User{}} =
               Audited.update_preferences(context, user, %{page_outline_panel_active?: true})

      assert audit_events(:preferences_changed) == []
    end

    test "compares an account without preferences with the defaults" do
      user = insert(:user, preferences: nil)
      context = Context.for_actor(user, source: :ui)

      assert {:ok, _} = Audited.update_preferences(context, user, %{show_math_previews?: true})
      assert audit_events(:preferences_changed) == []

      assert {:ok, _} = Audited.update_preferences(context, user, %{show_math_previews?: false})

      event = assert_audited(:preferences_changed, actor: user, affected_user_id: user.id)

      assert event.changes == %{
               "show_math_previews?" => %{
                 "operation" => "set",
                 "before" => true,
                 "after" => false
               }
             }
    end

    test "rejects keys of another kind or unknown keys and writes nothing" do
      user = insert(:user, preferences: %UserPreferences{})
      context = Context.for_actor(user, source: :ui)

      assert {:error, :protected} =
               Audited.update_preferences(context, user, %{editor: "markdown"})

      assert {:error, :protected} =
               Audited.update_preferences(context, user, %{"curriculum_view" => "Full"})

      assert audit_events(:preferences_changed) == []
    end

    test "returns the changeset for an invalid value" do
      author = insert(:author, preferences: %AuthorPreferences{})
      context = Context.for_actor(author, source: :api)

      assert {:error, %Ecto.Changeset{}} =
               Audited.update_preferences(context, author, %{"show_relative_dates" => "maybe"})

      assert audit_events(:preferences_changed) == []
    end

    test "only the account holder can change its preferences" do
      author = insert(:author)
      other = insert(:author)

      assert {:error, :invalid_request} =
               Audited.update_preferences(Context.for_actor(other, source: :ui), author, %{
                 editor: "markdown"
               })

      assert Repo.get!(Author, author.id).preferences == author.preferences
    end

    test "an event that cannot be recorded writes nothing" do
      author = insert(:author, preferences: %AuthorPreferences{editor: "slate"})
      context = Context.for_actor(author, source: :ui)

      assert {:error, _reason} =
               Audited.update_preferences(invalid_audit_context(context), author, %{
                 editor: "markdown"
               })

      assert Repo.get!(Author, author.id).preferences.editor == "slate"
    end
  end

  describe "update_timezone/3" do
    test "updates the author and user of the session with one event per account changed" do
      author = insert(:author, preferences: %AuthorPreferences{timezone: "UTC"})
      user = insert(:user, preferences: %UserPreferences{timezone: "America/Lima"})
      context = Context.for_actor(author, source: :ui)

      assert {:ok, [%Author{} = updated_author, %User{} = updated_user]} =
               Audited.update_timezone(context, [author, user], "America/Lima")

      assert updated_author.preferences.timezone == "America/Lima"
      assert updated_user.preferences.timezone == "America/Lima"

      event = assert_audited(:preferences_changed, actor: author, affected_author_id: author.id)
      assert event.operation_id == context.operation_id

      assert event.changes == %{
               "timezone" => %{"operation" => "set", "before" => "UTC", "after" => "America/Lima"}
             }

      assert audit_events(:preferences_changed, affected_user_id: user.id) == []
    end

    test "the other account of the session acts for itself under the same operation" do
      author = insert(:author, preferences: %AuthorPreferences{timezone: "UTC"})
      user = insert(:user, preferences: %UserPreferences{timezone: "UTC"})
      context = Context.for_actor(author, source: :ui)

      assert {:ok, _} = Audited.update_timezone(context, [author, user], nil)

      event = assert_audited(:preferences_changed, actor: user, affected_user_id: user.id)
      assert event.operation_id == context.operation_id
      assert event.changes["timezone"]["after"] == nil
    end

    test "rejects a context that belongs to no account of the session" do
      author = insert(:author)
      user = insert(:user)
      other = insert(:author)

      assert {:error, :invalid_request} =
               Audited.update_timezone(
                 Context.for_actor(other, source: :ui),
                 [author, user],
                 "UTC"
               )

      assert audit_events(:preferences_changed) == []
    end

    test "an event that cannot be recorded writes neither account" do
      author = insert(:author, preferences: %AuthorPreferences{timezone: "UTC"})
      user = insert(:user, preferences: %UserPreferences{timezone: "UTC"})
      context = Context.for_actor(author, source: :ui)
      reject_audit_inserts()

      assert {:error, _reason} = Audited.update_timezone(context, [author, user], "America/Lima")

      assert Repo.get!(Author, author.id).preferences.timezone == "UTC"
      assert Repo.get!(User, user.id).preferences.timezone == "UTC"
    end
  end

  describe "update_cookie_consent/4" do
    @expiration ~U[2027-04-26 18:17:21Z]

    test "writes the consent cookies and records the accepted categories before and after" do
      user = insert(:user)
      context = Context.for_actor(user, source: :ui)

      assert {:ok, :persisted} =
               Audited.update_cookie_consent(context, user, [
                 choices(~s({"necessary":true,"analytics":true,"targeting":false})),
                 cookie("_cky_opt_in", "true")
               ])

      assert {:ok, :persisted} =
               Audited.update_cookie_consent(context, user, [
                 choices(~s({"necessary":true,"analytics":false,"personalization":true}))
               ])

      assert [first, second] =
               audit_events(:preferences_changed, actor: user, affected_user_id: user.id)

      assert first.changes == %{
               "cookie_consent" => %{
                 "operation" => "set",
                 "before" => nil,
                 "after" => ["analytics", "necessary"]
               }
             }

      assert second.changes["cookie_consent"]["after"] == ["necessary", "personalization"]
      assert length(Oli.Consent.retrieve_cookies(user.id)) == 2
    end

    test "ignores unknown cookie names" do
      user = insert(:user)
      context = Context.for_actor(user, source: :ui)

      assert {:ok, :persisted} =
               Audited.update_cookie_consent(context, user, [
                 cookie("_cky_opt_in", "true"),
                 cookie("anything_else", "value")
               ])

      assert [%{name: "_cky_opt_in"}] = Oli.Consent.retrieve_cookies(user.id)
      assert audit_events(:preferences_changed) == []
    end

    test "a repeated cookie name records the value that is stored" do
      user = insert(:user)
      context = Context.for_actor(user, source: :ui)

      assert {:ok, :persisted} =
               Audited.update_cookie_consent(context, user, [
                 choices(~s({"necessary":true,"analytics":true})),
                 choices(~s({"necessary":true,"analytics":false}))
               ])

      assert [%{value: ~s({"necessary":true,"analytics":false})}] =
               Oli.Consent.retrieve_cookies(user.id)

      assert [event] = audit_events(:preferences_changed, affected_user_id: user.id)
      assert event.changes["cookie_consent"]["after"] == ["necessary"]
    end

    test "records only short lowercase category names, at most ten" do
      user = insert(:user)
      context = Context.for_actor(user, source: :ui)
      many = Enum.map_join(1..12, ",", &~s("c#{<<?a + &1>>}":true))

      assert {:ok, :persisted} =
               Audited.update_cookie_consent(context, user, [
                 choices(
                   ~s({"analytics":true,"<b>x</b>":true,"#{String.duplicate("a", 33)}":true})
                 )
               ])

      assert {:ok, :persisted} =
               Audited.update_cookie_consent(context, user, [choices("{#{many}}")])

      assert [first, second] = audit_events(:preferences_changed, actor: user)
      assert first.changes["cookie_consent"]["after"] == ["analytics"]
      assert length(second.changes["cookie_consent"]["after"]) == 10
    end

    test "a renewed expiration or the same choices record nothing" do
      user = insert(:user)
      context = Context.for_actor(user, source: :ui)
      value = ~s({"necessary":true,"analytics":true})

      assert {:ok, :persisted} = Audited.update_cookie_consent(context, user, [choices(value)])

      assert {:ok, :persisted} =
               Audited.update_cookie_consent(context, user, [
                 %{
                   choices(~s({"analytics":true,"necessary":true}))
                   | expiration: ~U[2028-01-01 00:00:00Z]
                 }
               ])

      assert [_first] = audit_events(:preferences_changed)
    end

    test "only the user can change its consent" do
      user = insert(:user)
      other = insert(:user)

      assert {:error, :invalid_request} =
               Audited.update_cookie_consent(Context.for_actor(other, source: :ui), user, [
                 choices(~s({"analytics":true}))
               ])

      assert Oli.Consent.retrieve_cookies(user.id) == []
    end

    test "an event that cannot be recorded writes no cookie" do
      user = insert(:user)
      context = Context.for_actor(user, source: :ui)

      assert {:error, _reason} =
               Audited.update_cookie_consent(invalid_audit_context(context), user, [
                 choices(~s({"analytics":true}))
               ])

      assert Oli.Consent.retrieve_cookies(user.id) == []
    end

    defp choices(value), do: cookie("_cky_opt_choices", value)
    defp cookie(name, value), do: %{name: name, value: value, expiration: @expiration}
  end
end
