defmodule Bonfire.Fasp.Peer do
  @moduledoc """
  One stored registration between this instance and a remote party: the row behind a `Fasp.Peer`.

  A plain table, not a pointable: nothing links to a peer, and it needs no feed, boundary or federation. `local_id` is the identifier we generated for the peer (the `keyid` it signs with, so it is looked up on every inbound request and is unique); `remote_id` is the one the peer generated for us.

  Keys are stored as their raw bytes, `private_key` being the 32-byte Ed25519 seed (the public half is derived on load) and `remote_public_key` the 32-byte public key. `to_fasp/1` and `attrs/1` convert from and to the key tuples of a `Fasp.Peer`.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}

  schema "bonfire_fasp_peer" do
    field(:role, Ecto.Enum, values: [:server, :provider])
    field(:base_url, :string)
    field(:local_id, :string)
    field(:remote_id, :string)
    field(:private_key, :binary, redact: true)
    field(:remote_public_key, :binary)
    # the enabled capabilities, a list of `%{"id" => _, "version" => _}`
    field(:capabilities, {:array, :map}, default: [])
    field(:state, Ecto.Enum, values: [:pending_manual, :registered, :revoked])

    timestamps(type: :utc_datetime_usec)
  end

  @fields [
    :role,
    :base_url,
    :local_id,
    :remote_id,
    :private_key,
    :remote_public_key,
    :capabilities,
    :state
  ]
  @required [:role, :base_url, :local_id, :state]

  def changeset(%__MODULE__{} = row, attrs) do
    row
    |> Ecto.Changeset.cast(attrs, @fields)
    |> Ecto.Changeset.validate_required(@required)
    |> Ecto.Changeset.unique_constraint(:local_id)
  end

  @doc "The attributes of a `Fasp.Peer` (or of a map of some of its fields) as stored: key tuples become raw bytes."
  def attrs(%Fasp.Peer{} = peer), do: peer |> Map.from_struct() |> attrs()

  def attrs(attrs) when is_map(attrs) do
    attrs
    |> Map.take(@fields)
    |> Map.new(fn
      {:private_key, key} -> {:private_key, dump_private_key(key)}
      {:remote_public_key, key} -> {:remote_public_key, dump_public_key(key)}
      other -> other
    end)
  end

  @doc "The `Fasp.Peer` for a stored row: raw key bytes become the key tuples."
  def to_fasp(%__MODULE__{} = row) do
    %Fasp.Peer{
      role: row.role,
      base_url: row.base_url,
      local_id: row.local_id,
      remote_id: row.remote_id,
      private_key: load_private_key(row.private_key),
      remote_public_key: load_public_key(row.remote_public_key),
      capabilities: row.capabilities || [],
      state: row.state
    }
  end

  defp dump_private_key({:ed_pri, :ed25519, _public, private}), do: private
  defp dump_private_key(nil), do: nil

  defp dump_public_key({:ed_pub, :ed25519, public}), do: public
  defp dump_public_key(nil), do: nil

  defp load_private_key(nil), do: nil

  defp load_private_key(private) do
    {public, ^private} = :crypto.generate_key(:eddsa, :ed25519, private)
    {:ed_pri, :ed25519, public, private}
  end

  defp load_public_key(nil), do: nil
  defp load_public_key(public), do: {:ed_pub, :ed25519, public}
end
