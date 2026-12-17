defmodule Bonfire.Fasp.Client.CapabilityDetailsTest do
  @moduledoc """
  `Bonfire.Fasp.Client.capability_details/3`: what a FASP's capability offers (for `rms`, its `GET /rms/v0/features`), asked for before the capability is enabled, cached per FASP, for an admin.
  """
  use Bonfire.Fasp.DataCase, async: false

  alias Bonfire.Common.Cache
  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client

  @url "https://fasp.example.com/fasp/rms/v0/features"

  setup do
    Cache.remove_group(:lists)
    Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])
    key = Fasp.Keys.generate()

    # `rms` is offered but not enabled
    {:ok, peer} =
      Adapter.insert_peer(%Fasp.Peer{
        role: :client,
        base_url: "https://fasp.example.com/fasp",
        local_id: "replaced by the id of the AP Peer",
        remote_id: "our-id-at-the-fasp",
        private_key: Fasp.Keys.generate(),
        remote_public_key: {:ed_pub, :ed25519, elem(key, 2)},
        capabilities: [],
        state: :registered
      })

    {:ok, peer: peer, key: key}
  end

  # answers the features request, and tells the test about each request
  defp mock_features(peer, key, status \\ 200) do
    test = self()

    Tesla.Mock.mock(fn %{method: :get, url: @url} ->
      send(test, :features_requested)

      case status do
        200 ->
          body =
            Jason.encode!(%{
              "contentSecurityPolicy" => %{"hosts" => ["https://fasp.example"]},
              "contentTypes" => ["image/png", "image/webp"],
              "representations" => [%{"type" => "image"}]
            })

          %Tesla.Env{
            status: 200,
            body: body,
            headers:
              [{"content-type", "application/json"}] ++
                Bonfire.Fasp.SignedResponse.headers(200, body, key, peer.remote_id)
          }

        # as rms_fasp's signature check answers a client it does not know: no signature
        status ->
          %Tesla.Env{status: status, body: ""}
      end
    end)
  end

  defp requests do
    receive do
      :features_requested -> 1 + requests()
    after
      0 -> 0
    end
  end

  test "an admin gets the rms details of a registered peer, before rms is enabled", %{
    peer: peer,
    key: key
  } do
    mock_features(peer, key)

    assert {:ok, details} =
             Client.capability_details(peer.local_id, "rms", skip_boundary_check: true)

    assert details == [
             content_types: ["image/png", "image/webp"],
             representations: ["image"],
             content_security_policy_hosts: ["https://fasp.example"]
           ]

    assert 1 == requests()
  end

  test "a second call within the cache time makes no request", %{peer: peer, key: key} do
    mock_features(peer, key)

    assert {:ok, details} =
             Client.capability_details(peer.local_id, "rms", skip_boundary_check: true)

    assert 1 == requests()

    assert {:ok, ^details} =
             Client.capability_details(peer.local_id, "rms", skip_boundary_check: true)

    assert 0 == requests()
  end

  test "a non-admin gets the Admin.check error and no request is made", %{peer: peer, key: key} do
    mock_features(peer, key)

    assert {:error, _} = Client.capability_details(peer.local_id, "rms", [])

    assert {:error, _} =
             Client.capability_details(peer.local_id, "rms",
               current_user: Bonfire.Me.Fake.fake_user!()
             )

    assert 0 == requests()
  end

  test "a provider that answers 401 gives an error, and the peer stays registered", %{
    peer: peer,
    key: key
  } do
    mock_features(peer, key, 401)

    assert {:error, _} =
             Client.capability_details(peer.local_id, "rms", skip_boundary_check: true)

    assert 1 == requests()

    assert %Fasp.Peer{state: :registered} = Adapter.get_peer_by_local_id(peer.local_id, :client)
    refute Client.unrecognised?(%Client.PeerProvider{id: peer.local_id})
  end

  test "control: a capability with no module gives an error and makes no request", %{
    peer: peer,
    key: key
  } do
    mock_features(peer, key)

    assert {:error, _} =
             Client.capability_details(peer.local_id, "callback", skip_boundary_check: true)

    assert 0 == requests()
  end

  test "an unknown or not registered peer is an error" do
    assert {:error, :not_found} =
             Client.capability_details("nope", "rms", skip_boundary_check: true)
  end

  test "the configured map sends rms to Fasp.Media.Capability" do
    assert %{"rms" => Fasp.Media.Capability} = Application.fetch_env!(:fasp_ex, :capabilities)
  end
end
