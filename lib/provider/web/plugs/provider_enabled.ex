defmodule Bonfire.Fasp.Provider.Web.Plugs.ProviderEnabled do
  @moduledoc "Answers 404 and halts unless `Bonfire.Fasp.Provider.enabled?/0`."
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if Bonfire.Fasp.Provider.enabled?() do
      conn
    else
      conn
      |> send_resp(404, "FASP provider endpoints are disabled")
      |> halt()
    end
  end
end
