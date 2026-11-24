defmodule Bonfire.Fasp.Client do
  @moduledoc """
  The client side: the FASPs this instance uses (`role: :client` in the stored peers).

  Every function acts for an instance admin: pass `current_user:` (it must be allowed to configure the instance) or `skip_boundary_check: true`. Without either it returns `{:error, :unauthorized}`.
  """

  import Ecto.Query, only: [from: 2]

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Admin
  alias Bonfire.Fasp.Client.RegistrationSignature
  alias Bonfire.Fasp.Peer
  alias Bonfire.Fasp.Client.Workers.RevokeWorker

  @doc "The FASPs we use, oldest first, as `{:ok, [Fasp.Peer]}`."
  def list_peers(opts \\ []) do
    with :ok <- Admin.check(opts) do
      {:ok,
       from(p in Peer, where: p.role == :client, order_by: [asc: p.inserted_at, asc: p.id])
       |> Bonfire.Fasp.repo().all()
       |> Enum.map(&Peer.to_fasp/1)}
    end
  end

  @doc """
  Registers this instance with the FASP at `host` (see `Fasp.Client.Registration.register/2` for the results).

  When the FASP wants a manual sign-up, the new pending entry replaces the older pending ones of the same FASP, so the admin has one link to follow.
  """
  def add_provider(host, opts \\ []) do
    with :ok <- Admin.check(opts) do
      case register(host) do
        {:manual_required, url} = result ->
          drop_older_pending(url)
          result

        other ->
          other
      end
    end
  end

  # the one place that registers with a FASP
  defp register(host),
    do: Fasp.Client.Registration.register(host, sign: &RegistrationSignature.sign/4)

  @doc "Sends the registration of the pending peer that `return_id` (the `return_to_server` id) names again. `{:error, :not_found}` when no pending peer of ours has that id."
  def complete_registration(return_id, opts \\ []) do
    with :ok <- Admin.check(opts) do
      case Adapter.get_peer_by_local_id(return_id) do
        %Fasp.Peer{role: :client, state: :pending_manual} = peer ->
          Fasp.Client.Registration.complete(peer, sign: &RegistrationSignature.sign/4)

        _ ->
          {:error, :not_found}
      end
    end
  end

  @doc "Schedules the revocation of our registration at a FASP (`Bonfire.Fasp.Client.Workers.RevokeWorker`)."
  def revoke(local_id, opts \\ []) do
    with :ok <- Admin.check(opts) do
      case Adapter.get_peer_by_local_id(local_id) do
        %Fasp.Peer{role: :client, state: :registered} ->
          %{"local_id" => local_id} |> RevokeWorker.new() |> Oban.insert()

        _ ->
          {:error, :not_found}
      end
    end
  end

  @doc "The capabilities a FASP offers now (`Fasp.Client.ProviderInfo.fetch/1`, a call to the FASP), as `%{\"id\" => _, \"version\" => _}` maps."
  def offered_capabilities(local_id, opts \\ []) do
    with :ok <- Admin.check(opts),
         %Fasp.Peer{role: :client, state: :registered} = peer <-
           Adapter.get_peer_by_local_id(local_id) || {:error, :not_found},
         {:ok, info} <- Fasp.Client.ProviderInfo.fetch(peer) do
      {:ok, info |> Map.get("capabilities", []) |> Enum.map(&Map.take(&1, ["id", "version"]))}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  @doc "Turns a capability of a registered FASP on or off, at the FASP first."
  def set_capability(local_id, id, version, enabled?, opts \\ []) do
    with :ok <- Admin.check(opts) do
      case Adapter.get_peer_by_local_id(local_id) do
        %Fasp.Peer{role: :client, state: :registered} = peer ->
          if enabled?,
            do: Fasp.Client.Capabilities.activate(peer, id, version),
            else: Fasp.Client.Capabilities.deactivate(peer, id, version)

        _ ->
          {:error, :not_found}
      end
    end
  end

  # the `return_to_server` id of the sign-up link names the peer just stored; older pending entries of the same FASP go
  defp drop_older_pending(url) do
    with %{"return_to_server" => return_id} <-
           url |> URI.parse() |> Map.get(:query) |> to_string() |> URI.decode_query(),
         %Peer{base_url: base_url} <- Bonfire.Fasp.repo().get_by(Peer, local_id: return_id) do
      Bonfire.Fasp.repo().delete_all(
        from(p in Peer,
          where:
            p.role == :client and p.state == :pending_manual and p.base_url == ^base_url and
              p.local_id != ^return_id
        )
      )
    end
  end
end
