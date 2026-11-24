defmodule Bonfire.Fasp.Provider.Web.RegistrationModeLive do
  @moduledoc """
  Radio cards for who may register with this instance as their FASP, saved to the instance setting `[:bonfire_fasp, :provider_registration]`. The same pattern as `Bonfire.UI.Me.SettingsViewsLive.FederationModeLive`: the native radios and CSS own the highlight, `phx-change` saves, and the grid is `phx-update="ignore"` so the re-render after saving does not reset the choice.
  """
  use Bonfire.UI.Common.Web, :stateless_component

  # the current mode, as a radio value
  prop mode, :string, default: "allowlist"

  def cards do
    [
      %{
        value: "allowlist",
        name: l("Archipelago"),
        tag: l("Allow-list only"),
        icon: "ph:list-checks-duotone",
        description: l("Only instances on the federation allow-list may register.")
      },
      %{
        value: "open",
        name: l("Open"),
        tag: l("Any instance"),
        icon: "ph:globe-duotone",
        description: l("Any instance may register.")
      },
      %{
        value: "closed",
        name: l("Closed"),
        tag: l("Nobody"),
        icon: "ph:prohibit-duotone",
        description: l("No instance may register.")
      }
    ]
  end

  def allowlist_link,
    do: {~p"/settings/instance/remote_allow_list", l("Manage archipelago federation allow-list")}
end
