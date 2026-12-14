defmodule Bonfire.Fasp.Client.RmsHookTest do
  @moduledoc """
  The `rms` webhooks through the real endpoint: `POST /fasp/client/fasp/rms/v0/hooks/:hook` is signed by the provider, answered 204 (signed) for every well-formed hook, and the body's `hook` decides what is done to the hold of the media (rms_fasp posts its `create` to the `reject` path).
  """
  use Bonfire.Fasp.ConnCase, async: false
  @moduletag :fasp

  import Bonfire.Common.Config, only: [repo: 0]

  alias Bonfire.Common.URIs
  alias Bonfire.Files.Hold

  @base_path "/fasp/client/fasp/rms/v0/hooks/"

  # a provider with `rms` registered with us, as `%{peer: peer, key: key}`: the key is the one the provider signs with, `peer.local_id` the keyid (and the AP Peer's id, which a hold carries as `peer_id`)
  defp register!(base) do
    key = Fasp.Keys.generate()

    {:ok, peer} =
      Bonfire.Fasp.Adapter.insert_peer(%Fasp.Peer{
        role: :client,
        base_url: base,
        local_id: Fasp.Keys.generate_id(),
        remote_id: "our-id-at-the-fasp",
        private_key: Fasp.Keys.generate(),
        remote_public_key: {:ed_pub, :ed25519, elem(key, 2)},
        capabilities: [%{"id" => "rms", "version" => "0.1"}],
        state: :registered
      })

    %{peer: peer, key: key}
  end

  setup do
    me = Bonfire.Me.Fake.fake_user!()
    %{peer: peer, key: key} = register!("https://fasp.example.com/fasp")
    Process.put(:ssrf_allow_hosts, ["fasp.example.com:443"])

    # a rejection applies the fallback, which reads the provider's `features` (the only call a hook leads to)
    Tesla.Mock.mock(fn %{method: :get, url: "https://fasp.example.com/fasp/rms/v0/features"} ->
      body = Jason.encode!(%{"contentTypes" => ["image/png"]})

      %Tesla.Env{
        status: 200,
        body: body,
        headers:
          [{"content-type", "application/json"}] ++
            Bonfire.Fasp.SignedResponse.headers(200, body, key, peer.remote_id)
      }
    end)

    {:ok, row} =
      Bonfire.Files.save_url_as_media(
        me,
        "https://mocked.local/media/a-#{System.unique_integer([:positive])}.png",
        %{media_type: "image/png", client_name: "a"},
        Bonfire.Files.ImageUploader
      )

    hold =
      %Hold{id: row.id, peer_id: peer.local_id, request_id: "req-1", status: :enqueued}
      |> Hold.changeset(%{})
      |> repo().insert!()

    {:ok, peer: peer, key: key, hold: hold}
  end

  defp reload(%Hold{id: id, peer_id: peer_id}), do: repo().get_by(Hold, id: id, peer_id: peer_id)

  defp signed_post(%{peer: peer, key: key}, path_hook, body) do
    path = @base_path <> path_hook
    url = URIs.base_url() <> path
    headers = Bonfire.Fasp.SignedRequest.headers(:post, url, body, key, peer.local_id)
    conn = Enum.reduce(headers, build_conn(), fn {k, v}, conn -> put_req_header(conn, k, v) end)

    dispatch(conn, @endpoint, :post, path, body)
  end

  defp hook_body(hook, hold, data_extra) do
    Jason.encode!(%{
      "hook" => hook,
      "data" =>
        Map.merge(
          %{
            "id" => hold.request_id,
            "activityPubId" => "https://mocked.local/pub/1234",
            "originalURL" => "https://mocked.local/media/a.png"
          },
          data_extra
        )
    })
  end

  defp create_body(hold),
    do:
      hook_body("create", hold, %{
        "status" => "ok",
        "contentType" => "image/png",
        "extension" => ".png"
      })

  test "a signed create hook: 204, a signed answer, the hold :ok", ctx do
    conn = signed_post(ctx, "create", create_body(ctx.hold))

    assert response(conn, 204) == ""
    assert [_] = get_resp_header(conn, "content-digest")
    assert [_] = get_resp_header(conn, "signature")
    assert %Hold{status: :ok} = reload(ctx.hold)
  end

  test "rms_fasp's create posted to the reject path: the body's hook decides", ctx do
    conn = signed_post(ctx, "reject", create_body(ctx.hold))

    assert response(conn, 204) == ""
    assert %Hold{status: :ok} = reload(ctx.hold)
  end

  test "a signed reject hook: 204, the hold :rejected with the reason's code", ctx do
    body =
      hook_body("reject", ctx.hold, %{
        "status" => "rejected",
        "reason" => %{"code" => "private", "message" => "Private object"}
      })

    conn = signed_post(ctx, "reject", body)

    assert response(conn, 204) == ""
    assert %Hold{status: :rejected, reason_code: "private"} = reload(ctx.hold)
  end

  test "a hook for a hold we don't have, a delete hook and an unknown hook are all 204", ctx do
    assert signed_post(ctx, "create", create_body(%{ctx.hold | request_id: "nope"}))
           |> response(204)

    assert signed_post(ctx, "delete", hook_body("delete", ctx.hold, %{"status" => "deleted"}))
           |> response(204)

    assert signed_post(ctx, "create", hook_body("archive", ctx.hold, %{"status" => "ok"}))
           |> response(204)

    assert %Hold{status: :enqueued} = reload(ctx.hold)
  end

  test "unsigned: 401, the hold is as it was", ctx do
    assert build_conn()
           |> put_req_header("content-type", "application/json")
           |> post(@base_path <> "create", create_body(ctx.hold))
           |> response(401)

    assert %Hold{status: :enqueued} = reload(ctx.hold)
  end

  test "a body with no hook, or that is not JSON: 400", ctx do
    assert signed_post(ctx, "create", Jason.encode!(%{"data" => %{"id" => ctx.hold.request_id}}))
           |> response(400)

    # the JSON parser of the pipeline refuses it before the action: Plug answers 400 for that error
    assert_error_sent(400, fn -> signed_post(ctx, "create", "not json") end)
    assert %Hold{status: :enqueued} = reload(ctx.hold)
  end

  test "another registered provider's hook leaves the hold as it is", ctx do
    other = register!("https://fasp2.example.com/fasp")

    conn =
      signed_post(Map.merge(ctx, Map.take(other, [:peer, :key])), "create", create_body(ctx.hold))

    assert response(conn, 204) == ""
    assert %Hold{status: :enqueued} = reload(ctx.hold)
  end
end
