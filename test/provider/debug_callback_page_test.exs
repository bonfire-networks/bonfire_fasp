defmodule Bonfire.Fasp.Provider.Web.DebugCallbackPageTest do
  @moduledoc """
  "Services we provide": the log of the debug `callback` calls received from the instances that use us, shown while the instance offers the capability.
  """
  use Bonfire.Fasp.FeatureCase, async: false

  alias Bonfire.Fasp.Client
  alias Bonfire.Fasp.DebugCallback

  @path "/fasp/services/provided"
  @skip [skip_boundary_check: true]

  defp admin_conn do
    account = fake_account!()
    admin = fake_admin!(account)
    conn(user: admin, account: account)
  end

  setup do
    Helpers.provider!(true)
    Helpers.registration_mode!(:open)
    DebugCallback.clear(:provider)

    %URI{host: host, port: port} = URI.parse(URIs.base_url())
    Process.put(:ssrf_allow_hosts, ["#{host}:#{port}"])
    Bonfire.Fasp.TestHost.mock()

    {:ok, peer} = Fasp.Client.Registration.register(URIs.base_url())
    {:ok, _} = Client.set_capability(peer.local_id, "callback", "0.1", true, @skip)
    {:ok, peer: peer}
  end

  test "lists the calls received, with the instance, the IP and the body", %{peer: peer} do
    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("[data-role=fasp_debug_log]")
    |> refute_has("[data-role=fasp_debug_entry]")

    assert {:ok, _} =
             Bonfire.Fasp.Client.DebugCallback.trigger(
               peer.local_id,
               [body: %{"ping" => "pong"}] ++ @skip
             )

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("[data-role=fasp_debug_entry]", count: 1)
    |> assert_has("[data-role=fasp_debug_entry]", text: "127.0.0.1")
    |> assert_has("[data-role=fasp_debug_entry]", text: "pong")
    |> assert_has("[data-role=fasp_debug_entry]", text: URIs.base_url())
  end

  test "no log while the instance does not offer callback" do
    Process.put([:bonfire_fasp, :debug_callback_enabled], false)

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("[data-role=fasp_registration_mode]")
    |> refute_has("[data-role=fasp_debug_log]")
  end
end
