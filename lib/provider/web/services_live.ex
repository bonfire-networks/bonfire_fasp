defmodule Bonfire.Fasp.Provider.Web.ServicesLive do
  @moduledoc """
  "Services we provide": who may register with this instance as their FASP, and which instances did. An admin page in the instance settings (`/fasp/services/provided`, behind `:admin_required`), only while `Bonfire.Fasp.Provider.enabled?/0`. The data is in `Bonfire.Fasp.Provider.Registrations`.
  """
  use Bonfire.UI.Common.Web, :surface_live_view

  on_mount(
    {LivePlugs, [Bonfire.UI.Me.LivePlugs.LoadCurrentUser, Bonfire.UI.Me.LivePlugs.AdminRequired]}
  )

  alias Bonfire.Fasp.Provider.Registrations

  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        page_title: l("Services we provide"),
        nav_items: Bonfire.UI.Me.InstanceSidebarSettingsNavLive.declared_nav() |> List.wrap(),
        without_sidebar: :minimal,
        back: true,
        selected_tab: "fasp_provider",
        id: nil,
        section: nil,
        page: "instance_settings",
        scope: :instance
      )

    case Registrations.list(current_user: current_user(socket)) do
      {:ok, peers} ->
        {:ok,
         assign(socket,
           authorized: true,
           peers: peers,
           registration_mode: to_string(Registrations.registration_mode())
         )}

      _ ->
        {:ok, assign(socket, authorized: false, peers: [], registration_mode: nil)}
    end
  end

  def state_label(:registered), do: l("Registered")
  def state_label(:revoked), do: l("Revoked")
  def state_label(_), do: l("Unknown")
end
