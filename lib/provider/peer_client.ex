defmodule Bonfire.Fasp.Provider.PeerClient do
  @moduledoc """
  A server that uses us as its FASP (our provider side): a plain mixin on the pointable `Bonfire.Data.ActivityPub.Peer`, one row for each server. See `Bonfire.Fasp.Client.PeerProvider` for the other side, which has the same fields; the same server can have a row in each.

  - `base_path` is the path of the client's registered `baseUrl`; the scheme, host and port are the Peer's `ap_base_uri`.
  - As on the other side, the `local_id` (our `serverId` for that client, the `keyid` it signs with) is the row's `id`, the AP Peer's id.
  - `capabilities` are the ones that server turned on with us (written by the activation endpoint of fasp_ex), which our provider checks before serving a capability.
  - `state` has no `:unrecognised`: that is a client-side state.

  Limits: it is only a record, it makes no call to the server. A row is replaced, not added, when the same server registers again.
  """
  use Needle.Mixin,
    otp_app: :bonfire_fasp,
    source: "bonfire_fasp_provider_peer_client"

  mixin_schema do
    field(:base_path, :string)
    field(:remote_id, :string)
    field(:remote_public_key, :binary)
    field(:capabilities, {:array, :map}, default: [])
    field(:state, Ecto.Enum, values: [pending_manual: 1, registered: 2, revoked: 4])

    timestamps(type: :utc_datetime_usec)
  end
end
