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

  @required_runnable [:a, :b, :c, :d, :policies, :horizon]

  @doc """
  `validate/1` plus the keys a bundle needs to be RUN (issue #233): `:a`, `:b`, `:c`,
  `:d`, `:policies` and an integer `:horizon >= 1` must be present. `validate/1` alone
  accepts partial bundles (tests, builders mid-construction).
  """
  @spec validate_runnable(map()) :: :ok | {:error, Exception.t()}
  def validate_runnable(bundle) when is_map(bundle) do
    missing = Enum.reject(@required_runnable, &Map.has_key?(bundle, &1))

    case validate(bundle) do
      :ok when missing == [] ->
        :ok

      :ok ->
        {:error,
         Jido.Error.validation_error(
           "invalid bundle: missing required key(s) #{inspect(missing)}",
           kind: :config,
           subject: :bundle,
           details: %{reasons: ["missing #{inspect(missing)}"]}
         )}

      {:error, _} = err ->
        err
    end
  end

  def validate_runnable(other), do: validate(other)

  @doc "Like `validate_runnable/1` but raises the validation error."
  @spec validate_runnable!(map()) :: :ok
  def validate_runnable!(bundle) do
    case validate_runnable(bundle) do
      :ok -> :ok
      {:error, e} -> raise e
    end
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
      scalar_reasons(b),
      adapter_reasons(b, a_info),
      two_level_reasons(b, a_info)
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

  # `dims` must be a map with ATOM keys; every present key is checked on its own, so a
  # partial `%{n_obs: 3}` is compared with A like the full form (issue #233).
  defp dims_reasons(b, a_info) do
    case Map.get(b, :dims) do
      nil ->
        []

      %{} = dims ->
        shape = if match?({:ok, _, _}, a_info), do: a_info, else: nil

        bad_keys =
          for k <- Map.keys(dims), k not in [:n_obs, :n_states, :width, :height], is_binary(k) do
            "dims has a string key #{inspect(k)}; use atoms (:n_obs, :n_states)"
          end

        typed =
          for k <- [:n_obs, :n_states], Map.has_key?(dims, k), not is_integer(dims[k]) do
            "dims.#{k} must be an integer, got #{inspect(dims[k])}"
          end

        compared =
          case shape do
            {:ok, n_obs, n_states} ->
              for {k, expected, what} <- [
                    {:n_obs, n_obs, "rows"},
                    {:n_states, n_states, "columns"}
                  ],
                  is_integer(dims[k]),
                  dims[k] != expected do
                "dims.#{k}=#{dims[k]} but A has #{expected} #{what}"
              end

            _ ->
              []
          end

        bad_keys ++ typed ++ compared

      _ ->
        ["dims must be a map with :n_obs / :n_states"]
    end
  end

  defp scalar_reasons(b) do
    horizon =
      case Map.fetch(b, :horizon) do
        :error -> []
        {:ok, h} when is_integer(h) and h >= 1 -> []
        {:ok, h} -> ["horizon must be an integer >= 1, got #{inspect(h)}"]
      end

    depth =
      case Map.fetch(b, :policy_depth) do
        :error -> []
        {:ok, d} when is_integer(d) and d >= 1 -> []
        {:ok, d} -> ["policy_depth must be an integer >= 1, got #{inspect(d)}"]
      end

    lookahead =
      case Map.fetch(b, :lookahead) do
        :error -> []
        {:ok, n} when is_integer(n) and n in 0..200 -> []
        {:ok, n} -> ["lookahead must be an integer in 0..200, got #{inspect(n)}"]
      end

    horizon ++ depth ++ lookahead
  end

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
        for {v, i} <- Enum.with_index(c),
            not (is_list(v) and Enum.all?(v, &is_number/1) and
                   (is_nil(n_obs) or length(v) == n_obs)) do
          if is_list(v) and Enum.all?(v, &is_number/1),
            do: "C[#{i}] has #{length(v)} entries, expected n_obs=#{n_obs}",
            else: "C[#{i}] must be a list of numbers"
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
        is_nil(pol) ->
          []

        pol == [] ->
          ["policies must not be empty (empty action vocabulary?)"]

        not is_list(pol) ->
          ["policies must be a list"]

        not Enum.all?(pol, &is_list/1) ->
          ["each policy must be a list of actions"]

        Enum.any?(pol, &(&1 == [])) ->
          ["a policy must contain at least one action"]

        not Enum.all?(pol, fn p -> Enum.all?(p, &is_atom/1) end) ->
          ["policies must be flat lists of action atoms"]

        true ->
          unknown_actions(pol, Map.get(b, :b))
      end

    e_reasons =
      case {Map.get(b, :e), pol} do
        {nil, _} ->
          []

        {e, p} when is_list(e) ->
          cond do
            not Enum.all?(e, &is_number/1) ->
              ["E (habit prior) must be a list of numbers"]

            is_list(p) and length(e) != length(p) ->
              ["E (habit prior) has #{length(e)} entries but there are #{length(p)} policies"]

            true ->
              []
          end

        {_, _} ->
          ["E (habit prior) must be a list of numbers or nil"]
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
        case adapter_width(mod, b) do
          nil ->
            []

          ^n_obs ->
            []

          width ->
            ["obs_adapter #{inspect(mod)} emits #{width} observations but A has #{n_obs} rows"]
        end

      _ ->
        []
    end
  end

  defp adapter_reasons(_, _), do: []

  # An adapter's width: `n_obs/0`, or `n_obs/1` of the bundle for an adapter whose width
  # depends on the model (the two-level agent's). nil when it cannot say.
  defp adapter_width(mod, bundle) do
    cond do
      not Code.ensure_loaded?(mod) -> nil
      function_exported?(mod, :n_obs, 0) -> mod.n_obs()
      function_exported?(mod, :n_obs, 1) and is_map(bundle[:two_level]) -> width_of(mod, bundle)
      true -> nil
    end
  end

  defp width_of(mod, bundle) do
    mod.n_obs(bundle)
  rescue
    _ -> nil
  end

  # A two-level bundle (`AgentPlane.BundleBuilder.TwoLevel`): its `:two_level` part must
  # fit the tile model, and its upper model must itself be a valid bundle.
  defp two_level_reasons(%{two_level: two_level}, a_info) do
    case two_level do
      %{n_regions: r, region_of: region_of, upper: %{} = upper}
      when is_integer(r) and r >= 1 and is_map(region_of) ->
        width =
          case a_info do
            {:ok, n_obs, _} when n_obs != 64 * r ->
              ["two_level: A has #{n_obs} rows, expected 64 x #{r} regions = #{64 * r}"]

            _ ->
              []
          end

        regions =
          if Enum.all?(region_of, fn {tile, region} ->
               is_integer(tile) and is_integer(region) and region >= 0 and region < r
             end),
             do: [],
             else: ["two_level: region_of must map tile indices to regions 0..#{r - 1}"]

        upper_reasons =
          for reason <- reasons(Map.delete(upper, :two_level)), do: "two_level upper: " <> reason

        upper_size =
          if upper |> Map.get(:d, []) |> length() == r,
            do: [],
            else: ["two_level upper: D must have one entry per region (#{r})"]

        width ++ regions ++ upper_reasons ++ upper_size

      _ ->
        ["two_level must be %{n_regions: integer, region_of: map, upper: map}"]
    end
  end

  defp two_level_reasons(_, _), do: []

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
