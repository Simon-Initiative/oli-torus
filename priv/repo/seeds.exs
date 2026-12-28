# Script for populating the database. You can run it as:
#
#     mix run priv/repo/seeds.exs
#
# Inside the script, you can read and write to any of your
# repositories directly:
#
#     Oli.Repo.insert!(%Oli.SomeSchema{})
#
# We recommend using the bang functions (`insert!`, `update!`
# and so on) as they will fail if something goes wrong.

alias Oli.Seeder
alias Oli.Utils
alias Oli.Features
alias Oli.Accounts
alias Oli.Accounts.{User, Author}
alias Oli.Repo
alias Oli.Utils.DataGenerators.NameGenerator
alias Oli.GenAI.Completions.{ServiceConfig, RegisteredModel}
alias Oli.GenAI.FeatureConfig

import Ecto.Query, only: [from: 2]

# create system roles
if !Oli.Repo.get_by(Oli.Accounts.SystemRole, id: 1) do
  Oli.Repo.insert!(%Oli.Accounts.SystemRole{
    id: 1,
    type: "author"
  })

  Oli.Repo.insert!(%Oli.Accounts.SystemRole{
    id: 2,
    type: "admin"
  })
end

# bootstrap admin if author with ADMIN_EMAIL does not exist already
admin_email = System.get_env("ADMIN_EMAIL")
admin_password = System.get_env("ADMIN_PASSWORD")
is_dev = Application.fetch_env!(:oli, :env) == :dev

should_seed_admin? =
  cond do
    is_dev ->
      true

    admin_email && admin_password ->
      true

    true ->
      false
  end

if should_seed_admin? do
  # these fallbacks will only be used in dev environment when env vars are not set
  email = admin_email || "admin@example.edu"
  password = admin_password || "changeme"

  if !Oli.Repo.get_by(Oli.Accounts.Author, email: email) do
    {:ok, _admin} =
      %Author{}
      |> Author.bootstrap_admin_changeset(%{
        email: email,
        name: "Administrator",
        password: password,
        system_role_id: Oli.Accounts.SystemRole.role_id().system_admin,
        email_confirmed_at: DateTime.utc_now()
      })
      |> Repo.insert()
  end
else
  IO.puts("Skipping admin seed: ADMIN_EMAIL and ADMIN_PASSWORD must be explicitly set.")
end

# create project roles
if !Oli.Repo.get_by(Oli.Authoring.Authors.ProjectRole, id: 1) do
  Oli.Repo.insert!(%Oli.Authoring.Authors.ProjectRole{
    id: 1,
    type: "owner"
  })

  Oli.Repo.insert!(%Oli.Authoring.Authors.ProjectRole{
    id: 2,
    type: "contributor"
  })
end

# create feature flag states
Features.bootstrap_feature_states()

# create resource types
existing_rts =
  Oli.Resources.list_resource_types()
  |> Enum.map(fn %{id: id} -> id end)
  |> MapSet.new()

Oli.Resources.ResourceType.get_types()
|> Enum.each(fn rt ->
  if !MapSet.member?(existing_rts, rt.id) do
    Oli.Resources.create_resource_type(rt)
  end
end)

# create scoring strategy types
if !Oli.Repo.get_by(Oli.Resources.ScoringStrategy, id: 1) do
  Oli.Resources.ScoringStrategy.get_types()
  |> Enum.map(&Oli.Resources.create_scoring_strategy/1)
end

# Seed the database with the locally implemented activity types
Oli.Registrar.register_local_activities(
  MapSet.new([
    "oli_multiple_choice",
    "oli_check_all_that_apply",
    "oli_short_answer",
    "oli_ordering"
  ])
)

# Seed the database with the locally implemented part component types
Oli.Registrar.register_local_part_components(
  MapSet.new([
    "janus_text_flow",
    "janus_image",
    "janus_input_text",
    "janus_input_number",
    "janus_navigation_button",
    "janus_multi_line_text",
    "janus_dropdown",
    "janus_audio",
    "janus_video",
    "janus_slider",
    "janus_image_carousel",
    "janus_mcq",
    "janus_popup",
    "janus_capi_iframe",
    "janus_fill_blanks",
    "janus_hub_spoke",
    "janus-text-slider",
    "janus-formula",
    "janus_ai_trigger",
    "janus_item_bank",
    "janus_list_sort",
    "janus_matching",
    "janus_flashcards",
    "janus_accordion"
  ])
)

