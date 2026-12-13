defmodule Bonfire.Fasp.RegistrationFlowTest do
  @moduledoc """
  The library's client and provider router run end to end through `Bonfire.Fasp.Adapter` and the database: this instance registers with itself as a pretend FASP on another host (mocked HTTP, answered in process, see `Bonfire.Fasp.Helpers.self_as_fasp!/0`), so it holds one row per side.
  """
  use Bonfire.Fasp.DataCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client.PeerProvider
  alias Bonfire.Fasp.Helpers
  alias Bonfire.Fasp.Provider.PeerClient

  import Bonfire.Fasp.Helpers, only: [rows: 1]

  @opts [skip_boundary_check: true]

  setup do
    host = Helpers.self_as_fasp!()
    # instance settings are cached outside the test sandbox and leak between tests
    Helpers.registration_mode!(:allowlist)
    %{host: host}
  end

  test "the adapter is the one the library is configured with" do
    assert Fasp.Adapter.impl() == Adapter
  end

  test "registers, reads provider_info, refuses an unknown capability and revokes", %{host: host} do
    Helpers.registration_mode!(:open)

    assert {:ok, %Fasp.Peer{role: :client, state: :registered} = server} =
             Bonfire.Fasp.Client.add_provider(host, @opts)

    # the router stored the other half of the registration as a row of the provider side
    assert [%PeerClient{state: :registered, id: provider_local_id, remote_id: provider_remote_id}] =
             rows(:provider)

    assert [%PeerProvider{state: :registered, id: server_local_id}] = rows(:client)
    assert server_local_id == server.local_id

    # the pretend client has its own host, so its Peer is another one: its id is what the FASP gave us
    assert provider_local_id == server.remote_id
    assert provider_remote_id == server.local_id

    # the stored keys sign and verify: provider_info is a signed call both ways
    assert {:ok, %{"name" => name, "capabilities" => [%{"id" => "callback"}]}} =
             Fasp.Client.ProviderInfo.fetch(server)

    assert is_binary(name)

    # no capability is offered yet
    assert {:error, :unknown_capability} =
             Fasp.Client.Capabilities.activate(server, "callback", "1.0")

    assert %Fasp.Peer{capabilities: []} = Adapter.get_peer_by_local_id(server.local_id, :client)

    assert :ok = Fasp.Client.Registration.revoke(server)

    assert {:ok, %Fasp.Peer{state: :revoked}} =
             Fasp.Client.Registration.persist_revocation(server)

    assert [%PeerProvider{state: :revoked}] = rows(:client)
    # the provider side marked its row revoked when it handled the call
    assert [%PeerClient{state: :revoked}] = rows(:provider)

    # a revoked peer no longer authenticates
    assert {:error, _} = Fasp.Client.ProviderInfo.fetch(server)
  end

  test "a closed registration policy registers nothing", %{host: host} do
    assert {:error, :closed} = Bonfire.Fasp.Client.add_provider(host, @opts)
    assert rows(:client) == []
    assert rows(:provider) == []
  end

  test "outgoing calls go through the SSRF protection" do
    Process.delete(:ssrf_allow_hosts)
    Helpers.registration_mode!(:open)

    assert {:error, {:ssrf, _}} = Fasp.Client.Registration.register("http://127.0.0.1:4000")
    assert rows(:client) == []
  end
end
