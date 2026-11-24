defmodule Bonfire.Fasp.FeatureCase do
  @moduledoc """
  The test case for the pages of the extension: `Bonfire.Fasp.ConnCase` plus `PhoenixTest` and the LiveView helpers.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      use Bonfire.Fasp.ConnCase

      import Phoenix.LiveViewTest, except: [open_browser: 1, open_browser: 2]
      import PhoenixTest
      use Oban.Testing, repo: Bonfire.Common.Repo

      alias Bonfire.Common.URIs
      alias Bonfire.Fasp.Helpers
    end
  end
end
