defmodule Bonfire.Fasp.Client.RegistrationSignature do
  @moduledoc """
  The ActivityPub HTTP signature of the registration request, which proves to a provider that the request comes from the instance whose `baseUrl` it names. The provider checks it with `Bonfire.Fasp.Provider.RegistrationSignature.signed_by?/2`.

  `sign/4` signs as the instance (service) actor, with the code ActivityPub uses for outgoing POSTs: RFC 9421 when the host is known to take it, draft-cavage otherwise, over the request target, the host and a digest of the body. `Bonfire.Fasp.Client` passes it to the library as `Fasp.Client.Registration.register(host, sign: &Bonfire.Fasp.Client.RegistrationSignature.sign/4)`.
  """

  alias ActivityPub.Safety.HTTP.Signatures, as: SignaturesAdapter
  alias ActivityPub.Safety.Keys
  alias ActivityPub.Utils

  @doc "The `sign` option of `Fasp.Client.Registration.register/2`: the `headers` of the request plus those of the signature."
  def sign(:post, url, headers, body) do
    uri = URI.parse(url)
    {:ok, actor} = Utils.service_actor()

    case SignaturesAdapter.get_signature_format(Keys.http_host(uri)) do
      :rfc9421 -> headers ++ rfc9421_headers(actor, uri, body)
      _ -> headers ++ cavage_headers(actor, uri, headers, body)
    end
  end

  defp cavage_headers(actor, uri, headers, body) do
    digest = "SHA-256=" <> (:crypto.hash(:sha256, body) |> Base.encode64())
    date = Utils.format_date()

    {:ok, signature} =
      Keys.sign(actor, %{
        "(request-target)": "post #{uri.path}",
        host: Keys.http_host(uri),
        "content-type": header(headers, "content-type"),
        digest: digest,
        date: date
      })

    [{"signature", signature}, {"digest", digest}, {"date", date}]
  end

  defp rfc9421_headers(actor, uri, body) do
    content_digest = HTTPSignatures.ContentDigest.build(body)

    {:ok, {signature_input, signature}} =
      Keys.sign(
        actor,
        %{
          "@method" => "POST",
          "@scheme" => uri.scheme || "https",
          "@authority" => Keys.http_host(uri),
          "@path" => uri.path || "/",
          "content-digest" => content_digest
        },
        format: :rfc9421,
        components: ["@method", "@target-uri", "content-digest"]
      )

    [
      {"signature-input", signature_input},
      {"signature", signature},
      {"content-digest", content_digest}
    ]
  end

  defp header(headers, name) do
    Enum.find_value(headers, fn {key, value} -> if String.downcase(key) == name, do: value end)
  end
end
