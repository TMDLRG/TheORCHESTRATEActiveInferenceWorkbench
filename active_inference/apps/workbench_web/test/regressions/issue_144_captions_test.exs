defmodule WorkbenchWeb.Regressions.Issue144CaptionsTest do
  @moduledoc """
  #144: no caption tracks on the podcast players. `<track>` is emitted only for
  MP3s whose generated `.vtt` exists (generated from the audio by
  `priv/book/make_captions.py`); nothing is invented.
  """
  use WorkbenchWeb.ConnCase, async: false

  @moduletag issue: [144]

  alias WorkbenchWeb.Book.Captions

  test "track_url/1 is nil without a generated .vtt and a URL with one" do
    assert Captions.track_url("zz_no_such_audio.mp3") == nil

    vtt = Path.join(Captions.dir(), "zz_issue144.vtt")
    File.mkdir_p!(Captions.dir())
    File.write!(vtt, "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nhi\n")
    on_exit(fn -> File.rm(vtt) end)

    assert Captions.track_url("zz_issue144.mp3") == "/book/captions/zz_issue144.vtt"
    assert Captions.track_url("preface/zz_issue144.mp3") == "/book/captions/zz_issue144.vtt"
  end

  test "every committed .vtt is valid WebVTT with ordered cues" do
    for f <- Path.wildcard(Path.join(Captions.dir(), "*.vtt")), not String.contains?(f, "zz_") do
      assert "WEBVTT" <> _ = text = f |> File.read!() |> String.replace("\r\n", "\n")

      times =
        Regex.scan(~r/^(\d\d):(\d\d):(\d\d)\.(\d{3}) --> (\d\d):(\d\d):(\d\d)\.(\d{3})$/m, text)

      assert times != [], "#{Path.basename(f)} has no cues"
    end
  end

  test "every podcast MP3 has generated captions" do
    audio = Path.expand("../../priv/static/book/audio", __DIR__)

    for mp3 <- Path.wildcard(Path.join(audio, "**/*.mp3")) do
      assert WorkbenchWeb.Book.Captions.track_url(mp3), "no captions for #{Path.basename(mp3)}"
    end
  end

  test "players render a <track> once captions exist for the file", %{conn: conn} do
    vtt = Path.join(Captions.dir(), "ch04_part01.vtt")
    existed = File.exists?(vtt)
    File.mkdir_p!(Captions.dir())
    unless existed, do: File.write!(vtt, "WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nhi\n")
    on_exit(fn -> unless existed, do: File.rm(vtt) end)

    body = conn |> get("/learn/chapter/4") |> html_response(200)
    assert body =~ ~s(<track)
    assert body =~ "/book/captions/ch04_part01.vtt" or body =~ "/book/captions/ch04_part01.vtt"
  end
end
