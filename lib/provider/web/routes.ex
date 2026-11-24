defmodule Bonfire.Fasp.Provider.Web.Routes do
  @moduledoc """
  Admin routes of the provider side: the "Services we provide" page, behind `:browser` and `:admin_required`, refused by the LiveView while its module is disabled.
  """
  @behaviour Bonfire.UI.Common.RoutesModule

  defmacro __using__(_) do
    quote do
      scope "/fasp", Bonfire.Fasp.Provider.Web do
        pipe_through(:browser)
        pipe_through(:admin_required)

        live("/services/provided", ServicesLive)
      end
    end
  end
end
