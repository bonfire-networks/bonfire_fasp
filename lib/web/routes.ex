defmodule Bonfire.Fasp.Web.Routes do
  @moduledoc """
  Route definitions for the FASP extension.

  - `/fasp/provider`: the provider role, `Fasp.Provider.Router` reached through `Bonfire.Fasp.Provider`, which answers 404 while that module is disabled. The router verifies and signs the calls that need it.
  - `/.well-known/host-meta.json`: see `Bonfire.Fasp.Provider.Web.HostMeta`.
  - `/fasp/client`: the base URL of the client role. Extensions with a capability that a FASP calls back on mount their routes there with `pipe_through(:fasp_client_api)`, which verifies the signature of the FASP and signs the response. This extension mounts `POST /debug/v0/callback/responses` of the debug capability (`Bonfire.Fasp.Client.Web.DebugCallbackController`), and `POST /fasp/rms/v0/hooks/:hook`, the webhooks of the `rms` capability (`Bonfire.Fasp.Client.Web.RmsHookController`: one action for `create`, `reject` and `delete`, which reads the body's `hook`, not the path's).
  """
  @behaviour Bonfire.UI.Common.RoutesModule

  defmacro __using__(_) do
    quote do
      pipeline :fasp_provider_api do
        plug(Bonfire.Fasp.Web.Plugs.RawBody)
      end

      pipeline :fasp_client_api do
        plug(:basic_json)
        plug(Bonfire.Fasp.Web.Plugs.RawBody)
        plug(Fasp.Plug.VerifySignature, role: :client)
        plug(Fasp.Plug.SignResponse)
      end

      scope "/" do
        pipe_through(:fasp_provider_api)

        forward("/fasp/provider", Bonfire.Fasp.Provider)
      end

      scope "/fasp/client", Bonfire.Fasp.Client.Web do
        pipe_through(:fasp_client_api)

        post("/debug/v0/callback/responses", DebugCallbackController, :create)
        post("/fasp/rms/v0/hooks/:hook", RmsHookController, :create)
      end

      get("/.well-known/host-meta.json", Bonfire.Fasp.Provider.Web.HostMeta, [])
    end
  end
end
