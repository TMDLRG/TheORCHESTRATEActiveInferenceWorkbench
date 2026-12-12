defmodule WorldPlane.Worlds.BirdsongCallResponse.AudioFeatures do
  @moduledoc """
  Small deterministic WAV-to-motif extractor for the Birdsong Call-Response lab.

  Scope is intentionally narrow: mono 16-bit PCM WAV, short clips, and coarse
  synthetic motif bins. Real species classification is outside this module.
  """

  @sample_rate 16_000
  @max_duration_ms 5_000
  @frame_ms 20
  @hop_ms 10
  # Documented segment filters (#175): drop events shorter than this, and merge
  # active runs separated by a shorter gap.
  @min_segment_ms 30
  @merge_gap_ms 40
  @analysis_lo 300
  @analysis_hi 7_000
  @analysis_step 25

  @type extracted :: %{
          sample_rate: pos_integer(),
          duration_ms: non_neg_integer(),
          motifs: [atom()],
          confidence: float(),
          ticks: [map()]
        }

  @doc "Extract coarse motif tokens from a WAV binary."
  @spec extract(binary()) :: {:ok, extracted()} | {:error, term()}
  def extract(wav) when is_binary(wav) do
    with {:ok, %{sample_rate: @sample_rate, samples: samples}} <- decode_pcm16_mono(wav),
         :ok <- validate_duration(samples),
         {:ok, motifs, ticks, confidence} <- motifs_from_samples(samples) do
      {:ok,
       %{
         sample_rate: @sample_rate,
         duration_ms: round(length(samples) / @sample_rate * 1000),
         motifs: motifs,
         confidence: confidence,
         ticks: ticks
       }}
    else
      {:ok, %{sample_rate: sr}} -> {:error, {:unsupported_sample_rate, sr}}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Build the observation timeline consumed by the birdsong world.

  Each motif contributes two ticks: the call (`:call` for the first motif,
  `:gap` for later ones) and the response window (`:response_due`). The heard
  channel keeps the call's motif through its response window (the call is held
  in echoic memory while the reply is due), so the model's latent "motif being
  answered" is observable on both ticks.
  """
  @spec observation_ticks([atom()]) :: [map()]
  def observation_ticks([]), do: [%{heard_motif: :silence, turn_phase: :call}]

  def observation_ticks(motifs) do
    motifs
    |> Enum.with_index()
    |> Enum.flat_map(fn {motif, i} ->
      phase = if i == 0, do: :call, else: :gap

      [
        %{heard_motif: motif, turn_phase: phase},
        %{heard_motif: motif, turn_phase: :response_due}
      ]
    end)
  end

  # RIFF/WAVE parsing walks every chunk (with the odd-size pad byte), so a
  # JUNK/LIST chunk before `fmt `, odd-sized chunks, and WAVE_FORMAT_EXTENSIBLE
  # PCM headers are accepted (#175). Only mono 16-bit PCM is supported.
  defp decode_pcm16_mono(<<"RIFF", _riff::little-32, "WAVE", chunks::binary>>) do
    case walk_chunks(chunks, %{fmt: nil, data: nil}) do
      %{fmt: fmt, data: data} when is_binary(fmt) and is_binary(data) ->
        with {:ok, sample_rate} <- parse_fmt(fmt),
             :ok <- validate_byte_size(data, sample_rate) do
          samples =
            for <<s::little-signed-16 <- data>> do
              s / 32_768.0
            end

          {:ok, %{sample_rate: sample_rate, samples: samples}}
        else
          {:error, {:clip_too_long_ms, _}} = too_long -> too_long
          _ -> {:error, :unsupported_wav_format}
        end

      %{data: nil} ->
        {:error, :missing_data_chunk}

      _ ->
        {:error, :unsupported_wav_format}
    end
  end

  defp decode_pcm16_mono(_), do: {:error, :invalid_wav}

  defp walk_chunks(<<id::binary-size(4), size::little-32, rest::binary>>, acc) do
    # A truncated final chunk (or a streaming header with a bogus size) keeps
    # whatever bytes are actually present.
    avail = min(size, byte_size(rest))
    <<body::binary-size(^avail), after_body::binary>> = rest
    pad = if rem(size, 2) == 1 and byte_size(after_body) > 0, do: 1, else: 0
    <<_pad::binary-size(^pad), next::binary>> = after_body

    acc =
      case id do
        "fmt " when is_nil(acc.fmt) -> %{acc | fmt: body}
        "data" when is_nil(acc.data) -> %{acc | data: trim_even(body)}
        _ -> acc
      end

    walk_chunks(next, acc)
  end

  defp walk_chunks(_rest, acc), do: acc

  defp trim_even(bin), do: binary_part(bin, 0, byte_size(bin) - rem(byte_size(bin), 2))

  # Plain PCM (tag 1) or WAVE_FORMAT_EXTENSIBLE (tag 0xFFFE) whose sub-format is PCM.
  defp parse_fmt(
         <<1::little-16, 1::little-16, sample_rate::little-32, _byte_rate::little-32,
           _block_align::little-16, 16::little-16, _::binary>>
       ),
       do: {:ok, sample_rate}

  defp parse_fmt(
         <<0xFFFE::little-16, 1::little-16, sample_rate::little-32, _byte_rate::little-32,
           _block_align::little-16, 16::little-16, _cb::little-16, _valid_bits::little-16,
           _mask::little-32, 1::little-16, _::binary>>
       ),
       do: {:ok, sample_rate}

  defp parse_fmt(_), do: :error

  # Issue #45: reject an over-long clip from its byte size, BEFORE decoding every
  # sample into a float (a 5 MB upload used to allocate ~90 MB first).
  defp validate_byte_size(data, sample_rate) when sample_rate > 0 do
    duration_ms = div(byte_size(data), 2) / sample_rate * 1000

    if duration_ms <= @max_duration_ms do
      :ok
    else
      {:error, {:clip_too_long_ms, round(duration_ms)}}
    end
  end

  defp validate_byte_size(_data, _sample_rate), do: {:error, :unsupported_wav_format}

  defp validate_duration(samples) do
    duration_ms = length(samples) / @sample_rate * 1000

    if duration_ms <= @max_duration_ms do
      :ok
    else
      {:error, {:clip_too_long_ms, round(duration_ms)}}
    end
  end

  defp motifs_from_samples(samples) do
    frame = div(@frame_ms * @sample_rate, 1000)
    hop = div(@hop_ms * @sample_rate, 1000)
    frames = frame_samples(samples, frame, hop)

    energies = Enum.map(frames, &rms/1)
    threshold = max(0.02, percentile(energies, 0.95) * 0.15)

    active =
      frames
      |> Enum.zip(energies)
      |> Enum.with_index()
      |> Enum.filter(fn {{_frame, energy}, _idx} -> energy > threshold end)

    # Issue #279: durations and gaps are measured in SAMPLES (acoustic extent),
    # not in overlapping 20 ms frames. Frames only locate candidate events; each
    # event's edges are then refined to the first/last sample above 10% of its
    # peak, so a click's length does not depend on its offset in the frame grid.
    tuple = List.to_tuple(samples)

    spans =
      active
      |> contiguous_segments()
      |> Enum.map(&refine_span(&1, tuple, hop, frame))
      |> merge_close_spans()
      |> Enum.reject(fn {s0, s1} -> (s1 - s0 + 1) * 1000 < @min_segment_ms * @sample_rate end)

    segments = Enum.map(spans, fn {s0, s1} -> Enum.slice(samples, s0, s1 - s0 + 1) end)

    case segments do
      [] ->
        {:ok, [:silence], observation_ticks([:silence]), 0.0}

      segments ->
        motif_scores =
          Enum.map(segments, fn seg_samples ->
            {freq, concentration} = estimate_frequency(seg_samples)
            motif = motif_for_frequency(freq)
            {motif, confidence_for(motif, freq, concentration), freq}
          end)

        # Distinct active segments stay distinct trials even when they carry the
        # same label ([:a, :a] is two calls, not one).
        motifs = Enum.map(motif_scores, fn {m, _c, _f} -> m end)

        confidence =
          motif_scores
          |> Enum.map(fn {_m, c, _f} -> c end)
          |> mean()

        {:ok, motifs, observation_ticks(motifs), confidence}
    end
  end

  # First/last sample of an event above 10% of its peak, inside the frame span.
  defp refine_span(seg, tuple, hop, frame) do
    first_idx = elem(hd(seg), 1)
    last_idx = elem(List.last(seg), 1)
    lo = first_idx * hop
    hi = min(last_idx * hop + frame, tuple_size(tuple)) - 1
    peak = Enum.reduce(lo..hi//1, 0.0, fn i, m -> max(m, abs(elem(tuple, i))) end)
    thr = 0.1 * peak

    s0 = Enum.find(lo..hi//1, lo, fn i -> abs(elem(tuple, i)) >= thr end)
    s1 = Enum.find(hi..lo//-1, hi, fn i -> abs(elem(tuple, i)) >= thr end)
    {s0, s1}
  end

  # Events separated by less than @merge_gap_ms of acoustic silence are one event.
  defp merge_close_spans(spans) do
    spans
    |> Enum.reduce([], fn {s0, s1}, acc ->
      case acc do
        [{p0, p1} | rest] ->
          if (s0 - p1 - 1) * 1000 < @merge_gap_ms * @sample_rate,
            do: [{p0, s1} | rest],
            else: [{s0, s1} | acc]

        [] ->
          [{s0, s1}]
      end
    end)
    |> Enum.reverse()
  end

  defp frame_samples(samples, frame, hop) do
    max_start = max(length(samples) - frame, 0)

    0..max_start//hop
    |> Enum.map(fn start -> samples |> Enum.drop(start) |> Enum.take(frame) end)
    |> Enum.reject(&(length(&1) < frame))
  end

  defp rms(samples) do
    :math.sqrt(Enum.reduce(samples, 0.0, fn x, acc -> acc + x * x end) / max(length(samples), 1))
  end

  defp percentile([], _), do: 0.0

  defp percentile(values, q) do
    sorted = Enum.sort(values)
    idx = round((length(sorted) - 1) * q)
    Enum.at(sorted, idx)
  end

  defp contiguous_segments(active) do
    active
    |> Enum.chunk_while(
      [],
      fn item, acc ->
        idx = elem(item, 1)

        case acc do
          [] -> {:cont, [item]}
          [prev | _] when elem(prev, 1) + 1 == idx -> {:cont, [item | acc]}
          _ -> {:cont, Enum.reverse(acc), [item]}
        end
      end,
      fn
        [] -> {:cont, []}
        acc -> {:cont, Enum.reverse(acc), []}
      end
    )
  end

  # Spectral estimate (#13): Hann-windowed Goertzel power on a 25 Hz grid over
  # 0.3-7 kHz, then the power-weighted centroid of every bin above 25% of the peak.
  # This is the segment's dominant band centre (a chirp reads as its mid
  # frequency, a pure tone as itself) and is not quantised by integer lags.
  # Returns `{freq_hz, concentration}`; concentration is the share of in-range
  # power held by the bins used for the centroid.
  defp estimate_frequency(samples) do
    # Analyse at most ~200 ms from the middle of the segment: bounded cost.
    max_n = div(200 * @sample_rate, 1000)
    n = length(samples)
    start = if n > max_n, do: div(n - max_n, 2), else: 0
    window = samples |> Enum.drop(start) |> Enum.take(max_n)
    count = length(window)

    windowed =
      window
      |> Enum.with_index()
      |> Enum.map(fn {x, i} ->
        x * (0.5 - 0.5 * :math.cos(2.0 * :math.pi() * i / max(count - 1, 1)))
      end)

    powers =
      for f <- @analysis_lo..@analysis_hi//@analysis_step do
        {f * 1.0, goertzel_power(windowed, f)}
      end

    peak = powers |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0.0 end)
    total = powers |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    if peak <= 0.0 or total <= 0.0 do
      {0.0, 0.0}
    else
      used = Enum.filter(powers, fn {_f, p} -> p >= 0.25 * peak end)
      used_total = used |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      centroid = Enum.reduce(used, 0.0, fn {f, p}, acc -> acc + f * p end) / used_total
      {centroid, used_total / total}
    end
  end

  defp goertzel_power(xs, freq) do
    w = 2.0 * :math.pi() * freq / @sample_rate
    coeff = 2.0 * :math.cos(w)

    {s1, s2} =
      Enum.reduce(xs, {0.0, 0.0}, fn x, {s_prev, s_prev2} ->
        {x + coeff * s_prev - s_prev2, s_prev}
      end)

    s1 * s1 + s2 * s2 - coeff * s1 * s2
  end

  defp motif_for_frequency(freq) when freq >= 1_500 and freq < 2_450, do: :a
  defp motif_for_frequency(freq) when freq >= 2_450 and freq < 3_350, do: :b
  defp motif_for_frequency(freq) when freq >= 3_350 and freq < 4_250, do: :c
  defp motif_for_frequency(freq) when freq >= 4_250 and freq <= 6_000, do: :d
  defp motif_for_frequency(_), do: :unknown

  # Confidence is the spectral concentration, discounted near a band edge where
  # a small estimation error flips the label.
  defp confidence_for(:unknown, _freq, _conc), do: 0.2

  defp confidence_for(motif, freq, concentration) do
    {lo, hi} = band(motif)
    margin = min(freq - lo, hi - freq)
    edge = min(1.0, max(margin, 0.0) / 150.0)
    Float.round(max(0.05, min(1.0, concentration)) * (0.5 + 0.5 * edge), 3)
  end

  defp band(:a), do: {1_500.0, 2_450.0}
  defp band(:b), do: {2_450.0, 3_350.0}
  defp band(:c), do: {3_350.0, 4_250.0}
  defp band(:d), do: {4_250.0, 6_000.0}

  defp mean([]), do: 0.0
  defp mean(xs), do: Enum.sum(xs) / length(xs)
end
