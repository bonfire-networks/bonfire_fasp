defmodule Bonfire.Fasp.DanceCase do
  @moduledoc """
  Test case for FASP tests between two real Bonfire instances (the primary one and the test instance), run with `just test-federation-dance`.
  """
  use ExUnit.CaseTemplate

  alias Bonfire.Common.TestInstanceRepo

  using do
    quote do
      use Bonfire.Common.Config

      import Bonfire.Fasp.DanceCase, only: [reset_caches: 0]

      @moduletag :test_instance
    end
  end

  setup_all tags do
    Bonfire.Common.Test.Interactive.setup_test_repo(tags)

    TestInstanceRepo.apply(fn ->
      reset_caches()

      if !Bonfire.Boundaries.Circles.exists?(Bonfire.Boundaries.Circles.get_id!(:local)) do
        Bonfire.Boundaries.Scaffold.insert()
      end
    end)

    :ok
  end

  # the AP actor caches and the generic cache survive between tests, so stale allow-list or actor entries could bleed in
  setup _tags do
    # the dance runs with the AP cache live, as in production
    Process.put(:activity_pub_enable_cache, true)
    reset_caches()
    TestInstanceRepo.apply(fn -> reset_caches() end)
    :ok
  end

  def reset_caches do
    ActivityPub.Utils.cache_clear()
    Bonfire.Common.Cache.remove_all()
    Bonfire.Common.Settings.reset_process_overrides()
  end
end
