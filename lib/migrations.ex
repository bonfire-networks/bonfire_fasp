defmodule Bonfire.Fasp.Migrations do
  @moduledoc false
  use Ecto.Migration
  import Needle.Migration

  alias Bonfire.Fasp.Client.PeerProvider
  alias Bonfire.Fasp.Provider.PeerClient

  @provider_table PeerProvider.__schema__(:source)
  @client_table PeerClient.__schema__(:source)

  def up do
    create_mixin_table Bonfire.Fasp.Client.PeerProvider do
      add(:base_path, :string, null: false)
      add(:remote_id, :string)
      add(:remote_public_key, :binary)
      add(:capabilities, {:array, :map}, null: false, default: [])
      add(:state, :smallint, null: false)

      timestamps(type: :utc_datetime_usec)
    end

    create_mixin_table Bonfire.Fasp.Provider.PeerClient do
      add(:base_path, :string, null: false)
      add(:remote_id, :string)
      add(:remote_public_key, :binary)
      add(:capabilities, {:array, :map}, null: false, default: [])
      add(:state, :smallint, null: false)

      timestamps(type: :utc_datetime_usec)
    end

    for table <- [@provider_table, @client_table] do
      create_if_not_exists(index(table, [:state]))
    end
  end

  def down do
    drop_mixin_table(PeerClient)
    drop_mixin_table(PeerProvider)
  end
end
