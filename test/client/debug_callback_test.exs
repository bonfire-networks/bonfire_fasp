defmodule Bonfire.Fasp.Client.DebugCallbackTest do
  @moduledoc """
  The client side of the debug `callback` capability through the real endpoint: `POST /fasp/client/debug/v0/callback/responses` is signed, only from a FASP whose `callback` is active, is logged and answered 201. The "Test callback" call to the FASP is `Bonfire.Fasp.Client.DebugCallback.trigger/2`.
  """
  use Bonfire.Fasp.ConnCase, async: false

  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client.DebugCallback, as: ClientDebug
  alias Bonfire.Fasp.DebugCallback

  @path "/fasp/client/debug/v0/callback/responses"

  setup do
    DebugCallback.clear(:client)
    :ok
  end

  # a FASP we use, as `{peer, key}`: the key is the one the FASP signs with, `peer.local_id` the keyid
  defp fasp!(capabilities, role \\ :client) do
    key = Fasp.Keys.generate()

    {:ok, peer} =
      Adapter.insert_peer(%Fasp.Peer{
        role: role,
        base_url: "https://fasp.example.com/fasp",
        local_id: Fasp.Keys.generate_id(),
        remote_id: "our-id-at-the-fasp",
        private_key: Fasp.Keys.generate(),
        remote_public_key: {:ed_pub, :ed25519, elem(key, 2)},
        capabilities: capabilities,
        state: :registered
      })

    {peer, key}
  end

  defp callback_capability, do: [%{"id" => "callback", "version" => "0.1"}]

  defp signed_post({peer, key}, body) do
    url = URIs.base_url() <> @path
    headers = Bonfire.Fasp.SignedRequest.headers(:post, url, body, key, peer.local_id)
    conn = Enum.reduce(headers, build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)

    dispatch(conn, @endpoint, :post, @path, body)
  end

  defp logs, do: elem(ClientDebug.logs(skip_boundary_check: true), 1)

  test "from a FASP whose callback is active: 201, signed, logged" do
    fasp = fasp!(callback_capability())

    conn = signed_post(fasp, Jason.encode!(%{"hello" => "world"}))

    assert response(conn, 201) == ""
    assert [_] = get_resp_header(conn, "content-digest")
    assert [_] = get_resp_header(conn, "signature")

    assert [
             %{
               at: %DateTime{},
               peer: "https://fasp.example.com/fasp",
               ip: "127.0.0.1",
               body: %{"hello" => "world"}
             }
           ] =
             logs()
  end

  test "an empty body is logged without a body" do
    fasp = fasp!(callback_capability())

    assert signed_post(fasp, "") |> response(201)
    assert [%{body: nil}] = logs()
  end

  test "unsigned: 401, nothing is logged" do
    fasp!(callback_capability())

    assert build_conn()
           |> put_req_header("content-type", "application/json")
           |> post(@path, "{}")
           |> response(401)

    assert logs() == []
  end

  test "from a FASP whose callback is not active: 403, nothing is logged" do
    fasp = fasp!([])

    assert signed_post(fasp, "{}") |> response(403)
    assert logs() == []
  end

  test "signed as a client of ours (the other role): 401" do
    fasp = fasp!(callback_capability(), :provider)

    assert signed_post(fasp, "{}") |> response(401)
    assert logs() == []
  end

  describe "trigger/2" do
    test "needs an instance admin" do
      {peer, _key} = fasp!(callback_capability())

      assert {:error, :unauthorized} = ClientDebug.trigger(peer.local_id)
      assert {:error, :unauthorized} = ClientDebug.logs()
    end

    test "refuses a FASP whose callback is not active, without calling it" do
      {peer, _key} = fasp!([])
      Tesla.Mock.mock(fn _ -> flunk("the FASP must not be called") end)

      assert {:error, :capability_not_active} =
               ClientDebug.trigger(peer.local_id, skip_boundary_check: true)
    end

    test "an unknown FASP is not found" do
      assert {:error, :not_found} = ClientDebug.trigger("nope", skip_boundary_check: true)
    end

    test "POSTs the signed body to the logs endpoint of the FASP, which answers 201" do
      {peer, key} = fasp!(callback_capability())
      Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])
      test = self()

      Tesla.Mock.mock(fn %{
                           method: :post,
                           url: "https://fasp.example.com/fasp/debug/v0/callback/logs",
                           body: sent,
                           headers: headers
                         } ->
        send(test, {:logs_call, sent, headers})

        %Tesla.Env{
          status: 201,
          body: "",
          headers: Bonfire.Fasp.SignedResponse.headers(201, "", key, peer.remote_id)
        }
      end)

      assert {:ok, _body} =
               ClientDebug.trigger(peer.local_id, skip_boundary_check: true, body: %{"n" => 1})

      assert_received {:logs_call, sent, headers}
      assert Jason.decode!(sent) == %{"n" => 1}
      assert {"signature", _} = List.keyfind(headers, "signature", 0)
    end

    test "a FASP that answers something else than 201 is an error" do
      {peer, key} = fasp!(callback_capability())
      Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])

      Tesla.Mock.mock(fn _ ->
        %Tesla.Env{
          status: 404,
          body: "",
          headers: Bonfire.Fasp.SignedResponse.headers(404, "", key, peer.remote_id)
        }
      end)

      assert {:error, {:http_status, 404}} =
               ClientDebug.trigger(peer.local_id, skip_boundary_check: true)
    end
  end
end
