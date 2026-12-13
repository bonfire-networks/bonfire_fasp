defmodule Bonfire.Fasp.DerivedKeyTest do
  @moduledoc """
  Our key in a registration is never stored: it is the Ed25519 key `ActivityPub.Safety.Keys.ed25519_keypair/1` derives from the service actor's RSA key, the same one for every registration of both sides.
  """
  use Bonfire.Fasp.DataCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Peer

  defp repo, do: Bonfire.Common.Config.repo()

  defp service_key do
    {:ok, actor} = ActivityPub.Utils.service_actor()
    {:ok, {public, private}} = ActivityPub.Safety.Keys.ed25519_keypair(actor)
    {:ed_pri, :ed25519, public, private}
  end

  defp insert!(attrs \\ %{}) do
    {:ok, stored} =
      Adapter.insert_peer(
        struct!(
          %Fasp.Peer{
            role: :client,
            base_url: "https://fasp.example.com/fasp",
            local_id: "ignored",
            remote_id: "their-id",
            private_key: Fasp.Keys.generate(),
            remote_public_key: {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)},
            capabilities: [],
            state: :registered
          },
          attrs
        )
      )

    stored
  end

  test "a stored peer's private key is the service actor's Ed25519 key, whatever key it was given" do
    stored = insert!()

    assert stored.private_key == service_key()
    assert Adapter.get_peer_by_local_id(stored.local_id, :client).private_key == service_key()
  end

  test "it is the same on every call and for both sides of one server" do
    as_fasp = insert!(%{role: :client})
    as_client = insert!(%{role: :provider})
    other = insert!(%{base_url: "https://other.example.com/fasp"})

    keys =
      for peer <- [as_fasp, as_client, other],
          do: Adapter.get_peer_by_local_id(peer.local_id, peer.role).private_key

    assert [key] = Enum.uniq(keys)
    assert {:ed_pri, :ed25519, _, <<_::binary-size(32)>>} = key
  end

  test "no private key is a column of either side" do
    for module <- [Bonfire.Fasp.Client.PeerProvider, Bonfire.Fasp.Provider.PeerClient] do
      refute :private_key in module.__schema__(:fields)
    end

    stored = insert!()
    row = repo().get!(Bonfire.Fasp.Client.PeerProvider, stored.local_id)
    refute Map.has_key?(row, :private_key)
  end

  test "the adapter's private_key/0 is that key, and Peer.private_key/0 too" do
    assert Adapter.private_key() == service_key()
    assert Peer.private_key() == service_key()
  end

  test "the publicKey of a registration request is the public half of that key" do
    test = self()
    Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])
    key = Fasp.Keys.encode_public_key(Fasp.Keys.generate())

    Tesla.Mock.mock(fn
      %{method: :get, url: "https://fasp.example.com/.well-known/host-meta.json"} ->
        Tesla.Mock.json(%{
          "links" => [
            %{"rel" => "https://fasp.dev/ns#baseUrl", "href" => "https://fasp.example.com/fasp"}
          ]
        })

      %{method: :post, url: "https://fasp.example.com/fasp/registration", body: body} ->
        send(test, {:public_key, Jason.decode!(body)["publicKey"]})
        Tesla.Mock.json(%{"serverId" => "id-at-the-fasp", "publicKey" => key}, status: 201)
    end)

    assert {:ok, %Fasp.Peer{} = peer} =
             Bonfire.Fasp.Client.add_provider("fasp.example.com", skip_boundary_check: true)

    assert_received {:public_key, sent}
    assert sent == Fasp.Keys.encode_public_key(service_key())
    assert peer.private_key == service_key()
  end

  test "a pending peer completed later sends the same publicKey as its first request" do
    test = self()
    Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])
    key = Fasp.Keys.encode_public_key(Fasp.Keys.generate())

    Tesla.Mock.mock(fn
      %{method: :get, url: "https://fasp.example.com/.well-known/host-meta.json"} ->
        Tesla.Mock.json(%{
          "links" => [
            %{"rel" => "https://fasp.dev/ns#baseUrl", "href" => "https://fasp.example.com/fasp"}
          ]
        })

      %{method: :post, url: "https://fasp.example.com/fasp/registration", body: body} ->
        send(test, {:public_key, Jason.decode!(body)["publicKey"]})

        if Process.get(:completed?),
          do: Tesla.Mock.json(%{"serverId" => "id-at-the-fasp", "publicKey" => key}, status: 201),
          else:
            Tesla.Mock.json(%{"manualRegistration" => "https://fasp.example.com/sign_up"},
              status: 403
            )
    end)

    assert {:manual_required, url} =
             Bonfire.Fasp.Client.add_provider("fasp.example.com", skip_boundary_check: true)

    assert_received {:public_key, first}

    %{"return_to_server" => return_id} =
      url |> URI.parse() |> Map.get(:query) |> URI.decode_query()

    Process.put(:completed?, true)

    assert {:ok, _} =
             Bonfire.Fasp.Client.complete_registration(return_id, skip_boundary_check: true)

    assert_received {:public_key, second}
    assert first == second
  end

  describe "when the RSA key of the service actor is replaced" do
    # the key the way an instance would get a new one: another RSA key stored for the service character, and the cached actor dropped
    defp replace_rsa_key! do
      import Ecto.Query, only: [from: 2]
      {:ok, actor} = ActivityPub.Utils.service_actor()
      {:ok, pem} = ActivityPub.Safety.Keys.generate_rsa_pem()

      {1, _} =
        repo().update_all(
          from(a in Bonfire.Data.ActivityPub.Actor, where: a.id == ^actor.pointer_id),
          set: [signing_key: pem]
        )

      ActivityPub.Actor.invalidate_cache(actor)
    end

    test "our key follows it, in the stored peers too" do
      before_key = service_key()
      stored = insert!()
      assert Adapter.get_peer_by_local_id(stored.local_id, :client).private_key == before_key

      replace_rsa_key!()

      refute service_key() == before_key
      assert Peer.private_key() == service_key()
      assert Adapter.get_peer_by_local_id(stored.local_id, :client).private_key == service_key()
    end

    test "a FASP that answers 401 to a call signed with the new key is marked as not recognising us" do
      stored = insert!(%{capabilities: [%{"id" => "rms", "version" => "0.1"}]})
      replace_rsa_key!()

      assert nil ==
               Bonfire.Fasp.Client.cached_capability_call(
                 Peer.get(stored.local_id, :client),
                 :features,
                 fn _ -> {:error, {:unsigned_response, 401}} end
               )

      assert %Fasp.Peer{state: :unrecognised} =
               Adapter.get_peer_by_local_id(stored.local_id, :client)

      assert [] == Bonfire.Fasp.Client.peers_with_capability("rms")
    end
  end
end
