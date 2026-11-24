defmodule Bonfire.Fasp.Web.ProviderRoutesTest do
  @moduledoc """
  The provider role through the real endpoint: off by default (404 everywhere, no host-meta links), and when on, signed requests verify and responses are signed.
  """
  use Bonfire.Fasp.ConnCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.Helpers
  alias Bonfire.Fasp.Peer
  alias Bonfire.Fasp.Provider

  @fasp_rel "https://fasp.dev/ns#baseUrl"

  defp provider_url(path \\ ""), do: URIs.base_url() <> "/fasp/provider" <> path

  defp enable_provider, do: Process.put([:bonfire_fasp, :provider_enabled], true)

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
    test "is not enabled unless asked for" do
      refute Provider.enabled?()
      Process.put([:bonfire_fasp, :provider_enabled], true)
      assert Provider.enabled?()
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

      assert Bonfire.Common.Config.repo().all(from(p in Peer, select: p.id)) == []
    end

    test "host-meta.json has no FASP links" do
      conn = build_conn() |> get("/.well-known/host-meta.json")

      assert %{"links" => []} = json_response(conn, 200)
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

    test "by default only a server of the allow-list may register" do
      {_key, conn} = post_registration("https://fedi.example.com")
      assert response(conn, 404)
      assert Bonfire.Common.Config.repo().all(from(p in Peer, select: p.id)) == []

      Helpers.allowlist_host!("fedi.example.com")

      {_key, conn} = post_registration("https://fedi.example.com")
      assert %{"serverId" => _} = json_response(conn, 201)

      {_key, conn} = post_registration("https://other.example.com")
      assert response(conn, 404)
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

      assert %{"capabilities" => [], "name" => _} = json_response(conn, 200)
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

      assert %Peer{state: :revoked} =
               Bonfire.Common.Config.repo().get_by!(Peer, local_id: server_id)

      assert signed(:get, "/provider_info", "", auth) |> response(401)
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
