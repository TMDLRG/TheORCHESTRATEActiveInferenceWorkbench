defmodule CompositionRuntime.Regressions.Issue31And171DeployTest do
  @moduledoc """
  Issue #31 — one failing agent boot took down every deployed composition and
  `deploy/1` reported success before boot finished.
  Issue #171 — duplicate Jido agent ids deployed an empty composition and
  silently targeted the wrong owner.
  """
  use ExUnit.Case, async: false

  @moduletag issue: [31, 171]
  @moduletag :capture_log

  alias AgentPlane.Runtime
  alias CompositionRuntime.TestSupport, as: S

  setup do
    S.clean_slate()
    on_exit(&S.clean_slate/0)
    :ok
  end

  test "a bad bundle returns {:error, _}, rolls back, and leaves other compositions alive" do
    assert {:ok, "good-comp"} = S.deploy("good-comp", ["good-a"])
    root = Process.whereis(CompositionRuntime.RootSupervisor)
    good_pid = Runtime.whereis("good-a")
    assert is_pid(good_pid)

    bad = %{agent_id: "bad-a", bundle: %{}, blanket: SharedContracts.Blanket.maze_default()}

    assert {:error, %Jido.Error.ExecutionError{}} =
             CompositionRuntime.deploy(%{composition_id: "bad-comp", agents: [bad], wires: []})

    # root supervisor and the unrelated composition survived
    assert Process.whereis(CompositionRuntime.RootSupervisor) == root
    assert Process.alive?(good_pid)
    assert Runtime.whereis("good-a") == good_pid
    assert map_size(CompositionRuntime.SignalBroker.agents("good-comp")) == 1

    # failed composition is not advertised
    assert CompositionRuntime.fetch("bad-comp") == :error
    refute Enum.any?(CompositionRuntime.list(), &(&1.composition_id == "bad-comp"))
    assert {:error, _} = CompositionRuntime.route("bad-comp", S.signal("x.y", %{}))
  end

  test "a failure part-way through boot stops the agents already started" do
    bad = %{agent_id: "bad-b", bundle: %{}, blanket: SharedContracts.Blanket.maze_default()}

    assert {:error, _} =
             CompositionRuntime.deploy(%{
               composition_id: "half-comp",
               agents: [S.agent("half-a"), bad],
               wires: []
             })

    assert Runtime.whereis("half-a") == nil
    assert CompositionRuntime.fetch("half-comp") == :error
  end

  test "deploying an agent id already owned by another composition is rejected" do
    assert {:ok, "c1"} = S.deploy("c1", ["shared-id"])
    owner = Runtime.whereis("shared-id")

    assert {:error, %Jido.Error.ValidationError{details: %{conflicts: ["shared-id"]}}} =
             S.deploy("c2", ["shared-id"])

    assert CompositionRuntime.fetch("c2") == :error
    assert Runtime.whereis("shared-id") == owner
    assert {:ok, _} = CompositionRuntime.fetch("c1")
  end

  test "duplicate agent ids inside one composition are rejected" do
    assert {:error, %Jido.Error.ValidationError{details: %{duplicates: ["dup"]}}} =
             S.deploy("c-dup", ["dup", "dup"])

    assert Runtime.whereis("dup") == nil
  end

  test "malformed compositions return {:error, _} instead of raising" do
    # `:wires` is optional (defaults to []); the old code raised FunctionClauseError.
    assert {:ok, "no-wires"} =
             CompositionRuntime.deploy(%{composition_id: "no-wires", agents: []})

    assert {:error, %Jido.Error.ValidationError{}} = CompositionRuntime.deploy(%{agents: []})
    assert {:error, %Jido.Error.ValidationError{}} = CompositionRuntime.deploy(:nope)
  end

  test "redeploying an existing composition id with a different spec is an explicit error" do
    assert {:ok, "re-comp"} = S.deploy("re-comp", ["re-a"])
    original = Runtime.whereis("re-a")

    # the identical spec is an idempotent no-op that does not restart anything
    assert {:ok, "re-comp"} = S.deploy("re-comp", ["re-a"])
    assert Runtime.whereis("re-a") == original

    assert {:error, %Jido.Error.ValidationError{details: %{reason: :already_deployed}}} =
             S.deploy("re-comp", ["re-b"])

    assert Runtime.whereis("re-a") == original
    assert Runtime.whereis("re-b") == nil
    assert {:ok, %{agents: [%{agent_id: "re-a"}]}} = CompositionRuntime.fetch("re-comp")
  end
end
