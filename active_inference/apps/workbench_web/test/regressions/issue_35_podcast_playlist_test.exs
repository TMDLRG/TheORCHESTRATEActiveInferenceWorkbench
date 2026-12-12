defmodule WorkbenchWeb.Regressions.Issue35PodcastPlaylistTest do
  @moduledoc """
  #35: six session podcast segments extended past their MP3's end (three were
  silent) and the chapter player used one `<audio>` with three `<source>`
  fallbacks, so only part 01 ever played.

  CI has no ffprobe, so MP3 lengths are the committed measurements in
  `priv/book/audio_durations.json` (produced once with
  `ffprobe -show_entries format=duration`); the tests assert against those.
  """
  use WorkbenchWeb.ConnCase, async: true

  @moduletag issue: [35]

  alias WorkbenchWeb.Book.{Chapters, Sessions}

  @durations Path.expand("../../priv/book/audio_durations.json", __DIR__)
             |> File.read!()
             |> Jason.decode!()
  @audio Path.expand("../../priv/static/book/audio", __DIR__)

  # A segment shorter than this is almost certainly a mis-cut.
  @min_segment 20

  test "every audio file has a measured duration and exists on disk" do
    for {file, dur} <- @durations do
      assert File.exists?(Path.join(@audio, file)), "#{file} missing"
      assert dur > 60
    end

    files = for ch <- Chapters.all(), f <- ch.podcasts, do: f
    for f <- files, do: assert(Map.has_key?(@durations, f), "no duration for #{f}")
  end

  test "every session podcast segment lies inside its MP3" do
    for s <- Sessions.all() do
      {file, {from, to}} = s.podcast
      dur = Map.fetch!(@durations, file)
      id = "#{s.chapter}/#{s.slug}"

      assert from >= 0 and from < dur, "#{id}: start #{from}s is past EOF (#{dur}s)"
      stop = if to == :end, do: dur, else: to
      assert stop <= dur, "#{id}: end #{stop}s is past EOF (#{dur}s)"
      assert stop - from >= @min_segment, "#{id}: segment is #{stop - from}s"
    end
  end

  test "segments of one file tile it without overlap" do
    s_by_file = Enum.group_by(Sessions.all(), fn s -> elem(s.podcast, 0) end)

    for {file, sessions} <- s_by_file, length(sessions) > 1 do
      cuts =
        sessions
        |> Enum.map(fn s -> elem(s.podcast, 1) end)
        |> Enum.sort_by(&elem(&1, 0))

      cuts
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.each(fn [{_, e1}, {s2, _}] ->
        assert e1 == s2, "#{file}: gap/overlap #{e1}->#{s2}"
      end)
    end
  end

  test "chapter page player is a playlist covering all parts", %{conn: conn} do
    body = conn |> get("/learn/chapter/4") |> html_response(200)

    assert body =~ ~s(data-playlist=)
    assert body =~ "ch04_part01.mp3"
    assert body =~ "ch04_part02.mp3"
    assert body =~ "ch04_part03.mp3"
    assert body =~ "data-playlist="
    # one <audio>, no <source> fallback chain that would hide parts 02-03
    assert [_] = Regex.scan(~r/<audio\b/, body)
    refute body =~ "<source src=\"/book/audio/ch04_part02.mp3\""
  end
end
