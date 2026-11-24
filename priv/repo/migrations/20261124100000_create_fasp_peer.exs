defmodule Bonfire.Repo.Migrations.CreateFaspPeer do
  @moduledoc false
  use Ecto.Migration

  def up, do: Bonfire.Fasp.Migrations.up()
  def down, do: Bonfire.Fasp.Migrations.down()
end
