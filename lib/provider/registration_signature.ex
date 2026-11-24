defmodule Bonfire.Fasp.Provider.RegistrationSignature do
  @moduledoc """
  The check a provider makes on the ActivityPub HTTP signature of a registration request (made by `Bonfire.Fasp.Client.RegistrationSignature.sign/4`), with the signature validation of ActivityPub: the key of the signer comes from its actor.
  """

  alias ActivityPub.Utils
  alias ActivityPub.Web.Plugs.HTTPSignaturePlug

  @doc """
  Whether the request carries an ActivityPub HTTP signature that verifies, made with a key of an actor on the host `base_url` is on.

  The signature has to cover the request target, the body (the digest is computed from the body the endpoint read) and the time, as for an ActivityPub delivery. The host named by the `keyId` is compared before anything is fetched, so only the key of an actor of `base_url` is ever looked up.
  """
  def signed_by?(%Plug.Conn{} = conn, base_url) when is_binary(base_url) do
    with %{"keyId" => key_id} when is_binary(key_id) <- HTTPSignatures.extract_signature(conn),
         true <- Utils.authority(key_id) == Utils.authority(base_url) do
      conn =
        %{
          conn
          | assigns: Map.drop(conn.assigns, [:valid_signature, :current_user, :current_actor])
        }
        |> HTTPSignaturePlug.call(fetch_public_key: true)

      conn.assigns[:valid_signature] == true
    else
      _ -> false
    end
  end

  def signed_by?(_conn, _base_url), do: false
end
