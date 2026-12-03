defmodule Bonfire.Fasp.Provider.Web.ServicesLive do
  @moduledoc """
  "Services we provide": the cards that turn the provider on or off and set who may register with this instance as their FASP, and while it is on, which instances did. An admin page in the instance settings (`/fasp/services/provided`, behind `:admin_required`), reachable while the `Bonfire.Fasp.Provider` module is disabled, so the cards can turn it on. The data is in `Bonfire.Fasp.Provider.Registrations`.
  """
  use Bonfire.UI.Common.Web, :surface_live_view

  on_mount(
    {LivePlugs, [Bonfire.UI.Me.LivePlugs.LoadCurrentUser, Bonfire.UI.Me.LivePlugs.AdminRequired]}
  )

  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        page_title: l("Services we provide"),
        nav_items:
          if(nav = maybe_module(Bonfire.UI.Me.InstanceSidebarSettingsNavLive),
            do: nav.declared_nav()
          )
          |> List.wrap(),
        without_sidebar: :minimal,
        back: true,
        selected_tab: "fasp_provider",
        id: nil,
        section: nil,
        page: "instance_settings",
        scope: :instance
      )

    {:ok, Bonfire.Fasp.Provider.Registrations.LiveHandler.load(socket)}
  end

  def debug_callback_offered?, do: Bonfire.Fasp.DebugCallback.offered?()

  def body_text(nil), do: "-"
  def body_text(body), do: Jason.encode!(body)

  def state_label(:registered), do: l("Registered")
  def state_label(:revoked), do: l("Revoked")
  def state_label(_), do: l("Unknown")
end
