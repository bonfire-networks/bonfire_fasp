defmodule Bonfire.Fasp.Dance.FaspDanceTest do
  @moduledoc """
  Two real Bonfire instances talking FASP over HTTP, no mocks: instance A (this test's instance, `localhost:4000`) uses instance B (`localhost:4002`) as its FASP.

  The registration is the real one: host-meta.json, then a POST signed with A's ActivityPub service actor key, which B verifies against A's actor fetched over HTTP from A, and B's allow-list. Run with `just test-federation-dance extensions/bonfire_fasp/test/dance`.

  The provider's on/off switch is application config, which both instances share (they run in one VM), so the provider role is on for both while a test runs; the allow-lists live in each instance's own database.
  """
  use Bonfire.Fasp.DanceCase, async: false

  @moduletag :test_instance

  import Bonfire.Common.Config, only: [repo: 0]
  import Ecto.Query, only: [from: 2]
  # A's services page, visited in this process, which calls B over HTTP
  import PhoenixTest
  import Bonfire.UI.Common.Testing.Helpers, only: [conn: 1, fake_account!: 0, fake_admin!: 1]

  @endpoint Application.compile_env!(:bonfire, :endpoint_module)

  alias Bonfire.Common.TestInstanceRepo
  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client
  alias Bonfire.Fasp.Client.DebugCallback, as: ClientDebug
  alias Bonfire.Fasp.DebugCallback
  alias Bonfire.Fasp.Helpers
  alias Bonfire.Fasp.Peer
  alias Bonfire.Fasp.Provider.Registrations

  @opts [skip_boundary_check: true]

  setup do
    a_url = URIs.base_url()
    b_url = TestInstanceRepo.apply(fn -> URIs.base_url() end)
    hosts = [URIs.base_domain(a_url), URIs.base_domain(b_url)]

    Helpers.provider!(true)

    reset_state(hosts)

    on_exit(fn -> reset_state(hosts) end)

    {:ok, a_url: a_url, b_url: b_url}
  end

  # no peers, nobody allow-listed, registration mode as default, on both instances
  defp reset_state(hosts) do
    for instance <- [:a, :b] do
      on_instance(instance, fn ->
        repo().delete_all(Bonfire.Fasp.Client.PeerProvider)
        repo().delete_all(Bonfire.Fasp.Provider.PeerClient)
        Helpers.registration_mode!(:allowlist)

        for host <- hosts do
          Bonfire.Federate.ActivityPub.Instances.remove_from_allowlist(host,
            scope: :instance_wide,
            skip_boundary_check: true
          )
        end

        reset_caches()
      end)
    end
  end

  defp host(url), do: URIs.base_domain(url)
  defp on_instance(:a, fun), do: fun.()
  defp on_instance(:b, fun), do: TestInstanceRepo.apply(fun)

  defp allowlist!(host) do
    assert {:ok, _} =
             Bonfire.Federate.ActivityPub.Instances.add_to_allowlist(host,
               scope: :instance_wide,
               skip_boundary_check: true
             )

    reset_caches()
  end

  defp peers(role) do
    Helpers.rows(role) |> Enum.map(&Peer.to_fasp/1)
  end

  defp peer!(%Fasp.Peer{local_id: local_id, role: role}),
    do: Adapter.get_peer_by_local_id(local_id, role)

  describe "A registers with B as its FASP" do
    test "registered by host-meta and an AP-signed POST, then a signed provider_info", context do
      allowlist_host_on_b!(context)

      assert {:ok, %Fasp.Peer{state: :registered, role: :client} = peer} =
               Client.add_provider(context.b_url, @opts)

      assert %Fasp.Peer{remote_id: server_id, base_url: provider_base_url} = peer!(peer)
      assert server_id != ""
      assert provider_base_url == context.b_url <> "/fasp/provider"

      # B stored us as a provider-role peer, under the ids that cross-match ours
      assert [%Fasp.Peer{state: :registered} = on_b] = on_instance(:b, fn -> peers(:provider) end)
      assert on_b.local_id == peer!(peer).remote_id
      assert on_b.remote_id == peer.local_id
      assert on_b.base_url == context.a_url <> "/fasp/client"
      assert [] = on_instance(:b, fn -> peers(:client) end)

      # a signed request, and a response signed by B that the library verified
      assert {:ok,
              %{"name" => name, "capabilities" => [%{"id" => "callback", "version" => "0.1"}]}} =
               Fasp.Client.ProviderInfo.fetch(peer)

      assert is_binary(name) and name != ""

      assert {:ok, [%{"id" => "callback", "version" => "0.1"}], info} =
               Client.offered_capabilities(peer.local_id, @opts)

      # B's own provider info reaches A
      assert info["name"] == on_instance(:b, fn -> Adapter.provider_info()["name"] end)

      assert info["privacyPolicy"] == [
               %{"url" => context.b_url <> "/privacy", "language" => "en"}
             ]

      # B offers the debug callback capability only: any other is refused by B, and nothing is stored
      assert {:error, :unknown_capability} =
               Client.set_capability(peer.local_id, "no_such_capability", "1", true, @opts)

      assert [] = peer!(peer).capabilities
      assert [] = hd(on_instance(:b, fn -> peers(:provider) end)).capabilities
    end

    test "A's services page shows B's provider info after \"Manage capabilities\"", context do
      allowlist_host_on_b!(context)
      assert {:ok, %Fasp.Peer{state: :registered}} = Client.add_provider(context.b_url, @opts)
      b_name = on_instance(:b, fn -> Adapter.provider_info()["name"] end)

      account = fake_account!()

      conn(user: fake_admin!(account), account: account)
      |> visit("/fasp/services/used")
      |> click_button("[data-role=fasp_load_capabilities]", "Manage capabilities")
      |> assert_has("[data-role=fasp_provider_info]", text: b_name)
      |> assert_has("[data-role=fasp_privacy_policy] a[href='#{context.b_url}/privacy']")
    end

    test "A is refused when B has not allow-listed A, and B stores nothing", context do
      assert {:error, :closed} = Client.add_provider(context.b_url, @opts)

      assert [] = peers(:client)
      assert [] = on_instance(:b, fn -> peers(:provider) end)
      assert {:ok, []} = on_instance(:b, fn -> Registrations.list(@opts) end)
    end

    test "revoking from A: B answers 204, both sides store the revocation, a later signed call is 401",
         context do
      allowlist_host_on_b!(context)
      assert {:ok, %Fasp.Peer{} = peer} = Client.add_provider(context.b_url, @opts)

      # positive first: the signed call works before the revocation
      assert {:ok, %{"capabilities" => [_]}} = Fasp.Client.ProviderInfo.fetch(peer)

      job = %Oban.Job{args: %{"local_id" => peer.local_id}, attempt: 1, max_attempts: 3}
      assert :ok = Client.Workers.RevokeWorker.perform(job)

      assert %Fasp.Peer{state: :revoked} = peer!(peer)
      assert [%Fasp.Peer{state: :revoked}] = on_instance(:b, fn -> peers(:provider) end)

      # B refuses the revoked key, and an unsigned 401 is what the library reports
      assert {:error, {:unsigned_response, 401}} = Fasp.Client.ProviderInfo.fetch(peer)
    end
  end

  describe "both roles at once" do
    test "B registers with A as well, and a signed call each way resolves the right peer and role",
         context do
      allowlist_host_on_b!(context)
      on_instance(:a, fn -> allowlist!(host(context.b_url)) end)

      assert {:ok, %Fasp.Peer{role: :client} = a_client} =
               Client.add_provider(context.b_url, @opts)

      assert {:ok, %Fasp.Peer{role: :client} = b_client} =
               on_instance(:b, fn -> Client.add_provider(context.a_url, @opts) end)

      # each instance has one row per role
      assert [%Fasp.Peer{} = a_provider_row] = peers(:provider)
      assert [%Fasp.Peer{local_id: local_id}] = peers(:client)
      assert local_id == a_client.local_id

      assert {[%Fasp.Peer{} = b_provider_row], [%Fasp.Peer{} = b_client_row]} =
               on_instance(:b, fn -> {peers(:provider), peers(:client)} end)

      assert b_client_row.local_id == b_client.local_id

      # on each instance both rows of the other server share its AP Peer's id (the two sides are told apart by the role), and the ids cross over between the instances
      assert a_client.local_id == a_provider_row.local_id
      assert b_client_row.local_id == b_provider_row.local_id
      refute a_client.local_id == b_client_row.local_id
      assert a_provider_row.local_id == b_client_row.remote_id
      assert a_provider_row.remote_id == b_client_row.local_id
      assert b_provider_row.local_id == a_client.remote_id
      assert b_provider_row.remote_id == a_client.local_id

      # A calls B: B resolves the provider row, signs the answer
      assert {:ok, %{"capabilities" => [_]}} = Fasp.Client.ProviderInfo.fetch(a_client)

      # B calls A: A resolves its provider row (not the client one)
      assert {:ok, %{"capabilities" => [_]}} =
               on_instance(:b, fn -> Fasp.Client.ProviderInfo.fetch(b_client) end)

      # revoking one direction leaves the other working
      job = %Oban.Job{args: %{"local_id" => a_client.local_id}, attempt: 1, max_attempts: 3}
      assert :ok = Client.Workers.RevokeWorker.perform(job)

      assert {:error, {:unsigned_response, 401}} = Fasp.Client.ProviderInfo.fetch(a_client)

      assert {:ok, %{"capabilities" => [_]}} =
               on_instance(:b, fn -> Fasp.Client.ProviderInfo.fetch(b_client) end)

      assert [%Fasp.Peer{state: :registered}] = peers(:provider)
      assert [%Fasp.Peer{state: :revoked}] = on_instance(:b, fn -> peers(:provider) end)
    end
  end

  describe "the debug callback capability" do
    test "A activates callback at B, triggers it, B logs it, and A receives the call back",
         context do
      allowlist_host_on_b!(context)
      assert {:ok, %Fasp.Peer{} = peer} = Client.add_provider(context.b_url, @opts)

      DebugCallback.clear(:client)
      on_instance(:b, fn -> DebugCallback.clear(:provider) end)

      body = %{"dance" => Fasp.Keys.generate_id()}

      # control: B refuses a call while callback is not activated, and logs nothing
      assert {:ok, %{status: 403}} =
               Fasp.SignedRequest.request(peer, :post, "/debug/v0/callback/logs", body)

      assert [] = on_instance(:b, fn -> DebugCallback.list(:provider) end)

      assert {:error, :capability_not_active} =
               ClientDebug.trigger(peer.local_id, [body: body] ++ @opts)

      # the activation succeeds at B, and both sides store it
      assert {:ok, %Fasp.Peer{capabilities: [%{"id" => "callback", "version" => "0.1"}]}} =
               Client.set_capability(peer.local_id, "callback", "0.1", true, @opts)

      assert [%{"id" => "callback"}] = peer!(peer).capabilities

      assert [%Fasp.Peer{capabilities: [%{"id" => "callback"}]}] =
               on_instance(:b, fn -> peers(:provider) end)

      # A asks B to call back: B logs the call (instance, IP, body) ...
      assert {:ok, ^body} = ClientDebug.trigger(peer.local_id, [body: body] ++ @opts)

      a_client_base_url = context.a_url <> "/fasp/client"

      assert [%{peer: ^a_client_base_url, ip: ip, body: ^body}] =
               on_instance(:b, fn -> DebugCallback.list(:provider) end)

      assert is_binary(ip) and ip != ""

      # ... and calls A back with the same body, signed, which A verifies and logs
      assert eventually(fn -> match?([%{body: ^body}], DebugCallback.list(:client)) end)
      assert [%{peer: peer_url, ip: _}] = DebugCallback.list(:client)
      assert peer_url == context.b_url <> "/fasp/provider"
    end
  end

  # the call back is queued: poll briefly
  defp eventually(fun, attempts \\ 50) do
    cond do
      fun.() -> true
      attempts == 0 -> false
      true -> Process.sleep(100) && eventually(fun, attempts - 1)
    end
  end

  defp allowlist_host_on_b!(context) do
    on_instance(:b, fn -> allowlist!(host(context.a_url)) end)
  end
end
