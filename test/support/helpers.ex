defmodule Bonfire.Fasp.Helpers do
  @moduledoc "Shortcuts for the FASP tests."

  alias Bonfire.Common.Settings

  @provider_modules [Bonfire.Fasp.Provider]

  @doc "Turns the provider role on or off the way the registration mode cards do (`Settings.put` of `[Bonfire.Fasp.Provider, :modularity]` at instance scope, `nil` to enable). Puts the default (off) back when the test ends."
  def provider!(on?) when is_boolean(on?) do
    set = fn value ->
      for module <- @provider_modules do
        Settings.put([module, :modularity], value,
          scope: :instance,
          skip_boundary_check: true
        )

        Bonfire.Common.Extend.clear_modularity_cache(module)
      end
    end

    set.(if on?, do: nil, else: :disabled)

    # the instance setting also lives in the application config, which outlasts the test (and its database sandbox)
    ExUnit.Callbacks.on_exit(fn ->
      for module <- @provider_modules do
        Bonfire.Common.Config.put([module, :modularity], :disabled, :bonfire_fasp)
        Bonfire.Common.Extend.clear_modularity_cache(module)
      end
    end)

    :ok
  end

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
