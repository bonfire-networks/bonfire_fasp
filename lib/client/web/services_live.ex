defmodule Bonfire.Fasp.Client.Web.ServicesLive do
  @moduledoc """
  "Services we use": the FASPs this instance uses, an admin page in the instance settings (`/fasp/services/used`, behind `:admin_required`). It lists them, adds one by host, shows the manual sign-up link when a FASP asks for one, toggles the capabilities a FASP offers, and revokes a registration.

  The data and the actions live in `Bonfire.Fasp.Client`; the events (`phx-click="Bonfire.Fasp.Client:..."`) are handled by `Bonfire.Fasp.Client.LiveHandler`.
  """
  use Bonfire.UI.Common.Web, :surface_live_view

  on_mount(
    {LivePlugs, [Bonfire.UI.Me.LivePlugs.LoadCurrentUser, Bonfire.UI.Me.LivePlugs.AdminRequired]}
  )

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: l("Services we use"),
       nav_items:
         if(nav = maybe_module(Bonfire.UI.Me.InstanceSidebarSettingsNavLive),
           do: nav.declared_nav()
         )
         |> List.wrap(),
       without_sidebar: :minimal,
       back: true,
       selected_tab: "fasp_client",
       id: nil,
       section: nil,
       page: "instance_settings",
       scope: :instance,
       # the capabilities each FASP offers, once asked for: `local_id => [%{"id" =>, "version" =>}]`
       offered: %{},
       add_result: nil
     )
     |> Bonfire.Fasp.Client.LiveHandler.load()}
  end

  def state_label(:registered), do: l("Registered")
  def state_label(:pending_manual), do: l("Waiting for the sign-up")
  def state_label(:revoked), do: l("Revoked")
  def state_label(_), do: l("Unknown")

  def host(%{base_url: base_url}), do: URI.parse(base_url).host || base_url

  def registered_count(peers), do: Enum.count(peers, &(&1.state == :registered))

  def callback_active?(peer), do: Bonfire.Fasp.DebugCallback.active?(peer)

  def body_text(nil), do: "-"
  def body_text(body), do: Jason.encode!(body)

  def enabled?(peer, %{"id" => id, "version" => version}),
    do: %{"id" => id, "version" => version} in peer.capabilities
end
