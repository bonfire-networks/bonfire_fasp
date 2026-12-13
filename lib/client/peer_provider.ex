defmodule Bonfire.Fasp.Client.PeerProvider do
  @moduledoc """
  A FASP we use (our client side): a plain mixin on the pointable `Bonfire.Data.ActivityPub.Peer`, so there is one row for each server. `id` is the AP Peer's id and the only key, which means that instance blocks and boundaries on that Peer are on its FASP too, and the same server can also be a `Bonfire.Fasp.Provider.PeerClient` (a server that uses us), as each side is a separate handshake with its own key ids.

  - `base_path` is the path of the FASP's base URL (rms_fasp's is `/fasp`). The scheme, host and port are the Peer's `ap_base_uri`, so building the URL loads the Peer: `Bonfire.Fasp.Peer.to_fasp/1` does it.
  - There is no `local_id` column: the `local_id` of a registration (the `keyid` the FASP signs its calls to us with, the `faspId` we registered with) is the row's `id`, the AP Peer's id. `remote_id` is the id the FASP gave us.
  - `remote_public_key` is the FASP's raw 32-byte Ed25519 public key, or `nil` when it is read from the FASP's actor (see `Bonfire.Fasp.Peer.to_fasp/1`). Our own key is not stored (it is derived).
  - `capabilities` are the ones we turned on with that FASP, a list of `%{"id" => _, "version" => _}`.
  - `state` is stored as a number. `:unrecognised`: the FASP answered 401 to a signed call, it has no record of this instance (eg. it lost our registration).

  Limits: it is only a record, it makes no call to the FASP; use `Bonfire.Fasp.Client` to act for an admin. A row is replaced, not added, when the same server registers again.
  """
  use Needle.Mixin,
    otp_app: :bonfire_fasp,
    source: "bonfire_fasp_client_peer_provider"

  mixin_schema do
    field(:base_path, :string)
    field(:remote_id, :string)
    field(:remote_public_key, :binary)
    field(:capabilities, {:array, :map}, default: [])

    field(:state, Ecto.Enum,
      values: [pending_manual: 1, registered: 2, unrecognised: 3, revoked: 4]
    )

    timestamps(type: :utc_datetime_usec)
  end
end
