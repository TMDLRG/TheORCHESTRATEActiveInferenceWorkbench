defmodule WorkbenchWeb.Params do
  @moduledoc """
  Bounded parsing of untrusted (client-supplied) numeric params.

  LiveView events arrive from the browser; HTML `min`/`max` attributes are
  advisory only. Every numeric value that drives compute or memory must be
  clamped server-side (issues #42, #45, #55).
  """

  @doc "Parse `v` to an integer and clamp to `min..max`; unparseable input gives `default`."
  @spec clamp_int(term(), integer(), integer(), integer()) :: integer()
  def clamp_int(v, default, min, max) when is_integer(min) and is_integer(max) do
    v
    |> parse_int(default)
    |> max(min)
    |> min(max)
  end

  defp parse_int(n, _) when is_integer(n), do: n

  defp parse_int(s, default) when is_binary(s) do
    case Integer.parse(String.trim(s)) do
      {n, _} -> n
      :error -> default
    end
  end

  defp parse_int(_, default), do: default
end
