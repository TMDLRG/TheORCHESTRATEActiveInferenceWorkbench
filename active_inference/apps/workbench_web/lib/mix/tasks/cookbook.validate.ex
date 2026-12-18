defmodule Mix.Tasks.Cookbook.Validate do
  @moduledoc """
  Validate every recipe under
  `apps/workbench_web/priv/cookbook/*.json` against the schema and the live
  runtime.

  A recipe **cannot ship** unless:

    * required keys are present (see `priv/cookbook/_schema.yaml` for the
      authoritative reference — recipes themselves are JSON to match the
      suite's state-file convention and avoid a new YAML dependency);
    * every `runtime.actions_used` atom resolves to a module under
      `AgentPlane.Actions.*`;
    * every `runtime.skills_used` atom resolves to a module under
      `AgentPlane.Skills.*`;
    * `runtime.world` is a registered maze (`WorldPlane.Worlds`) OR a
      registered continuous world (`WorldPlane.ContinuousWorlds`);
    * `runtime.bundle` says what the run builds for that world
      (`expected_bundle/1`).

  Run with:

      mix cookbook.validate
  """

  use Mix.Task

  alias WorkbenchWeb.Cookbook.{Loader, RecipeSpec, Refs}
  alias WorkbenchWeb.SpecCompiler

  @shortdoc "Validate cookbook JSON recipes against schema + runtime"

  @required_keys ~w(slug title level tier_label minutes tags runtime runnable math audiences orchestrate credits)a
  @required_audiences ~w(kid real equation derivation)a
  @required_runtime_keys ~w(agent_module bundle world actions_used skills_used horizon policy_depth preference_strength expected_outcome)a
  @required_orchestrate ~w(objective role context)a

  @impl true
  def run(_args) do
    Mix.Task.run("app.start")
    dir = cookbook_dir()

    files =
      dir
      |> File.ls!()
      |> Enum.filter(&String.ends_with?(&1, ".json"))
      |> Enum.reject(&String.starts_with?(&1, "_"))
      |> Enum.sort()
      |> Enum.map(&Path.join(dir, &1))

    {ok, errors} =
      Enum.reduce(files, {0, []}, fn path, {ok, errs} ->
        case validate_file(path) do
          :ok -> {ok + 1, errs}
          {:error, msgs} -> {ok, errs ++ Enum.map(msgs, &{path, &1})}
        end
      end)

    if errors == [] do
      Mix.shell().info("[cookbook.validate] #{ok} recipes, 0 errors")
      :ok
    else
      for {path, msg} <- errors do
        Mix.shell().error("  #{Path.basename(path)}: #{msg}")
      end

      Mix.shell().error(
        "[cookbook.validate] #{ok} passed, #{length(errors)} error#{if length(errors) == 1, do: "", else: "s"}"
      )

      exit({:shutdown, 1})
    end
  end

  @doc "Validate a single recipe file.  Returns `:ok` or `{:error, [messages]}`."
  @spec validate_file(Path.t()) :: :ok | {:error, [String.t()]}
  def validate_file(path) do
    with {:ok, body} <- File.read(path),
         {:ok, data} <- Jason.decode(body) do
      validate_recipe(data)
    else
      {:error, reason} -> {:error, ["parse error: #{inspect(reason)}"]}
    end
  end

  @doc false
  def validate_recipe(data) when is_map(data) do
    errs =
      []
      |> check_required_keys(data)
      |> check_audiences(data)
      |> check_runtime_keys(data)
      |> check_orchestrate(data)
      |> check_level(data)
      |> check_tags(data)
      |> check_runtime_modules(data)
      |> check_world(data)
      |> check_credits(data)
      |> check_types(data)
      |> check_display(data)
      |> check_refs(data)
      |> check_dry_run(data)

    case errs do
      [] -> :ok
      _ -> {:error, Enum.reverse(errs)}
    end
  end

  def validate_recipe(_), do: {:error, ["top-level must be a map"]}

  # --- per-check helpers ---------------------------------------------------

  defp check_required_keys(errs, data) do
    Enum.reduce(@required_keys, errs, fn key, acc ->
      if Map.has_key?(data, to_string(key)), do: acc, else: ["missing required key: #{key}" | acc]
    end)
  end

  defp check_audiences(errs, %{"audiences" => aud}) when is_map(aud) do
    Enum.reduce(@required_audiences, errs, fn tier, acc ->
      v = Map.get(aud, to_string(tier))

      cond do
        is_nil(v) -> ["audiences.#{tier} missing" | acc]
        not is_binary(v) -> ["audiences.#{tier} must be string" | acc]
        String.trim(v) == "" -> ["audiences.#{tier} must be non-empty" | acc]
        true -> acc
      end
    end)
  end

  defp check_audiences(errs, _), do: ["audiences block missing or not a map" | errs]

  defp check_runtime_keys(errs, %{"runtime" => rt}) when is_map(rt) do
    Enum.reduce(@required_runtime_keys, errs, fn key, acc ->
      if Map.has_key?(rt, to_string(key)), do: acc, else: ["runtime.#{key} missing" | acc]
    end)
  end

  defp check_runtime_keys(errs, _), do: ["runtime block missing or not a map" | errs]

  defp check_orchestrate(errs, %{"orchestrate" => orc}) when is_map(orc) do
    Enum.reduce(@required_orchestrate, errs, fn key, acc ->
      if Map.has_key?(orc, to_string(key)), do: acc, else: ["orchestrate.#{key} missing" | acc]
    end)
  end

  defp check_orchestrate(errs, _), do: ["orchestrate block missing or not a map" | errs]

  defp check_level(errs, %{"level" => l}) when is_integer(l) and l >= 1 and l <= 5, do: errs
  defp check_level(errs, %{"level" => l}), do: ["level must be 1..5, got #{inspect(l)}" | errs]
  defp check_level(errs, _), do: errs

  defp check_tags(errs, %{"tags" => t}) when is_list(t) and length(t) >= 1, do: errs
  defp check_tags(errs, %{"tags" => _}), do: ["tags must be a non-empty list" | errs]
  defp check_tags(errs, _), do: errs

  defp check_credits(errs, %{"credits" => c}) when is_list(c) and length(c) >= 1, do: errs
  defp check_credits(errs, %{"credits" => _}), do: ["credits must be a non-empty list" | errs]
  defp check_credits(errs, _), do: errs

  defp check_runtime_modules(errs, %{"runtime" => rt}) when is_map(rt) do
    errs
    |> check_module_list(rt["actions_used"], "AgentPlane.Actions", "runtime.actions_used")
    |> check_module_list(rt["skills_used"], "AgentPlane.Skills", "runtime.skills_used")
  end

  defp check_runtime_modules(errs, _), do: errs

  defp check_module_list(errs, nil, _prefix, label),
    do: ["#{label} missing" | errs]

  defp check_module_list(errs, list, prefix, label) when is_list(list) do
    Enum.reduce(list, errs, fn entry, acc ->
      atom = entry |> to_string() |> String.trim_leading(":")
      candidates = atom_to_module_candidates(atom) |> Enum.map(&(prefix <> "." <> &1))

      found? =
        Enum.any?(candidates, fn name ->
          case safe_module(name) do
            nil -> false
            mod -> Code.ensure_loaded?(mod)
          end
        end)

      if found? do
        acc
      else
        ["#{label}: no module for #{inspect(atom)} (tried #{Enum.join(candidates, ", ")})" | acc]
      end
    end)
  end

  defp check_module_list(errs, _, _, label), do: ["#{label} must be a list" | errs]

  # Generate a small set of candidate module-name spellings for a kebab/snake atom.
  # Handles common acronyms (KL, EFE, VFE) by uppercasing segments that are
  # obvious abbreviations.
  defp atom_to_module_candidates(str) do
    parts = String.split(str, ~r/[_\s-]+/)
    capitalised = Enum.map(parts, &String.capitalize/1) |> Enum.join()

    uppercase_short =
      parts
      |> Enum.map(fn p ->
        cond do
          String.length(p) <= 3 -> String.upcase(p)
          true -> String.capitalize(p)
        end
      end)
      |> Enum.join()

    [capitalised, uppercase_short] |> Enum.uniq()
  end

  defp safe_module(name) do
    try do
      String.to_existing_atom("Elixir." <> name)
    rescue
      ArgumentError -> nil
    end
  end

  defp check_world(errs, %{"runtime" => %{"world" => w}}) when is_binary(w) do
    # Force-load both world modules so their world-id atoms are registered
    # before we try `String.to_existing_atom/1`.
    Code.ensure_loaded?(WorldPlane.Worlds)
    continuous = safe_module("WorldPlane.ContinuousWorlds")
    if continuous, do: Code.ensure_loaded?(continuous)

    if continuous do
      # Pre-touch each registered id so the atom table holds them.
      Enum.each(apply(continuous, :all, []), fn world -> _ = world.id end)
    end

    Enum.each(WorldPlane.Worlds.all(), fn world -> _ = world.id end)

    atom =
      try do
        String.to_existing_atom(w)
      rescue
        ArgumentError -> nil
      end

    cond do
      is_nil(atom) ->
        ["runtime.world atom #{inspect(w)} not known (no matching world registered)" | errs]

      WorldPlane.Worlds.fetch(atom) != nil ->
        errs

      continuous && apply(continuous, :fetch, [atom]) != nil ->
        errs

      true ->
        ["runtime.world #{inspect(w)} not registered in Worlds or ContinuousWorlds" | errs]
    end
  end

  defp check_world(errs, _), do: errs

  # Issue #49: key *presence* is not enough; a recipe whose horizon is "banana"
  # or whose `runnable` is an unrelated object used to validate green.
  defp check_types(errs, data) do
    rt = Map.get(data, "runtime")

    errs
    |> check_pos_int(rt, "horizon")
    |> check_pos_int(rt, "policy_depth")
    |> check_number(rt, "preference_strength")
    |> check_string(rt, "bundle")
    |> check_bundle(rt)
    |> check_runnable(data)
    |> check_math(data)
    |> check_pc_prior(rt)
    |> check_claims(data)
  end

  # Issue #59: PredictiveCodingPass infers mu_2 unless `prior: true` holds it fixed, and
  # the two modes have different fixed points. A recipe that runs it must say which.
  defp check_pc_prior(errs, %{"actions_used" => actions} = rt) when is_list(actions) do
    if "predictive_coding_pass" in actions do
      case Map.fetch(rt, "pc_prior") do
        {:ok, b} when is_boolean(b) -> errs
        {:ok, bad} -> ["runtime.pc_prior must be true or false, got #{inspect(bad)}" | errs]
        :error -> ["runtime.pc_prior missing (required with predictive_coding_pass)" | errs]
      end
    else
      errs
    end
  end

  defp check_pc_prior(errs, _), do: errs

  # Issue #37/#155-#158: teaching text that describes behaviour the runtime does
  # not have (smoothing, recursive search, commit-k, decay, ...) fails the build.
  defp check_claims(errs, data),
    do: Enum.map(Loader.claim_errors(data), &"unsupported claim: #{&1}") ++ errs

  defp check_pos_int(errs, %{} = rt, key) do
    case Map.fetch(rt, key) do
      {:ok, n} when is_integer(n) and n >= 1 -> errs
      {:ok, bad} -> ["runtime.#{key} must be a positive integer, got #{inspect(bad)}" | errs]
      :error -> errs
    end
  end

  defp check_pos_int(errs, _, _), do: errs

  defp check_number(errs, %{} = rt, key) do
    case Map.fetch(rt, key) do
      {:ok, n} when is_number(n) and n >= 0 -> errs
      {:ok, bad} -> ["runtime.#{key} must be a number >= 0, got #{inspect(bad)}" | errs]
      :error -> errs
    end
  end

  defp check_number(errs, _, _), do: errs

  defp check_string(errs, %{} = rt, key) do
    case Map.fetch(rt, key) do
      {:ok, s} when is_binary(s) and s != "" -> errs
      {:ok, bad} -> ["runtime.#{key} must be a non-empty string, got #{inspect(bad)}" | errs]
      :error -> errs
    end
  end

  defp check_string(errs, _, _), do: errs

  # Issue #49: no code builds anything from `runtime.bundle` (a run compiles the
  # recipe's runtime values through SpecCompiler, which calls BundleBuilder.for_maze
  # on the recipe's maze), so any string validated, "NONSENSE_NOT_A_BUNDLE_OR_CALL"
  # included, and the continuous recipes named a maze bundle. It must now say what
  # the run builds for the recipe's world.
  defp check_bundle(errs, %{"bundle" => bundle, "world" => world})
       when is_binary(bundle) and is_binary(world) do
    case expected_bundle(world) do
      # An unknown world is check_world's error.
      nil ->
        errs

      ^bundle ->
        errs

      want ->
        [
          "runtime.bundle #{inspect(bundle)} does not match world #{inspect(world)}: " <>
            "expected #{inspect(want)}"
          | errs
        ]
    end
  end

  defp check_bundle(errs, _), do: errs

  @doc """
  The `runtime.bundle` a recipe on `world` must declare: `"BundleBuilder.for_maze(<world>)"`
  for a maze (SpecCompiler builds exactly that from the recipe's runtime values) and
  `"none"` for a continuous world (`ContinuousStep` runs the generalized filter on the
  world's samples; no bundle is built). `nil` for an unknown world.
  """
  @spec expected_bundle(String.t()) :: String.t() | nil
  def expected_bundle(world) when is_binary(world) do
    continuous = safe_module("WorldPlane.ContinuousWorlds")
    known? = fn worlds -> Enum.any?(worlds, &(Atom.to_string(&1.id) == world)) end

    cond do
      known?.(WorldPlane.Worlds.all()) -> "BundleBuilder.for_maze(#{world})"
      continuous && known?.(apply(continuous, :all, [])) -> "none"
      true -> nil
    end
  end

  defp check_runnable(errs, %{"runnable" => %{"builder_url" => b, "labs_url" => l}})
       when is_binary(b) and is_binary(l),
       do: errs

  defp check_runnable(errs, %{"runnable" => _}),
    do: ["runnable must be a map with string builder_url and labs_url" | errs]

  defp check_runnable(errs, _), do: errs

  defp check_math(errs, %{"math" => %{"latex" => l}}) when is_binary(l) and l != "", do: errs

  defp check_math(errs, %{"math" => _}),
    do: ["math must be a map with a non-empty latex string" | errs]

  defp check_math(errs, _), do: errs

  # Issue #221: everything the pages print must be printable.
  defp check_display(errs, data), do: Loader.display_errors(data) ++ errs

  # Issue #38: sessions and labs must exist. (An equation outside the registry is
  # allowed -- the page names it without a link.)
  defp check_refs(errs, data) do
    refs = Refs.for_recipe(data)

    for(%{path: nil, label: l} <- refs.sessions ++ refs.labs, do: "#{l} does not exist") ++ errs
  end

  # Dry-run: compile the recipe exactly the way its Run buttons do (issue #37).
  # Recipes about actions outside the episode loop have no run to check.
  defp check_dry_run(errs, %{"slug" => slug, "runtime" => %{}} = data) when is_binary(slug) do
    with :ok <- dry_runnable(data),
         {:ok, %{spec: spec, world: world}} <- RecipeSpec.from_recipe(data),
         {:ok, _bundle, _opts} <- SpecCompiler.compile(spec, WorldPlane.Worlds.fetch(world)) do
      errs
    else
      :skip -> errs
      {:error, reason} when is_binary(reason) -> ["dry-run bundle build failed: #{reason}" | errs]
      {:error, reason} -> ["dry-run bundle build failed: #{inspect(reason)}" | errs]
    end
  end

  defp check_dry_run(errs, _), do: errs

  defp dry_runnable(%{"runtime" => %{"actions_used" => actions}}) when is_list(actions) do
    if Enum.any?(actions, &(&1 in ["predictive_coding_pass", "continuous_step"])),
      do: :skip,
      else: :ok
  end

  defp dry_runnable(_), do: :skip

  defp cookbook_dir do
    Path.join([
      :code.priv_dir(:workbench_web) |> to_string(),
      "cookbook"
    ])
  end
end
