defmodule Bonfire.Fasp.Client.MessagesTest do
  @moduledoc """
  `Bonfire.Fasp.Client.Web.Messages.error/1`: the text for each error that the admin page of FASPs shows. The reasons below are the ones the real calls return against the local rms_fasp (12 December): `add_provider("localhost:3000")` with no scheme against an http provider, `add_provider` of an address nothing listens on, `add_provider` of a base URL the provider already has, and `offered_capabilities` after the provider lost our server row.
  """
  use Bonfire.Common.Config
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias Bonfire.Fasp.Client.Web.Messages

  test "a TLS failure says the host does not answer over https, and that a local provider needs http://" do
    reason =
      {:tls_alert,
       {:unexpected_message,
        ~c"TLS client: In state hello at tls_record.erl:524 generated CLIENT ALERT: Fatal - Unexpected Message\n {unsupported_record_type,72}"}}

    text = Messages.error(reason)
    assert text =~ "does not answer over https"
    assert text =~ "http://"
  end

  test "a response with no valid signature (401) says the FASP does not recognise this instance" do
    text = Messages.error({:unsigned_response, 401})
    assert text =~ "does not recognise this instance"
    assert text =~ "Remove it and register again"
  end

  test "a refused connection says nothing answers at that address" do
    assert Messages.error(:econnrefused) =~ "Nothing answers at that address"
  end

  test "a refusal of the registration shows the message of the provider" do
    reason = {:invalid, [%{"detail" => "Validation failed: Base url has already been taken"}]}
    assert Messages.error(reason) =~ "Validation failed: Base url has already been taken"
  end

  test "an error without a clause keeps its text and is logged with its reason" do
    reason = {:something_new, %{"why" => "unknown"}}

    log =
      capture_log(fn ->
        assert Messages.error(reason) =~ "Something went wrong"
      end)

    assert log =~ "something_new"
  end
end
