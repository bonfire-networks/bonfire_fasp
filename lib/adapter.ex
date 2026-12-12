defmodule Bonfire.Fasp.Adapter do
  @moduledoc """
  The `Fasp.Adapter` of Bonfire: peers live in `bonfire_fasp_peer` (`Bonfire.Fasp.Peer`), the instance data comes from Bonfire's config.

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
  def get_peer_by_local_id(local_id) when is_binary(local_id) do
    case repo().get_by(Peer, local_id: local_id) do
      nil -> nil
      row -> Peer.to_fasp(row)
    end
  end

  def get_peer_by_local_id(_), do: nil

  @impl true
  def insert_peer(%Fasp.Peer{} = peer) do
    with {:ok, row} <- %Peer{} |> Peer.changeset(Peer.attrs(peer)) |> repo().insert() do
      Bonfire.Fasp.Client.forget_cached(row.local_id)
      {:ok, Peer.to_fasp(row)}
    end
  end

  @impl true
  def update_peer(%Fasp.Peer{local_id: local_id}, attrs) do
    with %Peer{} = row <- repo().get_by(Peer, local_id: local_id),
         {:ok, row} <- row |> Peer.changeset(Peer.attrs(attrs)) |> repo().update() do
      Bonfire.Fasp.Client.forget_cached(row.local_id)
      {:ok, Peer.to_fasp(row)}
    else
      nil -> {:error, :not_found}
      other -> other
    end
  end

  @impl true
  def base_url(:client), do: URIs.base_url() <> "/fasp/client"
  def base_url(:provider), do: URIs.base_url() <> "/fasp/provider"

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
