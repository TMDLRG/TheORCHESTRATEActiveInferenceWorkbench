defmodule WorkbenchWeb.GuideLive.ExampleCatalog do
  @moduledoc """
  Static catalogue for the five prebuilt Active Inference examples.

  The fifth, L5, has two entries, of which one is shown: the two-level agent, or the
  design that runs one level (`WorldModels.Spec.TwoLevelRelease` decides).

  Each entry is rendered both in the listing (`/guide/examples`) and the
  detail page (`/guide/examples/:slug`). The `:spec_id` field, when set,
  links to a seeded `WorldModels.Spec` — the Builder opens it read-only
  or lets the user fork and tweak.
  """

  @examples [
    %{
      slug: "l1-hello-pomdp",
      level: "L1",
      name: "Hello POMDP",
      tagline: "The core Active Inference loop on the smallest maze.",
      world: "tiny_open_goal",
      world_note:
        "3×3 maze whose goal is two steps from the start — perfect to verify the A/B/C/D → Perceive → Plan → Act pipeline end-to-end.",
      blocks: [
        "likelihood_matrix (A)",
        "transition_matrix (B)",
        "preference_vector (C)",
        "prior_vector (D)",
        "bundle_assembler",
        "perceive",
        "plan",
        "act"
      ],
      teaches:
        "The core POMDP loop: beliefs are updated from observations (eq 4.13), the policy posterior selects π from G (eq 4.14), and the action is emitted to the world.",
      equations: [
        "eq_4_5_pomdp_likelihood",
        "eq_4_6_pomdp_prior_over_states",
        "eq_4_11_vfe_linear_algebra",
        "eq_4_13_state_belief_update",
        "eq_4_14_policy_posterior"
      ],
      spec_id: "example-l1-hello-pomdp"
    },
    %{
      slug: "l2-epistemic-explorer",
      level: "L2",
      name: "Epistemic explorer",
      tagline: "Zero pragmatic preference — the agent seeks information for its own sake.",
      world: "forked_paths",
      world_note:
        "7×6 maze with two branches. The agent knows the maze but not where in it it starts (D is uniform), and C = 0, so only the epistemic term of G is left. Its first observations settle where it is; after that little is left to find out, nothing draws it to the goal, and it roams.",
      blocks: [
        "likelihood_matrix (A)",
        "transition_matrix (B)",
        "preference_vector (C = 0)",
        "prior_vector (D)",
        "bundle_assembler",
        "perceive",
        "epistemic_preference (Skill)",
        "plan",
        "act"
      ],
      teaches:
        "The EFE decomposition (eq 2.6 / 4.10). G has an epistemic term (information gain about states) and a pragmatic term (distance to C). Zero C isolates epistemic drive — a minimal demonstration that active inference is also a theory of curiosity.",
      equations: [
        "eq_2_6_expected_free_energy",
        "eq_4_10_efe_linear_algebra",
        "eq_4_14_policy_posterior"
      ],
      spec_id: "example-l2-epistemic-explorer"
    },
    %{
      slug: "l3-sophisticated-planner",
      level: "L3",
      name: "Sophisticated planner",
      tagline: "Deep-horizon policy search with a beam, tried on the deceptive dead-end.",
      world: "deceptive_dead_end",
      world_note:
        "7×6 maze engineered to trap a greedy planner: the way to the goal starts by moving away from it, and the goal is eight steps off. The shipped planner looks ten steps ahead and values what can still follow, and takes the shortest route. In the Builder, set the horizon to 5 and the look-ahead to 0 to watch it get stuck.",
      blocks: [
        "likelihood_matrix (A)",
        "transition_matrix (B)",
        "preference_vector (C)",
        "prior_vector (D)",
        "bundle_assembler",
        "perceive",
        "sophisticated_planner",
        "act"
      ],
      teaches:
        "Deep policy search: at each step, roll beliefs forward under the candidate policies that the beam keeps, score each whole policy by G plus the best expected free energy still to come after it, and execute the first action of the policy it selects. It does not branch on imagined observations.",
      equations: [
        "eq_4_13_state_belief_update",
        "eq_4_14_policy_posterior",
        "eq_4_10_efe_linear_algebra"
      ],
      spec_id: "example-l3-sophisticated-planner"
    },
    %{
      slug: "l4-dirichlet-learner",
      level: "L4",
      name: "Online Dirichlet learner",
      tagline: "The agent updates its A and B from every step while it navigates.",
      world: "corridor_turns",
      world_note:
        "5×5 maze needing planning horizon > 1. The agent starts from the maze's own A and B, held with low confidence, and what it observes moves them.",
      blocks: [
        "likelihood_matrix (A)",
        "transition_matrix (B)",
        "preference_vector (C)",
        "prior_vector (D)",
        "bundle_assembler",
        "perceive",
        "dirichlet_a_learner",
        "dirichlet_b_learner",
        "plan",
        "act"
      ],
      teaches:
        "Parameter learning via Dirichlet counts (eq 7.10). After each observation and action, the A and B pseudo-counts are updated.",
      equations: [
        "eq_7_10_dirichlet_update",
        "eq_4_13_state_belief_update",
        "eq_4_14_policy_posterior"
      ],
      spec_id: "example-l4-dirichlet-learner"
    }
  ]

  # L5 as it has been since #65: a design on the canvas, one flat agent in Labs and
  # Studio. Used while `WorldModels.Spec.TwoLevelRelease` is at `:design_only`.
  @l5_design_only %{
    slug: "l5-hierarchical-composition",
    level: "L5",
    name: "Hierarchical composition",
    tagline:
      "A two-level design drawn on the canvas; Labs and Studio run only its lower level, as one flat agent.",
    world: "hierarchical_maze",
    world_note:
      "11×11 maze. Labs and Studio run one flat agent of this spec, its lower level (planning horizon 3), not the two levels. A two-level model exists in the code (`AgentPlane.Actions.HierarchicalPlan`) but is not what runs here (`docs/decisions/l5-two-level-model.md`). `AgentPlane.Hierarchical.switch_context/2` is something else: a library call that swaps one agent's preference C between named contexts, driven by your own loop.",
    blocks: [
      "meta_agent (design-only)",
      "sub_agent (design-only; what Labs and Studio run)",
      "wire: meta.preference → sub.preference, drawn, not executed (the topology seeded in seeds/examples.ex)"
    ],
    teaches:
      "The shape of hierarchical active inference: an upper level over regions, a lower one over tiles. Agents that are deployed together with `CompositionRuntime` talk through `Jido.Signal` routed by its broker, never through raw `send/2`.",
    equations: [
      "eq_4_13_state_belief_update",
      "eq_4_14_policy_posterior"
    ],
    spec_id: "example-l5-hierarchical-composition"
  }

  # L5 as one agent with a two-level model, in the words of
  # `docs/decisions/l5-two-level-model.md`, section 6 ("What learners see"). Used while
  # `WorldModels.Spec.TwoLevelRelease` is at `:two_level`. The world note quotes the
  # experiment's figures and is built when asked for (`WorkbenchWeb.L5Result`).
  @l5_two_level %{
    slug: "l5-hierarchical-composition",
    level: "L5",
    name: "Two-level agent",
    tagline:
      "One agent, two levels of one model: the region level's prediction becomes the tile level's preference.",
    world: "hierarchical_maze",
    blocks: [
      "meta_agent (upper level)",
      "sub_agent (lower level)",
      "wire: the upper level's prediction of the next region → the lower level's preference (the topology seeded in seeds/examples.ex)"
    ],
    teaches:
      "Two-level planning by active inference inside one agent: an upper level of the model over regions, a lower one over tiles. The upper level's prediction of the next region is used as the lower level's preference. Both levels run in one Jido action of one agent; no signal passes between them.",
    equations: [
      "eq_4_13_state_belief_update",
      "eq_4_14_policy_posterior"
    ],
    spec_id: "example-l5-hierarchical-composition"
  }

  @spec all() :: [map()]
  def all, do: @examples ++ [l5()]

  @spec fetch(String.t()) :: map() | nil
  def fetch(slug), do: Enum.find(all(), &(&1.slug == slug))

  @spec slugs() :: [String.t()]
  def slugs, do: Enum.map(all(), & &1.slug)

  # The L5 entry, by what `WorldModels.Spec.TwoLevelRelease` says runs.
  defp l5 do
    if WorldModels.Spec.TwoLevelRelease.two_level?(),
      do: Map.put(@l5_two_level, :world_note, WorkbenchWeb.L5Result.world_note()),
      else: @l5_design_only
  end
end
