defmodule Bonfire.Fasp.Client.Workers.RevokeWorkerTest do
  use Bonfire.Fasp.DataCase, async: false

  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Client.Workers.RevokeWorker

  setup do
    %URI{host: host, port: port} = URI.parse(URIs.base_url())
    Process.put(:ssrf_allow_hosts, ["#{host}:#{port}"])
    Bonfire.Fasp.Helpers.registration_mode!(:open)
    Bonfire.Fasp.TestHost.mock()

    {:ok, server} = Fasp.Client.Registration.register(URIs.base_url())
    {:ok, peer: server}
  end

  defp job(peer, attempt, max_attempts \\ 3),
    do: %Oban.Job{
      args: %{"local_id" => peer.local_id},
      attempt: attempt,
      max_attempts: max_attempts
    }

  defp state(peer), do: Adapter.get_peer_by_local_id(peer.local_id).state

  # the FASP cannot be reached
  defp unreachable, do: Tesla.Mock.mock(fn _ -> {:error, :econnrefused} end)

  test "retries at least three times, on a queue the app runs" do
    assert RevokeWorker.__opts__()[:max_attempts] >= 3
    assert RevokeWorker.__opts__()[:queue] in [:scheduled, "scheduled"]
  end

  test "revokes at the FASP and stores the revocation", %{peer: peer} do
    assert :ok = RevokeWorker.perform(job(peer, 1))

    assert state(peer) == :revoked
  end

  test "an error before the last attempt asks for a retry and stores nothing", %{peer: peer} do
    unreachable()

    assert {:error, _} = RevokeWorker.perform(job(peer, 1))
    assert {:error, _} = RevokeWorker.perform(job(peer, 2))

    assert state(peer) == :registered
  end

  test "an error on the last attempt stores the revocation anyway", %{peer: peer} do
    unreachable()

    assert {:error, _} = RevokeWorker.perform(job(peer, 3))

    assert state(peer) == :revoked
  end

  test "a peer that is not stored is cancelled" do
    assert {:cancel, :not_found} =
             RevokeWorker.perform(%Oban.Job{
               args: %{"local_id" => "nope"},
               attempt: 1,
               max_attempts: 3
             })
  end
end
