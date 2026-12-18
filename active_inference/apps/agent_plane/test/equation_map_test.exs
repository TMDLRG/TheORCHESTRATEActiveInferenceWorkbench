defmodule AgentPlane.EquationMapTest do
  @moduledoc """
  Plan §8.4 — registry linking DiscreteTime operations to equation IDs.
  Closes GAP-R1 insofar as Glass Engine needs an authoritative mapping
  from "which function ran" → "which book equation it implements".
  """

  use ExUnit.Case, async: true

  alias ActiveInferenceCore.{DiscreteTime, Equations}
  alias AgentPlane.EquationMap

  describe "T1: lookup by {module, fn, arity}" do
    test "policy_posterior → eq_4_14_policy_posterior" do
      assert EquationMap.lookup(DiscreteTime, :policy_posterior, 3) ==
               "eq_4_14_policy_posterior"
    end

    test "update_state_beliefs → eq_4_13_state_belief_update" do
      assert EquationMap.lookup(DiscreteTime, :update_state_beliefs, 8) ==
               "eq_4_13_state_belief_update"
    end

    test "expected_free_energy → eq_4_10_efe_linear_algebra" do
      assert EquationMap.lookup(DiscreteTime, :expected_free_energy, 4) ==
               "eq_4_10_efe_linear_algebra"
    end

    test "unknown function returns nil" do
      assert EquationMap.lookup(DiscreteTime, :not_a_real_fn, 99) == nil
    end
  end

  describe "T2: every mapped equation resolves in the registry" do
    test "EquationMap.all values are real equation IDs" do
      mapped_ids = EquationMap.all() |> Map.values() |> Enum.uniq()

      for id <- mapped_ids do
        assert %ActiveInferenceCore.Equation{} = Equations.fetch(id),
               "EquationMap references #{id} which is not in the equation registry"
      end
    end

    test "every public DiscreteTime function has a mapping" do
      # List public functions from the DiscreteTime module, excluding
      # protocol and helper fns that aren't meant to be equation-grounded.
      expected =
        [
          {:predict_obs, 2},
          {:update_state_beliefs, 8},
          {:sweep_state_beliefs, 7},
          {:variational_free_energy, 6},
          {:expected_free_energy, 4},
          {:policy_posterior, 3},
          {:choose_action, 4},
          {:marginal_over_policies, 3},
          {:fresh_beliefs, 1},
          {:rollout_forward, 4}
        ]

      for {fn_name, arity} <- expected do
        assert is_binary(EquationMap.lookup(DiscreteTime, fn_name, arity)),
               "no equation mapping for DiscreteTime.#{fn_name}/#{arity}"
      end
    end

    # Issue #24: derive the list from the module so a new public function
    # cannot ship without an equation mapping (and its telemetry spans
    # therefore always carry an equation_id).
    test "every public DiscreteTime function name is mapped (derived, not hand-listed)" do
      # Diagnostics that do not evaluate an equation (`inference_fingerprint/4`, issue
      # #146, is a hash of the model, not an equation, and opens no telemetry span).
      non_equation = [
        :inference_path,
        :inference_tol,
        :inference_max_iters,
        :inference_fingerprint
      ]

      mapped_names =
        EquationMap.all() |> Map.keys() |> Enum.map(fn {_m, f, _a} -> f end) |> MapSet.new()

      public_names =
        DiscreteTime.__info__(:functions)
        |> Enum.map(&elem(&1, 0))
        |> Enum.uniq()
        |> Kernel.--(non_equation)

      for name <- public_names do
        assert MapSet.member?(mapped_names, name),
               "DiscreteTime.#{name} has no EquationMap entry (telemetry would emit equation_id: nil)"
      end
    end

    # Issue #96: telemetry is keyed by {module, fn, ARITY}, so a name-level check
    # is not enough — every exported arity (default-argument variants included)
    # must resolve.
    test "every public DiscreteTime {function, arity} resolves (issue #96)" do
      non_equation = [
        :inference_path,
        :inference_tol,
        :inference_max_iters,
        :inference_fingerprint
      ]

      for {name, arity} <- DiscreteTime.__info__(:functions), name not in non_equation do
        assert is_binary(EquationMap.lookup(DiscreteTime, name, arity)),
               "DiscreteTime.#{name}/#{arity} has no EquationMap entry"
      end
    end

    test "apply_precision/1 and inference_log_a/1 resolve to registry equations (issue #24)" do
      for {f, a} <- [apply_precision: 1, inference_log_a: 1] do
        id = EquationMap.lookup(DiscreteTime, f, a)
        assert is_binary(id), "no mapping for #{f}/#{a}"
        assert %ActiveInferenceCore.Equation{} = Equations.fetch(id)
      end
    end
  end
end
