defmodule Bonfire.Fasp.Client.LiveHandler do
  @moduledoc """
  Handles the `phx-click="Bonfire.Fasp.Client:..."` events of `Bonfire.Fasp.Client.Web.ServicesLive`, and loads its data. The work is in `Bonfire.Fasp.Client`, which refuses anyone who may not configure the instance.
  """
  use Bonfire.UI.Common.Web, :live_handler

  alias Bonfire.Fasp.Client.Web.Messages

  @doc "Assigns the FASPs we use; `authorized: false` and none when the viewer may not configure the instance."
  def load(socket) do
    case Bonfire.Fasp.Client.list_peers(opts(socket)) do
      {:ok, peers} ->
        {:ok, callbacks} = Bonfire.Fasp.Client.DebugCallback.logs(opts(socket))

        assign(socket,
          authorized: true,
          peers: in_order(peers, socket),
          callbacks: callbacks,
          our_base_url: Bonfire.Fasp.Adapter.base_url(:client)
        )

      _ ->
        assign(socket,
          authorized: false,
          peers: [],
          callbacks: [],
          our_base_url: nil
        )
    end
  end

  # the registered FASPs in the admin's order, then the others
  defp in_order(peers, socket) do
    {:ok, ordered} = Bonfire.Fasp.Client.ordered_peers(opts(socket))
    ordered ++ Enum.reject(peers, &(&1.state == :registered))
  end

  def handle_event("move_peer", %{"peer" => local_id, "direction" => direction}, socket)
      when direction in ["up", "down"] do
    case Bonfire.Fasp.Client.move_peer(local_id, String.to_existing_atom(direction), opts(socket)) do
      :ok ->
        {:noreply, load(socket)}

      {:error, reason} ->
        {:noreply, socket |> assign_flash(:error, Messages.error(reason)) |> load()}
    end
  end

  def handle_event("test_callback", %{"local_id" => local_id}, socket) do
    case Bonfire.Fasp.Client.DebugCallback.trigger(local_id, opts(socket)) do
      {:ok, _body} ->
        {:noreply,
         socket
         |> assign_flash(:info, l("The FASP was asked to call back. Refresh the log to see it."))
         |> load()}

      {:error, reason} ->
        {:noreply, assign_flash(socket, :error, Messages.error(reason))}
    end
  end

  def handle_event("refresh_callbacks", _params, socket), do: {:noreply, load(socket)}

  def handle_event("add", %{"host" => host}, socket) do
    host = String.trim(host)

    {result, socket} =
      if host == "" do
        {{:error, l("Enter the host of a FASP.")}, socket}
      else
        case Bonfire.Fasp.Client.add_provider(host, opts(socket)) do
          {:ok, %Fasp.Peer{base_url: base_url, local_id: local_id}} ->
            {{:ok, URI.parse(base_url).host || host}, show_offered(socket, local_id)}

          {:manual_required, url} ->
            {{:manual, url}, socket}

          {:error, reason} ->
            {{:error, Messages.error(reason)}, socket}
        end
      end

    {:noreply, socket |> assign(add_result: result) |> load()}
  end

  def handle_event("revoke", %{"local_id" => local_id}, socket) do
    case Bonfire.Fasp.Client.revoke(local_id, opts(socket)) do
      {:ok, _job} ->
        {:noreply, socket |> assign_flash(:info, l("The revocation is scheduled.")) |> load()}

      {:error, reason} ->
        {:noreply, assign_flash(socket, :error, Messages.error(reason))}
    end
  end

  def handle_event("load_capabilities", %{"local_id" => local_id}, socket) do
    case Bonfire.Fasp.Client.offered_capabilities(local_id, opts(socket)) do
      {:ok, capabilities, info} ->
        {:noreply, assign_offered(socket, local_id, capabilities, info)}

      {:error, reason} ->
        {:noreply, assign_flash(socket, :error, Messages.error(reason))}
    end
  end

  # the offered capabilities, and the details of each that has any (a refusal or a capability with no module just shows none)
  defp assign_offered(socket, local_id, capabilities, info) do
    details =
      for %{"id" => id} <- capabilities,
          {:ok, list} <- [Bonfire.Fasp.Client.capability_details(local_id, id, opts(socket))],
          into: %{},
          do: {id, list}

    assign(socket,
      offered: Map.put(socket.assigns.offered, local_id, capabilities),
      info: Map.put(socket.assigns[:info] || %{}, local_id, info),
      details: Map.put(socket.assigns[:details] || %{}, local_id, details)
    )
  end

  @doc "Lists the capabilities a FASP offers, with their toggles (all off until turned on), as `\"Manage capabilities\"` does. Used right after a registration; a FASP that does not answer just shows no list, and the button still works."
  def show_offered(socket, local_id) do
    case Bonfire.Fasp.Client.offered_capabilities(local_id, opts(socket)) do
      {:ok, capabilities, info} ->
        assign_offered(socket, local_id, capabilities, info)

      _ ->
        socket
    end
  end

  def handle_event(
        "toggle_capability",
        %{"local_id" => local_id, "capability" => id, "version" => version} = params,
        socket
      ) do
    case Bonfire.Fasp.Client.set_capability(
           local_id,
           id,
           version,
           params["enabled"] == "true",
           opts(socket)
         ) do
      {:ok, _peer} ->
        {:noreply, load(socket)}

      {:error, reason} ->
        {:noreply, socket |> assign_flash(:error, Messages.error(reason)) |> load()}
    end
  end

  defp opts(socket), do: [current_user: current_user(socket)]
end
