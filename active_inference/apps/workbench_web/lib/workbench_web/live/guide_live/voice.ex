defmodule WorkbenchWeb.GuideLive.Voice do
  @moduledoc "C8 -- voice features guide."
  use WorkbenchWeb, :live_view

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Voice guide",
       qwen_page_type: :guide,
       qwen_page_key: "voice",
       qwen_page_title: "Voice guide"
     )}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <p><.link navigate={~p"/guide"}>&larr; Guide</.link></p>
    <h1>Voice -- TTS, narration, and autoplay</h1>
    <p style="color:#9cb0d6;max-width:900px;">
      The suite ships local speech synthesis via two engines, a browser TTS fallback, and a
      small shim that auto-plays `speak` tool-call results in LibreChat.  Everything here is
      server-side or in-browser -- no cloud TTS is required.
    </p>

    <div class="card">
      <h2>Two engines</h2>
      <table>
        <thead><tr><th>Engine</th><th>Latency</th><th>Quality</th><th>Notes</th></tr></thead>
        <tbody>
          <tr><td>Piper TTS</td><td>about 20x faster than real time</td><td>Good</td><td>Default; MIT license; reads a chapter without gaps.</td></tr>
          <tr><td>XTTS-v2</td><td>about 9x slower than real time on a CPU</td><td>High</td><td>Coqui public model; for a short phrase you can wait for, not for chapters.</td></tr>
          <tr><td>Browser Web Speech</td><td>immediate</td><td>Varies</td><td>Fallback if the HTTP service is down.</td></tr>
        </tbody>
      </table>
      <p>
        Speeds measured on 18 December 2026 on one machine, CPU only, heavily loaded (below).
        Nothing here says what a GPU does: it was not tried.
      </p>
    </div>

    <div class="card">
      <h2>How fast is a voice</h2>
      <ul>
        <li>
          <strong>Piper:</strong> a 964-character segment, 57.8 s of speech, took 3.12 s.
        </li>
        <li>
          <strong>XTTS-v2:</strong> a 997-character segment, 67.5 s of speech, took 609.5 s:
          9.0 times slower than it plays.  A warm short sentence took 17.3 to 19.3 s for 4.7 to
          5.8 s of speech; the first sentence after a start took 263 s, the model load included.
        </li>
      </ul>
      <p>
        So a chapter reads well with a Piper voice, and XTTS suits a short phrase.  A chapter
        narrated with an XTTS voice leaves minutes of silence between segments.  The voice
        service times every finished job and reports, for each voice,
        <code class="inline">realtime_factor</code> (synthesis time per second of speech; null
        until the voice has been timed) and <code class="inline">slow</code> (true when that is
        above 0.8: the voice cannot keep up with playback).  Until a voice has been timed it
        assumes the numbers above.  The narrator says "This voice is slower than real time on
        this machine" before it reads with a slow voice, offers the fastest voice in one click
        (it carries on from the segment it was at), and while a segment is late shows "Waiting
        for the voice (segment n of m, about T s to go)" with the service's own estimate.
      </p>
      <p>
        <code class="inline">POST /speech/speak</code> waits 30 s for its one request.  A
        slower voice is answered <code class="inline">504</code> with what to do (a Piper
        voice, or the job API below, which waits as long as it takes).  The voice service
        itself, for a direct <code class="inline">/speak</code>, waits twice its estimate plus
        30 s, between <code class="inline">VOICE_SPEAK_TIMEOUT_MIN_S</code> (150) and
        <code class="inline">VOICE_SPEAK_TIMEOUT_MAX_S</code> (1800) seconds.
      </p>
    </div>

    <div class="card">
      <h2>HTTP endpoints</h2>
      <ul>
        <li><code class="inline">GET /speech/voices</code> -- list installed voices.</li>
        <li><code class="inline">POST /speech/speak</code> -- body <code class="inline" phx-no-curly-interpolation>{text, voice, rate}</code> (the engine is derived from the voice name), returns <code class="inline">audio/wav</code>.  For short texts: the request waits for the synthesis.</li>
        <li><code class="inline">POST /speech/submit</code> -- the same body; queues one segment and returns its <code class="inline">job_id</code>.</li>
        <li><code class="inline">POST /speech/audio/:job_id</code> -- <code class="inline">202</code> while the segment is queued or synthesized, then its <code class="inline">audio/wav</code>.</li>
        <li><code class="inline">POST /speech/stop/:job_id</code> -- stops a segment that will not be played.</li>
      </ul>
      <p>
        The page calls only this app; Phoenix adds the voice service's token, which never reaches the browser.
      </p>
    </div>

    <div class="card">
      <h2>LibreChat voice-autoplay shim</h2>
      <p>
        Bookmarklet + TamperMonkey userscript that polls <code class="inline">speak~voice</code>
        tool-call results for <code class="inline">audio_url</code> and auto-plays them.
        Install from <.link navigate={~p"/learn/voice-autoplay"}>/learn/voice-autoplay</.link>.
      </p>
    </div>

    <div class="card">
      <h2>Honest state</h2>
      <p>
        "Narrate this chapter" and "Narrate this session" read the whole text, start to end.
        The text is cut at sentence and paragraph ends into segments of at most 1,000
        characters (the first one shorter, so speech starts within seconds); each segment is
        one job for the voice service, the next one is synthesized while the current one
        plays, and the controls show "Segment n of m".  Pause, Resume and Stop work at any
        point.  If the voice service is down, or stops answering part-way, the browser's own
        voice reads the rest, in short utterances, and the page says so.  The voice service
        loads its default voice when it starts, so the first sentence does not wait for the
        model.  The voice is chosen for the narration in the narrator's own controls (this page has no
        other voice control); a slow voice is warned about before it reads.  Tracking the rest in the
        <.link navigate={~p"/guide/features"}>features table</.link>.
      </p>
    </div>
    """
  end
end
