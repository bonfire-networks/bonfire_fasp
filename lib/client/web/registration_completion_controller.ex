defmodule Bonfire.Fasp.Client.Web.RegistrationCompletionController do
  @moduledoc """
  `GET /fasp/client/registration_completion?return_id=`: where a FASP sends the admin back after a manual sign-up. `return_id` is the `return_to_server` id of the link we gave out; `Bonfire.Fasp.Client.complete_registration/2` sends that registration again. The answer is a message on the "Services we use" page. The route is behind `:admin_required`.
  """
  use Bonfire.UI.Common.Web, :controller

  alias Bonfire.Fasp.Client.Web.Messages

  @page_path "/fasp/services/used"

  def show(conn, params) do
    case Bonfire.Fasp.Client.complete_registration(params["return_id"],
           current_user: current_user(conn)
         ) do
      {:ok, %Fasp.Peer{base_url: base_url, local_id: local_id}} ->
        conn
        |> assign_flash(
          :info,
          l("Registered with %{host}.", host: URI.parse(base_url).host || base_url)
        )
        |> redirect_to("#{@page_path}?#{URI.encode_query(%{"offered" => local_id})}")

      {:manual_required, _url} ->
        conn
        |> assign_flash(
          :error,
          l("The FASP did not accept the registration yet: finish the sign-up there first.")
        )
        |> redirect_to(@page_path)

      {:error, reason} ->
        conn
        |> assign_flash(:error, Messages.error(reason))
        |> redirect_to(@page_path)
    end
  end
end
