defmodule Bonfire.Fasp.DebugCallback do
  @moduledoc """
  What both sides of the debug `callback` capability share: the capability itself, and the in-memory log of the calls received.

  The capability (`callback` 0.1 of the debug specification) is for development and testing: a client asks the provider to call it back, and both log what they receive. This instance offers it as a provider only while the config key `[:bonfire_fasp, :debug_callback_enabled]` is `true` (off in production, on in dev and test, see config/bonfire_fasp.exs). The client side needs no switch: it only answers a FASP that has the capability active.

  The log is one bounded ring per role in an ETS table that `Bonfire.Fasp.Application` creates (nothing is stored in the database, a restart empties it). Its size is the config key `[:bonfire_fasp, :debug_callback_log_size]`. The admin views are `Bonfire.Fasp.Client.DebugCallback.logs/1` and `Bonfire.Fasp.Provider.DebugCallback.logs/1`.
  """

  use Bonfire.Common.Config

  @table :bonfire_fasp_debug_callback_log
  @id "callback"
  @version "0.1"
  @default_log_size 100

  @doc false
  def init_log, do: :ets.new(@table, [:ordered_set, :public, :named_table])

  @doc "Whether this instance, as a FASP, offers the capability."
  def offered?, do: Config.get([:bonfire_fasp, :debug_callback_enabled], false) == true

  @doc "The capability as it is listed in `provider_info` and stored on a peer."
  def capability, do: %{"id" => @id, "version" => @version}

  @doc "Whether the peer (a `Fasp.Peer`, or a stored row of `Bonfire.Fasp.Client.PeerProvider` or `Bonfire.Fasp.Provider.PeerClient`) has the capability active."
  def active?(%{capabilities: capabilities}),
    do: Enum.any?(capabilities, &(&1["id"] == @id))

  @doc "The body of a call: `{:ok, nil}` when empty, `{:ok, map}` for a JSON object, `:error` for anything else."
  def parse_body(raw) when raw in [nil, ""], do: {:ok, nil}

  def parse_body(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{} = body} -> {:ok, body}
      _ -> :error
    end
  end

  @doc "The IP address of the sender of the request, as text."
  def remote_ip(%Plug.Conn{remote_ip: ip}), do: ip |> :inet.ntoa() |> to_string()

  @doc "Logs a call received from `peer` (`role` is `:client` or `:provider`, the role of this instance), keeping the newest entries only."
  def record(role, %Fasp.Peer{} = peer, ip, body) when role in [:client, :provider] do
    entry = %{at: DateTime.utc_now(), peer: peer.base_url, ip: ip, body: body}
    :ets.insert(@table, {{role, System.unique_integer([:monotonic])}, entry})

    role
    |> keys()
    |> Enum.drop(-Config.get([:bonfire_fasp, :debug_callback_log_size], @default_log_size))
    |> Enum.each(&:ets.delete(@table, {role, &1}))

    entry
  end

  @doc "The entries of the role, newest first."
  def list(role) do
    role
    |> keys()
    |> Enum.reverse()
    |> Enum.map(fn key -> @table |> :ets.lookup({role, key}) |> hd() |> elem(1) end)
  end

  @doc "Empties the log of the role."
  def clear(role), do: Enum.each(keys(role), &:ets.delete(@table, {role, &1}))

  # oldest first
  defp keys(role), do: :ets.select(@table, [{{{role, :"$1"}, :_}, [], [:"$1"]}])
end
