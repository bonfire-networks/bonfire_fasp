defmodule Bonfire.Fasp.Provider.DebugCallback do
  @moduledoc """
  The provider side of the debug `callback` capability (see `Bonfire.Fasp.DebugCallback`): logging the calls clients make, and calling them back.

  `logs/1` acts for an instance admin: pass `current_user:` (it must be allowed to configure the instance) or `skip_boundary_check: true`, otherwise it returns `{:error, :unauthorized}`.
  """

  alias Bonfire.Fasp.Admin
  alias Bonfire.Fasp.DebugCallback
  alias Bonfire.Fasp.Provider.Workers.DebugCallbackWorker

  @doc "Logs a call from a client that has `callback` active, and queues the call back to it with the same body (`Bonfire.Fasp.Provider.Workers.DebugCallbackWorker`)."
  def receive_call(%Fasp.Peer{role: :provider} = peer, ip, body) do
    DebugCallback.record(:provider, peer, ip, body)

    {:ok, _job} =
      %{"local_id" => peer.local_id, "body" => body} |> DebugCallbackWorker.new() |> Oban.insert()

    :ok
  end

  @doc "The calls received, newest first, as `{:ok, [%{at:, peer:, ip:, body:}]}`."
  def logs(opts \\ []) do
    with :ok <- Admin.check(opts), do: {:ok, DebugCallback.list(:provider)}
  end
end
