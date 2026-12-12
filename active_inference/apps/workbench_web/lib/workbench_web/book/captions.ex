defmodule WorkbenchWeb.Book.Captions do
  @moduledoc """
  WebVTT caption tracks for the podcast MP3s (#144).

  Captions are generated *from the audio* with `priv/book/make_captions.py`
  (speech-to-text, needs the MP3s and `faster-whisper`) into
  `priv/static/book/captions/<name>.vtt`. Nothing is invented: a `<track>` is
  only emitted for an MP3 whose generated `.vtt` file is actually present.
  """

  @doc """
  Absolute directory the generated `.vtt` files live in.

  Resolved through the OTP application's own `priv` directory at run time
  (never `__DIR__`, which points at the build machine's source tree and does
  not exist inside the release image, #271).
  """
  @spec dir() :: Path.t()
  def dir, do: Path.join(priv_dir(), "static/book/captions")

  defp priv_dir do
    case :code.priv_dir(:workbench_web) do
      {:error, _} -> Path.expand("../../../priv", __DIR__)
      path -> List.to_string(path)
    end
  end

  @doc """
  Public URL of the caption track for an audio path such as
  `\"ch04_part02.mp3\"` or `\"preface/preface.mp3\"`, or `nil` when no
  generated captions exist for it.
  """
  @spec track_url(String.t()) :: String.t() | nil
  def track_url(audio) when is_binary(audio) do
    name = audio |> Path.basename() |> Path.rootname()
    if File.exists?(Path.join(dir(), name <> ".vtt")), do: "/book/captions/#{name}.vtt"
  end
end
