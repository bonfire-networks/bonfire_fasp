defmodule Bonfire.Fasp.Client.CachedCapabilityCallTest do
  @moduledoc """
  `Bonfire.Fasp.Client.cached_capability_call/3`: a call to a FASP, cached per FASP and key, and dropped when that FASP changes (a capability toggled, a revocation) or the list of FASPs for a capability changes.
  """
  use Bonfire.Fasp.DataCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Common.Cache
  alias Bonfire.Fasp.Client

  @rms %{"id" => "rms", "version" => "0.1"}

  # the database is rolled back after each test, the cache is not
  setup do
    Cache.remove_group(:lists)
    :ok
  end

  defp fasp!(capabilities \\ [@rms]) do
    {:ok, peer} =
      Adapter.insert_peer(%Fasp.Peer{
        role: :client,
        base_url: "https://fasp.example.com/fasp",
        local_id: Fasp.Keys.generate_id(),
        remote_id: "our-id-at-the-fasp",
        private_key: Fasp.Keys.generate(),
        remote_public_key: {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)},
        capabilities: capabilities,
        state: :registered
      })

    peer
  end

  # a call that tells the test it ran, and answers with the answer it is given
  defp call(answer) do
    test = self()

    fn peer ->
      send(test, {:called, peer.local_id})
      answer
    end
  end

  defp calls(local_id) do
    receive do
      {:called, ^local_id} -> 1 + calls(local_id)
    after
      0 -> 0
    end
  end

  test "two calls make one request, and give the same answer" do
    peer = fasp!()

    assert %{"a" => 1} == Client.cached_capability_call(peer, :features, call({:ok, %{"a" => 1}}))
    assert %{"a" => 1} == Client.cached_capability_call(peer, :features, call({:ok, %{"a" => 2}}))
    assert 1 == calls(peer.local_id)
  end

  test "another key or another peer asks again" do
    peer = fasp!()
    other = fasp!()

    Client.cached_capability_call(peer, :features, call({:ok, 1}))
    Client.cached_capability_call(peer, :namespace, call({:ok, 2}))
    Client.cached_capability_call(other, :features, call({:ok, 3}))

    assert 2 == calls(peer.local_id)
    assert 1 == calls(other.local_id)
  end

  test "an error gives nil and is cached for a short time, until the peer changes" do
    peer = fasp!()

    assert nil == Client.cached_capability_call(peer, :features, call({:error, :unavailable}))
    assert 1 == calls(peer.local_id)

    assert nil == Client.cached_capability_call(peer, :features, call({:ok, %{}}))
    assert 0 == calls(peer.local_id)

    {:ok, _} = Adapter.update_peer(peer, %{capabilities: []})
    assert %{} == Client.cached_capability_call(peer, :features, call({:ok, %{}}))
    assert 1 == calls(peer.local_id)
  end

  test "toggling the capability off drops it, and on again asks again" do
    peer = fasp!()
    Client.cached_capability_call(peer, :features, call({:ok, 1}))
    assert 1 == calls(peer.local_id)

    {:ok, _} = Adapter.update_peer(peer, %{capabilities: []})
    Client.cached_capability_call(peer, :features, call({:ok, 1}))
    assert 1 == calls(peer.local_id)

    {:ok, _} = Adapter.update_peer(peer, %{capabilities: [@rms]})
    Client.cached_capability_call(peer, :features, call({:ok, 1}))
    assert 1 == calls(peer.local_id)
  end

  test "revoking the peer drops it, and the other peer's entry stays" do
    peer = fasp!()
    other = fasp!()
    Client.cached_capability_call(peer, :features, call({:ok, 1}))
    Client.cached_capability_call(other, :features, call({:ok, 1}))
    calls(peer.local_id)
    calls(other.local_id)

    {:ok, _} = Adapter.update_peer(peer, %{state: :revoked})

    Client.cached_capability_call(peer, :features, call({:ok, 1}))
    Client.cached_capability_call(other, :features, call({:ok, 1}))
    assert 1 == calls(peer.local_id)
    assert 0 == calls(other.local_id)
  end

  describe "the ordered list for a capability" do
    test "is read once, and follows a change of the peers" do
      first = fasp!()
      assert [first.local_id] == Enum.map(Client.peers_with_capability("rms"), & &1.local_id)

      # a row written behind the cache's back shows only once the cache is dropped, as the adapter does on every write
      Bonfire.Fasp.repo().delete_all(Bonfire.Fasp.Peer)
      assert [first.local_id] == Enum.map(Client.peers_with_capability("rms"), & &1.local_id)

      second = fasp!()
      assert [second.local_id] == Enum.map(Client.peers_with_capability("rms"), & &1.local_id)

      {:ok, _} = Adapter.update_peer(second, %{state: :revoked})
      assert [] == Client.peers_with_capability("rms")
    end

    test "follows a move of the order" do
      older = fasp!()
      newer = fasp!()
      ids = fn -> Enum.map(Client.peers_with_capability("rms"), & &1.local_id) end
      assert [newer.local_id, older.local_id] == ids.()

      assert :ok = Client.move_peer(older.local_id, :up, skip_boundary_check: true)
      assert [older.local_id, newer.local_id] == ids.()
    end
  end
end
