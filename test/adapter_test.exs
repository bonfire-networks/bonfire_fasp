defmodule Bonfire.Fasp.AdapterTest do
  use Bonfire.Fasp.DataCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Helpers
  alias Bonfire.Fasp.Peer

  defp repo, do: Bonfire.Common.Config.repo()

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

  describe "insert_peer/1 and get_peer_by_local_id/1" do
    test "round trip keeps every field, with the key tuples intact" do
      peer = peer(%{capabilities: [%{"id" => "callback", "version" => "1.0"}]})

      assert {:ok, stored} = Adapter.insert_peer(peer)
      assert stored == peer
      assert Adapter.get_peer_by_local_id(peer.local_id) == peer
    end

    test "returns nil for an unknown or missing id" do
      assert Adapter.get_peer_by_local_id("nope") == nil
      assert Adapter.get_peer_by_local_id(nil) == nil
    end

    test "the private key is stored as its raw 32 bytes and kept out of inspect output" do
      peer = peer()
      {:ok, _} = Adapter.insert_peer(peer)
      {:ed_pri, :ed25519, _public, private} = peer.private_key

      row = repo().one!(from(p in Peer, where: p.local_id == ^peer.local_id))
      assert row.private_key == private
      assert byte_size(row.private_key) == 32
      refute inspect(row) =~ inspect(private)
      assert row.remote_public_key == elem(peer.remote_public_key, 2)
    end

    test "a pending peer with no remote id or key is stored" do
      pending = peer(%{state: :pending_manual, remote_id: nil, remote_public_key: nil})

      assert {:ok, _} = Adapter.insert_peer(pending)
      assert Adapter.get_peer_by_local_id(pending.local_id) == pending
    end

    test "a second peer with the same local id is refused" do
      peer = peer()
      assert {:ok, _} = Adapter.insert_peer(peer)
      assert {:error, %Ecto.Changeset{errors: errors}} = Adapter.insert_peer(peer)
      assert Keyword.has_key?(errors, :local_id)
    end
  end

  describe "update_peer/2" do
    test "stores capabilities and state, leaving the rest" do
      peer = peer()
      {:ok, _} = Adapter.insert_peer(peer)
      capabilities = [%{"id" => "callback", "version" => "1.0"}]

      assert {:ok, updated} =
               Adapter.update_peer(peer, %{capabilities: capabilities, state: :revoked})

      assert updated == %{peer | capabilities: capabilities, state: :revoked}
      assert Adapter.get_peer_by_local_id(peer.local_id) == updated
    end

    test "completes a pending peer with the id and key tuple the other side sent" do
      pending = peer(%{state: :pending_manual, remote_id: nil, remote_public_key: nil})
      {:ok, _} = Adapter.insert_peer(pending)
      public_key = {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)}

      assert {:ok, updated} =
               Adapter.update_peer(pending, %{
                 remote_id: "server-id",
                 remote_public_key: public_key,
                 state: :registered
               })

      assert updated.remote_public_key == public_key
      assert Adapter.get_peer_by_local_id(pending.local_id) == updated
    end

    test "a peer that is not stored is an error" do
      assert {:error, :not_found} = Adapter.update_peer(peer(), %{state: :revoked})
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
