defmodule WorkbenchWeb.Regressions.Issue65L5RelabelTest do
  @moduledoc """
  #65 Option B (`docs/decisions/audit-65-l5-relabel.md`): Labs and Studio run the L5
  example as one flat agent. The canvas knobs `sector_count`, `macro_horizon` and
  `micro_horizon` changed nothing and are gone; the meta block is labelled design-only.

  The identity gates (T65a, T65b) compare with HEAD f66d07e: the digests below were
  measured by this file on master's code (`audit-rest-evidence/65/before_tests.log`).
  """
  use WorldModels.MnesiaCase, async: false
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias WorkbenchWeb.{Episode, SpecCompiler}
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldModels.Spec.{BlockSchema, Topology}
  alias WorldPlane.Worlds

  @endpoint WorkbenchWeb.Endpoint
  @moduletag issue: 65
  @moduletag timeout: 300_000

  @l5 "example-l5-hierarchical-composition"
  @knobs ["sector_count", "macro_horizon", "micro_horizon"]

  # HEAD (f66d07e), measured with this file on master's code.
  @head_compiled_digest "255317E6635667CE1EE1340A0568AEC84B151FB61756CD0F0B1986229C1D2619"
  @head_run_digest "DA6B627BBFB6F6FB436EB15CCEC40EC83EB22BBA24CCD65692E1BC51E2D54CD5"

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    {:ok, spec} = AgentRegistry.fetch_spec(@l5)
    %{spec: spec}
  end

  defp digest(term),
    do: :sha256 |> :crypto.hash(:erlang.term_to_binary(term, [:deterministic])) |> Base.encode16()

  # The compiled model without the ids a compile mints or copies from the spec.
  defp compiled(spec) do
    {:ok, bundle, agent_opts} = SpecCompiler.compile(spec, Worlds.hierarchical_maze())
    {Map.drop(bundle, [:bundle_id, :spec_id, :provenance]), agent_opts}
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

  test "T65a the example compiles to HEAD's model: one flat agent", %{spec: spec} do
    {bundle, _} = compiled = compiled(spec)

    assert bundle.dims.n_states == 121
    assert length(bundle.policies) == 64
    assert bundle.horizon == 3
    IO.puts("#65 T65a compiled digest: #{digest(compiled)}")
    assert digest(compiled) == @head_compiled_digest
  end

  test "T65b a 30-step L5 run is HEAD's, action for action and belief for belief",
       %{spec: spec} do
    series = run_30(spec)
    assert length(series) in 1..30
    # The same run twice is the same run (no hidden randomness).
    assert run_30(spec) == series

    IO.puts(
      "#65 T65b #{length(series)} steps, actions: #{inspect(Enum.map(series, &elem(&1, 0)), limit: :infinity)}"
    )

    IO.puts("#65 T65b run digest: #{digest(series)}")
    assert digest(series) == @head_run_digest
  end

  test "the meta and sub blocks and their wire say they are design-only" do
    for {type, text} <- [
          {"meta_agent", "Design-only: the upper level of a two-level hierarchy."},
          {"sub_agent", "Design-only: the lower level."}
        ] do
      assert BlockSchema.fetch(type).description =~ text
      assert Topology.node_types()[type].description =~ text
    end

    assert Topology.port_label("meta_agent", :out, "preference") ==
             "preference (drawn, not executed)"

    assert Topology.port_label("sub_agent", :in, "preference") ==
             "preference (drawn, not executed)"

    # Every other port is labelled by its name.
    assert Topology.port_label("sub_agent", :in, "bundle") == "bundle"
  end

  test "Labs and Studio name the example as a design that runs one level" do
    label = "Example — L5 Hierarchical (design; runs one level)"
    {:ok, _v, labs} = live(build_conn(), "/labs")
    assert labs =~ label

    # Studio lists specs in its "spec" flow.
    {:ok, studio, _} = live(build_conn(), "/studio/new")
    assert render_click(studio, "set_flow", %{"flow" => "spec"}) =~ label
  end
end
