defmodule Bonfire.Fasp.Client do
  @moduledoc """
  The client side: the FASPs this instance uses (`role: :client` in the stored peers).

  Every function acts for an instance admin: pass `current_user:` (it must be allowed to configure the instance) or `skip_boundary_check: true`. Without either it returns `{:error, :unauthorized}`.

  The FASPs are given as stored rows (`Bonfire.Fasp.Client.PeerProvider`, see `list_peers/1`).

  Our key in every registration is derived from the RSA key of the service actor (`Bonfire.Fasp.Peer.private_key/0`). If that RSA key is replaced, every FASP still holds the old public key and answers 401: each shows as `:unrecognised` after its next call, and nothing registers again by itself. The admin revokes it and adds it again.
  """

  use Bonfire.Common.Config
  use Bonfire.Common.Settings

  import Ecto.Query, only: [from: 2, limit: 2]

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Admin
  alias Bonfire.Common.Cache
  alias Bonfire.Fasp.Client.PeerProvider
  alias Bonfire.Fasp.Client.RegistrationSignature
  alias Bonfire.Fasp.Peer
  alias Bonfire.Fasp.Client.Workers.RevokeWorker

  @doc """
  The FASPs we use, oldest first, as `{:ok, [Bonfire.Fasp.Client.PeerProvider]}`: the stored rows, whose `id` is the AP Peer's id (the `local_id` of the registration). Their `base_url` is not stored: `Bonfire.Fasp.Peer.base_url/1` builds it. `Bonfire.Fasp.Peer.to_fasp/1` makes the `Fasp.Peer` that fasp_ex wants, only when a call to the FASP is made.
  """
  def list_peers(opts \\ []) do
    with :ok <- Admin.check(opts) do
      {:ok,
       from(p in PeerProvider, order_by: [asc: p.inserted_at])
       |> Bonfire.Fasp.repo().all()}
    end
  end

  @doc """
  The registered FASP we use that has the capability `id` enabled, as a `Bonfire.Fasp.Client.PeerProvider` row, or `nil`: the first of `peers_with_capability/1`.

  Like `peers_with_capability/1` it makes no admin check.
  """
  def peer_with_capability(id) when is_binary(id) do
    cached(:lists, {:one, id, peer_order()}, fn ->
      id
      |> peers_query()
      |> limit(1)
      |> Bonfire.Fasp.repo().one()
    end)
  end

  @doc """
  The answer of `fun.(peer)`, a call to the FASP that returns `{:ok, value}` or an error, as `value`, or `nil` for an error. `peer` is the stored `Bonfire.Fasp.Client.PeerProvider` row (as `list_peers/1` and `peers_with_capability/1` give them): `fun` gets the `Fasp.Peer` made from it with `Bonfire.Fasp.Peer.to_fasp/1`, and only when the call is made, not when the answer is cached. It is cached per FASP and `key` for the config key `[:bonfire_fasp, :cached_call_ttl]` (an hour by default), an error for the short time `Bonfire.Common.Cache.maybe_apply_cached/3` caches errors. The entries of a FASP are dropped whenever it is written (a capability toggled, a registration revoked), see `forget_cached/1`.

  An error of `{:error, {:unsigned_response, 401}}` (the FASP has no record of us) also marks the FASP with `mark_unrecognised/1`, which drops its cache entries, so that 401 is not kept. A `fun` that returns that error in another shape (eg. wrapped) is not seen as a 401.

  Limitations: the FASP's own changes are not seen until the entry expires (call `forget_cached/1` to force it); an error is remembered for the short error time, so a FASP that is back is asked again only then; a FASP that fails every time is asked once per error time, not on every call. The old entries of a dropped FASP stay in memory until they expire (see `Bonfire.Common.Cache.remove_group/2`). Pass a shorter `[:bonfire_fasp, :cached_call_ttl]` if that matters.

  It makes no admin check.
  """
  def cached_capability_call(%PeerProvider{id: id} = row, key, fun)
      when is_function(fun, 1) do
    case cached(id, key, fn -> fun.(Peer.to_fasp(row)) end) do
      {:ok, value} ->
        value

      {:error, {:unsigned_response, 401}} ->
        mark_unrecognised(row)
        nil

      _ ->
        nil
    end
  end

  @doc """
  Marks the registered FASP as one that does not know this instance (state `:unrecognised`), after it answered 401 to a signed call: it has no record of us, eg. it lost our registration. A marked FASP is no longer one of `peers_with_capability/1`, `add_provider_with_capability/3` registers again instead of reusing it, and what is cached for it is dropped.

  Limitations: only a `:registered` peer is changed, others are left as they are; it makes no admin check (it records what the FASP said, it does not act for an admin); it does not tell the FASP, a FASP that kept the old registration is not asked to revoke it; the mark is not undone, registering again makes a new peer.
  """
  def mark_unrecognised(%PeerProvider{id: id}) do
    case Adapter.get_peer_by_local_id(id, :client) do
      %Fasp.Peer{state: :registered} = peer -> Adapter.update_peer(peer, %{state: :unrecognised})
      _ -> :ok
    end
  end

  @doc "Whether the FASP is marked as one that does not know this instance (`mark_unrecognised/1`), read from the stored peer, not from the row given."
  def unrecognised?(%PeerProvider{id: id}),
    do: match?(%Fasp.Peer{state: :unrecognised}, Adapter.get_peer_by_local_id(id, :client))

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

  @doc """
  The registered FASPs we use that have the capability `id` enabled, as `Bonfire.Fasp.Client.PeerProvider` rows (see `list_peers/1`), or `[]`: in the admin's order (see `move_peer/3`), the FASPs it does not list after them, newest registration first. A revoked or pending FASP does not count, and a listed one that is revoked or lacks the capability is left out.

  The list is cached (`cached_capability_call/3` explains the limits), keyed by the admin's order and dropped on every write of a peer through `Bonfire.Fasp.Adapter`; a row changed any other way shows only once the entry expires or `forget_cached/1` is called.

  It makes no admin check: it is for code that decides which FASP to use (such as the ingest of a post), not for a page.
  """
  def peers_with_capability(id) when is_binary(id) do
    cached(:lists, {:all, id, peer_order()}, fn ->
      id
      |> peers_query()
      |> Bonfire.Fasp.repo().all()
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
    # the ids are stored as UUIDs
    order =
      for id <- peer_order(), {:ok, raw} = Needle.UID.dump(id), do: Ecto.UUID.cast!(raw)

    from(p in PeerProvider,
      where: p.state == :registered,
      order_by: [
        asc_nulls_last:
          fragment("array_position(?::uuid[], ?)", type(^order, {:array, Ecto.UUID}), p.id),
        desc: p.inserted_at
      ]
    )
  end

  # the local ids of the admin's order of FASPs, as strings
  defp peer_order do
    case Settings.get([:bonfire_fasp, :peer_order], [], scope: :instance) do
      list when is_list(list) -> Enum.filter(list, &Bonfire.Common.Types.is_uid?/1)
      _ -> []
    end
  end

  @doc "The registered FASPs we use in the order new work follows (the admin's order, then the rest newest first), as `{:ok, [Bonfire.Fasp.Client.PeerProvider]}` (see `list_peers/1`)."
  def ordered_peers(opts \\ []) do
    with :ok <- Admin.check(opts) do
      {:ok, registered_query() |> Bonfire.Fasp.repo().all()}
    end
  end

  @doc """
  Moves the registered FASP `local_id` one place `:up` or `:down` in the admin's order (see `ordered_peers/1`), and saves the whole order as the instance setting `[:bonfire_fasp, :peer_order]`, a list of local ids. Moving the first up or the last down changes nothing. `{:error, :not_found}` for a FASP that is not registered.
  """
  def move_peer(local_id, direction, opts \\ []) when direction in [:up, :down] do
    with :ok <- Admin.check(opts),
         {:ok, peers} <- ordered_peers(skip_boundary_check: true) do
      ids = Enum.map(peers, & &1.id)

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

  When the FASP wants a manual sign-up, the new pending entry replaces the entry of the same FASP (one row for each server, see `Bonfire.Fasp.Adapter.insert_peer/1`), so the admin has one link to follow.
  """
  def add_provider(host, opts \\ []) do
    with :ok <- Admin.check(opts) do
      register(host)
    end
  end

  # the one place that registers with a FASP: the id we register with is the id of the AP Peer of the host the FASP's host-meta names (so it is the `local_id` of the stored peer, see `Bonfire.Fasp.Adapter.insert_peer/1`)
  defp register(host) do
    with {:ok, %{base_url: base_url}} <- Fasp.Client.HostMeta.fetch(host),
         {:ok, %{id: id}} <- Peer.ap_peer(base_url) do
      Fasp.Client.Registration.register(host, sign: &RegistrationSignature.sign/4, local_id: id)
    end
  end

  @doc "Sends the registration of the pending peer that `return_id` (the id the sign-up link carries) names again. `{:error, :not_found}` when no pending peer of ours has that id."
  def complete_registration(return_id, opts \\ []) do
    with :ok <- Admin.check(opts) do
      case Adapter.get_peer_by_local_id(return_id, :client) do
        %Fasp.Peer{role: :client, state: :pending_manual} = peer ->
          Fasp.Client.Registration.complete(peer, sign: &RegistrationSignature.sign/4)

        _ ->
          {:error, :not_found}
      end
    end
  end

  @doc "Schedules the revocation of our registration at a FASP (`Bonfire.Fasp.Client.Workers.RevokeWorker`). It takes a `:registered` FASP, and an `:unrecognised` one (it answered 401, so the call to it is likely to fail too: the revocation is stored on our side after the last attempt anyway). Any other state gives `{:error, :not_found}`."
  def revoke(local_id, opts \\ []) do
    with :ok <- Admin.check(opts) do
      case Adapter.get_peer_by_local_id(local_id, :client) do
        %Fasp.Peer{role: :client, state: state} when state in [:registered, :unrecognised] ->
          %{"local_id" => local_id} |> RevokeWorker.new() |> Oban.insert()

        _ ->
          {:error, :not_found}
      end
    end
  end

  @doc "The capabilities a FASP offers now (`Fasp.Client.ProviderInfo.fetch/1`, a call to the FASP) and the rest of what it says about itself, as `{:ok, capabilities, info}`: the capabilities are `%{\"id\" => _, \"version\" => _}` maps, `info` has the keys of the provider info that were sent among `\"name\"`, `\"privacyPolicy\"`, `\"signInUrl\"`, `\"contactEmail\"` and `\"fediverseAccount\"`, as sent (not checked, so show them escaped and only link `http` and `https` URLs). When the FASP answers 401 (`{:error, {:unsigned_response, 401}}`) it has no record of us: the peer is marked with `mark_unrecognised/1` and the error is returned. Only a `:registered` peer is asked; any other gives `{:error, :not_found}`."
  def offered_capabilities(local_id, opts \\ []) do
    with :ok <- Admin.check(opts),
         %Fasp.Peer{role: :client, state: :registered} = peer <-
           Adapter.get_peer_by_local_id(local_id, :client) || {:error, :not_found},
         {:ok, info} <- Fasp.Client.ProviderInfo.fetch(peer) do
      {:ok, info |> Map.get("capabilities", []) |> Enum.map(&Map.take(&1, ["id", "version"])),
       Map.take(info, ["name", "privacyPolicy", "signInUrl", "contactEmail", "fediverseAccount"])}
    else
      {:error, {:unsigned_response, 401}} = error ->
        mark_unrecognised(%PeerProvider{id: local_id})
        error

      {:error, _} = error ->
        error

      _ ->
        {:error, :not_found}
    end
  end

  @doc """
  What the capability `id` of a registered FASP offers, as `{:ok, [{key, [string]}]}` (`Fasp.Client.Capabilities.details/2`: for `rms` the content types, representations and CSP hosts of its features), asked before the capability is enabled. Only a `:registered` FASP is asked; any other, or an unknown `local_id`, gives `{:error, :not_found}`.

  It is cached per FASP and capability (`cached_capability_call/3` explains the limits), as a second entry for the endpoint `Bonfire.Files.Fasp` caches under `:features`: one more signed request per FASP per hour. Any failure gives `{:error, :unavailable}`, the reason is not kept, and a capability with no module in `config :fasp_ex, capabilities: %{}` always gives it.

  A provider may refuse the request until the capability is enabled, so its 401 is an error here, and does not mark the FASP as unrecognised: the provider info of the same click (`offered_capabilities/2`) is what detects a lost registration.
  """
  def capability_details(local_id, id, opts \\ []) when is_binary(id) do
    with :ok <- Admin.check(opts) do
      case Peer.get(local_id, :client) do
        %PeerProvider{state: :registered} = row ->
          case cached_capability_call(row, {:details, id}, &capability_details_call(&1, id)) do
            nil -> {:error, :unavailable}
            details -> {:ok, details}
          end

        _ ->
          {:error, :not_found}
      end
    end
  end

  # a 401 in this shape is not seen by `cached_capability_call/3` as a lost registration
  defp capability_details_call(peer, id) do
    case Fasp.Client.Capabilities.details(peer, id) do
      {:error, {:unsigned_response, 401}} -> {:error, {:refused, 401}}
      other -> other
    end
  end

  @doc "Turns a capability of a registered FASP on or off, at the FASP first."
  def set_capability(local_id, id, version, enabled?, opts \\ []) do
    with :ok <- Admin.check(opts) do
      case Adapter.get_peer_by_local_id(local_id, :client) do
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

  It reuses a registered peer of ours at the same host and port instead of registering again, and does nothing when the capability is already on. A peer that answers 401 to the `provider_info` call (the FASP lost our registration) is marked with `mark_unrecognised/1` and not reused: the instance registers again, and the new peer is the one returned. A peer already marked is never reused.

  Limitations:
  * The version enabled is the one the FASP offers, whatever it is.
  * A FASP that wants a manual sign-up gives `{:manual_required, url}`, as `add_provider/2` does, and nothing is enabled: follow the link, then use `complete_registration/2` and `set_capability/5`.
  * A capability the FASP does not offer gives `{:error, :unknown_capability}`; the registration stays.
  * The reused peer is found by the host and port of `host` (a `host` with no scheme counts as `https`), so two FASPs on one host and port are not told apart. Use `list_peers/1` and `set_capability/5` to choose one.
  * Like the other functions, it needs `current_user:` or `skip_boundary_check: true`.
  """
  def add_provider_with_capability(host, id, opts \\ []) when is_binary(host) and is_binary(id) do
    with :ok <- Admin.check(opts),
         {:ok, %Fasp.Peer{} = peer, offered} <- registered_peer_at(host, opts),
         {:ok, version} <- offered_version(offered, id) do
      if enabled?(peer, id),
        do: {:ok, peer},
        else: set_capability(peer.local_id, id, version, true, opts)
    end
  end

  # the registered peer at the host with what it offers, or a new registration when there is none or it answers 401
  defp registered_peer_at(host, opts) do
    authority = authority(host)

    with {:ok, peers} <- list_peers(opts) do
      case Enum.find(
             peers,
             &(&1.state == :registered and authority(Peer.base_url(&1)) == authority)
           ) do
        %PeerProvider{} = row ->
          case offered_capabilities(row.id, opts) do
            {:ok, offered, _info} -> {:ok, Peer.to_fasp(row), offered}
            {:error, {:unsigned_response, 401}} -> register_and_offer(host, opts)
            other -> other
          end

        nil ->
          register_and_offer(host, opts)
      end
    end
  end

  defp register_and_offer(host, opts) do
    with {:ok, %Fasp.Peer{} = peer} <- add_provider(host, opts),
         {:ok, offered, _info} <- offered_capabilities(peer.local_id, opts) do
      {:ok, peer, offered}
    end
  end

  defp authority(url) do
    url = if String.contains?(url, "://"), do: url, else: "https://" <> url
    %URI{host: host, port: port} = URI.parse(url)
    {host, port}
  end

  defp offered_version(offered, id) do
    case Enum.find(offered, &(&1["id"] == id)) do
      %{"version" => version} -> {:ok, version}
      nil -> {:error, :unknown_capability}
    end
  end

  defp enabled?(%Fasp.Peer{capabilities: capabilities}, id),
    do: Enum.any?(capabilities || [], &(&1["id"] == id))

  # TODO: not needed since a registration replaces the row of the same server (`Bonfire.Fasp.Adapter.insert_peer/1`), so there is only one pending entry for a FASP. Remove once that is confirmed in use.
  # the `return_id` of the sign-up link names the peer just stored; older pending entries of the same FASP go
  # defp drop_older_pending(url) do
  #   with %{"return_id" => return_id} <-
  #          url |> URI.parse() |> Map.get(:query) |> to_string() |> URI.decode_query(),
  #        %Peer{base_url: base_url} <- Bonfire.Fasp.repo().get_by(Peer, local_id: return_id) do
  #     Bonfire.Fasp.repo().delete_all(
  #       from(p in Peer,
  #         where:
  #           p.role == :client and p.state == :pending_manual and p.base_url == ^base_url and
  #             p.local_id != ^return_id
  #       )
  #     )
  #   end
  # end
end
