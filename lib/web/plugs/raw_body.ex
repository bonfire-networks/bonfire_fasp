defmodule Bonfire.Fasp.Web.Plugs.RawBody do
  @moduledoc """
  Gives `Fasp.Plug.VerifySignature` the raw request body.

  The endpoint's `Plug.Parsers` reads the body of a JSON request before the router runs, and keeps it in `conn.private[:bonfire_raw_body]` (`Bonfire.UI.Common.RawBodyReader`). The library looks for it in `conn.assigns.fasp_raw_body`. A request with no stored body (a GET, say) is left alone, and the library reads the still unread body itself.
  """
  @behaviour Plug

  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{private: %{bonfire_raw_body: body}} = conn, _opts) when is_binary(body),
    do: assign(conn, :fasp_raw_body, body)

  def call(conn, _opts), do: conn
end
