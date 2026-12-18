defmodule WorkbenchWeb.Cookbook.Loader do
  @moduledoc """
  Runtime loader for cookbook recipes.  D2 (plan).

  Reads every `*.json` under `priv/cookbook/` (skipping `_`-prefixed files)
  at boot, validates lightly, and exposes query helpers.  Bad recipes log
  a warning and are skipped -- the app must not crash because one recipe
  file is malformed.

  Source of truth for the schema lives in
  `priv/cookbook/_schema.yaml` and `mix cookbook.validate` is the
  authoritative gate.
  """

  require Logger

  @typedoc "Decoded recipe map (JSON as loaded)."
  @type recipe :: map()

  @doc "Return all loaded recipes, sorted by level then slug."
  @spec list() :: [recipe()]
  def list do
    cached_all()
    |> Enum.sort_by(fn r -> {Map.get(r, "level", 99), Map.get(r, "slug", "zz")} end)
  end

  @doc "Fetch a recipe by slug; `nil` if unknown."
  @spec get(String.t()) :: recipe() | nil
  def get(slug) when is_binary(slug) do
    Enum.find(list(), &(Map.get(&1, "slug") == slug))
  end

  @doc "Filter by level (1..5)."
  @spec by_level(integer()) :: [recipe()]
  def by_level(level) when is_integer(level),
    do: Enum.filter(list(), &(Map.get(&1, "level") == level))

  @doc "Filter by tag."
  @spec by_tag(String.t()) :: [recipe()]
  def by_tag(tag) when is_binary(tag) do
    Enum.filter(list(), fn r -> tag in (Map.get(r, "tags") || []) end)
  end

  @doc """
  Return a recipe's runtime settings: a keyword list suitable for
  `AgentPlane.BundleBuilder.for_maze/1` plus the world id.  The Run buttons go
  through `WorkbenchWeb.Cookbook.RecipeSpec`, which builds on this.
  """
  @spec spec_for(String.t()) ::
          {:ok, %{world: atom(), opts: keyword()}} | {:error, String.t()}
  def spec_for(slug) do
    case get(slug) do
      nil ->
        {:error, "unknown recipe: #{slug}"}

      recipe ->
        runtime_opts(recipe)
    end
  end

  @doc "`spec_for/1` for a recipe map."
  @spec runtime_opts(map()) :: {:ok, %{world: atom(), opts: keyword()}} | {:error, String.t()}
  def runtime_opts(recipe) do
    case Map.get(recipe, "runtime") || %{} do
      rt ->
        # Issue #49: recipe JSON is data. Coerce ordinary JSON numbers, look the
        # world up in the registered catalogue (never String.to_atom/1), and
        # return an error tuple for anything else instead of crashing later.
        with {:ok, world} <- fetch_world(rt["world"] || "tiny_open_goal"),
             {:ok, horizon} <- pos_int(rt["horizon"], 4, "horizon"),
             {:ok, policy_depth} <- pos_int(rt["policy_depth"], horizon, "policy_depth"),
             {:ok, pref} <- number(rt["preference_strength"], 4.0, "preference_strength"),
             {:ok, c_override} <- preferences(rt["preferences"], rt["c_preference_override"]),
             :ok <- obs_vector(c_override, "c_preference_override"),
             {:ok, lookahead} <- lookahead(rt["lookahead"]),
             {:ok, concentration} <- concentration(rt["dirichlet_prior_concentration"]),
             :ok <- obs_vector(rt["precision_vector"], "precision_vector"),
             {:ok, d_prior} <- d_prior(rt["d_prior"]),
             {:ok, beta} <- positive_number(rt["softmax_beta"], "softmax_beta"),
             {:ok, decay} <- decay(rt["dirichlet_decay"]),
             {:ok, cue_rel} <- cue_reliability(rt["cue_reliability"]) do
          opts = [horizon: horizon, policy_depth: policy_depth, preference_strength: pref]

          # Issue #155 / #158: the prior on the first state and the policy
          # softmax's inverse temperature are runtime knobs a recipe may declare.
          # `RecipeSpec` turns them into canvas blocks (prior_vector / plan).
          opts = if d_prior == :uniform, do: Keyword.put(opts, :d_prior, :uniform), else: opts
          opts = if beta, do: Keyword.put(opts, :softmax_beta, beta), else: opts
          opts = if decay, do: Keyword.put(opts, :dirichlet_decay, decay), else: opts
          opts = if cue_rel, do: Keyword.put(opts, :cue_reliability, cue_rel), else: opts

          opts = if lookahead, do: Keyword.put(opts, :lookahead, lookahead), else: opts

          opts =
            if concentration,
              do: Keyword.put(opts, :dirichlet_prior_concentration, concentration),
              else: opts

          # Optional bundle-builder knobs (G6).
          opts =
            case c_override do
              list when is_list(list) -> Keyword.put(opts, :c_preference_override, list)
              _ -> opts
            end

          opts =
            case rt["precision_vector"] do
              list when is_list(list) -> Keyword.put(opts, :precision_vector, list)
              _ -> opts
            end

          opts =
            case rt["learning_enabled"] do
              true -> Keyword.put(opts, :learning_enabled, true)
              _ -> opts
            end

          {:ok, %{world: world, opts: opts}}
        end
    end
  end

  defp fetch_world(name) when is_binary(name) do
    case Enum.find(WorldPlane.Worlds.all(), &(Atom.to_string(&1.id) == name)) do
      %{id: id} -> {:ok, id}
      nil -> {:error, "unknown world: #{inspect(name)}"}
    end
  end

  defp fetch_world(other), do: {:error, "world must be a string, got #{inspect(other)}"}

  defp d_prior(nil), do: {:ok, :start_tile}
  defp d_prior("start_tile"), do: {:ok, :start_tile}
  defp d_prior("uniform"), do: {:ok, :uniform}

  defp d_prior(bad),
    do: {:error, ~s(d_prior must be "start_tile" or "uniform", got #{inspect(bad)})}

  defp cue_reliability(nil), do: {:ok, nil}
  defp cue_reliability(r) when is_number(r) and r > 0.2 and r < 1, do: {:ok, r * 1.0}

  defp cue_reliability(bad),
    do: {:error, "cue_reliability must be in (0.2, 1), got #{inspect(bad)}"}

  # Steps beyond the plan that the planner values (`BundleBuilder`'s `:lookahead`).
  defp lookahead(nil), do: {:ok, nil}
  defp lookahead(n) when is_integer(n) and n in 0..200, do: {:ok, n}
  defp lookahead(bad), do: {:error, "lookahead must be an integer in 0..200, got #{inspect(bad)}"}

  # Pseudo-count weight of the model the learners start from (the learner block's range).
  defp concentration(nil), do: {:ok, nil}
  defp concentration(c) when is_number(c) and c >= 0.01 and c <= 100, do: {:ok, c * 1.0}

  defp concentration(bad),
    do: {:error, "dirichlet_prior_concentration must be in 0.01..100, got #{inspect(bad)}"}

  # A readable way to write a whole C: a list of `{"logit": x, ...}` entries, each adding its
  # logit to every observation that fits its conditions (`walls`: exactly these sides are
  # walls; `goal`, `wall_hit`: true or false). It replaces the default goal and wall-hit
  # preferences, like `c_preference_override`, which lists one number per observation code.
  @sides [{"north", 1}, {"east", 2}, {"south", 4}, {"west", 8}]

  defp preferences(nil, override), do: {:ok, override}

  defp preferences(_, override) when override != nil,
    do: {:error, "give preferences or c_preference_override, not both"}

  defp preferences([_ | _] = entries, nil) do
    case Enum.find_value(entries, &preference_error/1) do
      nil ->
        {:ok,
         for o <- 0..(AgentPlane.ObsAdapter.n_obs() - 1) do
           entries |> Enum.filter(&fits?(&1, div(o, 10))) |> Enum.map(& &1["logit"]) |> sum()
         end}

      why ->
        {:error, "preferences: #{why}"}
    end
  end

  defp preferences(bad, nil),
    do: {:error, "preferences must be a non-empty list, got #{inspect(bad)}"}

  defp sum(logits), do: Enum.reduce(logits, 0.0, &(&1 + &2))

  defp preference_error(%{"logit" => l} = e) when is_number(l) do
    sides = Enum.map(@sides, &elem(&1, 0))

    cond do
      extra = Enum.find(Map.keys(e), &(&1 not in ["logit", "walls", "goal", "wall_hit"])) ->
        "unknown key #{inspect(extra)}"

      not (is_list(Map.get(e, "walls", [])) and Map.get(e, "walls", []) -- sides == []) ->
        "walls must list sides out of #{Enum.join(sides, ", ")}"

      bad = Enum.find(["goal", "wall_hit"], &(not is_boolean(Map.get(e, &1, true)))) ->
        "#{bad} must be true or false"

      true ->
        nil
    end
  end

  defp preference_error(bad), do: "each entry needs a numeric logit, got #{inspect(bad)}"

  # `base` is `wall_sig * 4 + goal * 2 + hit` (`AgentPlane.ObsAdapter`).
  defp fits?(entry, base) do
    walls? =
      case entry["walls"] do
        nil -> true
        walls -> Enum.sum(for({side, bit} <- @sides, side in walls, do: bit)) == div(base, 4)
      end

    walls? and entry["goal"] in [nil, rem(div(base, 2), 2) == 1] and
      entry["wall_hit"] in [nil, rem(base, 2) == 1]
  end

  # Dirichlet forgetting factor gamma in (0, 1] (issue #158).
  defp decay(nil), do: {:ok, nil}
  defp decay(g) when is_number(g) and g > 0 and g <= 1, do: {:ok, g * 1.0}
  defp decay(bad), do: {:error, "dirichlet_decay must be in (0, 1], got #{inspect(bad)}"}

  defp positive_number(nil, _), do: {:ok, nil}
  defp positive_number(n, _) when is_number(n) and n > 0, do: {:ok, n * 1.0}

  defp positive_number(bad, name),
    do: {:error, "#{name} must be a positive number, got #{inspect(bad)}"}

  # Issue #234: one number per observation code, checked before it reaches the
  # bundle builder (which raises) or the maths (which crashes).
  defp obs_vector(nil, _), do: :ok

  defp obs_vector(list, name) when is_list(list) do
    n = AgentPlane.ObsAdapter.n_obs()

    if length(list) == n and Enum.all?(list, &is_number/1),
      do: :ok,
      else: {:error, "#{name} must be a list of #{n} numbers"}
  end

  defp obs_vector(_, name), do: {:error, "#{name} must be a list of numbers"}

  defp pos_int(nil, default, _), do: {:ok, default}
  defp pos_int(n, _, _) when is_integer(n) and n >= 1, do: {:ok, n}
  defp pos_int(f, _, _) when is_float(f) and f >= 1.0 and f == trunc(f), do: {:ok, trunc(f)}

  defp pos_int(bad, _, name),
    do: {:error, "#{name} must be a positive integer, got #{inspect(bad)}"}

  defp number(nil, default, _), do: {:ok, default}
  defp number(n, _, _) when is_number(n), do: {:ok, n * 1.0}
  defp number(bad, _, name), do: {:error, "#{name} must be a number, got #{inspect(bad)}"}

  # -- internals ------------------------------------------------------------

  # Issue #49: list/get/by_tag used to re-read and decode every recipe file on
  # every call. Cache the decoded recipes in :persistent_term, keyed by the
  # files' mtimes/sizes so an edit (or add/remove) invalidates it. Re-checking
  # the stamp stats every file (slow on Windows), so it is done at most once per
  # `@recheck_ms`: edits show up within a second, repeated calls cost nothing.
  @recheck_ms 1_000

  defp cached_all do
    dir = cookbook_dir()
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get({__MODULE__, :cache}, nil) do
      {^dir, _stamp, recipes, checked} when now - checked < @recheck_ms ->
        recipes

      {^dir, stamp, recipes, _checked} ->
        fresh = stamp(dir)

        if fresh == stamp do
          :persistent_term.put({__MODULE__, :cache}, {dir, stamp, recipes, now})
          recipes
        else
          reload(dir, fresh, now)
        end

      _ ->
        reload(dir, stamp(dir), now)
    end
  end

  defp reload(dir, stamp, now) do
    recipes = load_all()
    :persistent_term.put({__MODULE__, :cache}, {dir, stamp, recipes, now})
    recipes
  end

  defp stamp(dir) do
    if File.dir?(dir) do
      for f <- File.ls!(dir), String.ends_with?(f, ".json"), not String.starts_with?(f, "_") do
        case File.stat(Path.join(dir, f), time: :posix) do
          {:ok, %{mtime: m, size: s}} -> {f, m, s}
          _ -> {f, 0, 0}
        end
      end
      |> Enum.sort()
    else
      []
    end
  end

  defp load_all do
    dir = cookbook_dir()

    if File.dir?(dir) do
      dir
      |> File.ls!()
      |> Enum.filter(&String.ends_with?(&1, ".json"))
      |> Enum.reject(&String.starts_with?(&1, "_"))
      |> Enum.map(&Path.join(dir, &1))
      |> Enum.flat_map(&load_one/1)
    else
      []
    end
  end

  defp load_one(path) do
    with {:ok, body} <- File.read(path),
         {:ok, data} <- Jason.decode(body) do
      case minimal_check(data) do
        :ok ->
          [data]

        {:error, reason} ->
          Logger.warning("[cookbook.loader] skipping #{Path.basename(path)}: #{reason}")

          []
      end
    else
      {:error, reason} ->
        Logger.warning(
          "[cookbook.loader] skipping #{Path.basename(path)}: parse error #{inspect(reason)}"
        )

        []
    end
  end

  # Runtime check is lighter than mix cookbook.validate: slug + level + runtime
  # block, and that everything the pages print is printable.  The heavy check is
  # a build-time gate, not a boot-time one.
  defp minimal_check(%{"slug" => s, "level" => l, "runtime" => rt} = recipe)
       when is_binary(s) and is_integer(l) and is_map(rt) do
    case display_errors(recipe) do
      [] -> :ok
      [first | _] -> {:error, first}
    end
  end

  defp minimal_check(_), do: {:error, "missing slug / level / runtime"}

  @doc """
  Problems with the fields the cookbook pages render (issue #221): a map where a
  string belongs used to pass the validator and crash the page. Shared by the
  loader (skips the recipe) and `mix cookbook.validate` (fails the build).
  """
  @spec display_errors(map()) :: [String.t()]
  def display_errors(r) do
    text? = &is_binary/1
    number_or_text? = &(is_binary(&1) or is_number(&1))
    texts? = fn v -> is_list(v) and Enum.all?(v, &is_binary/1) end
    text_map? = fn v -> is_map(v) and Enum.all?(Map.values(v), &is_binary/1) end

    checks = [
      {["title"], text?, "a string"},
      {["tier_label"], text?, "a string"},
      {["minutes"], number_or_text?, "a number"},
      {["tags"], texts?, "a list of strings"},
      {["credits"], texts?, "a list of strings"},
      {["equation_refs"], texts?, "a list of strings"},
      {["figure_refs"], texts?, "a list of strings"},
      {["session_refs"], texts?, "a list of strings"},
      {["labs"], texts?, "a list of strings"},
      {["audiences"], text_map?, "a map of strings"},
      {["orchestrate"], text_map?, "a map of strings"},
      {["math", "latex"], text?, "a string"},
      {["math", "symbols"], text_map?, "a map of strings"},
      {["runtime", "expected_outcome"], text?, "a string"},
      {["runtime", "agent_module"], text?, "a string"},
      {["runtime", "bundle"], text?, "a string"},
      {["runtime", "world"], text?, "a string"},
      {["runtime", "horizon"], &is_number/1, "a number"},
      {["runtime", "policy_depth"], &is_number/1, "a number"},
      # The page prints it too (issue #272); the runtime takes an integer (`lookahead/1`).
      {["runtime", "lookahead"], &is_integer/1, "an integer"},
      {["runtime", "preference_strength"], &is_number/1, "a number"},
      {["runtime", "actions_used"], texts?, "a list of strings"},
      {["runtime", "skills_used"], texts?, "a list of strings"}
    ]

    for {path, ok?, wanted} <- checks,
        {:ok, value} <- [fetch_path(r, path)],
        not ok?.(value),
        do: "#{Enum.join(path, ".")} must be #{wanted}"
  end

  # Missing keys are the validator's business; an explicit null is a bad value.
  defp fetch_path(map, [key]) when is_map(map), do: Map.fetch(map, key)

  defp fetch_path(map, [key | rest]) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, %{} = inner} -> fetch_path(inner, rest)
      {:ok, other} -> {:ok, {:not_a_map, other}}
      :error -> :error
    end
  end

  # Phrases that described behaviour the runtime does NOT implement. A recipe
  # that brings one back fails `mix cookbook.validate`; to teach the feature,
  # implement it first.
  #
  # A function, not a module attribute: Elixir 1.18 on OTP 28 cannot inject a compiled
  # regex held in an attribute into a function body, so the module did not compile there
  # (issue #78).
  defp unsupported_claims do
    [
      # Any mention, unless the text says "not forward-backward": listing whole phrases
      # let "using the bundle's forward-backward sweep" through.
      {~r/(?<!not )forward[- ]?backward|smoothing effect|retrospectively sharpen/i,
       "perception is a filter; there is no backward message (issue #156)"},
      {~r/recursive lookahead|best next-step policy given|conditioned on the imagined obs|commit in \{|execute k actions before replanning|min_\{pi_\{t\+1\}\}/i,
       "SophisticatedPlan is deep policy enumeration with an optional beam: no recursion over imagined observations, no commit-k (issue #157)"},
      {~r/C = softmax\(logits\)|bundle\.c = softmax\(/i,
       "the stored C is log softmax(logits) (issue #158)"},
      {~r/epistemic \(info-gain\) and pragmatic \(preference\) columns/i,
       "the engine reports risk and ambiguity columns; ambiguity is not information gain (issue #158)"},
      {~r/prune policies with q\(pi\) < 1e-3|Skip expansion when q\(pi\)/i,
       "the beam ranks prefixes by expected free energy, not by policy probability (issue #157)"},
      {~r/prefixes (by|with the lowest) (single-step )?ambiguity|ranks prefixes by ambiguity/i,
       "the beam ranks prefixes by expected free energy, not by ambiguity (issue #316)"},
      # The old softmax-temperature recipe: q(pi) = sigma_beta(-G) = exp(-beta G) / Z,
      # in LaTeX or plain text. Saying it reduces to exp(-beta gamma G) on the default
      # path, with the reason, is not matched.
      {~r/\\sigma_\\beta\s*\(\s*-\s*G\b|exp\(\s*-\s*\\?beta\s*(\\,)?\s*G\b/,
       "the policy posterior is sigma((ln E - F - gamma G) / T); F is in it and only cancels when it is equal across policies (issue #158)"}
    ]
  end

  @doc """
  Problems with what a recipe's teaching text *claims* the runtime does (issues
  #156-#158): each entry names a feature the code does not implement. Shared by
  `mix cookbook.validate` and the regression tests.
  """
  @spec claim_errors(map()) :: [String.t()]
  def claim_errors(recipe) do
    text = recipe |> collect_strings() |> Enum.join("\n")
    for {re, why} <- unsupported_claims(), Regex.match?(re, text), do: why
  end

  defp collect_strings(v) when is_binary(v), do: [v]

  defp collect_strings(v) when is_map(v),
    do: v |> Map.values() |> Enum.flat_map(&collect_strings/1)

  defp collect_strings(v) when is_list(v), do: Enum.flat_map(v, &collect_strings/1)
  defp collect_strings(_), do: []

  defp cookbook_dir do
    Path.join([:code.priv_dir(:workbench_web) |> to_string(), "cookbook"])
  end
end
