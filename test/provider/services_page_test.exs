defmodule Bonfire.Fasp.Provider.Web.ServicesPageTest do
  @moduledoc """
  "Services we provide" (`/fasp/services/provided`): the registration mode cards are also the provider's on/off switch (Disabled, No new registrations, Archipelago, All), and the instances registered with us show while the provider is on.
  """
  use Bonfire.Fasp.FeatureCase, async: false

  alias Bonfire.Common.Extend
  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Peer
  alias Bonfire.Fasp.Provider
  alias Bonfire.Fasp.Provider.Registrations

  @path "/fasp/services/provided"
  @mode_input "input[name='bonfire_fasp[provider_registration]']"

  defp admin_conn do
    account = fake_account!()
    admin = fake_admin!(account)
    conn(user: admin, account: account)
  end

  defp json_conn, do: build_conn() |> put_req_header("content-type", "application/json")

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

  # the request as a registered peer signs it, played through the endpoint
  defp signed_get(path, {key, keyid}) do
    url = URIs.base_url() <> "/fasp/provider" <> path
    headers = Bonfire.Fasp.SignedRequest.headers(:get, url, "", key, keyid)
    conn = Enum.reduce(headers, build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)

    dispatch(conn, @endpoint, :get, "/fasp/provider" <> path, "")
  end

  # waits for the page to save, then drops the test process's own cached on/off flag (each request of a real instance reads it afresh, in its own process)
  defp saved(session) do
    session = wait_async(session)
    Extend.clear_modularity_cache(Provider)
    session
  end

  defp host_meta, do: build_conn() |> get("/.well-known/host-meta.json")

  setup do
    # instance settings are cached outside the test sandbox and leak between tests
    Helpers.provider!(false)
    Helpers.registration_mode!(:closed)
    :ok
  end

  test "the provider is off by default, and the page is reachable by an admin with Disabled checked" do
    refute Extend.module_enabled?(Provider)
    assert Extend.module_enabled?(Provider.Web.ServicesLive)
    assert Extend.module_enabled?(Provider.Web.RegistrationModeLive)

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_path(@path)
    |> assert_has("#{@mode_input}[value=disabled][checked]")
    |> refute_has("#{@mode_input}[value=open][checked]")
    |> refute_has("[data-role=fasp_registered_servers]")

    assert Registrations.choice() == :disabled
    assert host_meta() |> response(404)
    assert build_conn() |> get("/fasp/provider/provider_info") |> response(404)
    {_key, conn} = post_registration("https://fedi.example.com")
    assert response(conn, 404)
  end

  test "a member who is not an admin is sent away, and cannot change the choice" do
    account = fake_account!()
    user = fake_user!(account)

    conn(user: user, account: account)
    |> visit(@path)
    |> refute_path(@path)

    assert {:error, :unauthorized} = Registrations.set_choice(:open, current_user: user)
    refute Extend.module_enabled?(Provider)
    assert Registrations.registration_mode() == :closed
  end

  test "an admin turns the provider on and off, and sets who may register, with the cards" do
    # the registered server of the other cases
    Helpers.provider!(true)
    Helpers.registration_mode!(:open)
    {key, conn} = post_registration("https://fedi.example.com")
    assert %{"serverId" => server_id} = json_response(conn, 201)
    auth = {key, server_id}
    Helpers.provider!(false)
    Helpers.registration_mode!(:closed)

    session =
      admin_conn()
      |> visit(@path)
      |> wait_async()
      |> assert_has("#{@mode_input}[value=disabled][checked]")
      |> refute_has("[data-role=fasp_registered_servers]")

    # All: on, anyone may register
    session =
      session
      |> choose("input[value=open]", "All", exact: false)
      |> saved()
      |> assert_has("[data-role=fasp_registered_servers]")

    assert Extend.module_enabled?(Provider)
    assert Registrations.choice() == :open
    assert %{"links" => [_]} = host_meta() |> json_response(200)
    {_key, conn} = post_registration("https://anyone.example.com")
    assert %{"serverId" => _} = json_response(conn, 201)

    # No new registrations: nobody new, the registered server still works
    session =
      session
      |> choose("input[value=closed]", "No new registrations", exact: false)
      |> saved()

    assert Extend.module_enabled?(Provider)
    assert Registrations.choice() == :closed
    {_key, conn} = post_registration("https://another.example.com")
    assert response(conn, 404)
    assert %{"name" => _} = signed_get("/provider_info", auth) |> json_response(200)

    # Archipelago: only the allow-list, and the page links to it
    session =
      session
      |> choose("input[value=allowlist]", "Archipelago", exact: false)
      |> saved()
      |> assert_has("a[href='/settings/instance/remote_allow_list']")

    assert Registrations.choice() == :allowlist
    Helpers.allowlist_host!("fedi.example.com")
    {_key, conn} = post_registration("https://fedi.example.com")
    assert response(conn, 404)
    {_key, conn} = post_registration("https://notlisted.example.com")
    assert response(conn, 404)
    assert %{"name" => _} = signed_get("/provider_info", auth) |> json_response(200)

    # Disabled: everything 404s again, the registered server is refused
    session
    |> choose("input[value=disabled]", "Disabled", exact: false)
    |> saved()
    |> refute_has("[data-role=fasp_registered_servers]")

    refute Extend.module_enabled?(Provider)
    assert Registrations.choice() == :disabled
    assert host_meta() |> response(404)
    assert signed_get("/provider_info", auth) |> response(404)
    {_key, conn} = post_registration("https://anyone.example.com")
    assert response(conn, 404)

    # the registration mode chosen last is kept for when it is turned on again
    assert Registrations.registration_mode() == :allowlist
  end

  test "while on, an admin sees the instances registered with us" do
    Helpers.provider!(true)
    Helpers.registration_mode!(:open)
    %URI{host: host, port: port} = URI.parse(URIs.base_url())
    Process.put(:ssrf_allow_hosts, ["#{host}:#{port}"])
    Bonfire.Fasp.TestHost.mock()
    {:ok, _client} = Fasp.Client.Registration.register(URIs.base_url())
    Helpers.registration_mode!(:allowlist)

    admin_conn()
    |> visit(@path)
    |> wait_async()
    |> assert_has("[data-role=fasp_client_entry]", text: Adapter.base_url(:client))
    |> assert_has("#{@mode_input}[value=allowlist][checked]")
    |> refute_has("#{@mode_input}[value=open][checked]")

    assert Bonfire.Common.Config.repo().all(Peer) != []
  end
end
