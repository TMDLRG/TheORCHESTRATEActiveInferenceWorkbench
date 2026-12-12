defmodule WorldPlane.Regressions.Issue279AudioDurationTest do
  use ExUnit.Case, async: true
  @moduletag issue: [279]

  alias WorldPlane.Worlds.BirdsongCallResponse.AudioFeatures

  @sr 16_000

  defp wav(samples) do
    pcm =
      samples
      |> Enum.map(fn x -> <<round(max(-1.0, min(1.0, x)) * 32_767)::little-signed-16>> end)
      |> IO.iodata_to_binary()

    fmt =
      <<1::little-16, 1::little-16, @sr::little-32, @sr * 2::little-32, 2::little-16,
        16::little-16>>

    body =
      "WAVE" <>
        <<"fmt ", byte_size(fmt)::little-32>> <>
        fmt <> <<"data", byte_size(pcm)::little-32>> <> pcm

    <<"RIFF", byte_size(body)::little-32, body::binary>>
  end

  defp tone(ms, freq \\ 2_000) do
    n = div(ms * @sr, 1000)
    for i <- 0..(n - 1), do: 0.6 * :math.sin(2.0 * :math.pi() * freq * i / @sr)
  end

  defp silence(ms), do: List.duplicate(0.0, div(ms * @sr, 1000))
  defp silence_samples(n), do: List.duplicate(0.0, n)

  defp motifs(samples) do
    {:ok, %{motifs: m}} = AudioFeatures.extract(wav(samples))
    m
  end

  test "a click shorter than 30 ms is dropped at EVERY offset in the frame grid" do
    for ms <- [20, 25, 29], offset <- 0..320//20 do
      samples = silence_samples(offset) ++ tone(ms) ++ silence(300)
      assert motifs(samples) == [:silence], "#{ms} ms click at offset #{offset} became a motif"
    end
  end

  test "an event of 40 ms or more is kept at every offset" do
    for offset <- 0..320//40 do
      samples = silence_samples(offset) ++ tone(40) ++ silence(300)
      assert motifs(samples) == [:a], "40 ms tone at offset #{offset} was dropped"
    end
  end

  test "silence gaps shorter than 40 ms merge, 40 ms and longer split (at several offsets)" do
    for gap_ms <- [20, 30, 38, 39], offset <- [0, 3, 90] do
      samples =
        silence_samples(offset) ++ tone(120) ++ silence(gap_ms) ++ tone(120) ++ silence(200)

      assert motifs(samples) == [:a], "#{gap_ms} ms gap at offset #{offset} did not merge"
    end

    for gap_ms <- [40, 45, 46, 47, 48, 49, 50, 60], offset <- [0, 3, 90] do
      samples =
        silence_samples(offset) ++ tone(120) ++ silence(gap_ms) ++ tone(120) ++ silence(200)

      assert motifs(samples) == [:a, :a], "#{gap_ms} ms gap at offset #{offset} did not split"
    end
  end
end
