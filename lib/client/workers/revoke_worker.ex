defmodule Bonfire.Fasp.Client.Workers.RevokeWorker do
  @moduledoc """
  Revokes our registration at a FASP (`DELETE /registration`, `Fasp.Client.Registration.revoke/1`) and stores the revocation.

  Args: `%{"local_id" => local_id}` of the peer. A failed call is retried; the revocation is stored once the FASP confirmed it, or after the last attempt, so an unreachable FASP cannot keep a registration alive on our side. A peer that is gone is cancelled.
  """

  use Oban.Worker, queue: :scheduled, max_attempts: 3

  alias Bonfire.Fasp.Adapter

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"local_id" => local_id}} = job) do
    case Adapter.get_peer_by_local_id(local_id, :client) do
      nil -> {:cancel, :not_found}
      peer -> revoke(peer, job)
    end
  end

  defp revoke(peer, job) do
    case Fasp.Client.Registration.revoke(peer) do
      :ok ->
        persist(peer)

      {:error, _} = error ->
        if job.attempt >= job.max_attempts do
          persist(peer)
          error
        else
          error
        end
    end
  end

  defp persist(peer) do
    with {:ok, _peer} <- Fasp.Client.Registration.persist_revocation(peer), do: :ok
  end
end
