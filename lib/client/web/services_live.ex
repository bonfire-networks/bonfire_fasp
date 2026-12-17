defmodule Bonfire.Fasp.Client.Web.ServicesLive do
  @moduledoc """
  "Services we use": the FASPs this instance uses, an admin page in the instance settings (`/fasp/services/used`, behind `:admin_required`). It lists them, adds one by host, shows the manual sign-up link when a FASP asks for one, toggles the capabilities a FASP offers, and revokes a registration.

  The data and the actions live in `Bonfire.Fasp.Client`; the events (`phx-click="Bonfire.Fasp.Client:..."`) are handled by `Bonfire.Fasp.Client.LiveHandler`.
  """
  use Bonfire.UI.Common.Web, :surface_live_view

  on_mount(
    {LivePlugs, [Bonfire.UI.Me.LivePlugs.LoadCurrentUser, Bonfire.UI.Me.LivePlugs.AdminRequired]}
  )

  def mount(params, _session, socket) do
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
       # what each offered capability offers, once asked for: `local_id => %{capability id => [{key, [string]}]}`
       details: %{},
       # what each FASP says about itself, once asked for: `local_id => %{"name" => _, ...}` (`Bonfire.Fasp.Client.offered_capabilities/2`)
       info: %{},
       add_result: nil
     )
     |> Bonfire.Fasp.Client.LiveHandler.load()
     |> show_just_registered(params)}
  end

  # the registration completion page sends the admin here with `?offered=<local_id>`
  defp show_just_registered(socket, %{"offered" => local_id}) when is_binary(local_id) do
    if connected?(socket) and socket.assigns.authorized do
      Bonfire.Fasp.Client.LiveHandler.show_offered(socket, local_id)
    else
      socket
    end
  end

  defp show_just_registered(socket, _params), do: socket

  def state_label(:registered), do: l("Registered")
  def state_label(:pending_manual), do: l("Waiting for the sign-up")
  def state_label(:revoked), do: l("Revoked")
  def state_label(:unrecognised), do: l("Not recognised")
  def state_label(_), do: l("Unknown")

  # why a FASP is in a state that needs the admin's attention, if it is
  def state_note(%{state: :unrecognised}),
    do: Bonfire.Fasp.Client.Web.Messages.error({:unsigned_response, 401})

  def state_note(_), do: nil

  def host(peer) do
    case Bonfire.Fasp.Peer.base_url(peer) do
      base_url when is_binary(base_url) -> URI.parse(base_url).host || base_url
      _ -> ""
    end
  end

  def registered_count(peers), do: Enum.count(peers, &(&1.state == :registered))

  def callback_active?(peer), do: Bonfire.Fasp.DebugCallback.active?(peer)

  def body_text(nil), do: "-"
  def body_text(body), do: Jason.encode!(body)

  # the provider's own URLs are linked only when they are web addresses
  def web_url?(url) when is_binary(url), do: URI.parse(url).scheme in ["http", "https"]
  def web_url?(_), do: false

  def detail_label(:content_types), do: l("Content types")
  def detail_label(:representations), do: l("Representations")
  def detail_label(:content_security_policy_hosts), do: l("Content security policy hosts")
  def detail_label(key), do: key |> to_string() |> String.replace("_", " ") |> String.capitalize()

  def enabled?(peer, %{"id" => id, "version" => version}),
    do: %{"id" => id, "version" => version} in peer.capabilities
end