# create a default active lti_1p3 jwk
if !Oli.Repo.get_by(Lti_1p3.DataProviders.EctoProvider.Jwk, id: 1) do
  %{private_key: private_key} = Lti_1p3.KeyGenerator.generate_key_pair()

  Lti_1p3.create_jwk(%Lti_1p3.Jwk{
    pem: private_key,
    typ: "JWT",
    alg: "RS256",
    kid: UUID.uuid4(),
    active: true
  })
end

# create lti_1p3 platform roles
if !Oli.Repo.get_by(Lti_1p3.DataProviders.EctoProvider.PlatformRole, id: 1) do
  Lti_1p3.Roles.PlatformRoles.list_roles()
  |> Enum.map(fn t ->
    struct(Lti_1p3.DataProviders.EctoProvider.PlatformRole, Map.from_struct(t))
  end)
  |> Enum.map(&Lti_1p3.DataProviders.EctoProvider.PlatformRole.changeset/1)
  |> Enum.map(fn t -> Oli.Repo.insert!(t, on_conflict: :replace_all, conflict_target: :id) end)
end

# create lti_1p3 context roles
if !Oli.Repo.get_by(Lti_1p3.DataProviders.EctoProvider.ContextRole, id: 1) do
  Lti_1p3.Roles.ContextRoles.list_roles()
  |> Enum.map(fn t ->
    struct(Lti_1p3.DataProviders.EctoProvider.ContextRole, Map.from_struct(t))
  end)
  |> Enum.map(&Lti_1p3.DataProviders.EctoProvider.ContextRole.changeset/1)
  |> Enum.map(fn t -> Oli.Repo.insert!(t, on_conflict: :replace_all, conflict_target: :id) end)
end

case Oli.Repo.all(RegisteredModel) do
  [] ->
    open_ai_key = System.get_env("OPENAI_API_KEY")
    open_ai_org_key = System.get_env("OPENAI_ORG_KEY")
    anthropic_api_key = System.get_env("ANTHROPIC_API_KEY")

    # Providers own credentials; registered models reference their connection.
    if open_ai_key do
      provider =
        Oli.Repo.insert!(%Oli.GenAI.Provider{
          name: "OpenAI",
          adapter: :open_ai,
          base_url: "https://api.openai.com",
          api_key: open_ai_key,
          organization_key: open_ai_org_key
        })

      Oli.Repo.insert!(%RegisteredModel{
        provider_id: provider.id,
        name: "openai-gpt4",
        model: "gpt-4-1106-preview"
      })
    end

    if anthropic_api_key do
      provider =
        Oli.Repo.insert!(%Oli.GenAI.Provider{
          name: "Anthropic",
          adapter: :claude,
          base_url: "https://api.anthropic.com/v1/messages",
          api_key: anthropic_api_key
        })

      Oli.Repo.insert!(%RegisteredModel{
        provider_id: provider.id,
        name: "claude",
        model: "claude-3-haiku-20240307"
      })
    end

    null_provider = Oli.Repo.insert!(%Oli.GenAI.Provider{name: "Null", adapter: :null})

    Oli.Repo.insert!(%RegisteredModel{
      provider_id: null_provider.id,
      name: "null",
      model: "null"
    })

    primary_model =
      from(r in RegisteredModel, order_by: [asc: :id], limit: 1)
      |> Oli.Repo.one!()

    # Insert the completions_service_config
    Oli.Repo.insert!(%ServiceConfig{
      name: "standard-no-backup",
      primary_model_id: primary_model.id,
      backup_model_id: nil
    })

    # And finally the defaults for the gen_ai_feature_configs
    service_config =
      Oli.Repo.get_by!(Oli.GenAI.Completions.ServiceConfig, name: "standard-no-backup")

    Oli.Repo.insert!(%FeatureConfig{
      feature: :student_dialogue,
      service_config_id: service_config.id,
      section_id: nil
    })

    # Dedicated ServiceConfig for the instructor email feature (MER-5257).
    # Fresh installs land the row here. Existing servers (Tokamaka, Proton)
    # get the row via the companion migration
    # `20260513120000_add_instructor_email_feature_config.exs` — seeds.exs
    # does not re-run on those instances.
    email_service_config =
      Oli.Repo.insert!(%ServiceConfig{
        name: "instructor-email-default",
        primary_model_id: primary_model.id,
        backup_model_id: nil
      })

    Oli.Repo.insert!(%FeatureConfig{
      feature: :instructor_email,
      service_config_id: email_service_config.id,
      section_id: nil
    })

  _ ->
    # already seeded
    nil
