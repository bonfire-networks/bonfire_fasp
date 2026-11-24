defmodule Bonfire.Fasp.Application do
  @moduledoc "Creates the in-memory table of the debug callback log (`Bonfire.Fasp.DebugCallback`)."
  use Application

  def start(_type, _args) do
    Bonfire.Fasp.DebugCallback.init_log()
    Supervisor.start_link([], strategy: :one_for_one, name: __MODULE__)
  end
end
