defmodule Bonfire.Fasp.Provider.Registrations do
  @moduledoc """
  The provider side as an admin sees it: who may register with this instance as their FASP, and who did (`role: :provider` in the stored peers).

  `list/1` acts for an instance admin: pass `current_user:` (it must be allowed to configure the instance) or `skip_boundary_check: true`, otherwise it returns `{:error, :unauthorized}`.
  """

  use Bonfire.Common.Settings

  import Ecto.Query, only: [from: 2]

  alias Bonfire.Common.Types
  alias Bonfire.Fasp.Admin
  alias Bonfire.Fasp.Peer

  @modes [:allowlist, :open, :closed]

  @doc "Who may register with this instance as their FASP: `:allowlist`, `:open` or `:closed` (the instance setting, `:allowlist` unless an admin chose otherwise)."
  def registration_mode do
    # it may come back from the database as a string
    mode =
      case Settings.get([:bonfire_fasp, :provider_registration], :allowlist, scope: :instance) do
        mode when is_binary(mode) -> Types.maybe_to_atom(mode)
        mode -> mode
      end

    if mode in @modes, do: mode, else: :closed
  end

  @doc "The instances registered with us, oldest first, as `{:ok, [Fasp.Peer]}`."
  def list(opts \\ []) do
    with :ok <- Admin.check(opts) do
      {:ok,
       from(p in Peer, where: p.role == :provider, order_by: [asc: p.inserted_at, asc: p.id])
       |> Bonfire.Fasp.repo().all()
       |> Enum.map(&Peer.to_fasp/1)}
    end
  end
end
