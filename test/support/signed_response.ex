defmodule Bonfire.Fasp.SignedResponse do
  @moduledoc "The headers a peer sends to sign a response: over `@status` and `content-digest`."

  alias HTTPSignatures.ContentDigest

  def headers(status, body, key, keyid) do
    digest = ContentDigest.build(body)
    {sig_input, sig} = Fasp.Signature.sign_response(key, keyid, status, digest)

    [{"content-digest", digest}, {"signature-input", sig_input}, {"signature", sig}]
  end
end
