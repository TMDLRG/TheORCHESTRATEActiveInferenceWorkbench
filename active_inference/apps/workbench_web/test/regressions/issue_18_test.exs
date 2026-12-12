defmodule WorkbenchWeb.Regressions.Issue18Test do
  @moduledoc """
  #18: SpecCompiler (1) inverted the pragmatic C for `pragmatic_weight: 0`
  (hard-coded index 2 from a stale 4-observation layout), (2) copied custom
  matrix cells verbatim so malformed shapes crashed the agent, and (3) the
  documented 2-arg `compile/2` raised KeyError.
  """
  use WorldModels.MnesiaCase, async: false

  alias ActiveInferenceCore.Math, as: M
  alias SharedContracts.Blanket
  alias WorkbenchWeb.SpecCompiler
  alias WorldModels.{AgentRegistry, Seeds}
  alias WorldModels.EventLog.Setup
  alias WorldPlane.Worlds

  @moduletag issue: [18]

  setup %{mnesia_dir: _} do
    :ok = Setup.ensure_schema!()
    :ok = Seeds.Examples.seed_all!()
    :ok
  end

  defp spec!(id) do
    {:ok, spec} = AgentRegistry.fetch_spec(id)
    spec
  end

  # Only blocks wired into the model count (issue #187), so reconfigure the
  # spec's own A/B block instead of dropping an orphan one next to it.
  defp with_node(spec, %{type: type, params: params}) do
    nodes =
      Enum.map(spec.topology.nodes, fn n ->
        if n.type == type, do: %{n | params: params}, else: n
      end)

    put_in(spec.topology.nodes, nodes)
  end

  test "pragmatic_weight 0 gives a uniform C (not one least-preferred goal observation)" do
    {:ok, bundle, _} =
      SpecCompiler.compile(spec!("example-l2-epistemic-explorer"), Worlds.tiny_open_goal(),
        blanket: Blanket.maze_default()
      )

    probs = M.softmax(bundle.c)
    n = length(probs)
    assert n == 640

    for p <- probs, do: assert_in_delta(p, 1.0 / n, 1.0e-12)
    assert_in_delta Enum.sum(Enum.map(bundle.c, &:math.exp/1)), 1.0, 1.0e-9
  end

  test "documented 2-arg compile/2 works (default blanket)" do
    assert {:ok, bundle, _} =
             SpecCompiler.compile(spec!("example-l1-hello-pomdp"), Worlds.tiny_open_goal())

    assert bundle.dims.n_states == 9
  end

  describe "custom matrices are validated" do
    defp custom(type, cells),
      do: %{id: "custom-#{type}", type: type, params: %{"init" => "custom", "cells" => cells}}

    test "garbage cells => {:error, {:invalid_matrix, slot}}, never a crash later" do
      spec = spec!("example-l1-hello-pomdp")
      maze = Worlds.tiny_open_goal()

      assert {:error, {:invalid_matrix, :a}} =
               SpecCompiler.compile(
                 with_node(spec, custom("likelihood_matrix", ["not-a-matrix"])),
                 maze
               )

      assert {:error, {:invalid_matrix, :b}} =
               SpecCompiler.compile(
                 with_node(spec, custom("transition_matrix", [[1.0, 0.0]])),
                 maze
               )

      # right rows, wrong width
      assert {:error, {:invalid_matrix, :a}} =
               SpecCompiler.compile(
                 with_node(spec, custom("likelihood_matrix", for(_ <- 1..640, do: [1.0]))),
                 maze
               )
    end

    test "a correctly shaped custom A and B compile into a bundle that validates" do
      spec = spec!("example-l1-hello-pomdp")
      maze = Worlds.tiny_open_goal()
      a = for _ <- 1..640, do: List.duplicate(1.0 / 640, 9)
      b = for i <- 0..8, do: for(j <- 0..8, do: if(i == j, do: 1.0, else: 0.0))

      assert {:ok, bundle, _} =
               SpecCompiler.compile(
                 spec
                 |> with_node(custom("likelihood_matrix", a))
                 |> with_node(custom("transition_matrix", b)),
                 maze
               )

      assert bundle.a == a
      assert Enum.all?(bundle.b, fn {_action, m} -> m == b end)
      assert :ok = AgentPlane.BundleValidator.validate(bundle)
    end
  end
end
