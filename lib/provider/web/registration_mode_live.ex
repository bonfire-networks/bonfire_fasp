defmodule Bonfire.Fasp.Provider.Web.RegistrationModeLive do
  @moduledoc """
  Radio cards that turn the provider role on or off and set who may register with this instance as their FASP: Disabled (the default), No new registrations, Archipelago, All. They save through `Bonfire.Fasp.Provider.Registrations.set_choice/2`: Disabled turns the `Bonfire.Fasp.Provider` module off, the others turn it on and set the instance setting `[:bonfire_fasp, :provider_registration]`. The same pattern as `Bonfire.Federate.ActivityPub.Web.FederationModeLive`: the native radios and CSS own the highlight, `phx-change` saves, and the grid is `phx-update="ignore"` so the re-render after saving does not reset the choice.
  """
  use Bonfire.UI.Common.Web, :stateless_component

  # the current choice, as a radio value
  prop mode, :string, default: "disabled"

  def cards do
    [
      %{
        value: "disabled",
        name: l("Disabled"),
        tag: l("Off"),
        icon: "ph:lock-simple-duotone",
        description: l("This instance doesn't act as a FASP provider.")
      },
      %{
        value: "closed",
        name: l("No new registrations"),
        tag: l("Nobody new"),
        icon: "ph:prohibit-duotone",
        description: l("This instance keeps serving the instances already registered.")
      },
      %{
        value: "allowlist",
        name: l("Archipelago"),
        tag: l("Allow-list only"),
        icon: "ph:list-checks-duotone",
        description: l("Only instances on the archipelago allow-list can register.")
      },
      %{
        value: "open",
        name: l("All"),
        tag: l("Any instance"),
        icon: "ph:globe-duotone",
        description: l("Any instance can register.")
      }
    ]
  end

  def allowlist_link,
    do: {~p"/settings/instance/remote_allow_list", l("Manage archipelago federation allow-list")}
end
