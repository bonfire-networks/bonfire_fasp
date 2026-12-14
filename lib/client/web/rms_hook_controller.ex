defmodule Bonfire.Fasp.Client.Web.RmsHookController do
  @moduledoc """
  `POST /fasp/client/fasp/rms/v0/hooks/:hook`: the webhooks of the Remote Media Storage (`rms`) capability, `create`, `reject` and `delete`. It runs behind the `:fasp_client_api` pipeline, which verifies the signature (the peer is in `conn.assigns.fasp_peer`) and signs the answer.

  One action serves the three paths: the path's `:hook` is not read, the body's `"hook"` decides (rms_fasp posts its `create` to the `reject` path). The capability's logic is `Bonfire.Files.Fasp.receive_hook/2` in bonfire_files, reached through `maybe_apply`: without it the answer is 404.

  Answers: 204 for every well-formed hook, whether or not it changed anything (the provider rolls its store back on any other answer), 400 for a body that is not a JSON object with a `hook` and a `data` object, 404 without bonfire_files. A provider can only change its own holds, which that function decides from the verified peer. Limits: only the `rms` capability's hooks are served here, and any registered provider may post them whether or not it has `rms` enabled (it has no hold to change without it).
  """
  use Bonfire.UI.Common.Web, :controller

  import Plug.Conn
  import Bonfire.Common.Utils, only: [maybe_apply: 4]

  def create(%{assigns: %{fasp_peer: peer}} = conn, _params) do
    case maybe_apply(Bonfire.Files.Fasp, :receive_hook, [peer, conn.assigns[:fasp_raw_body]],
           fallback_return: :not_available
         ) do
      :ok -> send_resp(conn, 204, "")
      {:error, :invalid} -> send_resp(conn, 400, "")
      _ -> send_resp(conn, 404, "")
    end
  end
end
