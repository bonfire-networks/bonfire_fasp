defmodule Bonfire.Fasp.RuntimeConfig do
  use Bonfire.Common.Localise

  @behaviour Bonfire.Common.ConfigModule
  def config_module, do: true

  @doc """
  Sets runtime configuration for the extension (typically by reading ENV variables).

  None so far: the provider role is switched on in the extensions settings (the `:modularity` of `Bonfire.Fasp.Provider`, off by default in config/bonfire_fasp.exs).
  """
  def config do
    :ok
  end
end
