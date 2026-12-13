defmodule Bonfire.Fasp.Client.DebugCallback do
  @moduledoc """
  The client side of the debug `callback` capability (see `Bonfire.Fasp.DebugCallback`): asking a FASP to call us back, and logging the calls we receive.

  `trigger/2` and `logs/1` act for an instance admin: pass `current_user:` (it must be allowed to configure the instance) or `skip_boundary_check: true`, otherwise they return `{:error, :unauthorized}`.
  """

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.Admin
  alias Bonfire.Fasp.DebugCallback

  @doc """
  Asks the FASP to call us back: a signed `POST /debug/v0/callback/logs` to it, with `body:` (a map; default a short test message) as JSON. The FASP answers 201 and then calls `POST /debug/v0/callback/responses` on us.

  Returns `{:ok, body}` (the body sent), `{:error, :not_found}` for a FASP that is not registered, `{:error, :capability_not_active}` when `callback` is not active at that FASP (the FASP is not called), `{:error, {:http_status, status}}` for another answer than 201, or the error of `Fasp.SignedRequest.request/4`.
  """
  def trigger(local_id, opts \\ []) do
    with :ok <- Admin.check(opts) do
      case Adapter.get_peer_by_local_id(local_id, :client) do
        %Fasp.Peer{role: :client, state: :registered} = peer ->
          if DebugCallback.active?(peer),
            do: call(peer, opts[:body] || default_body()),
            else: {:error, :capability_not_active}

        _ ->
          {:error, :not_found}
      end
    end
  end

  defp call(peer, body) do
    case Fasp.SignedRequest.request(peer, :post, "/debug/v0/callback/logs", body) do
      {:ok, %{status: 201}} -> {:ok, body}
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
      {:error, _} = error -> error
    end
  end

  defp default_body,
    do: %{"message" => "Test callback", "sent_at" => DateTime.to_iso8601(DateTime.utc_now())}

  @doc "Logs a call received from a FASP (the answer to `trigger/2`)."
  def receive_call(%Fasp.Peer{role: :client} = peer, ip, body),
    do: DebugCallback.record(:client, peer, ip, body)

  @doc "The callbacks received, newest first, as `{:ok, [%{at:, peer:, ip:, body:}]}`."
  def logs(opts \\ []) do
    with :ok <- Admin.check(opts), do: {:ok, DebugCallback.list(:client)}
  end
end
