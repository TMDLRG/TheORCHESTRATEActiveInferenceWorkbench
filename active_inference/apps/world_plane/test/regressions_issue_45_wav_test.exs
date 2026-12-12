defmodule WorldPlane.Regressions.Issue45WavTest do
  @moduledoc "#45: an over-long WAV was fully decoded to floats before the duration check."
  use ExUnit.Case, async: true

  alias WorldPlane.Worlds.BirdsongCallResponse.AudioFeatures

  @moduletag issue: [45]

  defp wav(seconds) do
    n = 16_000 * seconds
    data = :binary.copy(<<0, 0>>, n)

    <<"RIFF", 36 + byte_size(data)::little-32, "WAVE", "fmt ", 16::little-32, 1::little-16,
      1::little-16, 16_000::little-32, 32_000::little-32, 2::little-16, 16::little-16, "data",
      byte_size(data)::little-32, data::binary>>
  end

  test "a 150 s clip is rejected from the header, within a tiny heap" do
    clip = wav(150)
    parent = self()

    {pid, ref} =
      :erlang.spawn_opt(
        fn -> send(parent, {:result, AudioFeatures.extract(clip)}) end,
        [:monitor, max_heap_size: %{size: 400_000, kill: true, error_logger: false}]
      )

    assert_receive {:result, {:error, {:clip_too_long_ms, ms}}}, 10_000
    assert ms == 150_000
    assert_receive {:DOWN, ^ref, :process, ^pid, _}
  end
end
