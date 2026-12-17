defmodule Bonfire.Fasp.Live.DebugFaspTest do
  @moduledoc """
  Live interop: this instance as a FASP client against the `debug_fasp` provider of https://github.com/mastodon/fasp_ruby. No mocks: real HTTP, real signatures both ways (the library refuses a response without a valid signature).

  Excluded by default (tag `:live_fasp`). Run with `just test-fasp-live`, which needs:

    * `FASP_LIVE_URL`: where debug_fasp listens, eg. `http://localhost:3100`
    * `FASP_LIVE_RUNNER`: a shell command prefix that runs a Ruby snippet in the debug_fasp app, as `$FASP_LIVE_RUNNER '<ruby>'`. Each test uses it to empty the provider's servers and set its registration mode (`FASP_MODE`), because the provider keeps one server per `baseUrl` and its settings are not exposed over HTTP without a session.

  debug_fasp has to run with `RAILS_ENV=test` (no CSRF protection on its registration POST, which the automatic registration needs, and no settings cache shared with the runner). The provider's setup is in plans/fasp.md, 3.6.
  """
  use Bonfire.Fasp.DataCase, async: false

  @moduletag :live_fasp

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client

  @opts [skip_boundary_check: true]

  setup tags do
    url = System.fetch_env!("FASP_LIVE_URL")
    runner = System.fetch_env!("FASP_LIVE_RUNNER")

    # the provider is on loopback: allow exactly it, for the calls of this test
    %URI{host: host, port: port} = URI.parse(url)
    Process.put(:ssrf_allow_hosts, ["#{host}:#{port}"])

    provider_mode!(runner, Map.fetch!(tags, :mode))

    {:ok, url: url, runner: runner, client_base_url: Adapter.base_url(:client)}
  end

  # how many calls the provider logged (`Log` of debug_fasp)
  defp provider_log_count!(runner) do
    assert {output, 0} =
             System.cmd("bash", ["-c", "#{runner} 'puts Log.count'"], stderr_to_stdout: true)

    output
    |> String.split("\n", trim: true)
    |> List.last()
    |> String.trim()
    |> String.to_integer()
  end

  # registration modes of fasp_base: automatic (open), manual, invite_only, closed
  defp provider_mode!(runner, mode) do
    ruby =
      ~s|Log.destroy_all; FaspBase::Server.destroy_all; FaspBase::User.destroy_all; FaspBase::Setting.find_or_initialize_by(name: "registration").update!(value: ENV.fetch("FASP_MODE"))|

    assert {_, 0} =
             System.cmd("bash", ["-c", "#{runner} '#{ruby}'"],
               env: [{"FASP_MODE", mode}],
               stderr_to_stdout: true
             )
  end

  defp peer!(%Fasp.Peer{local_id: local_id}), do: Adapter.get_peer_by_local_id(local_id, :client)

  @tag mode: "automatic"
  test "open registration, provider_info, activating and deactivating callback, revoking", %{
    url: url,
    runner: runner
  } do
    assert {:ok, %Fasp.Peer{state: :registered, role: :client} = peer} =
             Client.add_provider(url, @opts)

    # the stored peer holds the id and the key the provider gave us
    assert %Fasp.Peer{state: :registered, remote_id: server_id, base_url: base_url} = peer!(peer)
    assert server_id != ""
    assert base_url == url <> "/fasp"

    # a signed call, with a signed answer, both checked
    assert {:ok, %{"name" => name, "capabilities" => capabilities}} =
             Fasp.Client.ProviderInfo.fetch(peer)

    assert is_binary(name)

    assert %{"id" => "callback", "version" => "0.1"} in capabilities

    assert {:ok, [%{"id" => "callback"} | _], %{}} =
             Client.offered_capabilities(peer.local_id, @opts)

    assert {:ok, %Fasp.Peer{capabilities: [%{"id" => "callback"}]}} =
             Client.set_capability(peer.local_id, "callback", "0.1", true, @opts)

    assert [%{"id" => "callback"}] = peer!(peer).capabilities

    # our signed `POST /debug/v0/callback/logs`: the provider stores a log entry. Its call back to us is not covered: debug_fasp makes it in an `after_commit` through an SSRF-filtered client (outside development) that refuses loopback, and the test env of Bonfire serves no HTTP port anyway. The failed call back makes the provider answer an unsigned 500 after it stored the entry, which is what the library reports
    logs_before = provider_log_count!(runner)

    assert {:error, {:unsigned_response, 500}} =
             Bonfire.Fasp.Client.DebugCallback.trigger(peer.local_id, @opts)

    assert provider_log_count!(runner) == logs_before + 1

    assert {:ok, %Fasp.Peer{capabilities: []}} =
             Client.set_capability(peer.local_id, "callback", "0.1", false, @opts)

    assert [] = peer!(peer).capabilities

    # an unknown capability is refused by the provider
    assert {:error, :unknown_capability} =
             Client.set_capability(peer.local_id, "no_such_capability", "1", true, @opts)

    # fasp_ruby has no `DELETE /registration` route (fasp_base/config/routes.rb: `resource :registration, only: :create`), so revoking is answered by an unsigned Rails 404; the worker stores the revocation on its last attempt anyway
    assert {:error, {:unsigned_response, 404}} = Fasp.Client.Registration.revoke(peer)

    job = %Oban.Job{args: %{"local_id" => peer.local_id}, attempt: 3, max_attempts: 3}
    assert {:error, {:unsigned_response, 404}} = Client.Workers.RevokeWorker.perform(job)
    assert %Fasp.Peer{state: :revoked} = peer!(peer)
  end

  @tag mode: "manual"
  test "manual registration: sign up at the provider, then complete", %{
    url: url,
    client_base_url: client_base_url
  } do
    assert {:manual_required, signup_url} = Client.add_provider(url, @opts)

    assert %URI{path: "/registration/new", query: query} = URI.parse(signup_url)
    assert %{"return_id" => return_id} = URI.decode_query(query)

    assert %Fasp.Peer{state: :pending_manual, role: :client} =
             Adapter.get_peer_by_local_id(return_id, :client)

    # still not accepted before the sign-up
    assert {:manual_required, _} = Client.complete_registration(return_id, @opts)

    # the sign-up form of the provider, with the cookie that keeps `return_id`
    assert %{status: 200} = page = Req.get!(signup_url, redirect: false, retry: false)

    cookie =
      page
      |> Req.Response.get_header("set-cookie")
      |> Enum.map_join("; ", &(&1 |> String.split(";") |> hd()))

    password = "a-long-enough-password"

    signup =
      Req.post!(url <> "/registration",
        form: [
          "manual_registration[email]": "bonfire@example.com",
          "manual_registration[base_url]": client_base_url,
          "manual_registration[password]": password,
          "manual_registration[password_confirmation]": password
        ],
        headers: [{"cookie", cookie}],
        redirect: false,
        retry: false
      )

    # the provider sends the admin back to the base URL we gave it, with our id
    assert signup.status == 302
    assert [location] = Req.Response.get_header(signup, "location")
    assert location == "#{client_base_url}/registration/completion?return_id=#{return_id}"

    assert {:ok, %Fasp.Peer{state: :registered, local_id: ^return_id, remote_id: server_id}} =
             Client.complete_registration(return_id, @opts)

    assert server_id != ""
    assert %Fasp.Peer{state: :registered} = Adapter.get_peer_by_local_id(return_id, :client)

    assert {:ok, %{"capabilities" => [_ | _]}} =
             Fasp.Client.ProviderInfo.fetch(Adapter.get_peer_by_local_id(return_id, :client))
  end

  @tag mode: "closed"
  test "a closed provider refuses the registration and we store nothing", %{url: url} do
    assert {:error, :closed} = Client.add_provider(url, @opts)
    assert {:ok, []} = Client.list_peers(@opts)
  end
end
