defmodule AgentPlane.SectorModel do
  @moduledoc """
  The upper level of a real two-level hierarchy (issue #65): a discrete POMDP whose
  hidden state is the **sector** the base agent is in, not a tile.

  * states: sectors (`n_sectors`); observation: the sector (A = identity with
    `p_sector` on the diagonal);
  * actions: `:goto_0 .. :goto_{n-1}` — "make sector k the next subgoal";
  * B[goto_k]: from sector `s` it steps to the next sector on the shortest path
    through the sector adjacency graph toward `k` (probability `p_move`, else it
    stays); in `k` it stays. Sectors with no path to `k` stay;
  * C: log-preference for the sector containing the goal tile; D: the start's sector.

  Adjacency is derived from the tiles: two sectors are adjacent when an open tile of
  one is 4-adjacent to an open tile of the other. The mapping tile -> sector comes from
  the caller (for the hierarchical maze, `WorldPlane.Worlds.sectors_for/1`); it may
  cover walls, which are dropped here (issue #322).
  """

  alias ActiveInferenceCore.Math, as: M
  alias AgentPlane.BundleBuilder

  @doc """
  Build the sector-level bundle.

  Options: `:width`, `:height`, `:walls` (flat tile indices), `:sectors`
  (`%{tile_idx => sector_id}`; ids `0..n-1`, each with an open tile), `:start_idx`,
  `:goal_idx`, `:preference_strength` (4.0), `:p_sector` (0.9), `:p_move` (0.9),
  `:policy_depth` (2), `:horizon` (policy depth), `:action_selection` (`:argmax`).
  """
  @spec build(keyword()) :: map()
  def build(opts) do
    width = Keyword.fetch!(opts, :width)
    walls = MapSet.new(Keyword.get(opts, :walls, []))
    height = Keyword.fetch!(opts, :height)
    mapping = Keyword.fetch!(opts, :sectors)
    sectors = Map.drop(mapping, MapSet.to_list(walls))
    start_idx = Keyword.fetch!(opts, :start_idx)
    goal_idx = Keyword.fetch!(opts, :goal_idx)
    pref = Keyword.get(opts, :preference_strength, 4.0)
    p_sector = Keyword.get(opts, :p_sector, 0.9)
    p_move = Keyword.get(opts, :p_move, 0.9)
    depth = Keyword.get(opts, :policy_depth, 2)

    ids = sectors |> Map.values() |> Enum.uniq() |> Enum.sort()
    n = length(ids)

    case Enum.uniq(Map.values(mapping)) -- ids do
      [] -> :ok
      closed -> raise ArgumentError, "sectors without an open tile: #{inspect(Enum.sort(closed))}"
    end

    if ids != Enum.to_list(0..(n - 1)//1),
      do: raise(ArgumentError, "sector ids must be 0..n-1, got #{inspect(ids)}")

    for {name, idx} <- [start_idx: start_idx, goal_idx: goal_idx] do
      unless Map.has_key?(sectors, idx),
        do: raise(ArgumentError, "#{name} #{idx} is not an open tile of a sector")
    end

    adj = adjacency(sectors, width, height)
    actions = for k <- ids, do: :"goto_#{k}"
    off = (1.0 - p_sector) / max(n - 1, 1)

    a = for o <- ids, do: for(s <- ids, do: if(o == s, do: p_sector, else: off))

    b =
      Map.new(ids, fn k ->
        hop = next_hops(adj, k)

        mat =
          for s_next <- ids do
            for s <- ids do
              target = Map.get(hop, s, s)
              moves? = target != s

              cond do
                moves? and s_next == target -> p_move
                moves? and s_next == s -> 1.0 - p_move
                s_next == s -> 1.0
                true -> 0.0
              end
            end
          end

        {:"goto_#{k}", mat}
      end)

    goal_sector = Map.fetch!(sectors, goal_idx)
    c_logits = for s <- ids, do: if(s == goal_sector, do: pref, else: 0.0)
    d = for s <- ids, do: if(s == Map.fetch!(sectors, start_idx), do: 1.0, else: 0.0)

    %{
      a: a,
      b: b,
      c: M.log_eps(M.softmax(c_logits)),
      d: M.normalise(d),
      e: nil,
      actions: actions,
      policies: BundleBuilder.enumerate_policies(actions, depth),
      horizon: Keyword.get(opts, :horizon, depth),
      dims: %{n_states: n, n_obs: n},
      obs_adapter: nil,
      precision_vector: nil,
      learning_enabled: false,
      softmax_temperature: Keyword.get(opts, :softmax_temperature, 1.0),
      action_selection: Keyword.get(opts, :action_selection, :argmax),
      rng_seed: Keyword.get(opts, :rng_seed, 0),
      family_id: "sector_pomdp",
      sector_meta: %{sectors: ids, adjacency: adj}
    }
  end

  @doc "The sector id a meta action `:goto_k` targets."
  @spec action_sector(atom()) :: non_neg_integer()
  def action_sector(action) do
    "goto_" <> k = Atom.to_string(action)
    String.to_integer(k)
  end

  @doc "Sector marginal of a tile-level belief (the meta observation distribution)."
  @spec sector_belief([float()], %{non_neg_integer() => non_neg_integer()}) :: [float()]
  def sector_belief(tile_belief, sectors) do
    n = sectors |> Map.values() |> Enum.max() |> Kernel.+(1)

    tile_belief
    |> Enum.with_index()
    |> Enum.reduce(List.duplicate(0.0, n), fn {p, idx}, acc ->
      case Map.fetch(sectors, idx) do
        {:ok, s} -> List.update_at(acc, s, &(&1 + p))
        :error -> acc
      end
    end)
  end

  # %{sector => MapSet of adjacent sectors}
  # `sectors` holds open tiles only, so membership is the wall test.
  defp adjacency(sectors, width, height) do
    Enum.reduce(sectors, %{}, fn {idx, s}, acc ->
      {c, r} = {rem(idx, width), div(idx, width)}

      for {nc, nr} <- [{c + 1, r}, {c, r + 1}],
          nc < width and nr < height,
          nidx = nr * width + nc,
          Map.has_key?(sectors, nidx),
          other = Map.fetch!(sectors, nidx),
          other != s,
          reduce: acc do
        acc2 ->
          acc2
          |> Map.update(s, MapSet.new([other]), &MapSet.put(&1, other))
          |> Map.update(other, MapSet.new([s]), &MapSet.put(&1, s))
      end
    end)
  end

  # For a target sector k: %{sector => next sector on a shortest path to k} (BFS from k).
  defp next_hops(adj, k), do: bfs(adj, [k], %{k => k}, %{})

  defp bfs(_adj, [], _seen, hops), do: hops

  defp bfs(adj, [cur | rest], seen, hops) do
    neighbours = adj |> Map.get(cur, MapSet.new()) |> Enum.sort()
    fresh = Enum.reject(neighbours, &Map.has_key?(seen, &1))
    seen = Enum.reduce(fresh, seen, &Map.put(&2, &1, cur))
    hops = Enum.reduce(fresh, hops, &Map.put(&2, &1, cur))
    bfs(adj, rest ++ fresh, seen, hops)
  end
end
