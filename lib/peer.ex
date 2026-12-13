defmodule Bonfire.Fasp.Peer do
  @moduledoc """
  The conversions between the stored registrations and a `Fasp.Peer`, the struct fasp_ex works with. It is not a schema: a registration is a row of one of two plain mixins on the AP Peer of the server, `Bonfire.Fasp.Client.PeerProvider` (a FASP we use, role `:client`) and `Bonfire.Fasp.Provider.PeerClient` (a server using us, role `:provider`). The module of a row gives its role, there is no role column.

  - `schema_for/1` is the mixin of a role.
  - `changeset/2` is the changeset of either mixin.
  - `attrs/1` turns a `Fasp.Peer` (or a map of some of its fields) into the attributes of a row: the URL becomes its path, and the key goes to its raw bytes.
  - `to_fasp/1` turns a row into a `Fasp.Peer`: the URL is the Peer's `ap_base_uri` plus the row's `base_path`, so it loads the Peer.

  Limits: `to_fasp/1` makes a query for the Peer on every call, so call it just before using the struct, not on every row of a list that is only displayed.
  """

  import Bonfire.Common.Utils, only: [maybe_apply: 4]

  alias Bonfire.Fasp.Client.PeerProvider
  alias Bonfire.Fasp.Provider.PeerClient

  @fields [:id, :base_path, :remote_id, :remote_public_key, :capabilities, :state]
  @required [:id, :state]

  @doc "The mixin that stores the registrations of a role: `Bonfire.Fasp.Client.PeerProvider` for `:client`, `Bonfire.Fasp.Provider.PeerClient` for `:provider`."
  def schema_for(:client), do: PeerProvider
  def schema_for(:provider), do: PeerClient

  @doc "The role of a registration row (or of its mixin module): `:client` for a `PeerProvider`, `:provider` for a `PeerClient`."
  def role(%module{}), do: role(module)
  def role(PeerProvider), do: :client
  def role(PeerClient), do: :provider

  @doc "The changeset of a registration row of either mixin. `id` is the AP Peer's id, which is also the registration's `local_id`; the one row per Peer is checked by the database, and comes back as an error on `:id`."
  def changeset(%module{} = row, attrs) do
    source = module.__schema__(:source)

    row
    |> Ecto.Changeset.cast(attrs, @fields, empty_values: [])
    |> Ecto.Changeset.validate_required(@required)
    |> Ecto.Changeset.unique_constraint(:id, name: :"#{source}_pkey")
    |> Ecto.Changeset.assoc_constraint(:pointer)
  end

  @doc """
  The attributes of a row for a `Fasp.Peer` (or for a map of some of its fields): the `base_url` becomes its `base_path`, the `remote_public_key` tuple becomes raw bytes, and the fields that are not stored (the role, our private key) are left out. The `id` of the AP Peer is not in a `Fasp.Peer`: the caller adds it.
  """
  def attrs(%Fasp.Peer{} = peer), do: peer |> Map.from_struct() |> attrs()

  def attrs(attrs) when is_map(attrs) do
    attrs
    |> Map.take([:base_url | @fields])
    |> Enum.flat_map(fn
      {:base_url, url} -> [{:base_path, base_path(url)}]
      {:remote_public_key, key} -> [{:remote_public_key, dump_public_key(key)}]
      other -> [other]
    end)
    |> Map.new()
  end

  @doc "The path of a URL (`\"/fasp\"` for `\"https://fasp.example.com/fasp\"`, `\"\"` when it has none): what a row stores of a FASP's base URL."
  def base_path(url) when is_binary(url), do: URI.parse(url).path || ""

  @doc """
  The `Fasp.Peer` for a stored row of either mixin: the role comes from the row's module, the `base_url` is the AP Peer's `ap_base_uri` plus the row's `base_path` (`nil` if the Peer can't be found), and the raw public key becomes its tuple.
  """
  def to_fasp(%module{} = row) do
    base_url = base_url(row)

    %Fasp.Peer{
      role: role(module),
      base_url: base_url,
      local_id: local_id(row),
      remote_id: row.remote_id,
      private_key: private_key(),
      remote_public_key: remote_public_key(row, base_url),
      capabilities: row.capabilities || [],
      state: row.state
    }
  end

  @doc """
  Our key in every registration, as a `Fasp.Keys` tuple (`{:ed_pri, :ed25519, public, private}`): the Ed25519 key `ActivityPub.Safety.Keys.ed25519_keypair/1` derives from the service actor's RSA key, which is also the assertion key of that actor's published multikeys and the key of its integrity proofs. It is not stored anywhere, and it is the same for every registration, of both sides.

  Limits: one key for both uses, so a leak affects both; it follows the RSA key, so when that is replaced the key changes, every FASP still holds the old public key and answers 401 to our calls, and those registrations show as not recognised until registered again (nothing is automatic). It is derived on each call (an HKDF and one key generation), not cached; `nil` when the service actor has no usable key.
  """
  def private_key do
    with {:ok, actor} <- ActivityPub.Utils.service_actor(),
         {:ok, {public, private}} <- ActivityPub.Safety.Keys.ed25519_keypair(actor) do
      {:ed_pri, :ed25519, public, private}
    else
      _ -> nil
    end
  end

  @doc "The registration row of that `role` whose `local_id` is the given id, or `nil`. The id is the AP Peer's id, so it is read by primary key; a value that is not an id of that form (or not a string) gives `nil`."
  def get(local_id, role) when is_binary(local_id) and byte_size(local_id) == 26 do
    with {:ok, id} when is_binary(id) <- Needle.UID.cast(local_id) do
      Bonfire.Common.Config.repo().get(schema_for(role), id)
    else
      _ -> nil
    end
  end

  def get(_, _), do: nil

  @doc "The `local_id` (the `keyid` the other side signs with) of a registration row: the AP Peer's id, which is the row's `id`. The one place that reads it from a row."
  def local_id(%{id: id}), do: id

  @doc """
  The AP Peer of the server at `base_url` (`Bonfire.Federate.ActivityPub.Instances.get_or_create/1`: one Peer for each scheme, host and port, made if it is new), as `{:ok, peer}`, or an error tuple: for a URL on this instance's own host, or when bonfire_federate_activitypub is not available. A mutation, so it is for registering, never for a read.
  """
  def ap_peer(base_url) when is_binary(base_url) do
    case maybe_apply(Bonfire.Federate.ActivityPub.Instances, :get_or_create, [base_url],
           fallback_return: nil
         ) do
      {:ok, %{id: _} = peer} -> {:ok, peer}
      {:error, _} = error -> error
      other -> {:error, other || :no_peer}
    end
  end

  @doc "The base URL of the server a registration row is with: the AP Peer's `ap_base_uri` plus the row's `base_path`, or `nil` when the Peer can't be found. It loads the Peer on each call (not cached); `to_fasp/1` calls it too, so call it only when the URL is needed (eg. to show the host)."
  def base_url(%{id: id, base_path: path}) do
    case maybe_apply(Bonfire.Federate.ActivityPub.Instances, :get_by_id, [id],
           fallback_return: nil
         ) do
      {:ok, %{ap_base_uri: uri}} -> uri <> (path || "")
      _ -> nil
    end
  end

  # the key kept on the row, or else the one the server's instance actor publishes (see `Bonfire.Fasp.ActorKey`)
  defp remote_public_key(%{remote_public_key: nil}, base_url) when is_binary(base_url),
    do: base_url |> Bonfire.Fasp.ActorKey.read() |> load_public_key()

  defp remote_public_key(%{remote_public_key: key}, _base_url), do: load_public_key(key)

  @doc """
  The attributes of a row (see `attrs/1`) without the `remote_public_key` when the instance actor of the server at `base_url` publishes that same key (`Bonfire.Fasp.ActorKey.published?/2`): the row then follows the actor (`to_fasp/1` reads the key from it). Attributes with no key, or a key the actor does not publish, are returned as they are.

  Limits: it is decided once, when the row is written; a row that kept its key does not start following an actor that publishes it later (register again). A row that follows the actor has no key at all while the actor is not known or not held: its signed calls then fail to verify, as for any peer with no key.
  """
  def follow_actor_key(%{remote_public_key: raw} = attrs, base_url) when is_binary(raw) do
    if Bonfire.Fasp.ActorKey.published?(base_url, raw),
      do: %{attrs | remote_public_key: nil},
      else: attrs
  end

  def follow_actor_key(attrs, _base_url), do: attrs

  defp dump_public_key({:ed_pub, :ed25519, public}), do: public
  defp dump_public_key(nil), do: nil

  defp load_public_key(nil), do: nil
  defp load_public_key(public), do: {:ed_pub, :ed25519, public}
end
