defmodule Bonfire.Fasp.Provider.Workers.DebugCallbackWorker do
  @moduledoc """
  Calls a client back after it called `POST /debug/v0/callback/logs`: a signed `POST /debug/v0/callback/responses` under its base URL, with the same body.

  Args: `%{"local_id" => local_id, "body" => body}` of the client peer and the JSON object it sent (or `nil`). The call is only made while the client has `callback` active; a client that is gone or turned it off is cancelled. Any answer but 201 is retried.
  """

  use Oban.Worker, queue: :scheduled, max_attempts: 3

  alias Bonfire.Fasp.Adapter
  alias Bonfire.Fasp.DebugCallback

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"local_id" => local_id} = args}) do
    case Adapter.get_peer_by_local_id(local_id, :provider) do
      %Fasp.Peer{role: :provider, state: :registered} = peer ->
        if DebugCallback.active?(peer),
          do: call_back(peer, args["body"]),
          else: {:cancel, :capability_not_active}

      _ ->
        {:cancel, :not_found}
    end
  end

  defp call_back(peer, body) do
    case Fasp.SignedRequest.request(peer, :post, "/debug/v0/callback/responses", body) do
      {:ok, %{status: 201}} -> :ok
      {:ok, %{status: status}} -> {:error, {:http_status, status}}
      {:error, _} = error -> error
    end
  end
end
