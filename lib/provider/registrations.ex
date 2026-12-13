defmodule Bonfire.Fasp.Provider.Registrations do
  @moduledoc """
  The provider side as an admin sees it: who may register with this instance as their FASP, and who did (`role: :provider` in the stored peers).

  `list/1` acts for an instance admin: pass `current_user:` (it must be allowed to configure the instance) or `skip_boundary_check: true`, otherwise it returns `{:error, :unauthorized}`.
  """

  use Bonfire.Common.Settings

  import Ecto.Query, only: [from: 2]

  alias Bonfire.Common.Extend
  alias Bonfire.Common.Types
  alias Bonfire.Fasp.Admin
  alias Bonfire.Fasp.Peer
  alias Bonfire.Fasp.Provider.PeerClient

  @modes [:allowlist, :open, :closed]

  @doc "Who may register with this instance as their FASP: `:allowlist`, `:open` or `:closed` (the instance setting, `:closed` unless an admin chose otherwise)."
  def registration_mode do
    # it may come back from the database as a string
    mode =
      case Settings.get([:bonfire_fasp, :provider_registration], :closed, scope: :instance) do
        mode when is_binary(mode) -> Types.maybe_to_atom(mode)
        mode -> mode
      end

    if mode in @modes, do: mode, else: :closed
  end

  @choices [:disabled | @modes]
  # the admin check is done by `set_choice/2`
  @put_opts [scope: :instance, skip_boundary_check: true]

  @doc "The provider's state as the registration mode cards show it: `:disabled` while the provider is off, else the `registration_mode/0`."
  def choice do
    if Extend.module_enabled?(Bonfire.Fasp.Provider), do: registration_mode(), else: :disabled
  end

  @doc """
  Sets the provider's state from one of the cards: `:disabled`, `:closed` (no new registrations), `:allowlist` or `:open` (also as strings), for an instance admin (`current_user:` or `skip_boundary_check: true`, else `{:error, :unauthorized}`; `{:error, :invalid}` for any other value).

  `:disabled` turns the `Bonfire.Fasp.Provider` module off, as the extensions settings do; the other three turn it on and set who may register. Disabling keeps the registration mode, for when the provider is turned on again.
  """
  def set_choice(choice, opts \\ []) do
    with :ok <- Admin.check(opts),
         {:ok, choice} <- parse_choice(choice) do
      do_set_choice(choice)
    end
  end

  defp parse_choice(choice) do
    choice = if is_binary(choice), do: Types.maybe_to_atom(choice), else: choice
    if choice in @choices, do: {:ok, choice}, else: {:error, :invalid}
  end

  defp do_set_choice(:disabled), do: set_enabled(false)

  defp do_set_choice(mode) do
    with {:ok, _} <- Settings.put([:bonfire_fasp, :provider_registration], mode, @put_opts) do
      set_enabled(true)
    end
  end

  defp set_enabled(enabled?) do
    with {:ok, _} <-
           Settings.put(
             [Bonfire.Fasp.Provider, :modularity],
             if(enabled?, do: nil, else: :disabled),
             @put_opts
           ) do
      Extend.clear_modularity_cache(Bonfire.Fasp.Provider)
      :ok
    end
  end

  @doc "The instances registered with us, oldest first, as `{:ok, [Fasp.Peer]}`."
  def list(opts \\ []) do
    with :ok <- Admin.check(opts) do
      {:ok,
       from(p in PeerClient, order_by: [asc: p.inserted_at])
       |> Bonfire.Fasp.repo().all()
       |> Enum.map(&Peer.to_fasp/1)}
    end
  end
end
