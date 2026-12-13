defmodule Bonfire.Fasp.Client.RegistrationSignatureTest do
  @moduledoc """
  The registration of this instance with a FASP is signed as the instance (service) actor, in the format ActivityPub uses for the host. The request the client sends is played back to this same instance: read by the body reader of the endpoint, then checked with the signature check of the provider (`ProviderSignature.signed_by?/2`) against the service actor. The allow-list is not part of this test (an instance cannot allow-list itself), see `Bonfire.Fasp.Web.ProviderRoutesTest` for it.
  """
  use Bonfire.Fasp.ConnCase, async: false

  alias ActivityPub.Safety.HTTP.Signatures, as: SignaturesAdapter
  alias Bonfire.Common.URIs
  alias Bonfire.Fasp.Client.RegistrationSignature
  alias Bonfire.Fasp.Provider.RegistrationSignature, as: ProviderSignature

  # a made-up FASP host: registering at this instance's own host is refused when the FASP is stored (its AP Peer is the host's)
  @fasp_host "https://fasp.local"

  setup do
    %URI{host: host, port: port} = uri = URI.parse(URIs.base_url())
    Process.put(:ssrf_allow_hosts, ["#{host}:#{port}", "fasp.local:443"])

    on_exit(fn ->
      ActivityPub.Instances.delete_host_cache(
        ActivityPub.Safety.Keys.http_host(uri),
        :signature_format
      )
    end)

    %{uri: uri}
  end

  # sends the registration to a FASP that answers 404, and returns the request it got
  defp registration_request do
    test = self()

    Tesla.Mock.mock(fn
      %{method: :get} ->
        Tesla.Mock.json(%{
          "links" => [
            %{
              "rel" => "https://fasp.dev/ns#baseUrl",
              "href" => URIs.base_url() <> "/fasp/provider"
            }
          ]
        })

      %{method: :post} = env ->
        send(test, {:registration_request, env})
        %Tesla.Env{status: 404, body: ""}
    end)

    assert {:error, :closed} =
             Fasp.Client.Registration.register(URIs.base_url(),
               sign: &RegistrationSignature.sign/4
             )

    assert_received {:registration_request, env}
    env
  end

  # the request as the endpoint of the FASP has read it, with the digest of the body the body reader computes
  defp received(env, uri) do
    host = ActivityPub.Safety.Keys.http_host(uri)

    conn =
      Enum.reduce(
        env.headers,
        %{
          Plug.Test.conn(:post, "/fasp/provider/registration", env.body)
          | host: uri.host,
            req_headers: [{"host", host}]
        },
        fn {name, value}, conn -> put_req_header(conn, name, value) end
      )

    Plug.Parsers.call(
      conn,
      Plug.Parsers.init(
        parsers: [:json],
        json_decoder: Jason,
        body_reader: {Bonfire.UI.Common.RawBodyReader, :read_body, []}
      )
    )
  end

  test "signed in draft-cavage format by default, and the provider check takes it", %{uri: uri} do
    env = registration_request()

    assert Tesla.get_header(env, "signature") =~ "keyId="
    assert Tesla.get_header(env, "digest") =~ "SHA-256="
    assert Tesla.get_header(env, "date")
    assert Tesla.get_header(env, "signature-input") == nil
    assert Tesla.get_header(env, "content-type") == "application/json"

    assert ProviderSignature.signed_by?(received(env, uri), URIs.base_url())
  end

  test "signed in RFC 9421 format for a host that takes it, and the provider check takes it", %{
    uri: uri
  } do
    SignaturesAdapter.maybe_put_signature_format(ActivityPub.Safety.Keys.http_host(uri), :rfc9421)

    env = registration_request()

    assert Tesla.get_header(env, "signature-input") =~ "content-digest"
    assert Tesla.get_header(env, "content-digest") =~ "sha-256=:"
    assert Tesla.get_header(env, "signature")

    assert ProviderSignature.signed_by?(received(env, uri), URIs.base_url())
  end

  test "the same request with another body, or for another host, is refused", %{uri: uri} do
    env = registration_request()
    assert ProviderSignature.signed_by?(received(env, uri), URIs.base_url())

    tampered = %{env | body: String.replace(env.body, "faspId", "faspID")}
    refute ProviderSignature.signed_by?(received(tampered, uri), URIs.base_url())

    refute ProviderSignature.signed_by?(received(env, uri), "https://elsewhere.example.com")
  end

  describe "through the client context" do
    test "adding a FASP sends a registration the provider check accepts" do
      test = self()

      Tesla.Mock.mock(fn
        %{method: :get} ->
          host_meta()

        %{method: :post} = env ->
          send(test, {:registration_request, env})
          %Tesla.Env{status: 404, body: ""}
      end)

      assert {:error, :closed} =
               Bonfire.Fasp.Client.add_provider(@fasp_host, skip_boundary_check: true)

      assert_received {:registration_request, env}
      assert Tesla.get_header(env, "signature") =~ "keyId="
      # played back to the FASP's host, the host the request was signed for
      assert ProviderSignature.signed_by?(received(env, URI.parse(env.url)), URIs.base_url())
    end

    test "completing a manual sign-up sends a registration the provider check accepts" do
      test = self()

      Tesla.Mock.mock(fn
        %{method: :get} ->
          host_meta()

        %{method: :post} = env ->
          send(test, {:registration_request, env})

          Tesla.Mock.json(%{"manualRegistration" => "https://fasp.example.com/sign-up"},
            status: 403
          )
      end)

      assert {:manual_required, url} =
               Bonfire.Fasp.Client.add_provider(@fasp_host, skip_boundary_check: true)

      assert_received {:registration_request, _first}

      %{"return_to_server" => return_id} =
        url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()

      assert {:manual_required, _} =
               Bonfire.Fasp.Client.complete_registration(return_id, skip_boundary_check: true)

      assert_received {:registration_request, env}
      assert ProviderSignature.signed_by?(received(env, URI.parse(env.url)), URIs.base_url())
    end

    defp host_meta do
      Tesla.Mock.json(%{
        "links" => [
          %{"rel" => "https://fasp.dev/ns#baseUrl", "href" => @fasp_host <> "/fasp/provider"}
        ]
      })
    end
  end
end
