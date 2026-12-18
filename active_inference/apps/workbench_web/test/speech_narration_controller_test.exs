defmodule WorkbenchWeb.SpeechNarrationControllerTest do
  @moduledoc """
  A whole chapter is narrated through the voice service's job API, one segment per
  job: `POST /speech/submit`, `POST /speech/audio/:job_id` (202 until the WAV is
  ready), `POST /speech/stop/:job_id`. A stub voice service (Bandit, as in
  `speech_controller_token_test.exs`) enforces the token and records every call.

  The old one-request chapter endpoint timed out after 30 s and read only the first
  12,000 characters.
  """
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3, get_resp_header: 2]

  @endpoint WorkbenchWeb.Endpoint
  @token "narration-test-token-0123456789"
  @chapter Path.expand("../priv/static/book/chapters/ch01.txt", __DIR__)

  defmodule Upstream do
    @moduledoc false
    import Plug.Conn

    def init(opts), do: opts

    def call(conn, _opts) do
      {:ok, body, conn} = read_body(conn)
      auth = get_req_header(conn, "authorization")
      send(:speech_narration_test, {:upstream, conn.method, conn.request_path, auth, body})

      if auth == ["Bearer " <> (System.get_env("VOICE_API_TOKEN") || "")] do
        route(conn, conn.method, conn.path_info, body)
      else
        send_resp(conn, 401, ~s({"detail":"unauthorized"}))
      end
    end

    defp route(conn, "POST", ["voice", "submit"], _body) do
      id = Agent.get_and_update(:speech_narration_script, &new_job/1)

      reply(conn, 200, %{
        job_id: id,
        status: "queued",
        queued_behind: 0,
        estimated_ms: 500,
        audio_url: "http://localhost:7712/voice/play/#{id}.wav",
        voice: "piper_jenny"
      })
    end

    defp route(conn, "GET", ["voice", "status", id], _body) do
      case Agent.get_and_update(:speech_narration_script, &next_status(&1, id)) do
        nil -> send_resp(conn, 404, ~s({"detail":"unknown job_id"}))
        status -> reply(conn, 200, status_body(id, status))
      end
    end

    # The voice list, as the service builds it: each voice with how fast it is here.
    defp route(conn, "GET", ["voices"], _body) do
      reply(conn, 200, [
        %{
          short_name: "piper_jenny",
          name: "Jenny (Piper)",
          engine: "piper",
          realtime_factor: 0.054,
          expected_realtime_factor: 0.054,
          measured_jobs: 3,
          slow: false
        },
        %{
          short_name: "xtts_female_warm",
          name: "Claribel (XTTS)",
          engine: "xtts",
          realtime_factor: nil,
          expected_realtime_factor: 9.0,
          measured_jobs: 0,
          slow: true
        }
      ])
    end

    defp route(conn, "GET", ["voice", "play", file], _body) do
      id = String.replace_suffix(file, ".wav", "")

      conn
      |> put_resp_content_type("audio/wav", nil)
      |> put_resp_header("x-duration-ms", "1234")
      |> send_resp(200, "RIFF" <> id)
    end

    defp route(conn, "POST", ["voice", "stop", id], _body), do: reply(conn, 200, %{stopped: [id]})

    defp reply(conn, status, body) do
      conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))
    end

    # A plan entry is a status, or `{status, remaining_ms}` (the service's own estimate).
    defp status_body(id, {status, remaining_ms}),
      do: %{job_id: id, status: status, remaining_ms: remaining_ms}

    defp status_body(id, status), do: %{job_id: id, status: status}

    # Each job answers the statuses of `plan`, in turn; the last one stays.
    defp new_job(%{n: n, plan: plan} = s) do
      id = "job" <> String.pad_leading(Integer.to_string(n), 19, "0")
      {id, %{s | n: n + 1, jobs: Map.put(s.jobs, id, plan)}}
    end

    defp next_status(s, id) do
      case Map.get(s.jobs, id) do
        nil -> {nil, s}
        [last] -> {last, s}
        [now | rest] -> {now, %{s | jobs: Map.put(s.jobs, id, rest)}}
      end
    end
  end

  @fresh_script %{n: 1, plan: ["synthesizing", "done"], jobs: %{}}

  # One stub service for the module: a Bandit stopped while its acceptors are still
  # starting logs errors.
  setup_all do
    start_supervised!(%{
      id: :script,
      start: {Agent, :start_link, [fn -> @fresh_script end, [name: :speech_narration_script]]}
    })

    start_supervised!({Bandit, plug: Upstream, port: 17_712, ip: {127, 0, 0, 1}})
    :ok
  end

  setup do
    Process.register(self(), :speech_narration_test)
    Agent.update(:speech_narration_script, fn _ -> @fresh_script end)
    prev = System.get_env("VOICE_API_TOKEN")
    System.put_env("VOICE_API_TOKEN", @token)

    on_exit(fn ->
      if prev,
        do: System.put_env("VOICE_API_TOKEN", prev),
        else: System.delete_env("VOICE_API_TOKEN")
    end)

    # A fresh owner and client address per test: the rate limits are global.
    n = System.unique_integer([:positive])
    {:ok, owner: "narration-owner-#{n}-0123456789", ip: {127, 0, 1, rem(n, 250) + 1}}
  end

  defp api(ctx) do
    build_conn()
    |> Map.put(:remote_ip, ctx.ip)
    |> Plug.Test.init_test_session(%{"owner_id" => ctx.owner})
    |> put_req_header("content-type", "application/json")
    |> put_req_header("origin", "http://localhost:4002")
  end

  defp plan(statuses), do: Agent.update(:speech_narration_script, &%{&1 | plan: statuses})

  defp submit(ctx, text, voice \\ nil) do
    body = if voice, do: %{text: text, voice: voice}, else: %{text: text}
    post(api(ctx), "/speech/submit", Jason.encode!(body))
  end

  defp audio(ctx, id), do: post(api(ctx), "/speech/audio/#{id}", "{}")

  # Segments of at most 1,000 characters, as the page sends them (narration.js cuts
  # at sentence ends; here any cut will do: this is about the proxy).
  defp segments(text) do
    text |> String.graphemes() |> Enum.chunk_every(1000) |> Enum.map(&Enum.join/1)
  end

  test "a whole chapter goes through the job API one segment at a time, in order, with the token",
       ctx do
    text = File.read!(@chapter)
    segs = segments(text)
    assert length(segs) > 20

    replies =
      for seg <- segs do
        sub = submit(ctx, seg, "piper_jenny")
        assert sub.status == 200
        job = Jason.decode!(sub.resp_body)
        # The page fetches through /speech/audio; the service's own URL is not passed on.
        assert Map.keys(job) |> Enum.sort() ==
                 ~w(estimated_ms job_id queued_behind status voice)

        waiting = audio(ctx, job["job_id"])
        assert waiting.status == 202
        assert Jason.decode!(waiting.resp_body) == %{"status" => "synthesizing"}

        ready = audio(ctx, job["job_id"])
        assert ready.status == 200
        assert get_resp_header(ready, "content-type") == ["audio/wav"]
        assert get_resp_header(ready, "x-duration-ms") == ["1234"]
        assert ready.resp_body == "RIFF" <> job["job_id"]
        [sub, waiting, ready]
      end

    sent =
      for _ <- segs do
        assert_received {:upstream, "POST", "/voice/submit", ["Bearer " <> @token], body}
        Jason.decode!(body)
      end

    assert Enum.map(sent, & &1["text"]) == segs
    assert Enum.map_join(sent, & &1["text"]) == text, "a character was lost or repeated"
    assert Enum.all?(sent, &(&1["voice"] == "piper_jenny"))

    for reply <- List.flatten(replies) do
      refute reply.resp_body =~ @token
      refute inspect(reply.resp_headers) =~ @token
    end
  end

  test "submit checks the text, voice and rate like speak, before calling the service", ctx do
    assert post(api(ctx), "/speech/submit", "{}").status == 400
    assert submit(ctx, String.duplicate("a", 20_001)).status == 413
    assert post(api(ctx), "/speech/submit", ~s({"text":"hi","voice":{}})).status == 400

    assert post(
             api(ctx),
             "/speech/submit",
             ~s({"text":"hi","rate":"#{String.duplicate("+", 21)}"})
           ).status == 400

    refute_received {:upstream, _, _, _, _}
  end

  test "the job API needs this app's session, own origin and JSON (ApiGuard)", ctx do
    anon =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post("/speech/submit", ~s({"text":"hi"}))

    assert anon.status == 401

    assert post(
             Plug.Conn.put_req_header(api(ctx), "origin", "http://evil.example"),
             "/speech/submit",
             ~s({"text":"hi"})
           ).status == 403

    no_session =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post("/speech/audio/job0000000000000000001", "{}")

    assert no_session.status == 401

    refute_received {:upstream, _, _, _, _}
  end

  test "audio answers queued, stopped, failed and unknown jobs", ctx do
    plan(["queued"])
    queued = Jason.decode!(submit(ctx, "One.").resp_body)["job_id"]
    plan(["stopped"])
    stopped = Jason.decode!(submit(ctx, "Two.").resp_body)["job_id"]
    plan(["error"])
    failed = Jason.decode!(submit(ctx, "Three.").resp_body)["job_id"]

    assert %{status: 202} = conn = audio(ctx, queued)
    assert Jason.decode!(conn.resp_body) == %{"status" => "queued"}
    assert audio(ctx, stopped).status == 410
    assert audio(ctx, failed).status == 502
    assert audio(ctx, "job9999999999999999999").status == 404
  end

  test "a segment that is not ready yet carries the service's own estimate of the time left",
       ctx do
    # A voice slower than real time: the service says how long (queued behind a cold
    # start: 263 s measured on 18 December 2026), and the page shows it.
    plan([{"queued", 263_000}, {"synthesizing", 41_000}, {"synthesizing", 0}, "done"])
    id = Jason.decode!(submit(ctx, "One.", "xtts_female_warm").resp_body)["job_id"]

    first = audio(ctx, id)
    assert first.status == 202
    assert Jason.decode!(first.resp_body) == %{"status" => "queued", "remaining_ms" => 263_000}

    assert Jason.decode!(audio(ctx, id).resp_body) == %{
             "status" => "synthesizing",
             "remaining_ms" => 41_000
           }

    # Past its estimate: 0, which the page reports as taking longer than expected.
    assert Jason.decode!(audio(ctx, id).resp_body) == %{
             "status" => "synthesizing",
             "remaining_ms" => 0
           }

    assert audio(ctx, id).status == 200
  end

  test "an estimate that is not a plain non-negative number is not passed on", ctx do
    for junk <- [-5, "soon", nil, 12.5] do
      plan([{"synthesizing", junk}, "done"])
      id = Jason.decode!(submit(ctx, "One.").resp_body)["job_id"]
      assert Jason.decode!(audio(ctx, id).resp_body) == %{"status" => "synthesizing"}
    end
  end

  test "the voice list reaches the page with each voice's speed and slow flag", ctx do
    conn = get(api(ctx), "/speech/voices")
    assert conn.status == 200
    [piper, xtts] = Jason.decode!(conn.resp_body)
    assert %{"slow" => false, "realtime_factor" => 0.054} = piper

    assert %{
             "slow" => true,
             "realtime_factor" => nil,
             "expected_realtime_factor" => 9.0,
             "short_name" => "xtts_female_warm"
           } = xtts

    assert_received {:upstream, "GET", "/voices", ["Bearer " <> @token], _}
  end

  test "a job id that is not one is refused before it reaches the service", ctx do
    for bad <- [
          "short",
          "has%20a%20space0000000",
          "..%2F..%2Fhealthz00000",
          String.duplicate("a", 65)
        ] do
      assert audio(ctx, bad).status == 400, bad
      assert post(api(ctx), "/speech/stop/#{bad}", "{}").status == 400, bad
    end

    refute_received {:upstream, _, _, _, _}
  end

  test "stop forwards to the service's /voice/stop with the token", ctx do
    id = Jason.decode!(submit(ctx, "One.").resp_body)["job_id"]
    conn = post(api(ctx), "/speech/stop/#{id}", "{}")
    assert conn.status == 200
    assert Jason.decode!(conn.resp_body) == %{"stopped" => [id]}
    assert_received {:upstream, "POST", "/voice/stop/" <> ^id, ["Bearer " <> @token], _}
  end

  test "polling a long chapter does not use up the synthesis budget", ctx do
    id = Jason.decode!(submit(ctx, "One.").resp_body)["job_id"]

    for _ <- 1..40, do: assert(audio(ctx, id).status in [200, 202])

    for _ <- 2..30, do: assert(submit(ctx, "Next.").status == 200)
    # The synthesis budget itself still holds: 30 a minute per owner.
    over = submit(ctx, "One too many.")
    assert over.status == 429
    assert get_resp_header(over, "retry-after") != []
  end

  test "the old one-request chapter endpoint is gone", ctx do
    assert post(api(ctx), "/speech/narrate/chapter/1", "{}").status in [404, 405]
  end
end
