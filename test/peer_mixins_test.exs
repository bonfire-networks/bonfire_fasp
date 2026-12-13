defmodule Bonfire.Fasp.PeerMixinsTest do
  @moduledoc """
  The two FASP registrations are plain mixins on the pointable `Bonfire.Data.ActivityPub.Peer`: `Client.PeerProvider` (a FASP we use) and `Provider.PeerClient` (a server using us). One row per server per side.
  """
  use Bonfire.Fasp.DataCase, async: false

  alias Bonfire.Fasp.Client.PeerProvider
  alias Bonfire.Fasp.Provider.PeerClient
  alias Bonfire.Fasp.Peer

  defp repo, do: Bonfire.Common.Config.repo()

  defp ap_peer!(url \\ "https://fasp.example.com") do
    {:ok, peer} = Bonfire.Federate.ActivityPub.Instances.get_or_create(url)
    peer
  end

  defp attrs(peer, extra \\ %{}) do
    Map.merge(
      %{
        id: peer.id,
        base_path: "/fasp",
        remote_id: "their-id",
        capabilities: [],
        state: :registered
      },
      extra
    )
  end

  defp insert(module, attrs), do: module |> struct() |> Peer.changeset(attrs) |> repo().insert()

  test "a server can be both a FASP we use and a server using us (archipelagos)" do
    peer = ap_peer!()

    assert {:ok, %PeerProvider{}} = insert(PeerProvider, attrs(peer))
    assert {:ok, %PeerClient{}} = insert(PeerClient, attrs(peer))

    assert repo().get(PeerProvider, peer.id)
    assert repo().get(PeerClient, peer.id)
  end

  test "a second row of the same side for the same Peer is refused" do
    peer = ap_peer!()
    assert {:ok, _} = insert(PeerProvider, attrs(peer))

    assert {:error, %Ecto.Changeset{errors: errors}} = insert(PeerProvider, attrs(peer))
    assert Keyword.has_key?(errors, :id)

    assert {:ok, _} = insert(PeerClient, attrs(peer))
    assert {:error, %Ecto.Changeset{errors: errors}} = insert(PeerClient, attrs(peer))
    assert Keyword.has_key?(errors, :id)
  end

  test "the local id is the row's id: there is no local_id column" do
    for module <- [PeerProvider, PeerClient] do
      refute :local_id in module.__schema__(:fields)
    end

    peer = ap_peer!()
    {:ok, row} = insert(PeerProvider, attrs(peer))
    assert Peer.local_id(row) == peer.id
  end

  test "a row for an id that is no Peer or pointer is refused" do
    assert {:error, %Ecto.Changeset{errors: errors}} =
             insert(
               PeerProvider,
               attrs(%{id: Needle.UID.generate(Bonfire.Data.ActivityPub.Peer)})
             )

    assert Keyword.has_key?(errors, :pointer)
  end

  test "deleting the Peer's pointer deletes the rows of both sides" do
    peer = ap_peer!()
    {:ok, _} = insert(PeerProvider, attrs(peer))
    {:ok, _} = insert(PeerClient, attrs(peer))

    repo().delete_all(from(p in Needle.Pointer, where: p.id == ^peer.id))

    refute repo().get(PeerProvider, peer.id)
    refute repo().get(PeerClient, peer.id)
  end

  test "the rows store the path of the base URL, the state as a number and no private key" do
    peer = ap_peer!()
    {:ok, row} = insert(PeerProvider, attrs(peer))

    for module <- [PeerProvider, PeerClient] do
      refute :private_key in module.__schema__(:fields)
      refute :role in module.__schema__(:fields)
      refute :base_url in module.__schema__(:fields)
      assert :base_path in module.__schema__(:fields)
    end

    {:ok, dumped_id} = Needle.UID.dump(row.id)

    assert %{rows: [["/fasp", 2]]} =
             Ecto.Adapters.SQL.query!(
               repo(),
               "SELECT base_path, state FROM #{PeerProvider.__schema__(:source)} WHERE id = $1",
               [dumped_id]
             )
  end

  test "Peer.to_fasp/1 gives the role of the side and the URL from the Peer's host plus the path" do
    peer = ap_peer!()
    {:ok, provider} = insert(PeerProvider, attrs(peer))
    {:ok, client} = insert(PeerClient, attrs(peer))

    assert %Fasp.Peer{role: :client, base_url: "https://fasp.example.com/fasp"} =
             Peer.to_fasp(provider)

    assert %Fasp.Peer{role: :provider, base_url: "https://fasp.example.com/fasp"} =
             Peer.to_fasp(client)

    assert Peer.to_fasp(provider).local_id == peer.id
    assert Peer.to_fasp(client).local_id == peer.id
  end

  test "an unknown state is refused, and the provider side has no unrecognised state" do
    peer = ap_peer!()

    assert {:error, %Ecto.Changeset{errors: errors}} =
             insert(PeerClient, attrs(peer, %{state: :unrecognised}))

    assert Keyword.has_key?(errors, :state)

    assert {:ok, _} = insert(PeerProvider, attrs(peer, %{state: :unrecognised}))
  end
end
