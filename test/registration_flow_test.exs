defmodule Bonfire.Fasp.RegistrationFlowTest do
  @moduledoc """
  The library's client and provider router run end to end through `Bonfire.Fasp.Adapter` and the database: this instance registers with itself (mocked HTTP, answered in process), so it holds one row per role.
  """
  use Bonfire.Fasp.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Peer

  defp repo, do: Bonfire.Common.Config.repo()

  defp rows(role), do: repo().all(from(p in Peer, where: p.role == ^role))

  setup do
    %URI{host: host, port: port} = URI.parse(URIs.base_url())
    Process.put(:ssrf_allow_hosts, ["#{host}:#{port}"])
    Bonfire.Fasp.TestHost.mock()
    # instance settings are cached outside the test sandbox and leak between tests
    Bonfire.Fasp.Helpers.registration_mode!(:allowlist)
    :ok
  end

  test "the adapter is the one the library is configured with" do
    assert Fasp.Adapter.impl() == Adapter
  end

  test "registers, reads provider_info, refuses an unknown capability and revokes" do
    Bonfire.Fasp.Helpers.registration_mode!(:open)

    assert {:ok, %Fasp.Peer{role: :client, state: :registered} = server} =
             Fasp.Client.Registration.register(URIs.base_url())

    # the router stored the other half of the registration as a provider row
    assert [%Peer{state: :registered, local_id: provider_local_id, remote_id: provider_remote_id}] =
             rows(:provider)

    assert [%Peer{state: :registered, local_id: server_local_id}] = rows(:client)
    assert server_local_id == server.local_id
    assert provider_local_id == server.remote_id
    assert provider_remote_id == server.local_id

    # the stored keys sign and verify: provider_info is a signed call both ways
    assert {:ok, %{"name" => name, "capabilities" => [%{"id" => "callback"}]}} =
             Fasp.Client.ProviderInfo.fetch(server)

    assert is_binary(name)

    # no capability is offered yet
    assert {:error, :unknown_capability} =
             Fasp.Client.Capabilities.activate(server, "callback", "1.0")

    assert %Fasp.Peer{capabilities: []} = Adapter.get_peer_by_local_id(server.local_id)

    assert :ok = Fasp.Client.Registration.revoke(server)

    assert {:ok, %Fasp.Peer{state: :revoked}} =
             Fasp.Client.Registration.persist_revocation(server)

    assert [%Peer{state: :revoked}] = rows(:client)
    # the provider side marked its row revoked when it handled the call
    assert [%Peer{state: :revoked}] = rows(:provider)

    # a revoked peer no longer authenticates
    assert {:error, _} = Fasp.Client.ProviderInfo.fetch(server)
  end

  test "a closed registration policy registers nothing" do
    assert {:error, :closed} = Fasp.Client.Registration.register(URIs.base_url())
    assert rows(:client) == []
    assert rows(:provider) == []
  end

  test "outgoing calls go through the SSRF protection" do
    Process.delete(:ssrf_allow_hosts)
    Bonfire.Fasp.Helpers.registration_mode!(:open)

    assert {:error, {:ssrf, _}} = Fasp.Client.Registration.register("http://127.0.0.1:4000")
    assert rows(:client) == []
  end
end
