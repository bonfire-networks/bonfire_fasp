defmodule Bonfire.Fasp.Client.PeersWithCapabilityTest do
  @moduledoc """
  `Bonfire.Fasp.Client.peers_with_capability/1`: the registered FASPs we use that have a capability enabled, with no admin check: the admin's pick for the capability first, then newest to oldest.
  """
  use Bonfire.Fasp.DataCase, async: false

  use Bonfire.Common.Settings

  # the database is rolled back after each test, the cache is not
  setup do
    Bonfire.Common.Cache.remove_group(:lists)
    :ok
  end

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client
  alias Bonfire.Fasp.Peer

  @rms %{"id" => "rms", "version" => "0.1"}

  defp repo, do: Bonfire.Fasp.repo()

  defp fasp!(capabilities, attrs \\ []) do
    {:ok, peer} =
      Adapter.insert_peer(
        struct!(
          %Fasp.Peer{
            role: :client,
            base_url: "https://fasp.example.com/fasp",
            local_id: Fasp.Keys.generate_id(),
            remote_id: "our-id-at-the-fasp",
            private_key: Fasp.Keys.generate(),
            remote_public_key: {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)},
            capabilities: capabilities,
            state: :registered
          },
          attrs
        )
      )

    peer
  end

  defp set_capabilities(peer, capabilities),
    do: Adapter.update_peer(peer, %{capabilities: capabilities})

  defp registered_at(peer, datetime) do
    repo().get_by!(Peer, local_id: peer.local_id)
    |> Ecto.Changeset.change(inserted_at: datetime)
    |> repo().update!()

    peer
  end

  # the admin's order of providers, as the page saves it
  defp order!(peers) do
    Settings.put_raw([:bonfire_fasp, :peer_order], Enum.map(peers, & &1.local_id),
      scope: :instance,
      skip_boundary_check: true
    )
  end

  defp ids, do: Enum.map(Client.peers_with_capability("rms"), & &1.local_id)

  # an older and a newer peer with `rms`
  defp two! do
    older = [@rms] |> fasp!() |> registered_at(~U[2026-01-01 00:00:00.000000Z])
    newer = [@rms] |> fasp!() |> registered_at(~U[2026-02-01 00:00:00.000000Z])
    {older, newer}
  end

  test "no peer: []" do
    assert [] == Client.peers_with_capability("rms")
  end

  test "a registered peer without the capability gives [], and the peer once it is enabled" do
    peer = fasp!([])
    assert [] == Client.peers_with_capability("rms")

    {:ok, _} = set_capabilities(peer, [@rms])
    assert [peer.local_id] == ids()

    {:ok, _} = set_capabilities(peer, [])
    assert [] == Client.peers_with_capability("rms")
  end

  test "another capability does not count" do
    fasp!([%{"id" => "callback", "version" => "0.1"}])
    assert [] == Client.peers_with_capability("rms")
  end

  test "a peer we serve as their provider does not count" do
    fasp!([@rms], role: :provider)
    assert [] == Client.peers_with_capability("rms")
  end

  test "a pending peer does not count" do
    fasp!([@rms], state: :pending_manual)
    assert [] == Client.peers_with_capability("rms")
  end

  test "a revoked peer gives [], and the peer while it is registered" do
    peer = fasp!([@rms])
    assert [peer.local_id] == ids()

    {:ok, _} = Adapter.update_peer(peer, %{state: :revoked})
    assert [] == Client.peers_with_capability("rms")
  end

  test "with two, the newest first" do
    {older, newer} = two!()
    assert [newer.local_id, older.local_id] == ids()
  end

  test "the order does not depend on the insertion order" do
    first_inserted = [@rms] |> fasp!() |> registered_at(~U[2026-01-01 00:00:00.000000Z])
    second_inserted = [@rms] |> fasp!() |> registered_at(~U[2026-02-01 00:00:00.000000Z])
    assert [second_inserted.local_id, first_inserted.local_id] == ids()
  end

  test "the admin's order is followed whatever the ages, and newest first is back without it" do
    {older, newer} = two!()
    assert [newer.local_id, older.local_id] == ids()

    {:ok, _} = order!([older, newer])
    assert [older.local_id, newer.local_id] == ids()

    {:ok, _} = order!([newer, older])
    assert [newer.local_id, older.local_id] == ids()

    {:ok, _} = order!([])
    assert [newer.local_id, older.local_id] == ids()
  end

  test "an order is read back as strings" do
    {older, _newer} = two!()
    {:ok, _} = order!([older])
    assert [older.local_id] == Settings.get([:bonfire_fasp, :peer_order], [], scope: :instance)
  end

  test "peers in the order come first, in it, then the rest newest first" do
    first = [@rms] |> fasp!() |> registered_at(~U[2026-01-01 00:00:00.000000Z])
    second = [@rms] |> fasp!() |> registered_at(~U[2026-02-01 00:00:00.000000Z])
    third = [@rms] |> fasp!() |> registered_at(~U[2026-03-01 00:00:00.000000Z])

    {:ok, _} = order!([second, first])
    assert [second.local_id, first.local_id, third.local_id] == ids()
  end

  test "a listed peer that is revoked drops out" do
    {older, newer} = two!()
    {:ok, _} = order!([older, newer])
    assert [older.local_id, newer.local_id] == ids()

    {:ok, _} = Adapter.update_peer(older, %{state: :revoked})
    assert [newer.local_id] == ids()
  end

  test "a listed peer without the capability drops out, and is back once it has it" do
    {older, newer} = two!()
    {:ok, _} = order!([older, newer])
    assert [older.local_id, newer.local_id] == ids()

    {:ok, _} = set_capabilities(older, [])
    assert [newer.local_id] == ids()

    {:ok, _} = set_capabilities(older, [@rms])
    assert [older.local_id, newer.local_id] == ids()
  end

  test "an unknown local id in the order is ignored" do
    {older, newer} = two!()

    {:ok, _} =
      Settings.put_raw([:bonfire_fasp, :peer_order], ["nosuchpeer", older.local_id],
        scope: :instance,
        skip_boundary_check: true
      )

    assert [older.local_id, newer.local_id] == ids()
  end

  describe "move_peer/3" do
    @opts [skip_boundary_check: true]

    test "moving the older one up puts it first, and down puts it back" do
      {older, newer} = two!()
      assert [newer.local_id, older.local_id] == ids()

      assert :ok = Client.move_peer(older.local_id, :up, @opts)
      assert [older.local_id, newer.local_id] == ids()

      assert :ok = Client.move_peer(older.local_id, :down, @opts)
      assert [newer.local_id, older.local_id] == ids()
    end

    test "the first can't move up and the last can't move down" do
      {older, newer} = two!()
      assert :ok = Client.move_peer(newer.local_id, :up, @opts)
      assert :ok = Client.move_peer(older.local_id, :down, @opts)
      assert [newer.local_id, older.local_id] == ids()
    end

    test "it saves the whole current order, listed peers first" do
      first = [@rms] |> fasp!() |> registered_at(~U[2026-01-01 00:00:00.000000Z])
      second = [@rms] |> fasp!() |> registered_at(~U[2026-02-01 00:00:00.000000Z])
      third = [@rms] |> fasp!() |> registered_at(~U[2026-03-01 00:00:00.000000Z])

      assert :ok = Client.move_peer(first.local_id, :up, @opts)

      assert [third.local_id, first.local_id, second.local_id] ==
               Settings.get([:bonfire_fasp, :peer_order], [], scope: :instance)
    end

    test "an unknown or revoked peer is not found" do
      {older, _newer} = two!()
      assert {:error, :not_found} = Client.move_peer("nosuchpeer", :up, @opts)

      {:ok, _} = Adapter.update_peer(older, %{state: :revoked})
      assert {:error, :not_found} = Client.move_peer(older.local_id, :up, @opts)
    end

    test "without an admin it is refused and nothing is saved" do
      {older, newer} = two!()
      assert {:error, :unauthorized} = Client.move_peer(older.local_id, :up, [])
      assert [newer.local_id, older.local_id] == ids()
    end
  end
