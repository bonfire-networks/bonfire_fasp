defmodule Bonfire.Fasp.RemoteKeyTest do
  @moduledoc """
  The key of the other side of a registration: it is read from the server's instance actor when that actor publishes the same Ed25519 key, so no copy is stored; otherwise it is the key kept on the row. Checked on the server side with a signed request through `Fasp.Plug.VerifySignature`, which uses the key the adapter gives.
  """
  use Bonfire.Fasp.DataCase, async: false

  import Plug.Conn

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.ActorKey
  alias Bonfire.Fasp.Provider.PeerClient

  @host "client.example.com"
  @base_url "https://client.example.com/fasp"
  @actor_id "https://client.example.com/actor"

  defp repo, do: Bonfire.Common.Config.repo()

  defp raw(key), do: elem(key, 2)

  defp insert!(key, attrs \\ %{}) do
    {:ok, stored} =
      Adapter.insert_peer(
        struct!(
          %Fasp.Peer{
            role: :provider,
            base_url: @base_url,
            local_id: "ignored",
            remote_id: "their-id",
            private_key: Fasp.Keys.generate(),
            remote_public_key: {:ed_pub, :ed25519, raw(key)},
            capabilities: [],
            state: :registered
          },
          attrs
        )
      )

    stored
  end

  defp stored_key(%{local_id: id}), do: repo().get!(PeerClient, id).remote_public_key

  # the instance actor of the host, as we would hold it after contacting the host: its URI known for the host, and the actor stored, with the keys it lists
  defp publish!(keys) do
    multikeys =
      for {key, index} <- Enum.with_index(keys) do
        %{
          "id" => "#{@actor_id}#key-#{index}",
          "type" => "Multikey",
          "controller" => @actor_id,
          "publicKeyMultibase" =>
            ActivityPub.Safety.Multibase.encode(<<0xED, 0x01>> <> raw(key), :base58btc)
        }
      end

    data = %{
      "id" => @actor_id,
      "type" => "Application",
      "preferredUsername" => @host,
      "inbox" => "https://client.example.com/inbox",
      "authentication" => multikeys,
      "assertionMethod" => multikeys
    }

    {:ok, _} = ActivityPub.Instances.Instance.set_service_actor_uri(@host, @actor_id)

    assert {:ok, %ActivityPub.Actor{} = actor} =
             ActivityPub.Actor.create_or_update_actor_from_object(data, already_fetched: true)

    # the next read is from the stored actor, not from the cache of an earlier one
    ActivityPub.Actor.invalidate_cache(actor)
    :ok
  end

  # a signed request of the client, as the router of the provider side sees it
  defp verify(peer, key) do
    body = ~s({"hello":"world"})
    url = Adapter.base_url(:provider) <> "/provider_info"

    conn =
      Plug.Test.conn(:post, url, body)
      |> put_req_header("content-type", "application/json")

    conn =
      Enum.reduce(
        Bonfire.Fasp.SignedRequest.headers(:post, url, body, key, peer.local_id),
        conn,
        fn {k, v}, conn -> put_req_header(conn, k, v) end
      )

    Fasp.Plug.VerifySignature.call(conn, Fasp.Plug.VerifySignature.init(role: :provider))
  end

  test "(i) the actor publishes the registered key: no key is stored, and the key is read from the actor" do
    key = Fasp.Keys.generate()
    publish!([key])

    stored = insert!(key)

    assert stored_key(stored) == nil
    assert ActorKey.published?(@base_url, raw(key))

    assert %Fasp.Peer{remote_public_key: {:ed_pub, :ed25519, read}} =
             Adapter.get_peer_by_local_id(stored.local_id, :provider)

    assert read == raw(key)

    conn = verify(stored, key)
    refute conn.halted
    assert %{assigns: %{fasp_peer: %Fasp.Peer{local_id: id}}} = conn
    assert id == stored.local_id
  end

  test "(ii) the actor publishes another Ed25519 key: the registered key is kept and used" do
    key = Fasp.Keys.generate()
    publish!([Fasp.Keys.generate()])

    stored = insert!(key)

    assert stored_key(stored) == raw(key)

    assert %Fasp.Peer{remote_public_key: {:ed_pub, :ed25519, used}} =
             Adapter.get_peer_by_local_id(stored.local_id, :provider)

    assert used == raw(key)
    refute verify(stored, key).halted
  end

  test "(iii) no actor is known for the host: the registered key is kept and used" do
    key = Fasp.Keys.generate()

    stored = insert!(key)

    assert stored_key(stored) == raw(key)
    assert [] == ActorKey.published(@base_url)

    assert %Fasp.Peer{remote_public_key: {:ed_pub, :ed25519, used}} =
             Adapter.get_peer_by_local_id(stored.local_id, :provider)

    assert used == raw(key)
    refute verify(stored, key).halted
  end

  test "(iv) the actor later publishes another key: a row that follows the actor follows it, one that kept its key does not" do
    key = Fasp.Keys.generate()
    publish!([key])
    follows = insert!(key)
    assert stored_key(follows) == nil

    kept = insert!(key, %{base_url: "https://other.example.com/fasp"})
    assert stored_key(kept) == raw(key)

    rotated = Fasp.Keys.generate()
    publish!([rotated])

    assert %Fasp.Peer{remote_public_key: {:ed_pub, :ed25519, now}} =
             Adapter.get_peer_by_local_id(follows.local_id, :provider)

    assert now == raw(rotated)
    refute verify(follows, rotated).halted
    # the old key no longer signs for it
    assert verify(follows, key).halted

    assert %Fasp.Peer{remote_public_key: {:ed_pub, :ed25519, still}} =
             Adapter.get_peer_by_local_id(kept.local_id, :provider)

    assert still == raw(key)
  end

  test "a key that is not an Ed25519 Multikey of the actor itself is not read" do
    key = Fasp.Keys.generate()

    data = %{
      "id" => @actor_id,
      "type" => "Application",
      "preferredUsername" => @host,
      "inbox" => "https://client.example.com/inbox",
      "authentication" => [
        %{
          "id" => "#{@actor_id}#other",
          "type" => "Multikey",
          "controller" => "https://elsewhere.example.com/actor",
          "publicKeyMultibase" =>
            ActivityPub.Safety.Multibase.encode(<<0xED, 0x01>> <> raw(key), :base58btc)
        }
      ]
    }

    {:ok, _} = ActivityPub.Instances.Instance.set_service_actor_uri(@host, @actor_id)
    {:ok, _} = ActivityPub.Actor.create_or_update_actor_from_object(data, already_fetched: true)

    assert [] == ActorKey.published(@base_url)
    assert stored_key(insert!(key)) == raw(key)
  end
end
