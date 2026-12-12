defmodule CompositionRuntime.Regressions.Issue32And172BrokerTest do
  @moduledoc """
  Issue #32 — broker restart lost registrations, declared wires were ignored by
  `route/2`, dead pids still returned `:ok`.
  Issue #172 — malformed targets crashed the broker, termination leaked agents
  and the registry entry, unknown composition ids exited `:noproc`.
  """
  use ExUnit.Case, async: false

  @moduletag issue: [32, 172]
  @moduletag :capture_log

  alias AgentPlane.Runtime
  alias CompositionRuntime.SignalBroker
  alias CompositionRuntime.TestSupport, as: S

  setup do
    S.clean_slate()
    on_exit(&S.clean_slate/0)
    :ok
  end

  defp broker_pid(id) do
    [{pid, _}] = Elixir.Registry.lookup(CompositionRuntime.NameRegistry, {:broker, id})
    pid
  end

  describe "#32 broker durability and wires" do
    test "killing the broker recovers its registrations" do
      assert {:ok, "c-restart"} = S.deploy("c-restart", ["r-a", "r-b"])
      old = broker_pid("c-restart")
      pids = SignalBroker.agents("c-restart")
      assert Map.keys(pids) |> Enum.sort() == ["r-a", "r-b"]

      Process.exit(old, :kill)

      recovered =
        S.await(fn ->
          with [{new, _}] <-
                 Elixir.Registry.lookup(CompositionRuntime.NameRegistry, {:broker, "c-restart"}),
               true <- new != old,
               %{} = agents <- SignalBroker.agents("c-restart"),
               2 <- map_size(agents) do
            agents
          else
            _ -> false
          end
        end)

      assert recovered == pids

      assert :ok =
               CompositionRuntime.route("c-restart", S.signal("t.x", %{target_agent_id: "r-a"}))
    end

    test "declared wires drive routing when the signal carries no explicit target" do
      wires = [%{from_agent_id: "src", to_agent_id: "dst", signal_type: "wire.go"}]

      assert {:ok, "c-wire"} =
               CompositionRuntime.deploy(%{composition_id: "c-wire", agents: [], wires: wires})

      :ok = SignalBroker.register_agent("c-wire", "dst", self())

      sig = S.signal("wire.go", %{n: 1}, source: "/agent/src")
      assert :ok = CompositionRuntime.route("c-wire", sig)
      assert_receive {:"$gen_cast", {:signal, %Jido.Signal{type: "wire.go"}}}

      # a different type / source does not match the wire
      assert {:error, %Jido.Error.RoutingError{details: %{reason: :no_target}}} =
               CompositionRuntime.route(
                 "c-wire",
                 S.signal("other.type", %{}, source: "/agent/src")
               )
    end

    test "a wire transform is applied to the delivered signal data" do
      wires = [
        %{
          from_agent_id: "src",
          to_agent_id: "dst",
          signal_type: "wire.t",
          transform: fn data -> Map.put(data, :seen, true) end
        }
      ]

      {:ok, _} = CompositionRuntime.deploy(%{composition_id: "c-tr", agents: [], wires: wires})
      :ok = SignalBroker.register_agent("c-tr", "dst", self())
      :ok = CompositionRuntime.route("c-tr", S.signal("wire.t", %{}, source: "/agent/src"))
      assert_receive {:"$gen_cast", {:signal, %Jido.Signal{data: %{seen: true}}}}
    end

    test "a dead registered pid is dropped and routing to it is an error, not :ok" do
      {:ok, _} = CompositionRuntime.deploy(%{composition_id: "c-ghost", agents: [], wires: []})
      ghost = spawn(fn -> :ok end)
      ref = Process.monitor(ghost)
      assert_receive {:DOWN, ^ref, :process, ^ghost, _}
      :ok = SignalBroker.register_agent("c-ghost", "ghost", ghost)

      assert {:error, %Jido.Error.RoutingError{}} =
               CompositionRuntime.route("c-ghost", S.signal("t.x", %{target_agent_id: "ghost"}))

      S.await(fn -> not Map.has_key?(SignalBroker.agents("c-ghost"), "ghost") end)
    end
  end

  describe "#172 robustness" do
    test "malformed signals/targets are errors and never crash the broker" do
      {:ok, _} = CompositionRuntime.deploy(%{composition_id: "c-bad", agents: [], wires: []})
      pid = broker_pid("c-bad")

      assert {:error, %Jido.Error.ValidationError{}} =
               CompositionRuntime.route("c-bad", :not_a_signal)

      # struct `data` used to raise UndefinedFunctionError inside the broker
      assert {:error, %Jido.Error.RoutingError{}} =
               CompositionRuntime.route("c-bad", S.signal("t.x", %URI{host: "h"}))

      assert {:error, %Jido.Error.RoutingError{}} =
               CompositionRuntime.route("c-bad", S.signal("t.x", %{target_agent_id: 42}))

      assert broker_pid("c-bad") == pid
      assert Process.alive?(pid)
    end

    test "the explicit data target is authoritative over the descriptive subject" do
      {:ok, _} = CompositionRuntime.deploy(%{composition_id: "c-subj", agents: [], wires: []})
      other = spawn_link(fn -> receive do: (:stop -> :ok) end)
      :ok = SignalBroker.register_agent("c-subj", "intended", self())
      :ok = SignalBroker.register_agent("c-subj", "decoy", other)

      sig = S.signal("t.x", %{target_agent_id: "intended"}, subject: "decoy")
      assert :ok = CompositionRuntime.route("c-subj", sig)
      assert_receive {:"$gen_cast", {:signal, %Jido.Signal{type: "t.x"}}}
      send(other, :stop)
    end

    test "unknown compositions return {:error, _} instead of exiting :noproc" do
      assert {:error, %Jido.Error.RoutingError{details: %{reason: :not_found}}} =
               CompositionRuntime.route("nope", S.signal("t.x", %{target_agent_id: "a"}))

      assert {:error, %Jido.Error.RoutingError{details: %{reason: :not_found}}} =
               SignalBroker.register_agent("nope", "a", self())

      assert {:error, %Jido.Error.RoutingError{details: %{reason: :not_found}}} =
               SignalBroker.agents("nope")
    end

    test "terminate/1 stops the agents, the supervisor and the registry entry" do
      assert {:ok, "c-term"} = S.deploy("c-term", ["t-a", "t-b"])
      assert is_pid(Runtime.whereis("t-a"))

      assert :ok = CompositionRuntime.terminate("c-term")

      assert Runtime.whereis("t-a") == nil
      assert Runtime.whereis("t-b") == nil
      assert CompositionRuntime.fetch("c-term") == :error

      assert [] ==
               Elixir.Registry.lookup(CompositionRuntime.NameRegistry, {:composition, "c-term"})

      assert {:error, %Jido.Error.RoutingError{details: %{reason: :not_found}}} =
               CompositionRuntime.route("c-term", S.signal("t.x", %{target_agent_id: "t-a"}))

      assert {:error, %Jido.Error.RoutingError{details: %{reason: :not_found}}} =
               CompositionRuntime.terminate("c-term")

      # the id can be deployed again
      assert {:ok, "c-term"} = S.deploy("c-term", ["t-a"])
    end
  end
end
