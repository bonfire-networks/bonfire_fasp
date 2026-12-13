defmodule Bonfire.Fasp.Client.CachedCapabilityCallTest do
  @moduledoc """
  `Bonfire.Fasp.Client.cached_capability_call/3`: a call to a FASP (given as its stored row), cached per FASP and key, and dropped when that FASP changes (a capability toggled, a revocation) or the list of FASPs for a capability changes.
  """
  use Bonfire.Fasp.DataCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Common.Cache
  alias Bonfire.Fasp.Client
  alias Bonfire.Fasp.Client.PeerProvider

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
        # one host for each FASP: a server is one row
        base_url: "https://fasp#{System.unique_integer([:positive])}.example.com/fasp",
        local_id: "replaced by the id of the AP Peer",
        remote_id: "our-id-at-the-fasp",
        private_key: Fasp.Keys.generate(),
        remote_public_key: {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)},
        capabilities: capabilities,
        state: :registered
      })

    peer
  end

  # the stored row of a FASP, which is what the client functions take and give
  defp row(%{local_id: local_id}), do: Bonfire.Fasp.Peer.get(local_id, :client)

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

  defp listed_ids, do: Enum.map(Client.peers_with_capability("rms"), & &1.id)

  test "two calls make one request, and give the same answer" do
    peer = fasp!()

    assert %{"a" => 1} ==
             Client.cached_capability_call(row(peer), :features, call({:ok, %{"a" => 1}}))

    assert %{"a" => 1} ==
             Client.cached_capability_call(row(peer), :features, call({:ok, %{"a" => 2}}))

    assert 1 == calls(peer.local_id)
  end

  test "the call gets the FASP as fasp_ex wants it, made from the row" do
    peer = fasp!()

    Client.cached_capability_call(row(peer), :features, fn %Fasp.Peer{} = fasp ->
      send(self(), {:got, fasp})
      {:ok, 1}
    end)

    assert_received {:got, %Fasp.Peer{role: :client, local_id: local_id, base_url: base_url}}
    assert local_id == peer.local_id
    assert base_url == peer.base_url
  end

  test "another key or another peer asks again" do
    peer = fasp!()
    other = fasp!()

    Client.cached_capability_call(row(peer), :features, call({:ok, 1}))
    Client.cached_capability_call(row(peer), :namespace, call({:ok, 2}))
    Client.cached_capability_call(row(other), :features, call({:ok, 3}))

    assert 2 == calls(peer.local_id)
    assert 1 == calls(other.local_id)
  end

  test "an error gives nil and is cached for a short time, until the peer changes" do
    peer = fasp!()

    assert nil ==
             Client.cached_capability_call(row(peer), :features, call({:error, :unavailable}))

    assert 1 == calls(peer.local_id)

    assert nil == Client.cached_capability_call(row(peer), :features, call({:ok, %{}}))
    assert 0 == calls(peer.local_id)

    {:ok, _} = Adapter.update_peer(peer, %{capabilities: []})
    assert %{} == Client.cached_capability_call(row(peer), :features, call({:ok, %{}}))
    assert 1 == calls(peer.local_id)
  end

  test "a 401 gives nil, marks the peer as one that does not know us, and is not kept" do
    peer = fasp!()

    assert nil ==
             Client.cached_capability_call(
               row(peer),
               :features,
               call({:error, {:unsigned_response, 401}})
             )

    assert %Fasp.Peer{state: :unrecognised} =
             Adapter.get_peer_by_local_id(peer.local_id, :client)

    assert Client.unrecognised?(row(peer))
    assert [] == Client.peers_with_capability("rms")
    assert 1 == calls(peer.local_id)

    # the entry went with the mark, so a later answer is not hidden
    assert %{} == Client.cached_capability_call(row(peer), :features, call({:ok, %{}}))
    assert 1 == calls(peer.local_id)
  end

  test "another failure does not mark the peer" do
    peer = fasp!()

    assert nil ==
             Client.cached_capability_call(
               row(peer),
               :features,
               call({:error, {:unsigned_response, 503}})
             )

    refute Client.unrecognised?(row(peer))

    assert %Fasp.Peer{state: :registered} =
             Adapter.get_peer_by_local_id(peer.local_id, :client)
  end

  test "toggling the capability off drops it, and on again asks again" do
    peer = fasp!()
    Client.cached_capability_call(row(peer), :features, call({:ok, 1}))
    assert 1 == calls(peer.local_id)

    {:ok, _} = Adapter.update_peer(peer, %{capabilities: []})
    Client.cached_capability_call(row(peer), :features, call({:ok, 1}))
    assert 1 == calls(peer.local_id)

    {:ok, _} = Adapter.update_peer(peer, %{capabilities: [@rms]})
    Client.cached_capability_call(row(peer), :features, call({:ok, 1}))
    assert 1 == calls(peer.local_id)
  end

  test "revoking the peer drops it, and the other peer's entry stays" do
    peer = fasp!()
    other = fasp!()
    Client.cached_capability_call(row(peer), :features, call({:ok, 1}))
    Client.cached_capability_call(row(other), :features, call({:ok, 1}))
    calls(peer.local_id)
    calls(other.local_id)

    {:ok, _} = Adapter.update_peer(peer, %{state: :revoked})

    Client.cached_capability_call(row(peer), :features, call({:ok, 1}))
    Client.cached_capability_call(row(other), :features, call({:ok, 1}))
    assert 1 == calls(peer.local_id)
    assert 0 == calls(other.local_id)
  end

  describe "the ordered list for a capability" do
    test "gives the stored rows, with the AP Peer id as id" do
      first = fasp!()

      assert [%PeerProvider{id: id, state: :registered}] = Client.peers_with_capability("rms")
      assert id == first.local_id
    end

    test "is read once, and follows a change of the peers" do
      first = fasp!()
      assert [first.local_id] == listed_ids()

      # a row written behind the cache's back shows only once the cache is dropped, as the adapter does on every write
      Bonfire.Fasp.repo().delete_all(Bonfire.Fasp.Client.PeerProvider)
      assert [first.local_id] == listed_ids()

      second = fasp!()
      assert [second.local_id] == listed_ids()

      {:ok, _} = Adapter.update_peer(second, %{state: :revoked})
      assert [] == Client.peers_with_capability("rms")
    end

    test "follows a move of the order" do
      older = fasp!()
      newer = fasp!()
      assert [newer.local_id, older.local_id] == listed_ids()

      assert :ok = Client.move_peer(older.local_id, :up, skip_boundary_check: true)
      assert [older.local_id, newer.local_id] == listed_ids()
    end
  end
end
