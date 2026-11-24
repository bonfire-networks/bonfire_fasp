defmodule Bonfire.Fasp do
  @moduledoc "./README.md" |> File.stream!() |> Enum.drop(1) |> Enum.join()

  use Bonfire.Common.Config
  use Bonfire.Common.Localise
  import Bonfire.Common.Modularity.DeclareHelpers

  declare_extension(
    l("Fediverse Auxiliary Service Providers"),
    icon: "bi:hdd-network",
    description: l("Use and offer fediverse auxiliary services, such as media storage")
  )

  def repo, do: Config.repo()
end
