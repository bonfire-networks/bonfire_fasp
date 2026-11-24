defmodule Bonfire.Fasp.Web.HostMeta do
  @moduledoc """
  `/.well-known/host-meta.json`: the FASP links of `Fasp.Provider.HostMeta` while the provider role is enabled, an empty list of links otherwise. ActivityPub serves `/.well-known/host-meta` (XML) on its own.
  """
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    if Bonfire.Fasp.Provider.enabled?() do
      Fasp.Provider.HostMeta.call(conn, Fasp.Provider.HostMeta.init(opts))
    else
      conn
      |> put_resp_content_type("application/json")
      |> send_resp(200, Jason.encode!(%{"links" => []}))
    end
  end
end
