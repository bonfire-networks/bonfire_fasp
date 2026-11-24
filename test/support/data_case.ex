defmodule Bonfire.Fasp.DataCase do
  @moduledoc """
  This module defines the setup for tests requiring
  access to the application's data layer.

  If the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      import Ecto
      import Ecto.Changeset
      import Ecto.Query

      @moduletag :backend
    end
  end

  setup tags do
    Bonfire.Common.Test.Interactive.setup_test_repo(tags)

    :ok
  end
end
