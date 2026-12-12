defmodule Bonfire.Fasp.Client do
  @moduledoc """
  The client side: the FASPs this instance uses (`role: :client` in the stored peers).

  Every function acts for an instance admin: pass `current_user:` (it must be allowed to configure the instance) or `skip_boundary_check: true`. Without either it returns `{:error, :unauthorized}`.
  """

  use Bonfire.Common.Config
  use Bonfire.Common.Settings

  import Ecto.Query, only: [from: 2, limit: 2]

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Admin
  alias Bonfire.Common.Cache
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
  The registered FASP we use that has the capability `id` enabled, as a `Fasp.Peer`, or `nil`: the first of `peers_with_capability/1`.

  Like `peers_with_capability/1` it makes no admin check.
  """
  def peer_with_capability(id) when is_binary(id) do
    cached(:lists, {:one, id, peer_order()}, fn ->
      id
      |> peers_query()
      |> limit(1)
      |> Bonfire.Fasp.repo().one()
      |> maybe_to_fasp()
    end)
  end

  @doc """
  The answer of `fun.(peer)`, a call to the FASP that returns `{:ok, value}` or an error, as `value`, or `nil` for an error. It is cached per FASP and `key` for the config key `[:bonfire_fasp, :cached_call_ttl]` (an hour by default), an error for the short time `Bonfire.Common.Cache.maybe_apply_cached/3` caches errors. The entries of a FASP are dropped whenever it is written (a capability toggled, a registration revoked), see `forget_cached/1`.

  Limitations: the FASP's own changes are not seen until the entry expires (call `forget_cached/1` to force it); an error is remembered for the short error time, so a FASP that is back is asked again only then; a FASP that fails every time is asked once per error time, not on every call. The old entries of a dropped FASP stay in memory until they expire (see `Bonfire.Common.Cache.remove_group/2`). Pass a shorter `[:bonfire_fasp, :cached_call_ttl]` if that matters.

  It makes no admin check.
  """
  def cached_capability_call(%Fasp.Peer{local_id: local_id} = peer, key, fun)
      when is_function(fun, 1) do
    case cached(local_id, key, fn -> fun.(peer) end) do
      {:ok, value} -> value
      _ -> nil
    end
  end

  @doc "Drops what is cached for the FASP with this `local_id` (`cached_capability_call/3`) and the lists of FASPs (`peers_with_capability/1`)."
  def forget_cached(local_id) do
    Cache.remove_group(local_id)
    Cache.remove_group(:lists)
  end

  defp cached(group, key, fun) do
    Cache.maybe_apply_cached(fun, [],
      cache_key: "bonfire_fasp:call:#{inspect(group)}:#{inspect(key)}",
      group: group,
      expire: Config.get([:bonfire_fasp, :cached_call_ttl], to_timeout(hour: 1))
    )
  end

  defp maybe_to_fasp(nil), do: nil
  defp maybe_to_fasp(row), do: Peer.to_fasp(row)

  @doc """
  The registered FASPs we use that have the capability `id` enabled, as `Fasp.Peer`s, or `[]`: in the admin's order (see `move_peer/3`), the FASPs it does not list after them, newest registration first. A revoked or pending FASP does not count, and a listed one that is revoked or lacks the capability is left out.

  The list is cached (`cached_capability_call/3` explains the limits), keyed by the admin's order and dropped on every write of a peer through `Bonfire.Fasp.Adapter`; a row changed any other way shows only once the entry expires or `forget_cached/1` is called.

  It makes no admin check: it is for code that decides which FASP to use (such as the ingest of a post), not for a page.
  """
  def peers_with_capability(id) when is_binary(id) do
    cached(:lists, {:all, id, peer_order()}, fn ->
      id
      |> peers_query()
      |> Bonfire.Fasp.repo().all()
      |> Enum.map(&Peer.to_fasp/1)
    end)
  end

  # the matching peers in order: the filter leaves out a listed peer that is revoked or has lost the capability
  defp peers_query(id) do
    from(p in registered_query(),
      where:
        fragment(
          "exists (select 1 from unnest(?) as c where c->>'id' = ?)",
          p.capabilities,
          ^id
        )
    )
  end

  # the registered FASPs we use, in the admin's order (the peers it lists, in it), then the rest newest first
  defp registered_query do
    order = peer_order()

    from(p in Peer,
      where: p.role == :client and p.state == :registered,
      order_by: [
        asc_nulls_last: fragment("array_position(?::text[], ?)", ^order, p.local_id),
        desc: p.inserted_at,
        desc: p.id
      ]
    )
  end

  # the local ids of the admin's order of FASPs, as strings
  defp peer_order do
    case Settings.get([:bonfire_fasp, :peer_order], [], scope: :instance) do
      list when is_list(list) -> Enum.filter(list, &is_binary/1)
      _ -> []
    end
  end

  @doc "The registered FASPs we use in the order new work follows (the admin's order, then the rest newest first), as `{:ok, [Fasp.Peer]}`."
  def ordered_peers(opts \\ []) do
    with :ok <- Admin.check(opts) do
      {:ok, registered_query() |> Bonfire.Fasp.repo().all() |> Enum.map(&Peer.to_fasp/1)}
    end
  end

  @doc """
  Moves the registered FASP `local_id` one place `:up` or `:down` in the admin's order (see `ordered_peers/1`), and saves the whole order as the instance setting `[:bonfire_fasp, :peer_order]`, a list of local ids. Moving the first up or the last down changes nothing. `{:error, :not_found}` for a FASP that is not registered.
  """
  def move_peer(local_id, direction, opts \\ []) when direction in [:up, :down] do
    with :ok <- Admin.check(opts),
         {:ok, peers} <- ordered_peers(skip_boundary_check: true) do
      ids = Enum.map(peers, & &1.local_id)

      case Enum.find_index(ids, &(&1 == local_id)) do
        nil ->
          {:error, :not_found}

        index ->
          to = if direction == :up, do: index - 1, else: index + 1

          with {:ok, _} <-
                 Settings.put_raw([:bonfire_fasp, :peer_order], move_item(ids, index, to),
                   scope: :instance,
                   skip_boundary_check: true
                 ),
               do: :ok
      end
    end
  end

  defp move_item(list, _from, to) when to < 0 or to >= length(list), do: list

  defp move_item(list, from, to) do
    {item, rest} = List.pop_at(list, from)
    List.insert_at(rest, to, item)
  end

  @doc """
  Registers this instance with the FASP at `host` (see `Fasp.Client.Registration.register/2` for the results).

  Errors, as returned by the call: `{:error, {:invalid, [%{"detail" => message}]}}` when the FASP refuses the registration with 422 and a message (rms_fasp: `"Validation failed: Base url has already been taken"` for a base URL it already holds; its production error page carries only a generic sentence), `{:error, {:invalid, []}}` when the refusal has none, `{:error, {:tls_alert, _}}` for a host entered with no scheme that serves plain http (it is tried over https: enter `http://host:port`), `{:error, :econnrefused}` when nothing listens at the address. `Bonfire.Fasp.Client.Web.Messages.error/1` turns each into text for the admin page.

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

  @doc """
  Registers this instance with the FASP at `host` and turns its capability `id` on, as `{:ok, %Fasp.Peer{}}` (`add_provider/2`, then `offered_capabilities/2` for the version, then `set_capability/5`). The one call for a script, a test or a dev setup; the admin pages call the three steps themselves.

  It reuses a registered peer of ours at the same host and port instead of registering again, and does nothing when the capability is already on.

  Limitations:
  * The version enabled is the one the FASP offers, whatever it is.
  * A FASP that wants a manual sign-up gives `{:manual_required, url}`, as `add_provider/2` does, and nothing is enabled: follow the link, then use `complete_registration/2` and `set_capability/5`.
  * A capability the FASP does not offer gives `{:error, :unknown_capability}`; the registration stays.
  * The reused peer is found by the host and port of `host` (a `host` with no scheme counts as `https`), so two FASPs on one host and port are not told apart. Use `list_peers/1` and `set_capability/5` to choose one.
  * Like the other functions, it needs `current_user:` or `skip_boundary_check: true`.
  """
  def add_provider_with_capability(host, id, opts \\ []) when is_binary(host) and is_binary(id) do
    with :ok <- Admin.check(opts),
         {:ok, %Fasp.Peer{} = peer} <- registered_peer_at(host, opts),
         {:ok, version} <- offered_version(peer, id, opts) do
      if enabled?(peer, id),
        do: {:ok, peer},
        else: set_capability(peer.local_id, id, version, true, opts)
    end
  end

  defp registered_peer_at(host, opts) do
    authority = authority(host)

    with {:ok, peers} <- list_peers(opts) do
      case Enum.find(peers, &(&1.state == :registered and authority(&1.base_url) == authority)) do
        %Fasp.Peer{} = peer -> {:ok, peer}
        nil -> add_provider(host, opts)
      end
    end
  end

  defp authority(url) do
    url = if String.contains?(url, "://"), do: url, else: "https://" <> url
    %URI{host: host, port: port} = URI.parse(url)
    {host, port}
  end

  defp offered_version(%Fasp.Peer{local_id: local_id}, id, opts) do
    with {:ok, offered} <- offered_capabilities(local_id, opts) do
      case Enum.find(offered, &(&1["id"] == id)) do
        %{"version" => version} -> {:ok, version}
        nil -> {:error, :unknown_capability}
      end
    end
  end

  defp enabled?(%Fasp.Peer{capabilities: capabilities}, id),
    do: Enum.any?(capabilities || [], &(&1["id"] == id))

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
