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

  @doc """
  Makes this instance its own pretend FASP for the process, over mocked HTTP (`Bonfire.Fasp.TestHost`): a FASP on this instance's own host is refused, so the pretend FASP is `https://fasp.local` and the pretend client of it is `https://client.local`, through the config key the adapter reads for its base URLs. Returns the host to register with (`"https://fasp.local"`).
  """
  def self_as_fasp! do
    Process.put([:bonfire_fasp, :base_urls], %{
      client: "https://client.local/fasp/client",
      provider: "https://fasp.local/fasp/provider"
    })

    Process.put(:ssrf_allow_hosts, ["fasp.local:443", "client.local:443"])
    Bonfire.Fasp.TestHost.mock()
    "https://fasp.local"
  end

  @doc "The stored registration rows of a role (`:client`: FASPs we use, `:provider`: servers using us), oldest first."
  def rows(role) do
    import Ecto.Query, only: [from: 2]
    module = Bonfire.Fasp.Peer.schema_for(role)
    Bonfire.Common.Config.repo().all(from(p in module, order_by: [asc: p.inserted_at]))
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
