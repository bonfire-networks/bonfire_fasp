defmodule Bonfire.Fasp.Web.ProviderRoutesTest do
  @moduledoc """
  The provider role through the real endpoint: off by default (404 everywhere, no host-meta links), and when on, signed requests verify and responses are signed.
  """
  use Bonfire.Fasp.ConnCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Bonfire.Common.Extend
  alias Bonfire.Common.URIs
  alias Bonfire.Federate.ActivityPub.Simulate
  alias Bonfire.Fasp.Helpers
  alias Bonfire.Fasp.Provider.PeerClient
  alias Bonfire.Fasp.Provider

  @fasp_rel "https://fasp.dev/ns#baseUrl"

  defp provider_url(path \\ ""), do: URIs.base_url() <> "/fasp/provider" <> path

  defp enable_provider, do: Helpers.provider!(true)

  defp json_conn, do: build_conn() |> put_req_header("content-type", "application/json")

  # registers a fediverse server with us (open policy) and returns its key and the `keyid` it signs with
  defp register! do
    Helpers.registration_mode!(:open)
    {key, conn} = post_registration("https://fedi.example.com")
    assert %{"serverId" => server_id, "publicKey" => _} = json_response(conn, 201)
    {key, server_id}
  end

  defp post_registration(base_url) do
    key = Fasp.Keys.generate()

    body =
      Jason.encode!(%{
        "baseUrl" => base_url,
        "faspId" => "client-fasp-id",
        "publicKey" => Fasp.Keys.encode_public_key(key)
      })

    {key, json_conn() |> post("/fasp/provider/registration", body)}
  end

  # the request as a peer signs it, played through the endpoint
  defp signed(method, path, body, {key, keyid}) do
    headers = Bonfire.Fasp.SignedRequest.headers(method, provider_url(path), body, key, keyid)

    conn = Enum.reduce(headers, build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)

    dispatch(conn, @endpoint, method, "/fasp/provider" <> path, body)
  end

  describe "provider disabled (the default)" do
    test "the provider module is disabled by default, and follows the extensions setting live" do
      refute Extend.module_enabled?(Provider)
      assert build_conn() |> get("/.well-known/host-meta.json") |> response(404)

      Helpers.provider!(true)
      assert Extend.module_enabled?(Provider)

      assert %{"links" => [_]} =
               build_conn() |> get("/.well-known/host-meta.json") |> json_response(200)

      assert build_conn() |> get("/fasp/provider/provider_info") |> response(401)

      Helpers.provider!(false)
      refute Extend.module_enabled?(Provider)
      assert build_conn() |> get("/.well-known/host-meta.json") |> response(404)
      assert build_conn() |> get("/fasp/provider/provider_info") |> response(404)
    end

    test "every provider route answers 404" do
      Helpers.registration_mode!(:open)

      assert build_conn() |> get("/fasp/provider/provider_info") |> response(404)
      assert {_key, conn} = post_registration("https://fedi.example.com")
      assert response(conn, 404)
      assert json_conn() |> post("/fasp/provider/registration", "{}") |> response(404)
      assert build_conn() |> delete("/fasp/provider/registration") |> response(404)

      assert json_conn()
             |> post("/fasp/provider/capabilities/callback/1.0/activation", "")
             |> response(404)

      assert Bonfire.Common.Config.repo().all(from(p in PeerClient, select: p.id)) == []
    end

    test "host-meta.json is 404" do
      assert build_conn() |> get("/.well-known/host-meta.json") |> response(404)
    end
  end

  describe "provider enabled" do
    setup do
      enable_provider()
      # instance settings are cached outside the test sandbox and leak between tests
      Helpers.registration_mode!(:allowlist)
      :ok
    end

    test "host-meta.json advertises the provider base URL, and leaves the ActivityPub host-meta alone" do
      conn = build_conn() |> get("/.well-known/host-meta.json")

      assert %{"links" => links} = json_response(conn, 200)
      assert [%{"href" => href}] = Enum.filter(links, &(&1["rel"] == @fasp_rel))
      assert href == provider_url()

      xml = build_conn() |> get("/.well-known/host-meta") |> response(200)
      assert xml =~ ~s(rel="lrdd")
      refute xml =~ "fasp"
    end

    test "host-meta.json advertises the base URL whatever the registration mode" do
      for mode <- [:allowlist, :open, :closed] do
        Helpers.registration_mode!(mode)

        assert %{"links" => [%{"rel" => @fasp_rel}]} =
                 build_conn() |> get("/.well-known/host-meta.json") |> json_response(200)
      end
    end

    test "by default an unsigned registration is refused, even from a host of the allow-list" do
      {_key, conn} = post_registration("https://fedi.example.com")
      assert response(conn, 404)

      Helpers.allowlist_host!("fedi.example.com")

      {_key, conn} = post_registration("https://fedi.example.com")
      assert response(conn, 404)
      assert Bonfire.Common.Config.repo().all(from(p in PeerClient, select: p.id)) == []
    end

    test "open registration accepts any server" do
      Helpers.registration_mode!(:open)

      {_key, conn} = post_registration("https://anyone.example.com")
      assert %{"serverId" => _} = json_response(conn, 201)
    end

    test "closed registration accepts nobody, not even a server of the allow-list" do
      Helpers.allowlist_host!("fedi.example.com")
      Helpers.registration_mode!(:closed)

      {_key, conn} = post_registration("https://fedi.example.com")
      assert response(conn, 404)
    end

    test "an unsigned request to a signed endpoint is 401" do
      assert build_conn() |> get("/fasp/provider/provider_info") |> response(401)
    end

    test "a registered server calls provider_info with a signature and gets a signed response" do
      auth = register!()

      conn = signed(:get, "/provider_info", "", auth)

      assert %{"capabilities" => [%{"id" => "callback"}], "name" => _} = json_response(conn, 200)
      assert [_] = get_resp_header(conn, "content-digest")
      assert [_] = get_resp_header(conn, "signature-input")
      assert [_] = get_resp_header(conn, "signature")
    end

    test "a request signed with an unknown keyid is 401" do
      {key, _server_id} = register!()

      assert signed(:get, "/provider_info", "", {key, "not-a-registered-id"}) |> response(401)
    end

    test "a registered server revokes its registration" do
      {_key, server_id} = auth = register!()

      assert signed(:delete, "/registration", "", auth) |> response(204)

      assert %PeerClient{state: :revoked} =
               Bonfire.Common.Config.repo().get!(PeerClient, server_id)

      assert signed(:get, "/provider_info", "", auth) |> response(401)
    end
  end

  describe "allow-list registration, proven by the ActivityPub signature of the registering server" do
    setup do
      enable_provider()
      # instance settings are cached outside the test sandbox and leak between tests
      Helpers.registration_mode!(:allowlist)
      :ok
    end

    # a remote server with one actor, whose key we hold
    defp new_server do
      n = System.unique_integer([:positive])
      host = "fasp#{n}.local"
      id = "https://#{host}/users/sam"

      {:ok, pem} = ActivityPub.Safety.Keys.generate_rsa_pem()
      {:ok, private_key, public_key} = ActivityPub.Safety.Keys.keypair_from_pem(pem)

      public_key_pem =
        :public_key.pem_entry_encode(:SubjectPublicKeyInfo, public_key)
        |> then(&:public_key.pem_encode([&1]))

      actor =
        Simulate.actor_json(id, "sam", %{
          "publicKey" => %{
            "id" => id <> "#main-key",
            "owner" => id,
            "publicKeyPem" => public_key_pem
          }
        })

      %{
        host: host,
        id: id,
        private_key: private_key,
        actor: actor,
        base_url: "https://#{host}/fasp/client"
      }
    end

    defp serve_actors(servers) do
      actors = Map.new(servers, &{&1.id, &1.actor})

      Tesla.Mock.mock(fn
        %{method: :get, url: url} ->
          case actors do
            %{^url => actor} -> Tesla.Mock.json(actor)
            _ -> %Tesla.Env{status: 404, body: ""}
          end
      end)
    end

    defp registration_json(base_url) do
      Jason.encode!(%{
        "baseUrl" => base_url,
        "faspId" => "client-fasp-id",
        "publicKey" => Fasp.Keys.encode_public_key(Fasp.Keys.generate())
      })
    end

    # posts `body` to the real endpoint, with a draft-cavage signature by the actor of `signer` over the digest of `signed_body`
    defp post_signed_registration(signer, body, signed_body \\ nil) do
      signed_body = signed_body || body
      path = "/fasp/provider/registration"
      host = URI.parse(URIs.base_url()).host
      date = Calendar.strftime(DateTime.utc_now(), "%a, %d %b %Y %H:%M:%S GMT")
      digest = "SHA-256=" <> Base.encode64(:crypto.hash(:sha256, signed_body))

      signature =
        HTTPSignatures.sign(signer.private_key, signer.id <> "#main-key", %{
          "(request-target)": "post #{path}",
          host: host,
          date: date,
          digest: digest
        })

      %{build_conn() | host: host, req_headers: [{"host", host}]}
      |> put_req_header("date", date)
      |> put_req_header("digest", digest)
      |> put_req_header("signature", signature)
      |> put_req_header("content-type", "application/json")
      |> post(path, body)
    end

    test "signed by an actor of the allow-listed host that the baseUrl names: 201" do
      server = new_server()
      serve_actors([server])
      Helpers.allowlist_host!(server.host)

      conn = post_signed_registration(server, registration_json(server.base_url))

      assert %{"serverId" => server_id, "publicKey" => _} = json_response(conn, 201)

      assert %Fasp.Peer{role: :provider, base_url: base_url} =
               Bonfire.Fasp.Adapter.get_peer_by_local_id(server_id, :provider)

      assert base_url == server.base_url
    end

    test "signed by an actor of a host that is not in the allow-list: 404" do
      server = new_server()
      serve_actors([server])

      conn = post_signed_registration(server, registration_json(server.base_url))

      assert response(conn, 404)
      assert Bonfire.Common.Config.repo().all(from(p in PeerClient, select: p.id)) == []
    end

    test "signed by a host that claims the baseUrl of another host of the allow-list: 404" do
      signer = new_server()
      victim = new_server()
      serve_actors([signer, victim])
      Helpers.allowlist_host!(signer.host)
      Helpers.allowlist_host!(victim.host)

      conn = post_signed_registration(signer, registration_json(victim.base_url))

      assert response(conn, 404)
      assert Bonfire.Common.Config.repo().all(from(p in PeerClient, select: p.id)) == []
    end

    test "unsigned, from a host of the allow-list: 404" do
      server = new_server()
      serve_actors([server])
      Helpers.allowlist_host!(server.host)

      conn =
        json_conn() |> post("/fasp/provider/registration", registration_json(server.base_url))

      assert response(conn, 404)
      assert Bonfire.Common.Config.repo().all(from(p in PeerClient, select: p.id)) == []
    end

    test "a body other than the one the digest was signed over: 404" do
      server = new_server()
      serve_actors([server])
      Helpers.allowlist_host!(server.host)

      body = registration_json(server.base_url)
      assert %{"serverId" => _} = post_signed_registration(server, body) |> json_response(201)

      conn =
        post_signed_registration(
          server,
          registration_json(server.base_url),
          registration_json("https://elsewhere.example.com/fasp/client")
        )

      assert response(conn, 404)
    end

    test "open mode still accepts an unsigned registration" do
      Helpers.registration_mode!(:open)
      server = new_server()

      conn =
        json_conn() |> post("/fasp/provider/registration", registration_json(server.base_url))

      assert %{"serverId" => _} = json_response(conn, 201)
    end
  end

  describe "Bonfire.Fasp.Web.Plugs.RawBody" do
    alias Bonfire.Fasp.Web.Plugs.RawBody

    test "hands the raw body the endpoint stored to the signature check" do
      conn = Plug.Test.conn(:post, "/") |> Plug.Conn.put_private(:bonfire_raw_body, ~s({"a": 1}))

      assert RawBody.call(conn, RawBody.init([])).assigns.fasp_raw_body == ~s({"a": 1})
    end

    test "leaves a request without a stored body alone" do
      conn = Plug.Test.conn(:get, "/")

      refute Map.has_key?(RawBody.call(conn, RawBody.init([])).assigns, :fasp_raw_body)
    end
  end
end
