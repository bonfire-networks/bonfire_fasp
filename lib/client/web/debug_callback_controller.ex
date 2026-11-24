defmodule Bonfire.Fasp.Client.Web.DebugCallbackController do
  @moduledoc """
  `POST /fasp/client/debug/v0/callback/responses`: the call a FASP makes back after we asked for it (`Bonfire.Fasp.Client.DebugCallback.trigger/2`). It runs behind the `:fasp_client_api` pipeline, which verifies the signature (the peer is in `conn.assigns.fasp_peer`) and signs the answer. Only a FASP that has `callback` active is served (403 otherwise); the call is logged and answered 201.
  """
  use Bonfire.UI.Common.Web, :controller

  import Plug.Conn

  alias Bonfire.Fasp.Client.DebugCallback, as: ClientDebug
  alias Bonfire.Fasp.DebugCallback

  def create(%{assigns: %{fasp_peer: peer}} = conn, _params) do
    with {:active, true} <- {:active, DebugCallback.active?(peer)},
         {:ok, body} <- DebugCallback.parse_body(conn.assigns[:fasp_raw_body]) do
      ClientDebug.receive_call(peer, DebugCallback.remote_ip(conn), body)
      send_resp(conn, 201, "")
    else
      {:active, false} -> send_resp(conn, 403, "")
      :error -> send_resp(conn, 400, "")
    end
  end
end
