defmodule CompositionRuntimeTest do
  use ExUnit.Case, async: false

  test "public API modules are loaded" do
    assert Code.ensure_loaded?(CompositionRuntime)
    assert Code.ensure_loaded?(CompositionRuntime.Registry)
    assert Code.ensure_loaded?(CompositionRuntime.SignalBroker)
    assert Code.ensure_loaded?(CompositionRuntime.Composition)
  end

  test "deploy/1 of an empty composition succeeds and is idempotent" do
    id = "probe-empty-#{System.unique_integer([:positive])}"
    spec = %{composition_id: id, agents: [], wires: []}

    assert {:ok, ^id} = CompositionRuntime.deploy(spec)
    # Deploying the same id again reports already-started as ok.
    assert {:ok, ^id} = CompositionRuntime.deploy(spec)
  end

  test "the public surface exists" do
    # function_exported?/3 is false for a not-yet-loaded module, so the result
    # used to depend on sibling-test order (issue #178).
    assert {:module, CompositionRuntime} = Code.ensure_loaded(CompositionRuntime)
    assert function_exported?(CompositionRuntime, :deploy, 1)
    assert function_exported?(CompositionRuntime, :route, 2)
    assert function_exported?(CompositionRuntime, :list, 0)
  end
end
