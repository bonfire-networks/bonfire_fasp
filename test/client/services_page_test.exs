defmodule Bonfire.Fasp.Client.Web.ServicesPageTest do
  @moduledoc """
  "Services we use" (`/fasp/services/used`): the FASPs this instance uses, added by host, with their capabilities and revocation.

  HTTP is mocked: the instance registers with itself through `Bonfire.Fasp.TestHost`, or with a made-up host that asks for a manual sign-up.
  """
  use Bonfire.Fasp.FeatureCase, async: false

  import Ecto.Query, only: [from: 2]

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Peer
  alias Bonfire.Fasp.Client.Workers.RevokeWorker

  @path "/fasp/services/used"
  @manual_host "fasp.example.com"
  @manual_signup "https://fasp.example.com/signup"

  defp repo, do: Bonfire.Common.Config.repo()
  defp rows(role), do: repo().all(from(p in Peer, where: p.role == ^role))

  defp admin_conn do
    account = fake_account!()
    admin = fake_admin!(account)
    conn(user: admin, account: account)
  end

  defp allow_ssrf(hosts), do: Process.put(:ssrf_allow_hosts, hosts)

  defp allow_self do
    %URI{host: host, port: port} = URI.parse(URIs.base_url())
    allow_ssrf(["#{host}:#{port}"])
  end

  # the FASP of `@manual_host`: asks for a manual sign-up
  defp mock_manual_fasp do
    allow_ssrf(["#{@manual_host}:443"])

    Tesla.Mock.mock(fn
      %{method: :get, url: "https://fasp.example.com/.well-known/host-meta.json"} ->
        Tesla.Mock.json(%{
          "links" => [
            %{"rel" => "https://fasp.dev/ns#baseUrl", "href" => "https://fasp.example.com/fasp"}
          ]
        })

      %{method: :post, url: "https://fasp.example.com/fasp/registration"} ->
        Tesla.Mock.json(%{"manualRegistration" => @manual_signup}, status: 403)
    end)
  end

  setup do
    # instance settings are cached outside the test sandbox and leak between tests
    Helpers.registration_mode!(:allowlist)
    :ok
  end

  describe "who may see it" do
    test "a member who is not an admin is sent away" do
      account = fake_account!()
      user = fake_user!(account)

      conn(user: user, account: account)
      |> visit(@path)
      |> refute_path(@path)
    end

    test "control: an admin gets the form" do
      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> assert_path(@path)
      |> assert_has("[data-role=fasp_add_form]")
    end
  end

  describe "adding a FASP" do
    test "registers at once, and lists it with its state" do
      Helpers.registration_mode!(:open)
      allow_self()
      Bonfire.Fasp.TestHost.mock()

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> refute_has("[data-role=fasp_provider_entry]")
      |> fill_in("FASP host", with: URIs.base_url())
      |> click_button("Add FASP")
      |> assert_has("[data-role=fasp_add_result]", text: "Registered with")
      |> assert_has("[data-role=fasp_provider_entry]", text: "Registered")

      assert [%Peer{state: :registered}] = rows(:client)
    end

    test "a FASP that wants a manual sign-up shows the link and our base URL; adding again keeps one pending entry" do
      mock_manual_fasp()

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> fill_in("FASP host", with: @manual_host)
      |> click_button("Add FASP")
      |> assert_has("a[data-role=fasp_signup_link][href^='#{@manual_signup}?return_to_server=']")
      |> assert_has("[data-role=fasp_our_base_url]", text: Adapter.base_url(:client))
      |> assert_has("[data-role=fasp_provider_entry]", text: "Waiting for the sign-up")
      |> fill_in("FASP host", with: @manual_host)
      |> click_button("Add FASP")
      |> assert_has("a[data-role=fasp_signup_link]")

      assert [%Peer{state: :pending_manual}] = rows(:client)
    end

    test "an error shows its reason" do
      allow_self()
      # the policy is the default allow-list and this instance is not in it
      Bonfire.Fasp.TestHost.mock()

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> fill_in("FASP host", with: URIs.base_url())
      |> click_button("Add FASP")
      |> assert_has("[data-role=fasp_add_error]", text: "not accepting registrations")

      assert rows(:client) == []
    end
  end

  describe "a registered FASP" do
    setup do
      Helpers.registration_mode!(:open)
      allow_self()
      Bonfire.Fasp.TestHost.mock()
      {:ok, peer} = Fasp.Client.Registration.register(URIs.base_url())
      {:ok, peer: peer}
    end

    test "capabilities it offers are toggled on and off", %{peer: peer} do
      # shared: the page's process answers the mocked call, not the test's
      Repatch.patch(Adapter, :provider_info, [mode: :shared], fn ->
        %{"name" => "Test FASP", "capabilities" => [%{"id" => "callback", "version" => "1.0"}]}
      end)

      capabilities = fn -> Adapter.get_peer_by_local_id(peer.local_id).capabilities end

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> click_button("[data-role=fasp_load_capabilities]", "Capabilities")
      |> assert_has("[data-role=fasp_capability]", text: "callback")
      |> refute_has("[data-role=fasp_capability] input[checked]")
      |> check("callback 1.0")
      |> assert_has("[data-role=fasp_capability] input[checked]")

      assert capabilities.() == [%{"id" => "callback", "version" => "1.0"}]

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> click_button("[data-role=fasp_load_capabilities]", "Capabilities")
      |> assert_has("[data-role=fasp_capability] input[checked]")
      |> uncheck("callback 1.0")
      |> refute_has("[data-role=fasp_capability] input[checked]")

      assert capabilities.() == []
    end

    test "revoking schedules the revocation, which marks it revoked", %{peer: peer} do
      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> click_button("[data-role=fasp_revoke]", "Revoke")
      |> assert_has("[role=alert]", text: "revocation")

      # a manual queue holds the job, an inline one has run it already
      for job <- all_enqueued(worker: RevokeWorker), do: perform_job(RevokeWorker, job.args)

      assert Adapter.get_peer_by_local_id(peer.local_id).state == :revoked

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> assert_has("[data-role=fasp_provider_entry]", text: "Revoked")
      |> refute_has("[data-role=fasp_revoke]")
    end
  end
end
