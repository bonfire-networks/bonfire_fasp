defmodule Bonfire.Fasp.Provider.Web.Routes do
  @moduledoc """
  Admin routes of the provider side: the "Services we provide" page, behind `:browser` and `:admin_required`, and a 404 unless `Bonfire.Fasp.Provider.enabled?/0`.
  """
  @behaviour Bonfire.UI.Common.RoutesModule

  defmacro __using__(_) do
    quote do
      pipeline :fasp_provider_admin do
        plug(Bonfire.Fasp.Provider.Web.Plugs.ProviderEnabled)
      end

      scope "/fasp", Bonfire.Fasp.Provider.Web do
        pipe_through(:browser)
        pipe_through(:admin_required)
        pipe_through(:fasp_provider_admin)

        live("/services/provided", ServicesLive)
      end
    end
  end
end
