defmodule Oli.Lti.LmsIdentity do
  @moduledoc "Resolves NRPS subjects and signed launches in the same registration namespace."
  use Ecto.Schema
  import Ecto.Query
  alias Oli.Accounts.User
  alias Oli.Delivery.Sections.Enrollment
  alias Oli.Lti.LtiParams
  alias Oli.Repo

  schema "lms_identities" do
    field :registration_id, :integer
    field :subject, :string
    field :user_id, :integer
  end

  @doc "Identifies the authority that owns LMS-managed enrollment in a section."
  def authority(%{lti_1p3_deployment: deployment} = section) do
    %{
      "institution" => section.institution_id,
      "deployment" => deployment.id,
      "registration" => deployment.registration_id,
      "issuer" => deployment.registration.issuer,
      "client" => deployment.registration.client_id,
      "external_deployment" => deployment.deployment_id,
      "context" => section.context_id
    }
  end

  @doc "Pins the first LMS authority under the caller's section lock and rejects rebinding."
  def pin_authority(%{lti_1p3_deployment_id: nil}), do: :ok

  def pin_authority(section) do
    binding = section |> Repo.preload(lti_1p3_deployment: :registration) |> authority()

    case section.roster_authority do
      nil ->
        section |> Ecto.Changeset.change(roster_authority: binding) |> Repo.update!()
        :ok

      ^binding ->
        :ok

      _ ->
        {:error, :scope_changed}
    end
  end

  @doc "Bulk-resolves known subjects. Ambiguous legacy evidence blocks the entire lookup."
  def resolve(_registration, _institution_id, []), do: {:ok, %{}}

  def resolve(registration, institution_id, subjects) do
    # An established alias takes precedence over heuristic legacy matches.
    linked =
      Repo.all(
        from(a in __MODULE__,
          join: u in User,
          on: u.id == a.user_id and not u.is_preview and not u.hidden,
          where: a.registration_id == ^registration.id and a.subject in ^subjects,
          select: {a.subject, u.id, u.sub, u.lti_institution_id}
        ),
        log: false
      )

    if Enum.all?(linked, fn {subject, _, sub, institution} ->
         subject == sub and institution == institution_id
       end) do
      known = Map.new(linked, fn {subject, id, _, _} -> {subject, id} end)
      missing = Enum.reject(subjects, &Map.has_key?(known, &1))
      resolve_legacy(registration, institution_id, missing, known)
    else
      {:error, :ambiguous_identity}
    end
  end

  defp resolve_legacy(_, _, [], known), do: {:ok, known}

  defp resolve_legacy(registration, institution_id, subjects, known) do
    candidates =
      Repo.all(
        from(u in User,
          where:
            u.sub in ^subjects and not u.independent_learner and not u.is_preview and not u.hidden,
          select: {u.sub, u.id, u.lti_institution_id}
        ),
        log: false
      )

    ids = Enum.map(candidates, &elem(&1, 1))

    aliases =
      Repo.all(
        from a in __MODULE__, where: a.user_id in ^ids, select: {a.user_id, a.registration_id}
      )

    claims =
      Repo.all(
        from(p in LtiParams,
          where: p.user_id in ^ids and p.sub in ^subjects,
          select: {p.user_id, p.issuer, p.client_id, p.sub},
          distinct: true
        ),
        log: false
      )

    legacy =
      Repo.all(
        from e in Enrollment,
          join: s in assoc(e, :section),
          where: e.user_id in ^ids and not s.open_and_free,
          distinct: true,
          select: {e.user_id, s.institution_id}
      )
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    registrations =
      Repo.one(
        from d in Oli.Lti.Tool.Deployment,
          where: d.institution_id == ^institution_id,
          select: count(d.registration_id, :distinct)
      )

    aliases = Enum.group_by(aliases, &elem(&1, 0), &elem(&1, 1))
    claims = Enum.group_by(claims, &elem(&1, 0))

    candidates
    |> Enum.group_by(&elem(&1, 0))
    |> Enum.reduce_while({:ok, known}, fn {subject, rows}, {:ok, found} ->
      eligible =
        Enum.filter(rows, fn {_, id, institution} ->
          institution == institution_id or
            (is_nil(institution) and
               (institution_id in Map.get(legacy, id, []) or
                  {id, registration.issuer, registration.client_id, subject} in Map.get(
                    claims,
                    id,
                    []
                  )))
        end)

      ambiguous =
        Enum.any?(rows, fn {_, id, institution} ->
          is_nil(institution) and
            ((Map.get(legacy, id, []) == [] and Map.get(claims, id, []) == []) or
               (institution_id in Map.get(legacy, id, []) and
                  Enum.any?(legacy[id], &(&1 != institution_id))))
        end)

      case {ambiguous, eligible} do
        {true, _} ->
          {:halt, {:error, :ambiguous_identity}}

        {false, []} ->
          {:cont, {:ok, found}}

        {false, [{_, id, _}]} ->
          registered = Map.get(aliases, id, [])
          launches = Map.get(claims, id, [])

          proven =
            Enum.any?(
              launches,
              &(&1 == {id, registration.issuer, registration.client_id, subject})
            )

          if registration.id in registered or proven or
               (registrations == 1 and registered == [] and launches == []) do
            {:cont, {:ok, Map.put(found, subject, id)}}
          else
            {:halt, {:error, :ambiguous_identity}}
          end

        _ ->
          {:halt, {:error, :ambiguous_identity}}
      end
    end)
  end

  @doc "Provisions or updates the account for a validated launch within its existing transaction."
  def launch(%{sub: sub} = attrs, registration, institution_id)
      when is_binary(sub) and sub != "" do
    # Serialize first provisioning across sections using the existing user uniqueness namespace.
    Repo.query!(
      "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
      [
        "lti-user/#{institution_id}/#{sub}"
      ],
      log: false
    )

    with {:ok, users} <- resolve(registration, institution_id, [sub]),
         {:ok, user} <- upsert_launch_user(users[sub], attrs, registration, institution_id) do
      Repo.insert!(%__MODULE__{registration_id: registration.id, subject: sub, user_id: user.id},
        on_conflict: :nothing,
        log: false
      )

      case Repo.get_by(__MODULE__, [registration_id: registration.id, subject: sub], log: false) do
        %{user_id: id} when id == user.id -> {:ok, user}
        _ -> {:error, :ambiguous_identity}
      end
    end
  end

  def launch(_, _, _), do: {:error, :invalid_subject}

  defp upsert_launch_user(nil, attrs, registration, institution_id) do
    changes = User.noauth_changeset(%User{independent_learner: false}, attrs)

    case Repo.insert(changes,
           on_conflict: :nothing,
           conflict_target: [:sub, :lti_institution_id],
           log: false
         ) do
      {:ok, %{id: nil}} ->
        # A simultaneous roster in a different section may have provisioned this user.
        with {:ok, links} <- resolve(registration, institution_id, [attrs.sub]),
             id when is_integer(id) <- links[attrs.sub] do
          upsert_launch_user(id, attrs, registration, institution_id)
        else
          _ -> {:error, :ambiguous_identity}
        end

      result ->
        result
    end
  end

  defp upsert_launch_user(id, attrs, _registration, _institution_id) do
    Repo.get!(User, id) |> User.noauth_changeset(attrs) |> Repo.update(log: false)
  end
end
