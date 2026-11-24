defmodule Bonfire.Fasp.SignedRequest do
  @moduledoc "The headers a peer sends to sign a request: over `@method`, `@target-uri` and `content-digest`."

  alias HTTPSignatures.{ContentDigest, RFC9421}

  def headers(method, url, body, key, keyid) do
    digest = ContentDigest.build(body)
    uri = URI.parse(url)

    values = %{
      "@method" => method |> to_string() |> String.upcase(),
      "@scheme" => uri.scheme,
      "@authority" =>
        if(uri.port == URI.default_port(uri.scheme),
          do: uri.host,
          else: "#{uri.host}:#{uri.port}"
        ),
      "@path" => uri.path,
      "content-digest" => digest
    }

    {sig_input, sig} =
      RFC9421.sign(key, keyid, values,
        components: ["@method", "@target-uri", "content-digest"],
        created: System.os_time(:second)
      )

    [
      {"content-type", "application/json"},
      {"content-digest", digest},
      {"signature-input", sig_input},
      {"signature", sig}
    ]
  end
end
