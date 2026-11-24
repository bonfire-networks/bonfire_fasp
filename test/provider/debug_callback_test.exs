defmodule Bonfire.Fasp.Provider.DebugCallbackTest do
  @moduledoc """
  The provider side of the debug `callback` capability through the real endpoint: `POST /fasp/provider/debug/v0/callback/logs` is signed, only for a client that activated `callback`, is logged and answered 201, and queues the signed call back to the client.
  """
  use Bonfire.Fasp.ConnCase, async: false
  use Oban.Testing, repo: Bonfire.Common.Repo

  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.DebugCallback
  alias Bonfire.Fasp.Helpers
  alias Bonfire.Fasp.Provider
  alias Bonfire.Fasp.Provider.Workers.DebugCallbackWorker

  @client_base_url "https://fedi.example.com/fasp/client"
  @logs_path "/debug/v0/callback/logs"
  @responses_url @client_base_url <> "/debug/v0/callback/responses"

  setup do
    Helpers.provider!(true)
    Helpers.registration_mode!(:open)
    DebugCallback.clear(:provider)
    Process.put(:ssrf_allow_hosts, ["fedi.example.com:443"])
    :ok
  end

  defp json_conn, do: build_conn() |> put_req_header("content-type", "application/json")

  # a client registered with us, as `{key, keyid}` to sign with
  defp register! do
    key = Fasp.Keys.generate()

    body =
      Jason.encode!(%{
        "baseUrl" => @client_base_url,
        "faspId" => "client-fasp-id",
        "publicKey" => Fasp.Keys.encode_public_key(key)
      })

    conn = json_conn() |> post("/fasp/provider/registration", body)
    assert %{"serverId" => server_id} = json_response(conn, 201)
    {key, server_id}
  end

  defp signed(method, path, body, {key, keyid}) do
    url = URIs.base_url() <> "/fasp/provider" <> path
    headers = Bonfire.Fasp.SignedRequest.headers(method, url, body, key, keyid)
    conn = Enum.reduce(headers, build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)

    dispatch(conn, @endpoint, method, "/fasp/provider" <> path, body)
  end

  defp activate!(auth) do
    assert signed(:post, "/capabilities/callback/0/activation", "", auth) |> response(204)
  end

  defp logs, do: elem(Provider.DebugCallback.logs(skip_boundary_check: true), 1)

  describe "POST /debug/v0/callback/logs" do
    test "from a client that activated callback: 201, signed, logged, and the callback is queued" do
      {_key, server_id} = auth = register!()
      activate!(auth)

      body = Jason.encode!(%{"hello" => "world"})
      conn = signed(:post, @logs_path, body, auth)

      assert response(conn, 201) == ""
      assert [_] = get_resp_header(conn, "content-digest")
      assert [_] = get_resp_header(conn, "signature")

      assert [
               %{
                 at: %DateTime{},
                 peer: @client_base_url,
                 ip: "127.0.0.1",
                 body: %{"hello" => "world"}
               }
             ] =
               logs()

      assert [%{args: %{"local_id" => ^server_id, "body" => %{"hello" => "world"}}}] =
               all_enqueued(worker: DebugCallbackWorker)
    end

    test "an empty body is logged without a body" do
      auth = register!()
      activate!(auth)

      assert signed(:post, @logs_path, "", auth) |> response(201)
      assert [%{body: nil}] = logs()
    end

    test "a body that is not a JSON object is refused" do
      auth = register!()
      activate!(auth)

      assert signed(:post, @logs_path, "[1, 2]", auth) |> response(400)
      assert logs() == []
    end

    test "unsigned: 401, nothing is logged or queued" do
      auth = register!()
      activate!(auth)

      assert json_conn() |> post("/fasp/provider" <> @logs_path, "{}") |> response(401)
      assert logs() == []
      assert [] = all_enqueued(worker: DebugCallbackWorker)
    end

    test "a registered client that did not activate callback: 403, nothing is logged or queued" do
      auth = register!()

      assert signed(:post, @logs_path, "{}", auth) |> response(403)
      assert logs() == []
      assert [] = all_enqueued(worker: DebugCallbackWorker)
    end

    test "when the instance does not offer callback: 404, and provider_info does not list it" do
      auth = register!()
      activate!(auth)

      Process.put([:bonfire_fasp, :debug_callback_enabled], false)

      assert signed(:post, @logs_path, "{}", auth) |> response(404)
      assert logs() == []

      assert %{"capabilities" => []} =
               signed(:get, "/provider_info", "", auth) |> json_response(200)
    end

    test "control: provider_info lists callback while it is offered" do
      auth = register!()

      assert %{"capabilities" => [%{"id" => "callback", "version" => "0.1"}]} =
               signed(:get, "/provider_info", "", auth) |> json_response(200)
    end
  end

  describe "the callback" do
    setup do
      auth = register!()
      activate!(auth)
      body = %{"hello" => "world"}
      assert signed(:post, @logs_path, Jason.encode!(body), auth) |> response(201)
      [job] = all_enqueued(worker: DebugCallbackWorker)

      test = self()
      {key, server_id} = auth

      Tesla.Mock.mock(fn
        %{method: :post, url: @responses_url, body: sent, headers: headers} ->
          send(test, {:callback, sent, headers})

          %Tesla.Env{
            status: 201,
            body: "",
            headers: Bonfire.Fasp.SignedResponse.headers(201, "", key, server_id)
          }
      end)

      {:ok, job: job, auth: auth, body: body}
    end

    test "is a signed POST of the same body to the client's responses endpoint", %{
      job: job,
      body: body
    } do
      assert :ok = perform_job(DebugCallbackWorker, job.args)

      assert_received {:callback, sent, headers}
      assert Jason.decode!(sent) == body
      assert {"content-digest", _} = List.keyfind(headers, "content-digest", 0)
      assert {"signature", _} = List.keyfind(headers, "signature", 0)
    end

    test "is not made once the client turned callback off", %{job: job, auth: auth} do
      assert signed(:delete, "/capabilities/callback/0/activation", "", auth) |> response(204)

      assert {:cancel, _} = perform_job(DebugCallbackWorker, job.args)
      refute_received {:callback, _, _}
    end

    test "a client that does not answer 201 is retried", %{job: job} do
      Tesla.Mock.mock(fn _ -> %Tesla.Env{status: 500, body: ""} end)

      assert {:error, _} = perform_job(DebugCallbackWorker, job.args)
    end
  end
end
