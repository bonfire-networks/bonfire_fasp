defmodule Bonfire.Fasp.ActorKey do
  @moduledoc """
  The public keys a server publishes in its own instance actor, as far as we already hold them. A FASP (or a client of ours) that has an actor may publish the Ed25519 key it signs FASP calls with as a `Multikey` there, so a registration need not store a copy of it that could go stale: `Bonfire.Fasp.Peer` stores no key when the actor publishes the registered one, and reads it from the actor instead.

  The actor of a host is the one `ActivityPub.Instances.Instance.get_service_actor_uri/1` knows (found through WebFinger or nodeinfo when the host was first contacted). Only the copy we already hold is read (`ActivityPub.Actor.get_cached/1`), never a request to the host.

  Limits:
  - Only keys listed in `authentication` or `assertionMethod` of that actor, controlled by it, of type `Multikey` and Ed25519, count. A key of another type is ignored.
  - Without a known actor, or one we do not hold, the answer is `[]` and the registered key is the one used.
  - If the actor lists several Ed25519 keys, `read/1` gives the first, so a row that follows the actor uses it, whichever key the FASP signs with. Such a FASP is not told apart by this module: store the key on the row (register while the actor lists only that key) if that matters.
  - Keys are not checked for revocation or expiry (`ActivityPub.Safety.IntegrityProofs.Resolver.resolve/2` does, for the signature checks of activity_pub itself).
  """

  alias ActivityPub.Safety.IntegrityProofs.Resolver
  alias ActivityPub.Safety.Multibase

  @doc "The raw Ed25519 public keys of the instance actor of the server at `base_url`, from the copy we hold, or `[]` (see the module doc for the limits)."
  def published(base_url) when is_binary(base_url) do
    with authority when is_binary(authority) <- ActivityPub.Utils.authority(base_url),
         uri when is_binary(uri) <-
           ActivityPub.Instances.Instance.get_service_actor_uri(authority),
         {:ok, %{data: %{"id" => id} = data}} <- ActivityPub.Actor.get_cached(ap_id: uri) do
      for method <- Resolver.methods(data, :authentication),
          method["controller"] == id,
          "Multikey" in List.wrap(method["type"]),
          {:ok, {:ed25519, raw}} <- [Multibase.decode_multikey(method["publicKeyMultibase"])],
          uniq: true,
          do: raw
    else
      _ -> []
    end
  end

  def published(_), do: []

  @doc "Whether the instance actor of the server at `base_url` publishes `raw_key` (the 32 raw bytes of an Ed25519 public key). Same limits as `published/1`."
  def published?(base_url, raw_key) when is_binary(raw_key), do: raw_key in published(base_url)
  def published?(_, _), do: false

  @doc "The raw key that a registration follows when it stores none: the first of `published/1`, or `nil`."
  def read(base_url), do: base_url |> published() |> List.first()
end
