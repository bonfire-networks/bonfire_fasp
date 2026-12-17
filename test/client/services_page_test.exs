defmodule Bonfire.Fasp.Client.Web.ServicesPageTest do
  @moduledoc """
  "Services we use" (`/fasp/services/used`): the FASPs this instance uses, added by host, with their capabilities and revocation.

  HTTP is mocked: the instance registers with itself through `Bonfire.Fasp.TestHost`, or with a made-up host that asks for a manual sign-up.
  """
  use Bonfire.Fasp.FeatureCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client.PeerProvider
  alias Bonfire.Fasp.Client.Workers.RevokeWorker

  import Bonfire.Fasp.Helpers, only: [rows: 1]

  @path "/fasp/services/used"
  @manual_host "fasp.example.com"
  @manual_signup "https://fasp.example.com/signup"

  defp admin_conn do
    account = fake_account!()
    admin = fake_admin!(account)
    conn(user: admin, account: account)
  end

  defp allow_ssrf(hosts), do: Process.put(:ssrf_allow_hosts, hosts)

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

  # shared: the page's process answers the mocked call, not the test's
  defp patch_provider_info do
    Repatch.patch(Adapter, :provider_info, [mode: :shared], fn ->
      %{"name" => "Test FASP", "capabilities" => [%{"id" => "callback", "version" => "1.0"}]}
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
      host = Helpers.self_as_fasp!()

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> refute_has("[data-role=fasp_provider_entry]")
      |> fill_in("FASP host", with: host)
      |> click_button("Add FASP")
      |> assert_has("[data-role=fasp_add_result]", text: "Registered with")
      |> assert_has("[data-role=fasp_provider_entry]", text: "Registered")

      assert [%PeerProvider{state: :registered}] = rows(:client)
    end

    test "right after registering, it lists the offered capabilities with every toggle off" do
      Helpers.registration_mode!(:open)
      host = Helpers.self_as_fasp!()
      patch_provider_info()

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> fill_in("FASP host", with: host)
      |> click_button("Add FASP")
      |> assert_has("[data-role=fasp_add_result]", text: "Registered with")
      |> assert_has("[data-role=fasp_capability]", text: "callback 1.0")
      |> refute_has("[data-role=fasp_capability] input[checked]")

      assert [%PeerProvider{state: :registered, capabilities: []}] = rows(:client)
    end

    test "a FASP that wants a manual sign-up shows the link and our base URL; adding again keeps one pending entry" do
      mock_manual_fasp()

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> fill_in("FASP host", with: @manual_host)
      |> click_button("Add FASP")
      |> assert_has("a[data-role=fasp_signup_link][href^='#{@manual_signup}?return_id=']")
      |> assert_has("[data-role=fasp_our_base_url]", text: Adapter.base_url(:client))
      |> assert_has("[data-role=fasp_provider_entry]", text: "Waiting for the sign-up")
      |> fill_in("FASP host", with: @manual_host)
      |> click_button("Add FASP")
      |> assert_has("a[data-role=fasp_signup_link]")

      assert [%PeerProvider{state: :pending_manual}] = rows(:client)
    end

    test "an error shows its reason" do
      # the policy is the default allow-list and this instance is not in it
      host = Helpers.self_as_fasp!()

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> fill_in("FASP host", with: host)
      |> click_button("Add FASP")
      |> assert_has("[data-role=fasp_add_error]", text: "not accepting registrations")

      assert rows(:client) == []
    end
  end

  describe "a FASP that does not recognise this instance" do
    defp fasp!(host, state) do
      {:ok, peer} =
        Adapter.insert_peer(%Fasp.Peer{
          role: :client,
          base_url: "https://#{host}/fasp",
          local_id: "replaced by the id of the AP Peer",
          remote_id: "our-id-at-the-fasp",
          private_key: Fasp.Keys.generate(),
          remote_public_key: {:ed_pub, :ed25519, elem(Fasp.Keys.generate(), 2)},
          capabilities: [],
          state: state
        })

      peer
    end

    test "its row shows its own state and why, and a registered one does not" do
      fasp!("lost.example.com", :unrecognised)
      fasp!("fine.example.com", :registered)

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> assert_has("[data-role=fasp_provider_entry]", count: 2)
      |> assert_has("[data-role=fasp_provider_entry]", text: "Not recognised", count: 1)
      |> assert_has("[data-role=fasp_provider_entry]", text: "Registered", count: 1)
      |> refute_has("[data-role=fasp_provider_entry]", text: "Unknown")
      # the note is in the unrecognised row only
      |> assert_has("[data-role=fasp_provider_entry] [data-role=fasp_state_note]",
        text: "does not recognise this instance",
        count: 1
      )
    end

    test "its own row, and no other, has a revoke control besides the registered one" do
      fasp!("fine.example.com", :registered)
      lost = fasp!("lost.example.com", :unrecognised)

      # the registered FASPs come first, then the others
      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> assert_has("#fasp-peer-0 [data-role=fasp_revoke]", count: 1)
      |> assert_has("#fasp-peer-1", text: "Not recognised")
      |> assert_has("#fasp-peer-1 [data-role=fasp_revoke]", count: 1)
      |> assert_has("#fasp-peer-1 [data-role=fasp_state_note]", text: "does not recognise")
      |> refute_has("#fasp-peer-0 [data-role=fasp_state_note]")
      # what only a registered FASP can do is not offered
      |> refute_has("#fasp-peer-1 [data-role=fasp_load_capabilities]")

      assert {:ok, %Oban.Job{}} =
               Bonfire.Fasp.Client.revoke(lost.local_id, skip_boundary_check: true)
    end

    test "a revoked FASP cannot be revoked again" do
      revoked = fasp!("gone.example.com", :revoked)

      assert {:error, :not_found} =
               Bonfire.Fasp.Client.revoke(revoked.local_id, skip_boundary_check: true)

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> refute_has("[data-role=fasp_revoke]")
    end
  end

  describe "a registered FASP" do
    setup do
      Helpers.registration_mode!(:open)
      host = Helpers.self_as_fasp!()
      {:ok, peer} = Bonfire.Fasp.Client.add_provider(host, skip_boundary_check: true)
      {:ok, peer: peer}
    end

    test "capabilities it offers are toggled on and off", %{peer: peer} do
      patch_provider_info()

      capabilities = fn -> Adapter.get_peer_by_local_id(peer.local_id, :client).capabilities end

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> assert_has("[data-role=fasp_load_capabilities]", text: "Manage capabilities")
      |> refute_has("[data-role=fasp_capability]")
      |> click_button("[data-role=fasp_load_capabilities]", "Manage capabilities")
      |> assert_has("[data-role=fasp_capability]", text: "callback")
      |> refute_has("[data-role=fasp_capability] input[checked]")
      |> check("callback 1.0")
      |> assert_has("[data-role=fasp_capability] input[checked]")

      assert capabilities.() == [%{"id" => "callback", "version" => "1.0"}]

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> click_button("[data-role=fasp_load_capabilities]", "Manage capabilities")
      |> assert_has("[data-role=fasp_capability] input[checked]")
      |> uncheck("callback 1.0")
      |> refute_has("[data-role=fasp_capability] input[checked]")

      assert capabilities.() == []
    end

    test "control: a FASP that was not just registered lists no capabilities until asked" do
      patch_provider_info()

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> assert_has("[data-role=fasp_provider_entry]", text: "Registered")
      |> refute_has("[data-role=fasp_capability]")
    end

    test "revoking schedules the revocation, which marks it revoked", %{peer: peer} do
      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> click_button("[data-role=fasp_revoke]", "Revoke")
      |> assert_has("[role=alert]", text: "revocation")

      # a manual queue holds the job, an inline one has run it already
      for job <- all_enqueued(worker: RevokeWorker), do: perform_job(RevokeWorker, job.args)

      assert Adapter.get_peer_by_local_id(peer.local_id, :client).state == :revoked

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> assert_has("[data-role=fasp_provider_entry]", text: "Revoked")
      |> refute_has("[data-role=fasp_revoke]")
    end
  end

  describe "what an offered capability offers, before it is enabled" do
    @features_url "https://fasp.example.com/fasp/rms/v0/features"

    # the only FASP on the page: one with a key the test holds, that offers the given capabilities and answers its features as `features` says (`:ok`, or a status for an unsigned answer)
    defp mock_fasp(offered, features, info \\ %{}) do
      key = Fasp.Keys.generate()
      Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])

      {:ok, peer} =
        Adapter.insert_peer(%Fasp.Peer{
          role: :client,
          base_url: "https://fasp.example.com/fasp",
          local_id: "replaced by the id of the AP Peer",
          remote_id: "our-id-at-the-fasp",
          private_key: Fasp.Keys.generate(),
          remote_public_key: {:ed_pub, :ed25519, elem(key, 2)},
          capabilities: [],
          state: :registered
        })

      signed = fn body ->
        %Tesla.Env{
          status: 200,
          body: body,
          headers:
            [{"content-type", "application/json"}] ++
              Bonfire.Fasp.SignedResponse.headers(200, body, key, peer.remote_id)
        }
      end

      Tesla.Mock.mock(fn
        %{method: :get, url: "https://fasp.example.com/fasp/provider_info"} ->
          signed.(
            Jason.encode!(
              Map.merge(
                %{"name" => "Details FASP", "privacyPolicy" => [], "capabilities" => offered},
                info
              )
            )
          )

        %{method: :get, url: @features_url} ->
          case features do
            :ok ->
              signed.(
                Jason.encode!(%{
                  "contentSecurityPolicy" => %{"hosts" => ["https://cdn.fasp.example"]},
                  "contentTypes" => ["image/png", "image/webp"],
                  "representations" => [%{"type" => "image"}]
                })
              )

            status ->
              %Tesla.Env{status: status, body: ""}
          end
      end)

      peer
    end

    test "the rms toggle is off and shows its content types and representations" do
      peer = mock_fasp([%{"id" => "rms", "version" => "0.1"}], :ok)

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> refute_has("[data-role=fasp_capability_details]")
      |> click_button("[data-role=fasp_load_capabilities]", "Manage capabilities")
      |> assert_has("[data-role=fasp_capability]", text: "rms")
      |> refute_has("[data-role=fasp_capability] input[checked]")
      |> assert_has("[data-role=fasp_capability_details]", text: "image/png")
      |> assert_has("[data-role=fasp_capability_details]", text: "image/webp")
      |> assert_has("[data-role=fasp_capability_details]", text: "image")
      |> assert_has("[data-role=fasp_capability_details]", text: "https://cdn.fasp.example")

      assert Adapter.get_peer_by_local_id(peer.local_id, :client).capabilities == []
    end

    test "a provider refusing the features shows the toggle with no details and no error" do
      peer = mock_fasp([%{"id" => "rms", "version" => "0.1"}], 401)

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> click_button("[data-role=fasp_load_capabilities]", "Manage capabilities")
      |> assert_has("[data-role=fasp_capability]", text: "rms")
      |> refute_has("[data-role=fasp_capability_details]")
      |> refute_has("[role=alert]")

      assert Adapter.get_peer_by_local_id(peer.local_id, :client).state == :registered
    end

    test "the provider info shows at the top of the expanded row, with what the provider sent" do
      mock_fasp([%{"id" => "callback", "version" => "1.0"}], :ok, %{
        "privacyPolicy" => [
          %{"url" => "https://fasp.example.com/privacy/en", "language" => "en"},
          %{"url" => "https://fasp.example.com/privacy/fr", "language" => "fr"}
        ],
        "signInUrl" => "https://fasp.example.com/sign-in",
        "contactEmail" => "admin@fasp.example.com",
        "fediverseAccount" => "@fasp@fasp.example.com"
      })

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> refute_has("[data-role=fasp_provider_info]")
      |> click_button("[data-role=fasp_load_capabilities]", "Manage capabilities")
      |> assert_has("[data-role=fasp_provider_info]", text: "Details FASP")
      |> assert_has(
        "[data-role=fasp_privacy_policy] a[href='https://fasp.example.com/privacy/en']"
      )
      |> assert_has(
        "[data-role=fasp_privacy_policy] a[href='https://fasp.example.com/privacy/fr']"
      )
      |> assert_has("[data-role=fasp_provider_info] a[href='https://fasp.example.com/sign-in']")
      |> assert_has("[data-role=fasp_provider_info]", text: "admin@fasp.example.com")
      |> assert_has("[data-role=fasp_provider_info]", text: "@fasp@fasp.example.com")
    end

    test "an optional field the provider did not send shows nothing" do
      mock_fasp([%{"id" => "callback", "version" => "1.0"}], :ok)

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> click_button("[data-role=fasp_load_capabilities]", "Manage capabilities")
      |> assert_has("[data-role=fasp_provider_info]", text: "Details FASP")
      |> refute_has("[data-role=fasp_privacy_policy]")
      |> refute_has("[data-role=fasp_sign_in_url]")
      |> refute_has("[data-role=fasp_contact_email]")
      |> refute_has("[data-role=fasp_fediverse_account]")
    end

    test "control: a capability with no module shows its toggle and no details" do
      mock_fasp([%{"id" => "callback", "version" => "1.0"}], :ok)

      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> click_button("[data-role=fasp_load_capabilities]", "Manage capabilities")
      |> assert_has("[data-role=fasp_capability]", text: "callback")
      |> refute_has("[data-role=fasp_capability_details]")
    end
  end
end
