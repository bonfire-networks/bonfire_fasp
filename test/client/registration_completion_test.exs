defmodule Bonfire.Fasp.Client.Web.RegistrationCompletionTest do
  @moduledoc """
  `GET /fasp/client/registration/completion?return_id=`: where a FASP sends the admin back after a manual sign-up. It finds the pending registration by the `return_id` of the sign-up link and sends the registration again.
  """
  use Bonfire.Fasp.FeatureCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client.PeerProvider

  @path "/fasp/client/registration/completion"
  @admin_page "/fasp/services/used"

  defp repo, do: Bonfire.Common.Config.repo()

  # a FASP that wanted a manual sign-up, and now accepts the registration
  setup do
    {:ok, agent} = Agent.start_link(fn -> :manual end)
    Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])
    key = Fasp.Keys.encode_public_key(Fasp.Keys.generate())

    Tesla.Mock.mock(fn
      %{method: :get, url: "https://fasp.example.com/.well-known/host-meta.json"} ->
        Tesla.Mock.json(%{
          "links" => [
            %{"rel" => "https://fasp.dev/ns#baseUrl", "href" => "https://fasp.example.com/fasp"}
          ]
        })

      %{method: :post, url: "https://fasp.example.com/fasp/registration"} ->
        case Agent.get(agent, & &1) do
          :manual ->
            Tesla.Mock.json(%{"manualRegistration" => "https://fasp.example.com/signup"},
              status: 403
            )

          :open ->
            Tesla.Mock.json(%{"serverId" => "their-id-for-us", "publicKey" => key}, status: 201)
        end
    end)

    {:manual_required, url} =
      Bonfire.Fasp.Client.add_provider("fasp.example.com", skip_boundary_check: true)

    %{"return_id" => return_id} =
      url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

    {:ok, agent: agent, return_id: return_id}
  end

  defp admin_conn do
    account = fake_account!()
    admin = fake_admin!(account)
    conn(user: admin, account: account)
  end

  test "an admin with a known id completes the registration", %{
    agent: agent,
    return_id: return_id
  } do
    # control: the FASP still refuses before the sign-up is done, and the registration stays pending
    admin_conn()
    |> visit("#{@path}?return_id=#{return_id}")
    |> assert_path(@admin_page)
    |> assert_has("[role=alert]", text: "did not accept the registration yet")

    assert %Fasp.Peer{state: :pending_manual} = Adapter.get_peer_by_local_id(return_id, :client)

    Agent.update(agent, fn _ -> :open end)

    # shared: the page's process answers the mocked call, not the test's
    Repatch.patch(Fasp.Client.ProviderInfo, :fetch, [mode: :shared], fn _peer ->
      {:ok,
       %{"name" => "Test FASP", "capabilities" => [%{"id" => "callback", "version" => "1.0"}]}}
    end)

    admin_conn()
    |> visit("#{@path}?return_id=#{return_id}")
    |> assert_path(@admin_page)
    |> wait_async()
    |> assert_has("[role=alert]", text: "Registered with")
    |> assert_has("[data-role=fasp_provider_entry]", text: "Registered")
    |> assert_has("[data-role=fasp_capability]", text: "callback 1.0")
    |> refute_has("[data-role=fasp_capability] input[checked]")

    assert %Fasp.Peer{state: :registered, remote_id: "their-id-for-us"} =
             Adapter.get_peer_by_local_id(return_id, :client)

    # the same peer row, not a second one
    assert repo().aggregate(PeerProvider, :count) == 1
  end

  test "an unknown id is an error and registers nothing" do
    admin_conn()
    |> visit("#{@path}?return_id=nothing-like-it")
    |> assert_path(@admin_page)
    |> wait_async()
    |> assert_has("[role=alert]", text: "No registration is waiting")
  end

  test "a missing id is an error too" do
    admin_conn()
    |> visit(@path)
    |> assert_path(@admin_page)
    |> assert_has("[role=alert]", text: "No registration is waiting")
  end

  test "an id of a registration that is already done is an error", %{
    agent: agent,
    return_id: return_id
  } do
    Agent.update(agent, fn _ -> :open end)
    {:ok, _} = Fasp.Client.Registration.complete(Adapter.get_peer_by_local_id(return_id, :client))

    admin_conn()
    |> visit("#{@path}?return_id=#{return_id}")
    |> assert_path(@admin_page)
    |> assert_has("[role=alert]", text: "No registration is waiting")
  end

  test "a member who is not an admin is sent away and nothing is sent", %{
    agent: agent,
    return_id: return_id
  } do
    Agent.update(agent, fn _ -> :open end)
    account = fake_account!()
    user = fake_user!(account)

    conn(user: user, account: account)
    |> visit("#{@path}?return_id=#{return_id}")
    |> refute_path(@path)
    |> refute_path(@admin_page)

    assert %Fasp.Peer{state: :pending_manual} = Adapter.get_peer_by_local_id(return_id, :client)
  end

  test "a guest is sent away and nothing is sent", %{agent: agent, return_id: return_id} do
    Agent.update(agent, fn _ -> :open end)

    conn()
    |> visit("#{@path}?return_id=#{return_id}")
    |> refute_path(@path)
    |> refute_path(@admin_page)

    assert %Fasp.Peer{state: :pending_manual} = Adapter.get_peer_by_local_id(return_id, :client)
  end
end
