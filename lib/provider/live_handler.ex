defmodule Bonfire.Fasp.Provider.Registrations.LiveHandler do
  @moduledoc """
  Handles the `phx-change="Bonfire.Fasp.Provider.Registrations:set_choice"` event of the registration mode cards on `Bonfire.Fasp.Provider.Web.ServicesLive`. The work is in `Bonfire.Fasp.Provider.Registrations`, which refuses anyone who may not configure the instance.

  This handler is not `Bonfire.Fasp.Provider.LiveHandler`, as the module `Bonfire.Fasp.Provider` is the one the cards switch off, and a disabled module's handler would refuse the event that turns it back on.
  """
  use Bonfire.UI.Common.Web, :live_handler

  alias Bonfire.Fasp.Provider.Registrations

  def handle_event(
        "set_choice",
        %{"bonfire_fasp" => %{"provider_registration" => choice}},
        socket
      ) do
    case Registrations.set_choice(choice, current_user: current_user(socket)) do
      :ok ->
        {:noreply, load(socket)}

      {:error, _} ->
        {:noreply,
         socket
         |> assign_flash(:error, l("You can't change this."))
         |> load()}
    end
  end

  @doc "Assigns the cards' current choice, and the instances registered with us (the page shows them only while the provider is on); `authorized: false` when the viewer may not configure the instance."
  def load(socket) do
    case Registrations.list(current_user: current_user(socket)) do
      {:ok, peers} ->
        {:ok, debug_calls} =
          Bonfire.Fasp.Provider.DebugCallback.logs(current_user: current_user(socket))

        assign(socket,
          authorized: true,
          peers: peers,
          debug_calls: debug_calls,
          registration_mode: to_string(Registrations.choice())
        )

      _ ->
        assign(socket, authorized: false, peers: [], debug_calls: [], registration_mode: nil)
    end
  end
end
