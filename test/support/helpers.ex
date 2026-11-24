defmodule Bonfire.Fasp.Helpers do
  @moduledoc "Shortcuts for the FASP tests."

  alias Bonfire.Common.Settings

  @doc "Sets who may register with us as their FASP: `:allowlist`, `:open` or `:closed`."
  def registration_mode!(mode) do
    Settings.put([:bonfire_fasp, :provider_registration], mode,
      scope: :instance,
      skip_boundary_check: true
    )
  end

  @doc "Adds a host to the instance-wide allow-list (the archipelago)."
  def allowlist_host!(host) do
    Bonfire.Federate.ActivityPub.Instances.add_to_allowlist(host,
      scope: :instance_wide,
      skip_boundary_check: true
    )
  end
end
