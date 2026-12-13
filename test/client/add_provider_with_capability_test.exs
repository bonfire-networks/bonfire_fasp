defmodule Bonfire.Fasp.Client.AddProviderWithCapabilityTest do
  @moduledoc """
  `Bonfire.Fasp.Client.add_provider_with_capability/3`: a registered peer at the same host is reused, unless it answers 401 (the FASP lost our registration): then it is marked as one that does not know us, and the instance registers again.

  What the FASP answers to `provider_info` and to a capability activation is stubbed (the calls are tested in fasp_ex); the registration goes through a mocked HTTP host.
  """
  use Bonfire.Fasp.DataCase, async: false

  require Repatch

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client
  alias Bonfire.Fasp.Client.PeerProvider

  @rms %{"id" => "rms", "version" => "0.1"}
  @opts [skip_boundary_check: true]

  setup do
    Bonfire.Common.Cache.remove_group(:lists)
    Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])
    test = self()
    key = Fasp.Keys.encode_public_key(Fasp.Keys.generate())

    # the peers that answer 401 to `provider_info`: the FASP has no record of us. A new registration makes it know us again
    {:ok, stale} = Agent.start_link(fn -> [] end)

    Tesla.Mock.mock(fn
      %{method: :get, url: "https://fasp.example.com/.well-known/host-meta.json"} ->
        Tesla.Mock.json(%{
          "links" => [
            %{"rel" => "https://fasp.dev/ns#baseUrl", "href" => "https://fasp.example.com/fasp"}
          ]
        })

      %{method: :post, url: "https://fasp.example.com/fasp/registration"} ->
        send(test, :registered_again)
        Agent.update(stale, fn _ -> [] end)
        Tesla.Mock.json(%{"serverId" => "new-id-at-the-fasp", "publicKey" => key}, status: 201)
    end)

    Repatch.patch(Fasp.Client.ProviderInfo, :fetch, [mode: :local], fn peer ->
      if peer.local_id in Agent.get(stale, & &1),
        do: {:error, {:unsigned_response, 401}},
        else: {:ok, %{"name" => "Test FASP", "capabilities" => [@rms]}}
    end)

    Repatch.patch(Fasp.Client.Capabilities, :activate, [mode: :local], fn peer, id, version ->
      Adapter.update_peer(peer, %{
        capabilities: peer.capabilities ++ [%{"id" => id, "version" => version}]
      })
    end)

    {:ok, stale: stale, fasp_key: key}
  end

  defp fasp!(capabilities \\ []) do
    {:ok, peer} =
      Adapter.insert_peer(%Fasp.Peer{
        role: :client,
        base_url: "https://fasp.example.com/fasp",
        local_id: "replaced by the id of the AP Peer",
        remote_id: "our-id-at-the-fasp",
        private_key: Fasp.Keys.generate(),
        remote_public_key: {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)},
        capabilities: capabilities,
        state: :registered
      })

    peer
  end

  defp client_rows, do: Bonfire.Fasp.Helpers.rows(:client)

  test "a healthy registered peer at the same host is reused, and the capability is turned on",
       %{} do
    peer = fasp!()

    assert {:ok, %Fasp.Peer{local_id: local_id, capabilities: [@rms]}} =
             Client.add_provider_with_capability("fasp.example.com", "rms", @opts)

    assert local_id == peer.local_id
    refute_received :registered_again
    assert [%PeerProvider{state: :registered}] = client_rows()
  end

  test "a registered peer that answers 401 is marked, and the instance registers again", %{
    stale: stale,
    fasp_key: fasp_key
  } do
    old = fasp!()
    Agent.update(stale, &[old.local_id | &1])

    assert {:ok, %Fasp.Peer{state: :registered, local_id: new_id, capabilities: [@rms]}} =
             Client.add_provider_with_capability("fasp.example.com", "rms", @opts)

    assert_received :registered_again

    # registering again replaces the row of that server: same id, registered again, the new key
    assert new_id == old.local_id
    assert [%PeerProvider{state: :registered, remote_id: "new-id-at-the-fasp"}] = client_rows()

    assert %Fasp.Peer{state: :registered, remote_public_key: public_key} =
             Adapter.get_peer_by_local_id(new_id, :client)

    assert {:ok, public_key} == Fasp.Keys.decode_public_key(fasp_key)
    refute public_key == old.remote_public_key

    # the new one is used from now on, the stale one is not listed for the capability
    assert [new_id] == Enum.map(Client.peers_with_capability("rms"), & &1.id)

    # and the next call reuses the new peer, with no third registration
    assert {:ok, %Fasp.Peer{local_id: ^new_id}} =
             Client.add_provider_with_capability("fasp.example.com", "rms", @opts)

    refute_received :registered_again
  end

  test "registering sends the id of the AP Peer of the host as faspId, and keeps it as the local id" do
    test = self()
    key = Fasp.Keys.encode_public_key(Fasp.Keys.generate())

    Tesla.Mock.mock(fn
      %{method: :get, url: "https://fasp.example.com/.well-known/host-meta.json"} ->
        Tesla.Mock.json(%{
          "links" => [
            %{"rel" => "https://fasp.dev/ns#baseUrl", "href" => "https://fasp.example.com/fasp"}
          ]
        })

      %{method: :post, url: "https://fasp.example.com/fasp/registration", body: body} ->
        send(test, {:fasp_id, Jason.decode!(body)["faspId"]})
        Tesla.Mock.json(%{"serverId" => "id-at-the-fasp", "publicKey" => key}, status: 201)
    end)

    assert {:ok, %Fasp.Peer{local_id: local_id}} = Client.add_provider("fasp.example.com", @opts)

    assert {:ok, %{id: ap_peer_id, ap_base_uri: "https://fasp.example.com"}} =
             Bonfire.Federate.ActivityPub.Instances.get("https://fasp.example.com")

    assert local_id == ap_peer_id
    assert_received {:fasp_id, ^ap_peer_id}

    # registering again at the host keeps the id
    assert {:ok, %Fasp.Peer{local_id: ^ap_peer_id}} =
             Client.add_provider("fasp.example.com", @opts)

    assert_received {:fasp_id, ^ap_peer_id}
  end

  test "a peer already marked as not knowing us is not reused" do
    old = fasp!()
    {:ok, _} = Adapter.update_peer(old, %{state: :unrecognised})

    assert {:ok, %Fasp.Peer{local_id: new_id, state: :registered}} =
             Client.add_provider_with_capability("fasp.example.com", "rms", @opts)

    assert_received :registered_again
    assert new_id == old.local_id
    assert [%PeerProvider{state: :registered}] = client_rows()
  end

  test "a 401 cached for the stale peer does not hide the new registration", %{stale: stale} do
    old = fasp!()
    Agent.update(stale, &[old.local_id | &1])

    # the 401 is seen through the cached call first
    assert nil ==
             Client.cached_capability_call(
               Bonfire.Fasp.Peer.get(old.local_id, :client),
               :features,
               &Fasp.Client.ProviderInfo.fetch/1
             )

    assert {:ok, %Fasp.Peer{local_id: new_id}} =
             Client.add_provider_with_capability("fasp.example.com", "rms", @opts)

    assert new_id == old.local_id
    assert [new_id] == Enum.map(Client.peers_with_capability("rms"), & &1.id)

    assert %{"name" => "Test FASP"} =
             Client.cached_capability_call(
               Bonfire.Fasp.Peer.get(new_id, :client),
               :features,
               &Fasp.Client.ProviderInfo.fetch/1
             )
  end
end
