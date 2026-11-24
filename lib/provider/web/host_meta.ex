defmodule Bonfire.Fasp.Provider.Web.HostMeta do
  @moduledoc """
  `/.well-known/host-meta.json`: the FASP links of `Fasp.Provider.HostMeta` while the provider role is enabled, 404 otherwise. ActivityPub serves `/.well-known/host-meta` (XML) on its own.
  """
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, opts) do
    if Bonfire.Common.Extend.module_enabled?(Bonfire.Fasp.Provider) do
      Fasp.Provider.HostMeta.call(conn, Fasp.Provider.HostMeta.init(opts))
    else
      send_resp(conn, 404, "")
    end
  end
end
