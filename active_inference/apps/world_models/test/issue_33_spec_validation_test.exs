defmodule WorldModels.Issue33SpecValidationTest do
  @moduledoc """
  #33: layout changed the provenance hash, string-keyed topologies hashed like
  empty ones, `Topology.validate/1` raised on malformed input and accepted
  broken graphs, archetypes seeded topologies failing their own requirements,
  and matrix coercion silently wiped data.
  """
  use ExUnit.Case, async: true

  alias WorldModels.{Archetypes, Spec}
  alias WorldModels.Spec.{BlockSchema, Topology}

  @moduletag issue: [33]

  defp spec(topology, extra \\ %{}) do
    Spec.new(
      Map.merge(
        %{
          id: "s",
          archetype_id: "pomdp_maze",
          family_id: "f",
          primary_equation_ids: [],
          topology: topology
        },
        extra
      )
    )
  end

  defp seeded, do: "pomdp_maze" |> Archetypes.fetch() |> Archetypes.seed_topology()
  defp stringify(t), do: t |> JSON.encode!() |> JSON.decode!()

  describe "provenance hash" do
    test "dragging a node does not change it" do
      moved =
        update_in(seeded().nodes, fn ns -> Enum.map(ns, &%{&1 | position: %{x: 1, y: 2}}) end)

      assert spec(seeded()).hash == spec(moved).hash
    end

    test "a string-keyed topology hashes like its atom-keyed twin, not like an empty one" do
      assert spec(stringify(seeded())).hash == spec(seeded()).hash

      one = %{"nodes" => [%{"id" => "a", "type" => "act"}], "edges" => []}
      other = %{"nodes" => [%{"id" => "a", "type" => "plan"}], "edges" => []}
      assert spec(one).hash != spec(other).hash
      assert spec(one).hash != spec(%{nodes: [], edges: []}).hash
    end

    test "a real edit still changes it" do
      edited =
        update_in(seeded().nodes, fn [b | rest] -> [%{b | params: %{horizon: 9}} | rest] end)

      assert spec(seeded()).hash != spec(edited).hash
    end
  end

  describe "Topology.validate/1" do
    defp errors(t) do
      case Topology.validate(t) do
        :ok -> []
        {:error, e} -> e
      end
    end

    test "never raises on malformed input" do
      assert {:malformed_node, _} = hd(errors(%{nodes: [%{id: "a"}], edges: []}))
      assert {:malformed_node, _} = hd(errors(%{nodes: ["x", nil], edges: []}))
      assert {:malformed_edge, _} = hd(errors(%{nodes: [], edges: [%{from_node: "a"}]}))
      assert {:malformed_topology, _} = hd(errors(%{nodes: :nope, edges: []}))
      assert {:malformed_topology, _} = hd(errors(nil))
    end

    test "string keys are validated like atom keys" do
      assert :ok = Topology.validate(stringify(seeded()))
    end

    test "duplicate ids, duplicate edges, self-loops and missing inputs are errors" do
      t = seeded()
      [edge | _] = t.edges

      assert {:duplicate_node_id, "n_act"} in errors(%{
               t
               | nodes: t.nodes ++ [List.last(t.nodes)]
             })

      assert {:duplicate_edge, edge} in errors(%{t | edges: [edge | t.edges]})

      loop = %{from_node: "n_bundle", from_port: "bundle", to_node: "n_bundle", to_port: "bundle"}
      assert {:self_loop, loop} in errors(%{t | edges: [loop | t.edges]})

      unwired = errors(%{t | edges: []})
      assert {:missing_required_input, {"n_plan", "plan", "beliefs"}} in unwired
      assert {:missing_required_input, {"n_act", "act", "action"}} in unwired
    end

    test "wired_nodes/1 leaves out blocks that are not connected to the action loop" do
      orphan = %{id: "n_orphan", type: "sophisticated_planner_notes", params: %{}}
      lone = %{id: "n_lone", type: "likelihood_matrix", params: %{}}
      t = update_in(seeded().nodes, &(&1 ++ [orphan, lone]))

      assert ~w(n_act n_bundle n_perceive n_plan) ==
               t |> Topology.wired_nodes() |> Enum.map(& &1.id) |> Enum.sort()
    end
  end

  test "every runnable archetype seeds a topology that satisfies itself" do
    for a <- Archetypes.enabled() do
      topology = Archetypes.seed_topology(a)
      assert topology.nodes != [], a.id
      assert :ok = Topology.validate(topology), a.id
    end
  end

  describe "BlockSchema" do
    test "custom B and D cells survive validation" do
      b = [[1.0, 0.0], [0.0, 1.0]]

      for type <- ["likelihood_matrix", "transition_matrix"] do
        assert {%{"init" => "custom", "cells" => ^b}, errs} =
                 BlockSchema.validate(type, %{"init" => "custom", "cells" => b})

        assert errs == %{}
      end

      assert {%{"cells" => [0.5, 0.5]}, errs} =
               BlockSchema.validate("prior_vector", %{"init" => "custom", "cells" => "[0.5, 0.5]"})

      assert errs == %{}
    end

    test "garbage cells are an error, never a silent []" do
      for bad <- ["nope", "{}", %{"a" => 1}, [1, 2], [[1], [1, 2]], [["x"]], 7] do
        {_params, errors} = BlockSchema.validate("likelihood_matrix", %{"cells" => bad})
        assert Map.has_key?(errors, "cells"), inspect(bad)
      end
    end

    test "booleans: false is kept and a hidden+checkbox list means the checkbox" do
      key = "epistemic_only?"

      assert {%{^key => true}, _} =
               BlockSchema.validate("preference_vector", %{key => ["false", "true"]})

      assert {%{^key => false}, _} =
               BlockSchema.validate("preference_vector", %{key => ["false"]})

      assert {%{^key => true}, _} = BlockSchema.validate("preference_vector", %{key => "true"})
      assert {%{^key => false}, _} = BlockSchema.validate("preference_vector", %{key => false})
    end
  end
end
