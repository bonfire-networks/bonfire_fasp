defmodule Bonfire.Fasp.Migrations do
  @moduledoc false
  use Ecto.Migration

  @table :bonfire_fasp_peer

  def up do
    create_if_not_exists table(@table, primary_key: false) do
      add(:id, :uuid, primary_key: true)
      add(:role, :string, null: false)
      add(:base_url, :string, null: false)
      add(:local_id, :string, null: false)
      add(:remote_id, :string)
      add(:private_key, :binary)
      add(:remote_public_key, :binary)
      add(:capabilities, {:array, :map}, null: false, default: [])
      add(:state, :string, null: false)

      timestamps(type: :utc_datetime_usec)
    end

    create_if_not_exists(unique_index(@table, [:local_id]))
    create_if_not_exists(index(@table, [:role, :state]))
  end

  def down do
    drop_if_exists(table(@table))
  end
end
