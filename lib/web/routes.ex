defmodule Bonfire.Fasp.Web.Routes do
  @moduledoc """
  Route definitions for the FASP extension.

  - `/fasp/provider`: the provider role, `Fasp.Provider.Router`, only while `Bonfire.Fasp.Provider.enabled?/0`. The router verifies and signs the calls that need it.
  - `/.well-known/host-meta.json`: see `Bonfire.Fasp.Web.HostMeta`.
  - `/fasp/server`: the base URL of the fediverse server role. Extensions with a capability that a FASP calls back on mount their routes there with `pipe_through(:fasp_server_api)`, which verifies the signature of the FASP and signs the response.
  """
  @behaviour Bonfire.UI.Common.RoutesModule

  defmacro __using__(_) do
    quote do
      pipeline :fasp_provider_api do
        plug(Bonfire.Fasp.Web.Plugs.ProviderEnabled)
        plug(Bonfire.Fasp.Web.Plugs.RawBody)
      end

      pipeline :fasp_server_api do
        plug(:basic_json)
        plug(Bonfire.Fasp.Web.Plugs.RawBody)
        plug(Fasp.Plug.VerifySignature, role: :server)
        plug(Fasp.Plug.SignResponse)
      end

      scope "/" do
        pipe_through(:fasp_provider_api)

        forward("/fasp/provider", Fasp.Provider.Router)
      end

      get("/.well-known/host-meta.json", Bonfire.Fasp.Web.HostMeta, [])
    end
  end
end
