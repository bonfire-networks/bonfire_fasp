defmodule Bonfire.Fasp.Provider.Web.DebugCallbackLogsPlug do
  @moduledoc """
  `POST /debug/v0/callback/logs` under the provider base URL: a client asks us to call it back (`Bonfire.Fasp.Provider` hands the request over). Answers:

  - 404 while this instance does not offer the capability (`Bonfire.Fasp.DebugCallback.offered?/0`)
  - 401 for a request that is not signed by a registered client
  - 403 (signed) for a client that did not activate `callback`
  - 400 (signed) for a body that is not empty or a JSON object
  - 201 (signed): the call is logged and the call back queued (`Bonfire.Fasp.Provider.DebugCallback.receive_call/3`)
  """
  @behaviour Plug

  import Plug.Conn

  alias Bonfire.Fasp.DebugCallback
  alias Bonfire.Fasp.Provider.DebugCallback, as: ProviderDebug
  alias Fasp.Plug.{SignResponse, VerifySignature}

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if DebugCallback.offered?() do
      conn = VerifySignature.call(conn, VerifySignature.init(role: :provider))

      if conn.halted, do: conn, else: conn |> SignResponse.call([]) |> handle()
    else
      conn |> send_resp(404, "") |> halt()
    end
  end

  defp handle(%{assigns: %{fasp_peer: peer, fasp_raw_body: raw}} = conn) do
    with {:active, true} <- {:active, DebugCallback.active?(peer)},
         {:ok, body} <- DebugCallback.parse_body(raw) do
      ProviderDebug.receive_call(peer, DebugCallback.remote_ip(conn), body)
      send_resp(conn, 201, "")
    else
      {:active, false} -> send_resp(conn, 403, "")
      :error -> send_resp(conn, 400, "")
    end
  end
end
