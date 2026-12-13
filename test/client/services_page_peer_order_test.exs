defmodule Bonfire.Fasp.Client.Web.ServicesPagePeerOrderTest do
  @moduledoc """
  "Services we use" (`/fasp/services/used`): the move buttons that order the registered FASPs, shown with two or more. The order is the one `Bonfire.Fasp.Client.peers_with_capability/1` follows.
  """
  use Bonfire.Fasp.FeatureCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client
  alias Bonfire.Fasp.Client.PeerProvider

  @path "/fasp/services/used"
  @rms %{"id" => "rms", "version" => "0.1"}

  defp admin_conn do
    account = fake_account!()
    admin = fake_admin!(account)
    conn(user: admin, account: account)
  end

  defp fasp!(host, state \\ :registered) do
    {:ok, peer} =
      Adapter.insert_peer(%Fasp.Peer{
        role: :client,
        base_url: "https://#{host}/fasp",
        local_id: "replaced by the id of the AP Peer",
        remote_id: "our-id-at-the-fasp",
        private_key: Fasp.Keys.generate(),
        remote_public_key: {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)},
        capabilities: [@rms],
        state: state
      })

    peer
  end

  defp registered_at(peer, datetime) do
    Bonfire.Fasp.repo().get!(PeerProvider, peer.local_id)
    |> Ecto.Changeset.change(inserted_at: datetime)
    |> Bonfire.Fasp.repo().update!()

    peer
  end

  defp order,
    do:
      Enum.map(
        Client.peers_with_capability("rms"),
        &URI.parse(Bonfire.Fasp.Peer.base_url(&1)).host
      )

  test "no move buttons with one registered FASP" do
    fasp!("one.example.com")
    fasp!("two.example.com", :revoked)

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("[data-role=fasp_provider_entry]", text: "one.example.com")
    |> refute_has("[data-role=move_up]")
    |> refute_has("[data-role=move_down]")
  end

  test "with two, moving the older one up puts it first, in the list and in the order used" do
    fasp!("older.example.com") |> registered_at(~U[2026-01-01 00:00:00.000000Z])
    fasp!("newer.example.com") |> registered_at(~U[2026-02-01 00:00:00.000000Z])
    assert ["newer.example.com", "older.example.com"] == order()

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("#fasp-peer-0", text: "newer.example.com")
    |> assert_has("#fasp-peer-1", text: "older.example.com")
    |> click_button("#fasp-peer-1 [data-role=move_up]", "")
    |> wait_async()
    |> assert_has("#fasp-peer-0", text: "older.example.com")
    |> assert_has("#fasp-peer-1", text: "newer.example.com")

    assert ["older.example.com", "newer.example.com"] == order()
  end
end
