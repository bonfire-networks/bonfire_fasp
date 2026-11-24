defmodule Bonfire.Fasp.Adapter do
  @moduledoc """
  The `Fasp.Adapter` of Bonfire: peers live in `bonfire_fasp_peer` (`Bonfire.Fasp.Peer`), the instance data comes from Bonfire's config.

  Set by `config :fasp_ex, adapter: Bonfire.Fasp.Adapter`. Who may register with us as their FASP is the instance setting `[:bonfire_fasp, :provider_registration]` (default `:allowlist` from the config): `:allowlist` accepts a server whose `baseUrl` host is in the instance-wide allow-list (the archipelago), `:open` anyone, `:closed` nobody. Anything else counts as `:closed`. Without a `baseUrl` (as for `host-meta.json`) `:allowlist` is `:closed`, which does not stop the base URL link from being advertised.
  """
  @behaviour Fasp.Adapter

  use Bonfire.Common.Config
  import Bonfire.Common.Config, only: [repo: 0]

  use Bonfire.Common.Settings

  alias Bonfire.Common.Types
  alias Bonfire.Common.URIs
  alias Bonfire.Common.Utils
  alias Bonfire.Fasp.Peer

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
      {:ok, Peer.to_fasp(row)}
    end
  end

  @impl true
  def update_peer(%Fasp.Peer{local_id: local_id}, attrs) do
    with %Peer{} = row <- repo().get_by(Peer, local_id: local_id),
         {:ok, row} <- row |> Peer.changeset(Peer.attrs(attrs)) |> repo().update() do
      {:ok, Peer.to_fasp(row)}
    else
      nil -> {:error, :not_found}
      other -> other
    end
  end

  @impl true
  def base_url(:server), do: URIs.base_url() <> "/fasp/server"
  def base_url(:provider), do: URIs.base_url() <> "/fasp/provider"

  @impl true
  def provider_info do
    base_url = URIs.base_url()

    %{
      "name" =>
        Config.get([:ui, :theme, :instance_name], nil) || Bonfire.Application.name_and_flavour(),
      "privacyPolicy" => [%{"url" => base_url <> "/privacy", "language" => "en"}],
      "capabilities" => []
    }
    |> maybe_put(
      "contactEmail",
      Config.get([:ui, :theme, :instance_welcome, :invite_contact_email], nil)
    )
  end

  @impl true
  def registration_policy(params) do
    case provider_registration() do
      :open -> :open
      :allowlist -> if allowlisted?(params["baseUrl"]), do: :open, else: :closed
      _ -> :closed
    end
  end

  # the instance setting, `:allowlist` unless an admin chose otherwise; it may come back from the database as a string
  defp provider_registration do
    case Settings.get([:bonfire_fasp, :provider_registration], :allowlist, scope: :instance) do
      mode when is_atom(mode) -> mode
      mode when is_binary(mode) -> Types.maybe_to_atom(mode)
      _ -> :closed
    end
  end

  # whether the host of the registering server is in the instance-wide allow-list (the archipelago)
  defp allowlisted?(base_url) when is_binary(base_url) do
    Utils.maybe_apply(
      Bonfire.Federate.ActivityPub.Instances,
      :instance_allowlisted?,
      [base_url, []], fallback_return: false) == true
  end

  defp allowlisted?(_), do: false

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, _key, ""), do: map
  defp maybe_put(map, key, value), do: Map.put(map, key, value)
end
