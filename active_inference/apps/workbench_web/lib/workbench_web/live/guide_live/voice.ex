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
          <tr><td>Piper TTS</td><td>&lt; 1s</td><td>Good</td><td>Default; MIT license; real-time-safe.</td></tr>
          <tr><td>XTTS-v2</td><td>~70s on CPU</td><td>High</td><td>Coqui public model; use for long-form narration.</td></tr>
          <tr><td>Browser Web Speech</td><td>immediate</td><td>Varies</td><td>Fallback if the HTTP service is down.</td></tr>
        </tbody>
      </table>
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
        model.  Engine selection is per narration (the voice list); tracking the rest in the
        <.link navigate={~p"/guide/features"}>features table</.link>.
      </p>
    </div>
    """
  end
end
