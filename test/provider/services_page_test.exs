defmodule Bonfire.Fasp.Provider.Web.ServicesPageTest do
  @moduledoc """
  "Services we provide" (`/fasp/services/provided`): only while the provider is on, who may register with this instance and the instances that did.
  """
  use Bonfire.Fasp.FeatureCase, async: false

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Provider.Registrations

  @path "/fasp/services/provided"
  @mode_input "input[name='bonfire_fasp[provider_registration]']"

  defp admin_conn do
    account = fake_account!()
    admin = fake_admin!(account)
    conn(user: admin, account: account)
  end

  setup do
    # instance settings are cached outside the test sandbox and leak between tests
    Helpers.registration_mode!(:allowlist)
    :ok
  end

  test "is not found while the provider is off" do
    refute Bonfire.Fasp.Provider.enabled?()

    assert admin_conn() |> get(@path) |> response(404)
  end

  test "a member who is not an admin is sent away" do
    Process.put([:bonfire_fasp, :provider_enabled], true)
    account = fake_account!()
    user = fake_user!(account)

    conn(user: user, account: account)
    |> visit(@path)
    |> refute_path(@path)
  end

  test "while on, an admin sees the registration mode and the instances registered with us" do
    Process.put([:bonfire_fasp, :provider_enabled], true)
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
    |> choose("input[value=open]", "Open", exact: false)

    assert Registrations.registration_mode() == :open
  end
end
