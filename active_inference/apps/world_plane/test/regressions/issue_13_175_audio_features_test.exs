defmodule WorldPlane.Regressions.Issue13And175AudioFeaturesTest do
  use ExUnit.Case, async: true
  @moduletag issue: [13, 175]

  alias WorldPlane.Worlds.BirdsongCallResponse.{AudioFeatures, Synth}

  @sr 16_000

  # -- helpers ----------------------------------------------------------------

  defp pcm(samples),
    do:
      samples
      |> Enum.map(fn x -> <<round(max(-1.0, min(1.0, x)) * 32_767)::little-signed-16>> end)
      |> IO.iodata_to_binary()

  defp tone(freq, ms, amp \\ 0.6) do
    n = div(ms * @sr, 1000)
    for i <- 0..(n - 1), do: amp * :math.sin(2.0 * :math.pi() * freq * i / @sr)
  end

  defp silence(ms), do: List.duplicate(0.0, div(ms * @sr, 1000))

  defp chunk(id, body) do
    pad = if rem(byte_size(body), 2) == 1, do: <<0>>, else: <<>>
    <<id::binary, byte_size(body)::little-32, body::binary, pad::binary>>
  end

  defp fmt_pcm,
    do:
      chunk(
        "fmt ",
        <<1::little-16, 1::little-16, @sr::little-32, @sr * 2::little-32, 2::little-16,
          16::little-16>>
      )

  defp riff(chunks) do
    body = IO.iodata_to_binary(["WAVE" | chunks])
    <<"RIFF", byte_size(body)::little-32, body::binary>>
  end

  defp tone_wav_data(freq), do: chunk("data", pcm(tone(freq, 200)))

  # -- #13 --------------------------------------------------------------------

  test "synth round-trips every motif (previously :d read back as :a)" do
    for motif <- [:a, :b, :c, :d] do
      assert {:ok, %{motifs: [^motif], confidence: c}} =
               AudioFeatures.extract(Synth.render_wav([motif]))

      assert c > 0.3
    end

    assert {:ok, %{motifs: [:d, :c, :b, :a]}} =
             AudioFeatures.extract(Synth.render_wav([:d, :c, :b, :a]))
  end

  test "pure tones away from band edges land in their nominal bin; estimates are not lag-quantised" do
    nominal = fn f ->
      cond do
        f < 2_450 -> :a
        f < 3_350 -> :b
        f < 4_250 -> :c
        true -> :d
      end
    end

    for f <- 1_600..5_900//100,
        abs(f - 2_450) > 100,
        abs(f - 3_350) > 100,
        abs(f - 4_250) > 100 do
      wav = riff([fmt_pcm(), tone_wav_data(f)])
      assert {:ok, %{motifs: [m]}} = AudioFeatures.extract(wav)
      assert m == nominal.(f), "#{f} Hz read as #{m}"
    end
  end

  test "out-of-band tone is :unknown" do
    wav = riff([fmt_pcm(), tone_wav_data(500)])
    assert {:ok, %{motifs: [:unknown]}} = AudioFeatures.extract(wav)
  end

  # -- #175 -------------------------------------------------------------------

  test "JUNK/LIST chunk before fmt, odd-sized chunk and RIFF pad are accepted" do
    wav =
      riff([chunk("JUNK", <<1, 2, 3>>), fmt_pcm(), chunk("LIST", "abcde"), tone_wav_data(2_000)])

    assert {:ok, %{motifs: [:a]}} = AudioFeatures.extract(wav)
  end

  test "WAVE_FORMAT_EXTENSIBLE PCM is accepted" do
    ext =
      chunk(
        "fmt ",
        <<0xFFFE::little-16, 1::little-16, @sr::little-32, @sr * 2::little-32, 2::little-16,
          16::little-16, 22::little-16, 16::little-16, 4::little-32, 1::little-16, 0, 0, 0, 0, 16,
          0, 128, 0, 0, 170, 0, 56, 155, 113>>
      )

    assert {:ok, %{motifs: [:b]}} = AudioFeatures.extract(riff([ext, tone_wav_data(2_900)]))
  end

  test "repeated motifs stay distinct trials (WAV path matches the symbolic path)" do
    assert {:ok, %{motifs: [:a, :a], ticks: ticks}} =
             AudioFeatures.extract(Synth.render_wav([:a, :a]))

    assert ticks == AudioFeatures.observation_ticks([:a, :a])
    assert length(ticks) == 4
  end

  test "bursts shorter than 30 ms are dropped (1/5/10/20 ms clicks)" do
    for ms <- [1, 5, 10, 20] do
      samples = tone(2_000, ms) ++ silence(300)

      assert {:ok, %{motifs: [:silence]}} =
               AudioFeatures.extract(riff([fmt_pcm(), chunk("data", pcm(samples))])),
             "#{ms} ms burst became a motif"
    end
  end

  test "a 40 ms gap inside one call does not split it" do
    samples = tone(2_000, 120) ++ silence(30) ++ tone(2_000, 120) ++ silence(100)

    assert {:ok, %{motifs: [:a]}} =
             AudioFeatures.extract(riff([fmt_pcm(), chunk("data", pcm(samples))]))
  end

  test "silence / unknown events render and demo_call_wav never raises for blanket motifs" do
    for m <- [:silence, :unknown, :a, :b, :c, :d] do
      assert is_binary(Synth.demo_call_wav(m))
    end

    assert {:ok, %{motifs: [:silence]}} = AudioFeatures.extract(Synth.demo_call_wav(:silence))
    assert {:error, {:invalid_motif, :teleport}} = Synth.render_wav_checked([:teleport])
    assert {:ok, wav} = Synth.render_wav_checked([:a])
    assert is_binary(wav)
  end
end
