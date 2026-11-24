defmodule Bonfire.Fasp.Client.Web.Routes do
  @moduledoc """
  Admin routes of the client side, all behind `:browser` and `:admin_required`: the "Services we use" page, and the page where a FASP sends the admin back after a manual sign-up.
  """
  @behaviour Bonfire.UI.Common.RoutesModule

  defmacro __using__(_) do
    quote do
      scope "/fasp", Bonfire.Fasp.Client.Web do
        pipe_through(:browser)
        pipe_through(:admin_required)

        live("/services/used", ServicesLive)
        get("/client/registration_completion", RegistrationCompletionController, :show)
      end
    end
  end
end