end

default_service_config_name = "standard-no-backup"

default_service_config =
  Oli.Repo.get_by(Oli.GenAI.Completions.ServiceConfig, name: default_service_config_name)

default_feature_config_exists? =
  Oli.Repo.exists?(
    from(fc in FeatureConfig,
      where: fc.feature == :instructor_dashboard_recommendation and is_nil(fc.section_id)
    )
  )

if default_service_config && !default_feature_config_exists? do
  Oli.Repo.insert!(%FeatureConfig{
    feature: :instructor_dashboard_recommendation,
    service_config_id: default_service_config.id,
    section_id: nil
  })
end

# only seed with sample data if in development mode
if Application.fetch_env!(:oli, :env) == :dev do
  if !Oli.Repo.get_by(Oli.Authoring.Course.Project, id: 1) do
    # create an example package and publication
    admin_author =
      Oli.Accounts.get_author_by_email(System.get_env("ADMIN_EMAIL", "admin@example.edu"))

    seeds = Seeder.base_project_with_resource(admin_author)

    seeds_context = Oli.Auditing.Context.for_system(:dev_seeds, source: :application)

    # The seeded project already has the admin as its owner; this keeps the earlier seeds' call,
    # which ignores that result
    Oli.Authoring.Audited.add_collaborator(seeds_context, admin_author, seeds.project)

    {:ok, publication} =
      Oli.Publishing.Audited.publish_project(
        seeds_context,
        seeds.project,
        "Initial publish",
        admin_author.id
      )

    section_params =
      %{}
      |> Map.put("title", "Example Course Section")
      |> Map.put("type", :enrollable)
      |> Map.put("base_project_id", seeds.project.id)
      |> Map.put("open_and_free", true)
      |> Map.put("context_id", UUID.uuid4())
      |> Map.put("registration_open", true)

    section =
      case Oli.Delivery.Sections.Audited.create_section_from_publication(
             seeds_context,
             publication,
             section_params
           ) do
        {:ok, section} -> section
        {:error, error} -> IO.inspect(error)
      end

    # create any seeds defined in seeds.json
    case Utils.read_json_file("./seeds.json") do
      {:ok, json} ->
        case json["registrations"] do
          nil ->
            nil

          registrations ->
            {:ok, %{id: jwk_id}} = Lti_1p3.get_active_jwk()

            registrations
            |> Enum.each(fn attrs ->
              attrs =
                attrs
                |> Map.merge(%{"tool_jwk_id" => jwk_id, "institution_id" => 1})

              %Oli.Lti.Tool.Registration{}
              |> Oli.Lti.Tool.Registration.changeset(attrs)
              |> Oli.Repo.insert()
            end)
        end

        case json["generate_authors"] do
          nil ->
            nil

          num_authors ->
            # create a bunch of authors
            IO.puts("Generating #{num_authors} authors...")

            0..num_authors
            |> Enum.each(fn index ->
              name = NameGenerator.name()

              params = %{
                email: "#{Oli.Utils.Slug.slugify(name)}_#{index}@example.edu",
                name: name,
                system_role_id: Accounts.SystemRole.role_id().author,
                email_confirmed_at: DateTime.utc_now()
              }

              {:ok, _author} =
                Author.noauth_changeset(%Author{}, params)
                |> Repo.insert()
            end)
        end

        case json["generate_users"] do
          nil ->
            nil

          num_users ->
            # create a bunch of users
            IO.puts("Generating #{num_users} users...")

            0..num_users
            |> Enum.each(fn index ->
              name = NameGenerator.name()

              params = %{
                sub: UUID.uuid4(),
                name: name,
                picture:
                  "https://platform.example.edu/#{Oli.Utils.Slug.slugify(name)}_#{index}.jpg",
                email: "#{Oli.Utils.Slug.slugify(name)}_#{index}@platform.example.edu",
                email_confirmed_at: DateTime.utc_now(),
                locale: "en-US"
              }

              {:ok, user} =
                User.noauth_changeset(%User{}, params)
                |> Repo.insert()

              Oli.Delivery.Sections.enroll(user.id, section.id, [
                Lti_1p3.Roles.ContextRoles.get_role(:context_learner)
              ])
            end)
        end

      _ ->
        # no seeds.json file, do nothing
        nil
    end
  end
end
