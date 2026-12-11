defmodule AgentPlane.BundleValidator do
  @moduledoc """
  Structural validation for generative-model bundles (the maps the builders,
  `SpecCompiler` and the cookbook produce).

  A bundle used to be an unvalidated bare map, so each producer and consumer
  assumed invariants nothing enforced: matrix shapes, vector lengths, the
  observation adapter's width, a non-empty action vocabulary... Violations
  surfaced far from their cause (`BadMapError`, a silent `Enum.zip_with`
  truncation, `ArithmeticError` in `choose_action`). This module is the single
  place those invariants are checked (audit issues #15, #18, #28 §3/§6, #49).

  `validate/1` returns `:ok` or `{:error, %Jido.Error.ValidationError{}}` whose
  `details.reasons` lists every problem found. Checks apply only to the keys
  that are present, so partial bundles used in tests are still accepted.
  """

  @doc "Validate `bundle`; `:ok` or `{:error, %Jido.Error.ValidationError{}}`."
  @spec validate(map()) :: :ok | {:error, Exception.t()}
  def validate(bundle) when is_map(bundle) do
    case reasons(bundle) do
      [] ->
        :ok

      rs ->
        {:error,
         Jido.Error.validation_error("invalid bundle: " <> Enum.join(rs, "; "),
           kind: :config,
           subject: :bundle,
           details: %{reasons: rs}
         )}
    end
  end

  def validate(other) do
    {:error,
     Jido.Error.validation_error("invalid bundle: expected a map, got #{inspect(other)}",
       kind: :config,
       subject: :bundle,
       details: %{reasons: ["not a map"]}
     )}
  end

  @doc "Like `validate/1` but raises the validation error."
  @spec validate!(map()) :: :ok
  def validate!(bundle) do
    case validate(bundle) do
      :ok -> :ok
      {:error, e} -> raise e
    end
  end

  @doc """
  Check that an observation vector produced by the bundle's adapter has the
  width `A` expects. Raises instead of letting `Math.matvec` truncate silently
  (issue #15).
  """
  @spec validate_obs_vector!(map(), [number()]) :: :ok
  def validate_obs_vector!(bundle, obs_vec) when is_list(obs_vec) do
    case Map.get(bundle, :a) do
      a when is_list(a) and a != [] ->
        if length(obs_vec) == length(a) do
          :ok
        else
          raise ArgumentError,
                "observation vector has #{length(obs_vec)} entries but the bundle's A has " <>
                  "#{length(a)} observation rows; the bundle's :obs_adapter does not match its model"
        end

      _ ->
        :ok
    end
  end

  # -- checks ----------------------------------------------------------------

  defp reasons(b) do
    a_info = a_shape(b)

    Enum.concat([
      a_reasons(b, a_info),
      dims_reasons(b, a_info),
      b_reasons(b, a_info),
      d_reasons(b, a_info),
      c_reasons(b, a_info),
      policy_reasons(b),
      adapter_reasons(b, a_info)
    ])
  end

  defp a_shape(b) do
    case Map.get(b, :a) do
      [[_ | _] | _] = a ->
        cols = length(hd(a))
        if rect_numeric?(a), do: {:ok, length(a), cols}, else: :bad

      nil ->
        :absent

      _ ->
        :bad
    end
  end

  defp a_reasons(b, :bad) when is_map_key(b, :a),
    do: ["A must be a non-empty rectangular list of numeric rows"]

  defp a_reasons(_, _), do: []

  defp dims_reasons(b, {:ok, n_obs, n_states}) do
    case Map.get(b, :dims) do
      %{n_obs: o, n_states: s} when is_integer(o) and is_integer(s) ->
        if(o == n_obs, do: [], else: ["dims.n_obs=#{o} but A has #{n_obs} rows"]) ++
          if s == n_states, do: [], else: ["dims.n_states=#{s} but A has #{n_states} columns"]

      _ ->
        []
    end
  end

  defp dims_reasons(_, _), do: []

  defp b_reasons(b, a_info) do
    case Map.get(b, :b) do
      nil ->
        []

      m when is_map(m) ->
        n = n_states(b, a_info)

        Enum.flat_map(m, fn {action, mat} ->
          cond do
            not (is_list(mat) and rect_numeric?(mat)) ->
              ["B[#{inspect(action)}] must be a rectangular numeric matrix"]

            n && (length(mat) != n or length(hd(mat)) != n) ->
              ["B[#{inspect(action)}] must be #{n}x#{n}, got #{length(mat)}x#{length(hd(mat))}"]

            true ->
              []
          end
        end)

      _ ->
        ["B must be a map of action => matrix"]
    end
  end

  defp d_reasons(b, a_info) do
    case Map.get(b, :d) do
      nil ->
        []

      d when is_list(d) ->
        n = n_states(b, a_info)

        cond do
          not Enum.all?(d, &is_number/1) -> ["D must be a list of numbers"]
          n && length(d) != n -> ["D has #{length(d)} entries, expected n_states=#{n}"]
          true -> []
        end

      _ ->
        ["D must be a list"]
    end
  end

  defp c_reasons(b, a_info) do
    n_obs = n_obs(b, a_info)

    case Map.get(b, :c) do
      nil ->
        []

      [first | _] = c when is_list(first) ->
        for {v, i} <- Enum.with_index(c), n_obs && length(v) != n_obs do
          "C[#{i}] has #{length(v)} entries, expected n_obs=#{n_obs}"
        end

      [] ->
        ["C must not be empty"]

      c when is_list(c) ->
        cond do
          not Enum.all?(c, &is_number/1) -> ["C must be a list of numbers"]
          n_obs && length(c) != n_obs -> ["C has #{length(c)} entries, expected n_obs=#{n_obs}"]
          true -> []
        end

      _ ->
        ["C must be a list"]
    end
  end

  defp policy_reasons(b) do
    pol = Map.get(b, :policies)

    pol_reasons =
      cond do
        is_nil(pol) -> []
        pol == [] -> ["policies must not be empty (empty action vocabulary?)"]
        not is_list(pol) -> ["policies must be a list"]
        Enum.any?(pol, &(&1 == [])) -> ["a policy must contain at least one action"]
        true -> unknown_actions(pol, Map.get(b, :b))
      end

    e_reasons =
      case {Map.get(b, :e), pol} do
        {e, p} when is_list(e) and is_list(p) and length(e) != length(p) ->
          ["E (habit prior) has #{length(e)} entries but there are #{length(p)} policies"]

        _ ->
          []
      end

    pol_reasons ++ e_reasons
  end

  defp unknown_actions(pol, bmap) when is_map(bmap) do
    missing =
      pol |> List.flatten() |> Enum.uniq() |> Enum.reject(&Map.has_key?(bmap, &1))

    if missing == [],
      do: [],
      else: ["policies use actions without a B matrix: #{inspect(missing)}"]
  end

  defp unknown_actions(_, _), do: []

  defp adapter_reasons(b, {:ok, n_obs, _}) do
    case Map.get(b, :obs_adapter) do
      mod when is_atom(mod) and not is_nil(mod) ->
        if Code.ensure_loaded?(mod) and function_exported?(mod, :n_obs, 0) and
             mod.n_obs() != n_obs do
          [
            "obs_adapter #{inspect(mod)} emits #{mod.n_obs()} observations but A has #{n_obs} rows"
          ]
        else
          []
        end

      _ ->
        []
    end
  end

  defp adapter_reasons(_, _), do: []

  defp n_states(b, {:ok, _, s}), do: dims(b, :n_states) || s
  defp n_states(b, _), do: dims(b, :n_states)
  defp n_obs(b, {:ok, o, _}), do: dims(b, :n_obs) || o
  defp n_obs(b, _), do: dims(b, :n_obs)

  defp dims(b, k) do
    case Map.get(b, :dims) do
      %{} = d -> Map.get(d, k)
      _ -> nil
    end
  end

  defp rect_numeric?([first | _] = rows) when is_list(first) do
    w = length(first)
    Enum.all?(rows, fn r -> is_list(r) and length(r) == w and Enum.all?(r, &is_number/1) end)
  end

  defp rect_numeric?(_), do: false
end
