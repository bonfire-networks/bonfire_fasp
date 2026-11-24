defmodule Bonfire.Fasp.Provider do
  @moduledoc "The provider role: this instance acting as a FASP for other fediverse servers (its clients)."

  use Bonfire.Common.Config

  @doc "Whether this instance acts as a FASP for other servers (`ENABLE_FASP_PROVIDER=true`, off by default). Its routes under `/fasp/provider`, and every place that advertises it (`host-meta.json`), follow this. The client role, using a FASP, is not affected."
  def enabled?, do: Config.get([:bonfire_fasp, :provider_enabled], false) == true
end
