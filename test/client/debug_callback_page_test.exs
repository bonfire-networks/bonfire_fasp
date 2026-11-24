defmodule Bonfire.Fasp.Client.Web.DebugCallbackPageTest do
  @moduledoc """
  "Services we use": the "Test callback" button of a FASP that offers `callback` and has it active, and the log of the callbacks received.

  HTTP is mocked: the instance registers with itself through `Bonfire.Fasp.TestHost`, which also answers the call to the FASP (this instance's own provider side).
  """
  use Bonfire.Fasp.FeatureCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client
  alias Bonfire.Fasp.DebugCallback
  alias Bonfire.Fasp.Provider.Workers.DebugCallbackWorker

  @path "/fasp/services/used"
  @skip [skip_boundary_check: true]

  defp admin_conn do
    account = fake_account!()
    admin = fake_admin!(account)
    conn(user: admin, account: account)
  end

  setup do
    Helpers.provider!(true)
    Helpers.registration_mode!(:open)
    DebugCallback.clear(:client)
    DebugCallback.clear(:provider)

    %URI{host: host, port: port} = URI.parse(URIs.base_url())
    Process.put(:ssrf_allow_hosts, ["#{host}:#{port}"])
    Bonfire.Fasp.TestHost.mock()

    {:ok, peer} = Fasp.Client.Registration.register(URIs.base_url())
    {:ok, peer: peer}
  end

  # a callback of the FASP, signed as the FASP signs it, played through the endpoint
  defp fasp_calls_back(peer, body) do
    %Fasp.Peer{private_key: key, remote_id: keyid} = Adapter.get_peer_by_local_id(peer.remote_id)
    path = "/fasp/client/debug/v0/callback/responses"
    headers = Bonfire.Fasp.SignedRequest.headers(:post, URIs.base_url() <> path, body, key, keyid)
    conn = Enum.reduce(headers, build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)

    assert dispatch(conn, @endpoint, :post, path, body) |> response(201)
  end

  test "no button until callback is active at the FASP", %{peer: peer} do
    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("[data-role=fasp_provider_entry]")
    |> refute_has("[data-role=fasp_test_callback]")

    assert {:ok, _} = Client.set_capability(peer.local_id, "callback", "0.1", true, @skip)

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("[data-role=fasp_test_callback]", text: "Test callback")
  end

  test "the button calls the FASP, which logs it and queues the call back", %{peer: peer} do
    assert {:ok, _} = Client.set_capability(peer.local_id, "callback", "0.1", true, @skip)
    assert {:ok, []} = Bonfire.Fasp.Provider.DebugCallback.logs(@skip)

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> click_button("[data-role=fasp_test_callback]", "Test callback")
    |> assert_has("[role=alert]", text: "call back")

    assert {:ok, [%{ip: "127.0.0.1", body: %{} = body}]} =
             Bonfire.Fasp.Provider.DebugCallback.logs(@skip)

    assert map_size(body) > 0
    assert [_] = all_enqueued(worker: DebugCallbackWorker)
  end

  test "an error of the FASP is shown", %{peer: peer} do
    assert {:ok, _} = Client.set_capability(peer.local_id, "callback", "0.1", true, @skip)
    Tesla.Mock.mock(fn _ -> %Tesla.Env{status: 500, body: ""} end)

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> click_button("[data-role=fasp_test_callback]", "Test callback")
    |> assert_has("[role=alert]", text: "Something went wrong")
  end

  test "the callbacks received are listed, newest first", %{peer: peer} do
    assert {:ok, _} = Client.set_capability(peer.local_id, "callback", "0.1", true, @skip)

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> refute_has("[data-role=fasp_callback_entry]")

    fasp_calls_back(peer, Jason.encode!(%{"first" => 1}))
    fasp_calls_back(peer, Jason.encode!(%{"second" => 2}))

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("[data-role=fasp_callback_entry]", count: 2)
    |> assert_has("[data-role=fasp_callback_entry]", text: "first")
    |> assert_has("[data-role=fasp_callback_entry]", text: "second")
    |> assert_has("[data-role=fasp_callback_entry]", text: "127.0.0.1")
  end
end
