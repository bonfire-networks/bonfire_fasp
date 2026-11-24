defmodule Bonfire.Fasp.TestHost do
  @moduledoc """
  Answers FASP requests in the calling process, for tests that mock HTTP with `Tesla.Mock`: it mounts the provider routes the way `Bonfire.Fasp.Web.Routes` does.

      Bonfire.Fasp.TestHost.mock()
  """

  use Plug.Router

  plug :match
  plug :dispatch

  get("/.well-known/host-meta.json", to: Fasp.Provider.HostMeta)

  # the one capability route of the extension, as `Bonfire.Fasp.Provider` dispatches it
  post("/fasp/provider/debug/v0/callback/logs",
    to: Bonfire.Fasp.Provider.Web.DebugCallbackLogsPlug
  )

  forward "/fasp/provider", to: Fasp.Provider.Router

  match _ do
    send_resp(conn, 404, "")
  end

  @doc "Makes every outgoing request of the process (`Tesla.Mock`) run through this host."
  def mock do
    Tesla.Mock.mock(fn %Tesla.Env{} = env ->
      conn =
        Enum.reduce(env.headers, Plug.Test.conn(env.method, env.url, env.body || ""), fn {k, v},
                                                                                         conn ->
          Plug.Conn.put_req_header(conn, k, v)
        end)

      conn = call(conn, init([]))

      %Tesla.Env{
        status: conn.status,
        headers: conn.resp_headers,
        body: IO.iodata_to_binary(conn.resp_body || "")
      }
    end)
  end
end
