defmodule Bonfire.Fasp.AdapterTest do
  use Bonfire.Fasp.DataCase, async: false

  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client.PeerProvider
  alias Bonfire.Fasp.Helpers
  alias Bonfire.Fasp.Provider.PeerClient

  defp repo, do: Bonfire.Common.Config.repo()

  # the `local_id` given is not used: a stored peer's `local_id` is the id of the AP Peer of its host
  defp peer(attrs \\ %{}) do
    struct!(
      %Fasp.Peer{
        role: :client,
        base_url: "https://fasp.example.com/api",
        local_id: Fasp.Keys.generate_id(),
        remote_id: "their-id",
        private_key: Fasp.Keys.generate(),
        remote_public_key: {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)},
        capabilities: [],
        state: :registered
      },
      attrs
    )
  end

  defp insert!(attrs \\ %{}) do
    {:ok, stored} = Adapter.insert_peer(peer(attrs))
    stored
  end

  defp ap_peer(row), do: Bonfire.Federate.ActivityPub.Instances.get_by_id(row.id)

  describe "insert_peer/1 and get_peer_by_local_id/2" do
    test "round trip keeps the fields, the local id is the id of the AP Peer" do
      peer = peer(%{capabilities: [%{"id" => "callback", "version" => "1.0"}]})

      assert {:ok, stored} = Adapter.insert_peer(peer)
      assert stored.local_id != peer.local_id
      assert byte_size(stored.local_id) == 26
      assert stored.base_url == peer.base_url
      assert stored.remote_id == peer.remote_id
      assert stored.remote_public_key == peer.remote_public_key
      assert stored.capabilities == peer.capabilities
      assert stored.state == :registered
      assert stored.role == :client

      assert Adapter.get_peer_by_local_id(stored.local_id, :client) == stored
    end

    test "returns nil for an unknown or missing id" do
      assert Adapter.get_peer_by_local_id("nope", :client) == nil
      assert Adapter.get_peer_by_local_id(nil, :client) == nil
    end

    test "a pending peer with no remote id or key is stored" do
      stored = insert!(%{state: :pending_manual, remote_id: nil, remote_public_key: nil})

      assert %Fasp.Peer{state: :pending_manual, remote_id: nil, remote_public_key: nil} =
               Adapter.get_peer_by_local_id(stored.local_id, :client)
    end

    test "the public key is stored as its raw 32 bytes" do
      peer = peer()
      stored = insert!(%{remote_public_key: peer.remote_public_key})

      row = repo().get!(PeerProvider, stored.local_id)
      assert row.remote_public_key == elem(peer.remote_public_key, 2)
      assert byte_size(row.remote_public_key) == 32
    end
  end

  describe "update_peer/2" do
    test "stores capabilities and state, leaving the rest" do
      stored = insert!()
      capabilities = [%{"id" => "callback", "version" => "1.0"}]

      assert {:ok, updated} =
               Adapter.update_peer(stored, %{capabilities: capabilities, state: :revoked})

      assert updated == %{stored | capabilities: capabilities, state: :revoked}
      assert Adapter.get_peer_by_local_id(stored.local_id, :client) == updated
    end

    test "completes a pending peer with the id and key tuple the other side sent" do
      pending = insert!(%{state: :pending_manual, remote_id: nil, remote_public_key: nil})
      public_key = {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)}

      assert {:ok, updated} =
               Adapter.update_peer(pending, %{
                 remote_id: "server-id",
                 remote_public_key: public_key,
                 state: :registered
               })

      assert updated.remote_public_key == public_key
      assert Adapter.get_peer_by_local_id(pending.local_id, :client) == updated
    end

    test "a peer that is not stored is an error" do
      assert {:error, :not_found} = Adapter.update_peer(peer(), %{state: :revoked})
    end
  end

  describe "insert_peer/1 finds or creates the AP Peer of the FASP's host" do
    test "the row's id is a Peer with the host's base URI and hostname" do
      stored = insert!(%{base_url: "https://fasp.example.com/fasp"})

      row = repo().get!(PeerProvider, stored.local_id)
      assert row.base_path == "/fasp"
      assert {:ok, ap} = ap_peer(row)
      assert ap.id == stored.local_id
      assert ap.ap_base_uri == "https://fasp.example.com"
      assert ap.display_hostname == "fasp.example.com"
      assert stored.base_url == "https://fasp.example.com/fasp"
    end

    test "a port stays part of the Peer" do
      stored = insert!(%{base_url: "http://localhost:3000/fasp"})

      row = repo().get!(PeerProvider, stored.local_id)
      assert {:ok, %{ap_base_uri: "http://localhost:3000"}} = ap_peer(row)
      assert stored.base_url == "http://localhost:3000/fasp"
    end

    test "a server that is both our FASP and our client shares one Peer, with a row in each side" do
      as_fasp = insert!(%{role: :client})
      as_client = insert!(%{role: :provider})

      assert as_fasp.local_id == as_client.local_id
      assert repo().get!(PeerProvider, as_fasp.local_id)
      assert repo().get!(PeerClient, as_client.local_id)
    end

    test "two hosts are two Peers" do
      one = insert!(%{base_url: "https://one.example.com/api"})
      two = insert!(%{base_url: "https://two.example.com/api"})

      refute one.local_id == two.local_id
    end

    test "an AP Peer that exists for the host is reused" do
      {:ok, existing} =
        Bonfire.Federate.ActivityPub.Instances.get_or_create("https://known.example.com")

      stored = insert!(%{base_url: "https://known.example.com/fasp"})

      assert stored.local_id == existing.id
    end

    test "update_peer/2 changes the row of the side its role names, not the other" do
      as_fasp = insert!(%{role: :client})
      as_client = insert!(%{role: :provider})

      assert {:ok, _} = Adapter.update_peer(as_fasp, %{state: :revoked})

      assert repo().get!(PeerProvider, as_fasp.local_id).state == :revoked
      assert repo().get!(PeerClient, as_client.local_id).state == :registered
    end

    test "a base URL on this instance's own host is an error, not a raise" do
      assert {:error, _} =
               Adapter.insert_peer(peer(%{base_url: URIs.base_url() <> "/fasp/provider"}))
    end

    test "the cache of the peer is dropped on insert and update" do
      stored = insert!()
      row = Bonfire.Fasp.Peer.get(stored.local_id, :client)
      Bonfire.Fasp.Client.cached_capability_call(row, :k, fn _ -> {:ok, 1} end)
      assert 1 == Bonfire.Fasp.Client.cached_capability_call(row, :k, fn _ -> {:ok, 2} end)

      {:ok, _} = Adapter.insert_peer(peer())
      assert 3 == Bonfire.Fasp.Client.cached_capability_call(row, :k, fn _ -> {:ok, 3} end)

      {:ok, _} = Adapter.update_peer(stored, %{state: :revoked})
      assert 4 == Bonfire.Fasp.Client.cached_capability_call(row, :k, fn _ -> {:ok, 4} end)
    end
  end

  describe "get_peer_by_local_id/2 reads the side of the role by primary key" do
    test "a FASP we use is found as :client only, a server using us as :provider only" do
      as_fasp = insert!(%{role: :client, base_url: "https://one.example.com/api"})
      as_client = insert!(%{role: :provider, base_url: "https://two.example.com/api"})

      assert %Fasp.Peer{role: :client} = Adapter.get_peer_by_local_id(as_fasp.local_id, :client)
      assert nil == Adapter.get_peer_by_local_id(as_fasp.local_id, :provider)

      assert %Fasp.Peer{role: :provider} =
               Adapter.get_peer_by_local_id(as_client.local_id, :provider)

      assert nil == Adapter.get_peer_by_local_id(as_client.local_id, :client)
    end

    test "a server on both sides is found on each, as that side's peer" do
      as_fasp = insert!(%{role: :client, capabilities: [%{"id" => "rms", "version" => "0.1"}]})
      insert!(%{role: :provider})

      assert %Fasp.Peer{role: :client, capabilities: [_]} =
               Adapter.get_peer_by_local_id(as_fasp.local_id, :client)

      assert %Fasp.Peer{role: :provider, capabilities: []} =
               Adapter.get_peer_by_local_id(as_fasp.local_id, :provider)
    end

    test "an unknown id, a value that is no id and a non-binary give nil" do
      assert nil == Adapter.get_peer_by_local_id("nope", :client)
      assert nil == Adapter.get_peer_by_local_id("nope", :provider)
      assert nil == Adapter.get_peer_by_local_id(String.duplicate("x", 26), :client)
      assert nil == Adapter.get_peer_by_local_id(nil, :client)
    end
  end

  describe "registering again replaces the row of the same host and side" do
    test "the same id keeps, the new state and keys replace the old" do
      first = insert!(%{state: :pending_manual})
      second = insert!(%{state: :registered, remote_id: "newer"})

      assert first.local_id == second.local_id

      assert %Fasp.Peer{state: :registered, remote_id: "newer"} =
               Adapter.get_peer_by_local_id(second.local_id, :client)

      assert 1 == repo().aggregate(PeerProvider, :count)
    end

    test "the cache of the id is dropped" do
      first = insert!()
      row = Bonfire.Fasp.Peer.get(first.local_id, :client)
      Bonfire.Fasp.Client.cached_capability_call(row, :k, fn _ -> {:ok, 1} end)

      second = insert!()

      assert first.local_id == second.local_id
      assert 2 == Bonfire.Fasp.Client.cached_capability_call(row, :k, fn _ -> {:ok, 2} end)
    end

    test "two pending sign-ups of one FASP leave one row" do
      insert!(%{state: :pending_manual})
      last = insert!(%{state: :pending_manual, remote_id: "last"})

      assert [%{id: id, remote_id: "last"}] = repo().all(PeerProvider)
      assert id == last.local_id
    end

    test "the row of the other side for that host is untouched" do
      as_client = insert!(%{role: :provider, remote_id: "client-side"})
      insert!(%{role: :client})
      insert!(%{role: :client})

      assert [%{id: id, remote_id: "client-side"}] = repo().all(PeerClient)
      assert id == as_client.local_id
    end
  end

  describe "base_url/1" do
    test "is the instance base URL with the path of the role" do
      assert Adapter.base_url(:client) == URIs.base_url() <> "/fasp/client"
      assert Adapter.base_url(:provider) == URIs.base_url() <> "/fasp/provider"
    end
  end

  describe "provider_info/0" do
    test "has the instance name, privacy policy and the debug callback capability (on in the test env)" do
      Process.put([:bonfire, :ui, :theme, :instance_name], "Fasp Test Instance")

      info = Adapter.provider_info()

      assert info["name"] == "Fasp Test Instance"
      assert info["capabilities"] == [%{"id" => "callback", "version" => "0.1"}]
      assert [%{"url" => url, "language" => "en"}] = info["privacyPolicy"]
      assert url == URIs.base_url() <> "/privacy"
    end

    test "offers no capability when the config key of the debug callback is off" do
      Process.put([:bonfire_fasp, :debug_callback_enabled], false)

      assert Adapter.provider_info()["capabilities"] == []
    end

    test "has the contact email only when the instance has one" do
      refute Map.has_key?(Adapter.provider_info(), "contactEmail")

      Process.put(
        [:bonfire, :ui, :theme, :instance_welcome, :invite_contact_email],
        "admin@example.com"
      )

      assert Adapter.provider_info()["contactEmail"] == "admin@example.com"
    end
  end

  describe "registration_policy/2" do
    @params %{"baseUrl" => "https://fedi.example.com"}

    # instance settings are cached outside the test sandbox and leak between tests
    setup do
      Helpers.registration_mode!(:allowlist)
      %{conn: Plug.Test.conn(:post, "/fasp/provider/registration")}
    end

    test "is the allow-list by default: closed for a server that is not in it", %{conn: conn} do
      assert Adapter.registration_policy(@params, conn) == :closed
    end

    test "the allow-list is closed for an unsigned request, even from a host in it", %{conn: conn} do
      Helpers.allowlist_host!("fedi.example.com")

      assert Adapter.registration_policy(@params, conn) == :closed

      assert Adapter.registration_policy(%{"baseUrl" => "https://other.example.com"}, conn) ==
               :closed
    end

    test "the allow-list is closed without a base URL", %{conn: conn} do
      Helpers.allowlist_host!("fedi.example.com")

      assert Adapter.registration_policy(%{}, conn) == :closed
      assert Adapter.registration_policy(%{"baseUrl" => 42}, conn) == :closed
    end

    test "open accepts anyone, signed or not", %{conn: conn} do
      Helpers.registration_mode!(:open)

      assert Adapter.registration_policy(@params, conn) == :open
      assert Adapter.registration_policy(%{}, conn) == :open
    end

    test "closed accepts nobody, even an allow-listed server", %{conn: conn} do
      Helpers.allowlist_host!("fedi.example.com")
      Helpers.registration_mode!(:closed)

      assert Adapter.registration_policy(@params, conn) == :closed
    end

    test "an unknown mode counts as closed", %{conn: conn} do
      Helpers.registration_mode!(:whatever)

      assert Adapter.registration_policy(@params, conn) == :closed
    end
  end
end
