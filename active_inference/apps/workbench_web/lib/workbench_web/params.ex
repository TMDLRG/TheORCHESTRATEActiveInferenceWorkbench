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

  @doc """
  Parse `v` as an integer and require it to lie within `min..max`.
  Unlike `clamp_int/4`, out-of-range or unparseable input is *rejected*.
  """
  @spec int_in_range(term(), integer(), integer()) :: {:ok, integer()} | :error
  def int_in_range(v, min, max) do
    case parse_int(v, :error) do
      n when is_integer(n) and n >= min and n <= max -> {:ok, n}
      _ -> :error
    end
  end

  @doc "Parse `v` to a float and clamp to `min..max`; unparseable input gives `default`."
  @spec clamp_float(term(), float(), float(), float()) :: float()
  def clamp_float(v, default, min, max) do
    parsed =
      case v do
        n when is_number(n) -> n
        s when is_binary(s) -> with {f, _} <- Float.parse(String.trim(s)), do: f
        _ -> :error
      end

    if is_number(parsed), do: (parsed |> max(min) |> min(max)) * 1.0, else: default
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
