defmodule Bonfire.Fasp.Adapter do
  @moduledoc """
  The `Fasp.Adapter` of Bonfire: registrations live in two mixins on the AP Peer of the server (`Bonfire.Fasp.Client.PeerProvider` for the FASPs we use, `Bonfire.Fasp.Provider.PeerClient` for the servers using us; `Bonfire.Fasp.Peer` converts them to the `Fasp.Peer` struct), the instance data comes from Bonfire's config.

  Set by `config :fasp_ex, adapter: Bonfire.Fasp.Adapter`. Who may register with us as their FASP is the instance setting `[:bonfire_fasp, :provider_registration]` (default `:closed` from the config, and only consulted while the provider is on): `:allowlist` accepts a server whose `baseUrl` host is in the instance-wide allow-list (the archipelago) and whose request carries an ActivityPub HTTP signature by an actor of that host (`Bonfire.Fasp.Provider.RegistrationSignature`), `:open` anyone (signed or not), `:closed` nobody. Anything else counts as `:closed`. Without a `baseUrl` (as for `host-meta.json`) `:allowlist` is `:closed`, which does not stop the base URL link from being advertised.
  """
  @behaviour Fasp.Adapter

  use Bonfire.Common.Config
  import Bonfire.Common.Config, only: [repo: 0]

  alias Bonfire.Common.URIs
  alias Bonfire.Common.Utils
  alias Bonfire.Fasp.DebugCallback
  alias Bonfire.Fasp.Peer
  alias Bonfire.Fasp.Provider.Registrations
  alias Bonfire.Fasp.Provider.RegistrationSignature

  @impl true
  def get_peer_by_local_id(local_id, role) do
    case Peer.get(local_id, role) do
      nil -> nil
      row -> Peer.to_fasp(row)
    end
  end

  @doc """
  Stores a registration for the server at the peer's `base_url`: the row of the side the role names, whose id is the id of the AP Peer of that host (made when it is new), which is also the `local_id` of the stored peer. The `local_id` of the struct given is not used, the stored peer has the Peer's id.

  Registering again at the same host and side replaces the row (same id, new keys, state and capabilities, new insert time): one row for each server and side. A pending sign-up that replaces a working registration breaks it until the admin completes it. `{:error, _}` for a URL on this instance's own host, or one that has no host.
  """
  @impl true
  def insert_peer(%Fasp.Peer{role: role, base_url: base_url} = peer) do
    with {:ok, %{id: id}} <- Peer.ap_peer(base_url),
         {:ok, row} <-
           Peer.schema_for(role)
           |> struct()
           |> Peer.changeset(
             peer
             |> Peer.attrs()
             |> Peer.follow_actor_key(base_url)
             |> Map.put(:id, id)
           )
           |> repo().insert(
             on_conflict:
               {:replace,
                [
                  :base_path,
                  :remote_id,
                  :remote_public_key,
                  :capabilities,
                  :state,
                  :inserted_at,
                  :updated_at
                ]},
             conflict_target: :id,
             returning: true
           ) do
      Bonfire.Fasp.Client.forget_cached(Peer.local_id(row))
      {:ok, Peer.to_fasp(row)}
    end
  end

  @impl true
  def update_peer(%Fasp.Peer{role: role, local_id: local_id}, attrs) do
    with %{} = row <- Peer.get(local_id, role),
         {:ok, row} <- row |> Peer.changeset(Peer.attrs(attrs)) |> repo().update() do
      Bonfire.Fasp.Client.forget_cached(Peer.local_id(row))
      {:ok, Peer.to_fasp(row)}
    else
      nil -> {:error, :not_found}
      other -> other
    end
  end

  @doc "Our key for a registration: the derived key of the service actor, see `Bonfire.Fasp.Peer.private_key/0`."
  @impl true
  def private_key, do: Peer.private_key()

  @doc """
  Our base URL for the role (`/fasp/client` or `/fasp/provider` on this instance's base URL).

  The config key `[:bonfire_fasp, :base_urls]`, a map of role to URL, overrides it for a role. It is for tests that make this instance register with itself: a FASP on this instance's own host is refused (see `insert_peer/1`), so the pretend FASP and the pretend client get other hosts. Leave it unset in production.
  """
  @impl true
  def base_url(role) when role in [:client, :provider] do
    case Config.get([:bonfire_fasp, :base_urls], %{}) do
      %{^role => url} when is_binary(url) -> url
      _ -> URIs.base_url() <> "/fasp/#{role}"
    end
  end

  @impl true
  def provider_info do
    base_url = URIs.base_url()

    %{
      "name" =>
        Config.get([:ui, :theme, :instance_name], nil) ||
          Bonfire.Common.Utils.maybe_apply(Bonfire.Application, :name_and_flavour, [],
            fallback_return: nil
          ),
      "privacyPolicy" => [%{"url" => base_url <> "/privacy", "language" => "en"}],
      "capabilities" => capabilities()
    }
    |> maybe_put(
      "contactEmail",
      Config.get([:ui, :theme, :instance_welcome, :invite_contact_email], nil)
    )
  end

  # the debug `callback` capability, while the config enables it
  defp capabilities do
    if DebugCallback.offered?(), do: [DebugCallback.capability()], else: []
  end

  @impl true
  def registration_policy(params, conn) do
    case Registrations.registration_mode() do
      :open -> :open
      :allowlist -> if proven_allowlisted?(params["baseUrl"], conn), do: :open, else: :closed
      _ -> :closed
    end
  end

  # the `baseUrl` is the registering server's own claim, so the allow-list needs proof of it: an ActivityPub HTTP signature by an actor of that same host
  defp proven_allowlisted?(base_url, conn) when is_binary(base_url) do
    allowlisted?(base_url) and RegistrationSignature.signed_by?(conn, base_url)
  end

  defp proven_allowlisted?(_, _), do: false

  # whether the host of the registering server is in the instance-wide allow-list (the archipelago)
  defp allowlisted?(base_url) when is_binary(base_url) do
    Utils.maybe_apply(
      Bonfire.Federate.ActivityPub.Instances,
      :instance_allowlisted?,
      [base_url, []],
      fallback_return: false
    ) == true
  end

  defp allowlisted?(_), do: false

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
