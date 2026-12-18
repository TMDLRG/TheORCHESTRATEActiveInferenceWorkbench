defmodule WorkbenchWeb.Regressions.Issue65L5RelabelTest do
  @moduledoc """
  #65 Option B (`docs/decisions/audit-65-l5-relabel.md`): Labs and Studio run the L5
  example as one flat agent. The canvas knobs `sector_count`, `macro_horizon` and
  `micro_horizon` changed nothing and are gone; the meta block is labelled design-only.

  The identity gates (T65a, T65b) compare with HEAD f66d07e: the digests below were
  measured by this file on master's code (`audit-rest-evidence/65/before_tests.log`).

  Since the two-level agent (`docs/decisions/l5-two-level-model.md`) the flat model is
  the example **without its upper block** (and, while
  `WorldModels.Spec.TwoLevelRelease` is at `:design_only`, the example itself). T65a and
  T65b pin that flat model to HEAD's digests, unchanged: gate T-off of that document.
  The 30-step run is the old flat model's; no test here runs the two-level agent for a
  step (its experiment must not be previewed). What the blocks, their wire and the run
  labels say follows the release switch, and is asserted for whichever setting is
  current.

  T65b compares a run with HEAD's number by number, not digest with digest. Until
  18 December 2026 it compared digests, and failed on GitHub's Linux machines: the run
  there has the same 20 actions, but its beliefs differ from this Windows machine's in
  their last binary digits, so its digest differs. The run the digest was measured on is
  kept in `docs/decisions/evidence/l5/t65b_flat_run.term`. The test requires that file's
  digest to be the one measured at HEAD, the same actions, and every belief and policy
  probability within 1e-9 of the file's.
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldModels.Spec.{BlockSchema, Topology, TwoLevelRelease}
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: 65
  @moduletag timeout: 300_000

  @l5 "example-l5-hierarchical-composition"
  @knobs ["sector_count", "macro_horizon", "micro_horizon"]

  # HEAD (f66d07e), measured with this file on master's code.
  @head_compiled_digest "255317E6635667CE1EE1340A0568AEC84B151FB61756CD0F0B1986229C1D2619"
  @head_run_digest "DA6B627BBFB6F6FB436EB15CCEC40EC83EB22BBA24CCD65692E1BC51E2D54CD5"

  # The run behind @head_run_digest, as text: one Erlang term, its floats in their
  # shortest exact form, so it reads back bit for bit on any machine.
  @head_run_file Path.expand(
                   "../../../../docs/decisions/evidence/l5/t65b_flat_run.term",
                   __DIR__
                 )
  # The largest difference allowed between a number of a run and of HEAD's run.
  @run_tolerance 1.0e-9

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    {:ok, spec} = AgentRegistry.fetch_spec(@l5)
    %{spec: spec}
  end

  defp digest(term),
    do: :sha256 |> :crypto.hash(:erlang.term_to_binary(term, [:deterministic])) |> Base.encode16()

  # HEAD's 30-step run, as recorded.
  defp head_run do
    {:ok, [series]} = :file.consult(String.to_charlist(@head_run_file))
    series
  end

  # Record mode: `I65_RUN_RECORD=1 mix test <this file>` writes the run to the file.
  # T65b still requires the file's digest to be @head_run_digest, which was measured at
  # HEAD, so the file cannot be re-pinned to a different run.
  defp record!(series), do: File.write!(@head_run_file, :io_lib.format("~p.~n", [series]))

  # The largest absolute difference between two terms of the same shape. Floats are
  # compared by value; everything else must be equal.
  defp gap(a, b) when is_float(a) and is_float(b), do: abs(a - b)

  defp gap(a, b) when is_list(a) and is_list(b) and length(a) == length(b),
    do: a |> Enum.zip(b) |> Enum.reduce(0.0, fn {x, y}, acc -> max(acc, gap(x, y)) end)

  defp gap(a, b) when is_tuple(a) and is_tuple(b) and tuple_size(a) == tuple_size(b),
    do: gap(Tuple.to_list(a), Tuple.to_list(b))

  defp gap(a, b) when is_map(a) and is_map(b) and map_size(a) == map_size(b),
    do: gap(Enum.sort(Map.to_list(a)), Enum.sort(Map.to_list(b)))

  defp gap(a, a), do: 0.0

  defp gap(a, b),
    do: flunk("the runs differ in shape: #{inspect(a, limit: 5)} and #{inspect(b, limit: 5)}")

  # The compiled model without the ids a compile mints or copies from the spec.
  defp compiled(spec) do
    {:ok, bundle, agent_opts} = SpecCompiler.compile(spec, Worlds.hierarchical_maze())
    {Map.drop(bundle, [:bundle_id, :spec_id, :provenance]), agent_opts}
  end

  # The example without its upper block (`meta_agent`) and that block's wire: the flat
  # agent Labs and Studio ran before the two-level model, whatever the release switch.
  defp flat(spec) do
    upper = for %{type: "meta_agent", id: id} <- spec.topology.nodes, do: id

    topology = %{
      spec.topology
      | nodes: Enum.reject(spec.topology.nodes, &(&1.id in upper)),
        edges: Enum.reject(spec.topology.edges, &(&1.from_node in upper or &1.to_node in upper))
    }

    %{spec | topology: topology}
  end

  # The spec as it was seeded before #65 Option B: the knobs on the meta and sub blocks.
  defp with_knobs(spec, meta, sub) do
    nodes =
      Enum.map(spec.topology.nodes, fn
        %{type: "meta_agent"} = n -> %{n | params: meta}
        %{type: "sub_agent"} = n -> %{n | params: sub}
        n -> n
      end)

    %{spec | topology: %{spec.topology | nodes: nodes}}
  end

  # 30 steps as Labs starts a run: compiled bundle, the spec's blanket, episode_opts.
  defp run_30(spec) do
    maze = Worlds.hierarchical_maze()
    {:ok, bundle, agent_opts} = SpecCompiler.compile(spec, maze)
    {:ok, blanket} = SpecCompiler.blanket(spec)

    {:ok, pid} =
      Episode.start_link(
        [
          session_id: "i65-l5-#{System.unique_integer([:positive])}",
          maze: maze,
          blanket: blanket,
          bundle: bundle,
          agent_id: "i65-l5-#{System.unique_integer([:positive])}",
          max_steps: 30,
          goal_idx: SpecCompiler.goal_idx(maze),
          mode: :pure
        ] ++ SpecCompiler.episode_opts(agent_opts)
      )

    # Each step: the action and the agent's marginal state belief and policy posterior
    # (not the observation packet, which carries the world's random run id).
    series =
      Enum.reduce_while(1..30, [], fn _, acc ->
        case Episode.step(pid) do
          {:ok, e} ->
            {:cont, [{e.action, e.marginal_state_belief, e.policy_posterior} | acc]}

          {:done, s} ->
            a = s.agent
            {:halt, [{a.last_action, a.marginal_state_belief, a.policy_posterior} | acc]}
        end
      end)

    GenServer.stop(pid)
    Enum.reverse(series)
  end

  test "the three knobs are gone from the block schema and the seed", %{spec: spec} do
    assert BlockSchema.fetch("meta_agent").fields == []
    assert BlockSchema.fetch("sub_agent").fields == []

    for %{type: t, params: params} <- spec.topology.nodes, t in ["meta_agent", "sub_agent"] do
      assert Map.take(params, @knobs) == %{}, t
    end

    # The drawn wire stays.
    assert Enum.any?(
             spec.topology.edges,
             &match?(%{from_node: "n_meta", from_port: "preference", to_port: "preference"}, &1)
           )
  end

  test "T65c an old spec that carries the knobs validates and compiles to the same model",
       %{spec: spec} do
    base = compiled(spec)

    for {meta, sub} <- [
          {%{"sector_count" => 4, "macro_horizon" => 3}, %{"micro_horizon" => 2}},
          {%{"sector_count" => 2, "macro_horizon" => 1}, %{"micro_horizon" => 1}},
          {%{"sector_count" => 64, "macro_horizon" => 10}, %{"micro_horizon" => 10}}
        ] do
      old = with_knobs(spec, meta, sub)

      for n <- old.topology.nodes do
        assert {_params, errors} = BlockSchema.validate(n.type, n.params)
        assert errors == %{}, "#{n.type}: #{inspect(errors)}"
      end

      assert SpecCompiler.validate(old) == :ok
      assert compiled(old) == base
    end
  end

  test "T65a the example without its upper block compiles to HEAD's model: one flat agent",
       %{spec: spec} do
    {bundle, _} = compiled = compiled(flat(spec))

    assert bundle.dims.n_states == 121
    assert length(bundle.policies) == 64
    assert bundle.horizon == 3
    assert bundle.lookahead == 30
    refute Map.has_key?(bundle, :two_level)
    IO.puts("#65 T65a compiled digest: #{digest(compiled)}")
    assert digest(compiled) == @head_compiled_digest

    # While the wire is drawn, not executed, the example itself is that flat agent.
    unless TwoLevelRelease.two_level?(),
      do: assert(digest(compiled(spec)) == @head_compiled_digest)
  end

  test "T65b a 30-step run of the flat L5 agent is HEAD's: the same actions, every belief within 1e-9",
       %{spec: spec} do
    # The example WITHOUT its upper block: the old flat model, never the two-level agent.
    spec = flat(spec)
    refute SpecCompiler.two_level?(spec)
    series = run_30(spec)
    assert length(series) in 1..30
    # The same run twice is the same run (no hidden randomness).
    assert run_30(spec) == series

    if System.get_env("I65_RUN_RECORD"), do: record!(series)

    # The recorded run is HEAD's: its digest is the one measured on master's code.
    head = head_run()
    assert digest(head) == @head_run_digest

    actions = Enum.map(series, &elem(&1, 0))
    IO.puts("#65 T65b #{length(series)} steps, actions: #{inspect(actions, limit: :infinity)}")
    IO.puts("#65 T65b run digest: #{digest(series)}")

    # Action for action.
    assert actions == Enum.map(head, &elem(&1, 0))

    # Belief for belief, and policy probability for policy probability. On the machine
    # the digest was measured on the difference is 0; on another kind of machine the last
    # binary digits differ.
    gap = gap(series, head)
    IO.puts("#65 T65b largest difference from HEAD's recorded run: #{gap}")
    assert gap <= @run_tolerance
  end

  test "the meta and sub blocks and their wire say what runs: two levels of one agent, or design-only" do
    {upper, lower, out, into} =
      if TwoLevelRelease.two_level?() do
        {"The upper level of one agent's two-level model: regions of the maze. It is not a separate agent",
         "The lower level of the same agent: tiles, walls and moves.",
         "prediction of the next region (the lower level's preference)",
         "preference for the next region (the upper level's prediction)"}
      else
        {"Design-only: the upper level of a two-level hierarchy.",
         "Design-only: the lower level.", "preference (drawn, not executed)",
         "preference (drawn, not executed)"}
      end

    for {type, text} <- [{"meta_agent", upper}, {"sub_agent", lower}] do
      assert BlockSchema.fetch(type).description =~ text
      assert Topology.node_types()[type].description =~ text
    end

    assert Topology.port_label("meta_agent", :out, "preference") == out
    assert Topology.port_label("sub_agent", :in, "preference") == into

    # Every other port is labelled by its name.
    assert Topology.port_label("sub_agent", :in, "bundle") == "bundle"

    if TwoLevelRelease.two_level?() do
      # The upper level receives no observation, and the blocks are shown by what they are.
      assert Topology.port_label("meta_agent", :in, "obs") ==
               "obs (not used: the upper level receives no observation)"

      assert Topology.type_label("meta_agent") == "upper level"
      assert Topology.type_label("sub_agent") == "lower level"
    else
      assert Topology.port_label("meta_agent", :in, "obs") == "obs"
      assert Topology.type_label("meta_agent") == nil
    end

    # The type ids stay, for saved specs; no other block has a second name.
    assert Topology.type_label("perceive") == nil
    assert Map.has_key?(Topology.node_types(), "meta_agent")
    assert Map.has_key?(Topology.node_types(), "sub_agent")
  end

  test "both settings of the release switch have every text" do
    for mode <- [:two_level, :design_only],
        key <-
          [:upper_block, :upper_block_schema, :lower_block, :lower_block_schema] ++
            [:upper_out_port, :lower_in_port, :palette_group, :run_label] do
      assert is_binary(TwoLevelRelease.text(mode, key)), "#{mode} #{key}"
    end

    assert TwoLevelRelease.text(:design_only, :run_label) ==
             "Example — L5 Hierarchical (design; runs one level)"

    assert TwoLevelRelease.text(:two_level, :run_label) ==
             "Example — L5 Hierarchical (one agent, two levels)"

    assert TwoLevelRelease.text(:two_level, :palette_group) == "Two-level model"
    assert TwoLevelRelease.mode() in [:two_level, :design_only]
  end

  test "Labs and Studio name the example by what runs" do
    label = TwoLevelRelease.text(:run_label)
    {:ok, _v, labs} = live(build_conn(), "/labs")
    assert labs =~ label

    # Studio lists specs in its "spec" flow.
    {:ok, studio, _} = live(build_conn(), "/studio/new")
    assert render_click(studio, "set_flow", %{"flow" => "spec"}) =~ label
  end
end
