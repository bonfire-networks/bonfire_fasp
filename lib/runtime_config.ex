defmodule Bonfire.Fasp.RuntimeConfig do
  use Bonfire.Common.Localise

  @behaviour Bonfire.Common.ConfigModule
  def config_module, do: true

  @doc """
  Sets runtime configuration for the extension (typically by reading ENV variables).

    * `ENABLE_FASP_PROVIDER` - set to `true` to act as a FASP for other fediverse servers (off by default)
  """
  def config do
    import Config

    config :bonfire_fasp,
      provider_enabled: System.get_env("ENABLE_FASP_PROVIDER") == "true"
  end
end
