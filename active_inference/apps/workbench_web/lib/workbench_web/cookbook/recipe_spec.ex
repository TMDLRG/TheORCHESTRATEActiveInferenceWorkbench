defmodule WorkbenchWeb.Cookbook.RecipeSpec do
  @moduledoc """
  Turns a cookbook recipe into the `WorldModels.Spec` its Run buttons use.

  Every run path used to map a recipe to one of five seeded examples and ignore
  the horizon, depth, preference and actions printed on the card (issue #37).
  The spec built here carries exactly those, so Builder, Labs and Studio all run
  what the recipe declares:

    * `horizon`, `policy_depth`, `preference_strength` (and the optional
      `preferences`, `c_preference_override`, `precision_vector`, `learning_enabled`) become
      `bundle_params`; `lookahead` goes to the planner block;
    * `actions_used` becomes the topology: the planner block, and only the
      learner blocks the recipe names. A recipe without a planner is
      perception-only.

  Some recipes demonstrate an action that is not part of the
  Perceive/Plan/Act episode loop (predictive-coding passes, continuous-time
  steps). Those are not runnable here, and `build/1` says why.
  """

  alias WorldModels.{AgentRegistry, Archetypes, Spec}
  alias WorldModels.Spec.BlockSchema
  alias WorkbenchWeb.Cookbook.Loader

  @loop_actions ~w(perceive plan sophisticated_plan act step dirichlet_update_a dirichlet_update_b)

  # Same pruning as the seeded L3 example: exhaustive search is |A|^horizon.
  @beam %{"tree_policy" => "beam", "beam_width" => 8, "discount" => 0.95}

  @doc "The id of a recipe's spec."
  @spec id(String.t()) :: String.t()
  def id(slug), do: "recipe-" <> slug

  @doc "The slug behind a recipe spec id, or nil for any other spec."
  @spec slug(term()) :: String.t() | nil
  def slug("recipe-" <> slug), do: slug
  def slug(_), do: nil

  @doc """
  Build the spec and world for `slug`. `{:error, message}` for an unknown recipe,
  one that cannot run in an episode, or bad runtime values.
  """
  @spec build(term()) :: {:ok, %{spec: Spec.t(), world: atom()}} | {:error, String.t()}
  def build(slug) when is_binary(slug) do
    case Loader.get(slug) do
      nil -> {:error, "unknown recipe: #{slug}"}
      recipe -> from_recipe(recipe)
    end
  end

  def build(_), do: {:error, "unknown recipe"}

  @doc "`build/1` for an already loaded (or not yet shipped) recipe map."
  @spec from_recipe(map()) :: {:ok, %{spec: Spec.t(), world: atom()}} | {:error, String.t()}
  def from_recipe(%{"slug" => slug} = recipe) do
    actions = List.wrap(get_in(recipe, ["runtime", "actions_used"]))

    with :ok <- in_loop(actions),
         {:ok, %{world: world, opts: opts}} <- Loader.runtime_opts(recipe) do
      archetype = Archetypes.fetch(archetype_id(actions))

      spec =
        Spec.new(%{
          id: id(slug),
          archetype_id: archetype.id,
          family_id: archetype.family_id,
          primary_equation_ids: archetype.primary_equation_ids,
          # `d_prior` (issue #155) is a bundle parameter: the default D is a point
          # mass no observation can move, so a recipe about belief updating from
          # a uniform prior says so. `softmax_beta` becomes the Plan block's
          # temperature in `topology/3` (and is not a bundle parameter).
          bundle_params:
            opts
            |> Keyword.drop([:softmax_beta, :dirichlet_decay, :dirichlet_prior_concentration])
            |> Map.new(),
          blanket: blanket(),
          topology: topology(archetype, actions, opts),
          created_by: "/cookbook/#{slug}"
        })

      {:ok, %{spec: spec, world: world}}
    end
  end

  @doc """
  `build/1` and store the spec, so it can be opened by id. The stored copy is
  rewritten only when the recipe changed.
  """
  @spec register(term()) :: {:ok, %{spec: Spec.t(), world: atom()}} | {:error, String.t()}
  def register(slug) do
    with {:ok, %{spec: %Spec{id: id, hash: hash} = spec} = built} <- build(slug) do
      case AgentRegistry.fetch_spec(id) do
        {:ok, %Spec{hash: ^hash}} ->
          {:ok, built}

        _ ->
          case AgentRegistry.register_spec(spec) do
            {:ok, stored} -> {:ok, %{built | spec: stored}}
            {:error, reason} -> {:error, "could not store the recipe spec: #{inspect(reason)}"}
          end
      end
    end
  end

  @doc "`:ok`, or `{:error, why}` when the recipe has no runnable episode."
  @spec runnable(map()) :: :ok | {:error, String.t()}
  def runnable(recipe) do
    with {:ok, _} <- from_recipe(recipe), do: :ok
  end

  defp in_loop(actions) do
    case actions -- @loop_actions do
      [] ->
        if "perceive" in actions, do: :ok, else: {:error, "the recipe does not perceive"}

      other ->
        {:error,
         "#{Enum.join(other, ", ")} is not part of the Perceive / Plan / Act episode loop, " <>
           "so there is no maze run for this recipe. Read it as a worked example."}
    end
  end

  defp archetype_id(actions) do
    cond do
      learners(actions) != [] -> "dirichlet_pomdp"
      planner(actions) -> "pomdp_maze"
      true -> "hmm"
    end
  end

  # A recipe comparing both planners runs the one it introduces.
  defp planner(actions) do
    cond do
      "sophisticated_plan" in actions -> "sophisticated_planner"
      "plan" in actions -> "plan"
      true -> nil
    end
  end

  defp learners(actions) do
    for {action, block} <- [
          {"dirichlet_update_a", "dirichlet_a_learner"},
          {"dirichlet_update_b", "dirichlet_b_learner"}
        ],
        action in actions,
        do: block
  end

  defp topology(archetype, actions, opts) do
    seed = Archetypes.seed_topology(archetype)
    keep = ["bundle", "perceive", "plan", "act"] ++ learners(actions)
    beta = opts[:softmax_beta]
    lookahead = opts[:lookahead] || 0

    learning =
      for {key, param} <- [
            dirichlet_decay: "decay",
            dirichlet_prior_concentration: "prior_concentration"
          ],
          value = opts[key],
          into: %{},
          do: {param, value}

    nodes =
      for n <- seed.nodes, n.type in keep do
        case {n.type, planner(actions)} do
          {"bundle", _} ->
            params = Map.take(Map.new(opts), [:horizon, :policy_depth, :preference_strength])
            %{n | params: stringify(params)}

          {"plan", "sophisticated_planner"} ->
            %{
              n
              | type: "sophisticated_planner",
                params: Map.merge(@beam, %{"horizon" => opts[:horizon], "lookahead" => lookahead})
            }

          # beta is the inverse of the Plan block's `temperature`, by which the
          # engine divides.
          {"plan", _} ->
            params = Map.merge(BlockSchema.defaults("plan"), stringify(n.params))
            params = if beta, do: Map.put(params, "temperature", 1.0 / beta), else: params
            %{n | params: Map.put(params, "lookahead", lookahead)}

          # A recipe's forgetting factor (issue #158) and prior weight go to the learner blocks.
          {type, _} when type in ["dirichlet_a_learner", "dirichlet_b_learner"] ->
            params = Map.merge(BlockSchema.defaults(type), stringify(n.params))
            %{n | params: Map.merge(params, learning)}

          {type, _} ->
            %{n | params: Map.merge(BlockSchema.defaults(type), stringify(n.params))}
        end
      end

    ids = MapSet.new(nodes, & &1.id)

    %{
      nodes: nodes,
      edges: Enum.filter(seed.edges, &(&1.from_node in ids and &1.to_node in ids)),
      required_types: []
    }
  end

  defp stringify(m), do: Map.new(m, fn {k, v} -> {to_string(k), v} end)

  defp blanket do
    b = SharedContracts.Blanket.maze_default()
    %{observation_channels: b.observation_channels, action_vocabulary: b.action_vocabulary}
  end
end
