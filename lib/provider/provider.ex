defmodule Bonfire.Fasp.Provider do
  @moduledoc """
  The provider role: this instance acting as a FASP for other fediverse servers (its clients).

  The role is off by default: this module (and the provider-only views) have `modularity: :disabled` in config/bonfire_fasp.exs, and an admin enables it in the extensions settings. Check it with `Bonfire.Common.Extend.module_enabled?(Bonfire.Fasp.Provider)`; the client role, using a FASP, is not affected.

  The module is also the Plug that `/fasp/provider` is forwarded to: it answers 404 while disabled (checked on every request, as the toggle is live), else hands the request to `Fasp.Provider.Router`, except `POST /debug/v0/callback/logs`, the endpoint of the debug capability (`Bonfire.Fasp.Provider.Web.DebugCallbackLogsPlug`).
  """
  @behaviour Plug

  import Plug.Conn
  alias Bonfire.Common.Extend

  @impl true
  def init(opts), do: Fasp.Provider.Router.init(opts)

  @impl true
  def call(conn, opts) do
    if Extend.module_enabled?(__MODULE__) do
      dispatch(conn, opts)
    else
      conn |> send_resp(404, "") |> halt()
    end
  end

  defp dispatch(%{method: "POST", path_info: ["debug", "v0", "callback", "logs"]} = conn, _opts),
    do: Bonfire.Fasp.Provider.Web.DebugCallbackLogsPlug.call(conn, [])

  defp dispatch(conn, opts), do: Fasp.Provider.Router.call(conn, opts)
end