end

defmodule Bonfire.Fasp.Client.PeerWithCapabilityTest do
  @moduledoc """
  `Bonfire.Fasp.Client.peer_with_capability/1`: the first of `peers_with_capability/1` (the admin's pick, else the newest), or `nil`.
  """
  use Bonfire.Fasp.DataCase, async: false

  use Bonfire.Common.Settings

  # the database is rolled back after each test, the cache is not
  setup do
    Bonfire.Common.Cache.remove_group(:lists)
    :ok
  end

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client
  alias Bonfire.Fasp.Peer

  @rms %{"id" => "rms", "version" => "0.1"}

  defp fasp!(capabilities, inserted_at) do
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

    Bonfire.Fasp.repo().get_by!(Peer, local_id: peer.local_id)
    |> Ecto.Changeset.change(inserted_at: inserted_at)
    |> Bonfire.Fasp.repo().update!()

    peer
  end

  test "no peer: nil, and a peer without the capability: nil until it is enabled" do
    assert nil == Client.peer_with_capability("rms")

    peer = fasp!([], ~U[2026-01-01 00:00:00.000000Z])
    assert nil == Client.peer_with_capability("rms")

    {:ok, _} = Adapter.update_peer(peer, %{capabilities: [@rms]})
    assert %Fasp.Peer{local_id: id} = Client.peer_with_capability("rms")
    assert id == peer.local_id
  end

  test "with two, the newest, and the first of the order when there is one" do
    older = fasp!([@rms], ~U[2026-01-01 00:00:00.000000Z])
    newer = fasp!([@rms], ~U[2026-02-01 00:00:00.000000Z])
    assert %Fasp.Peer{local_id: id} = Client.peer_with_capability("rms")
    assert id == newer.local_id

    {:ok, _} =
      Settings.put_raw([:bonfire_fasp, :peer_order], [older.local_id, newer.local_id],
        scope: :instance,
        skip_boundary_check: true
      )

    assert %Fasp.Peer{local_id: id} = Client.peer_with_capability("rms")
    assert id == older.local_id
  end

  test "a revoked peer gives nil" do
    peer = fasp!([@rms], ~U[2026-01-01 00:00:00.000000Z])
    assert %Fasp.Peer{} = Client.peer_with_capability("rms")

    {:ok, _} = Adapter.update_peer(peer, %{state: :revoked})
    assert nil == Client.peer_with_capability("rms")
  end
end
