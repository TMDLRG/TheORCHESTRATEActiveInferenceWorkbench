defmodule WorkbenchWeb.Regressions.Issue112EquationEventCatalogTest do
  @moduledoc """
  #112 — the event catalog documented payload keys the code does not emit
  (`fn`, `equation_ids`, `trace_id`/`span_id`/`duration_us` for runtime events,
  `state_beliefs`, `best_policy_chain`). Every event a test can produce is
  emitted here for real, and its keys are compared with the catalogue text in
  both directions: every emitted key is named as `key:`, and every key of the
  payload's leading `%{...}` is emitted.
  """
  use WorldModels.MnesiaCase, async: false

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @moduletag issue: [112]
  @moduletag :capture_log

  @endpoint WorkbenchWeb.Endpoint

  alias ActiveInferenceCore.DiscreteTime
  alias AgentPlane.{ActiveInferenceAgent, BundleBuilder, JidoInstance, Runtime}
  alias AgentPlane.Actions.{Act, Perceive, Plan}
  alias AgentPlane.Telemetry.{Bus, Context}
  alias SharedContracts.{Blanket, ObservationPacket}
  alias WorkbenchWeb.Docs.EventCatalog
  alias WorkbenchWeb.Episode
  alias WorldModels.EventLog
  alias WorldPlane.Worlds

  setup _ do
    :ok = WorldModels.EventLog.Setup.ensure_schema!()
    start_supervised!({Phoenix.PubSub, name: WorldModels.Bus})
    # The batching writer, as dev and prod run it: its flush/0 answers for this test's
    # events only (issue #72: without a writer it also reports earlier failed writes).
    start_supervised!(WorldModels.EventLog.Writer)
    _ = Bus.attach()
    :ok
  end

  test "the catalogued equation.evaluated payload matches the keys actually emitted" do
    Context.with_agent_context(%{agent_id: "agent-112"}, fn ->
      :telemetry.execute(
        [:active_inference_core, :discrete_time, :call, :stop],
        %{duration: 5},
        %{fn: :choose_action, arity: 4}
      )
    end)

    :ok = WorldModels.EventLog.Writer.flush()
    [event] = EventLog.query(agent_id: "agent-112", type: "equation.evaluated")
    assert event.provenance.equation_id == "eq_4_14_policy_posterior"

    entry = entry!(:event_log, "equation.evaluated")
    assert_keys_match(entry, event.data)

    refute entry.payload =~ "equation_ids"
    refute entry.payload =~ "%{fn:"
  end

  test "the DiscreteTime :stop span carries the catalogued measurements and metadata" do
    test_pid = self()
    handler = "issue-112-dt-#{System.unique_integer([:positive])}"

    :ok =
      :telemetry.attach(
        handler,
        [:active_inference_core, :discrete_time, :call, :stop],
        # Only this process's calls: other tests may run DiscreteTime meanwhile.
        fn _event, measurements, metadata, _ ->
          if self() == test_pid, do: send(test_pid, {:dt_stop, measurements, metadata})
        end,
        nil
      )

    try do
      _ = DiscreteTime.predict_obs([[0.9, 0.1], [0.1, 0.9]], [0.5, 0.5])
      assert_receive {:dt_stop, measurements, metadata}

      entry = entry!(:telemetry, "[:active_inference_core, :discrete_time, :call, :stop]")
      assert_section_keys(entry.payload, "measurements", measurements)
      assert_section_keys(entry.payload, "metadata", metadata)

      # A call that takes a bundle adds its provenance, as the catalogue says.
      _ = DiscreteTime.apply_precision(maze_bundle().bundle)
      assert_receive {:dt_stop, _, %{fn: :apply_precision, provenance: prov} = meta}
      assert Map.keys(meta) -- Map.keys(metadata) == [:provenance]

      for key <- Map.keys(prov),
          do: assert(entry.payload =~ to_string(key), "provenance key #{key} not catalogued")
    after
      :telemetry.detach(handler)
    end
  end

  test "Episode events (pure mode) carry the catalogued keys" do
    %{world: world, blanket: blanket, bundle: bundle, goal_idx: goal_idx} = maze_bundle()
    agent_id = "agent-112-pure"

    {:ok, pid} =
      Episode.start_link(
        session_id: "issue-112-pure",
        maze: world,
        blanket: blanket,
        bundle: bundle,
        agent_id: agent_id,
        max_steps: 8,
        goal_idx: goal_idx
      )

    assert run_to_end(pid).goal_reached?
    :ok = Episode.stop(pid)
    :ok = WorldModels.EventLog.Writer.flush()
    events = EventLog.query(agent_id: agent_id)

    for name <-
          ~w(world.observation agent.perceived agent.planned agent.action_emitted world.terminal) do
      event = Enum.find(events, &(&1.type == name)) || flunk("the run emitted no #{name}")
      assert_keys_match(entry!(:event_log, name), event.data)
    end

    refute entry!(:event_log, "agent.perceived").payload =~ "state_beliefs"
  end

  test "runtime.* events, the supervised action event and agent.stopped carry the catalogued keys" do
    JidoInstance.list_agents() |> Enum.each(fn {id, _pid} -> Runtime.stop_agent(id) end)
    %{world: world, blanket: blanket, bundle: bundle, goal_idx: goal_idx} = maze_bundle()
    agent_id = "agent-112-supervised"

    {:ok, pid} =
      Episode.start_link(
        session_id: "issue-112-supervised",
        maze: world,
        blanket: blanket,
        bundle: bundle,
        agent_id: agent_id,
        max_steps: 8,
        goal_idx: goal_idx,
        mode: :supervised
      )

    assert run_to_end(pid).goal_reached?

    # Jido 2.2.0 never emits [:jido, :agent, :cmd, *] (the catalogue says so);
    # the Bus handler is the same for every runtime event, so drive it directly.
    :telemetry.execute([:jido, :agent, :cmd, :stop], %{duration: 7}, %{
      agent_id: agent_id,
      action: Plan,
      jido_trace_id: "t",
      jido_span_id: "s",
      not_kept: :dropped
    })

    :ok = Episode.stop(pid)
    :ok = Runtime.stop_agent(agent_id)
    :ok = WorldModels.EventLog.Writer.flush()
    events = EventLog.query(agent_id: agent_id)

    runtime = Enum.filter(events, &String.starts_with?(&1.type, "runtime."))
    families = runtime |> Enum.map(&runtime_entry!(&1.type).name) |> Enum.uniq() |> Enum.sort()

    assert families == [
             "runtime.jido.agent.cmd.(start|stop|exception)",
             "runtime.jido.agent_server.directive.(start|stop|exception)",
             "runtime.jido.agent_server.signal.(start|stop|exception)"
           ]

    for event <- runtime do
      entry = runtime_entry!(event.type)
      assert_keys_match(entry, event.data)

      for key <- Map.keys(event.data.metadata),
          do: assert(entry.payload =~ "#{key}:", "#{event.type}: metadata key #{key}")
    end

    refute Enum.any?(runtime, &Map.has_key?(&1.data.metadata, :not_kept))

    refute entry!(:event_log, "runtime.jido.agent.cmd.(start|stop|exception)").payload =~
             "%{trace_id"

    # A supervised run sends the short action event the catalogue describes.
    action = Enum.find(events, &(&1.type == "agent.action_emitted"))
    assert Map.keys(action.data) |> Enum.sort() == [:action, :agent_id, :t]
    assert_keys_match(entry!(:event_log, "agent.action_emitted"), action.data)

    stopped = Enum.find(events, &(&1.type == "agent.stopped")) || flunk("no agent.stopped")
    assert_keys_match(entry!(:event_log, "agent.stopped"), stopped.data)
  end

  test "the active_inference.action signal and its Emit directive match the catalogue" do
    %{blanket: blanket, bundle: bundle, goal_idx: goal_idx} = maze_bundle()
    agent = ActiveInferenceAgent.fresh("agent-112-signal", bundle, blanket, goal_idx: goal_idx)

    obs =
      ObservationPacket.new(%{
        t: 0,
        channels: %{goal_cue: :unknown, tile: :start},
        world_run_id: "r-112",
        terminal?: false,
        blanket: blanket
      })

    {agent, _} = ActiveInferenceAgent.cmd(agent, {Perceive, %{observation: obs}})
    {agent, _} = ActiveInferenceAgent.cmd(agent, Plan)
    {_agent, dirs} = ActiveInferenceAgent.cmd(agent, Act)

    assert [%Jido.Agent.Directive.Emit{signal: signal}] =
             Enum.filter(dirs, &match?(%Jido.Agent.Directive.Emit{}, &1))

    assert signal.type == "active_inference.action"
    entry = entry!(:jido_signal, "active_inference.action")
    assert_keys_match(entry, signal.data)
    refute entry.payload =~ "best_policy_chain"

    assert entry!(:jido_directive, "Jido.Agent.Directive.Emit").payload =~ "Directive.Emit"
  end

  test "spec.saved from the builder carries the catalogued keys" do
    :ok = WorldModels.Bus.subscribe_global()
    {:ok, view, _html} = live(build_conn(), "/builder/new")
    render_hook(view, "seed_archetype", %{"archetype_id" => "pomdp_maze"})
    render_hook(view, "save_spec", %{})

    assert_receive {:world_event, %WorldModels.Event{type: "spec.saved", data: data}}, 5_000
    assert_keys_match(entry!(:event_log, "spec.saved"), data)
  end

  # -- helpers ---------------------------------------------------------------

  defp entry!(kind, name) do
    Enum.find(EventCatalog.all(), &(&1.kind == kind and &1.name == name)) ||
      flunk("the catalogue has no #{kind} entry #{name}")
  end

  # `runtime.jido.agent_server.signal.stop` -> the `...signal.(start|stop|exception)` entry.
  defp runtime_entry!(type) do
    Enum.find(EventCatalog.by_kind(:event_log), fn e ->
      [prefix | _] = String.split(e.name, ".(")
      String.starts_with?(e.name, "runtime.") and String.starts_with?(type, prefix <> ".")
    end) || flunk("no catalogue entry covers #{type}")
  end

  defp assert_keys_match(entry, data) do
    emitted = data |> Map.keys() |> Enum.map(&to_string/1)

    for key <- emitted do
      assert entry.payload =~ "#{key}:",
             "#{entry.name}: the event carries #{key}, the catalogue does not name it"
    end

    for key <- leading_keys(entry.payload) do
      assert key in emitted,
             "#{entry.name}: the catalogue names #{key}, the event has no such key " <>
               "(emitted: #{inspect(Enum.sort(emitted))})"
    end
  end

  # `section: %{...}` of a telemetry entry, compared both ways with `data`.
  defp assert_section_keys(payload, section, data) do
    [_, rest] = String.split(payload, section <> ": ", parts: 2)
    catalogued = leading_keys(rest)
    assert Enum.sort(catalogued) == data |> Map.keys() |> Enum.map(&to_string/1) |> Enum.sort()
  end

  # Top-level keys of the `%{...}` the text starts with (nested braces skipped).
  defp leading_keys("%{" <> rest) do
    rest
    |> top_level_body(0, [])
    |> Enum.map(&(&1 |> String.split(":", parts: 2) |> hd() |> String.trim()))
    |> Enum.filter(&(&1 =~ ~r/^\w+\??$/))
  end

  defp leading_keys(_), do: []

  # Split the body of the leading map on commas at depth 0, up to its closing brace.
  defp top_level_body(text, depth, acc, current \\ "")

  defp top_level_body("}" <> _, 0, acc, current), do: Enum.reverse([current | acc])
  defp top_level_body("," <> rest, 0, acc, current), do: top_level_body(rest, 0, [current | acc])

  defp top_level_body(<<c::utf8, rest::binary>>, depth, acc, current) do
    depth =
      case c do
        c when c in [?{, ?(, ?[] -> depth + 1
        c when c in [?}, ?), ?]] -> depth - 1
        _ -> depth
      end

    top_level_body(rest, depth, acc, current <> <<c::utf8>>)
  end

  defp top_level_body("", _depth, acc, current), do: Enum.reverse([current | acc])

  defp run_to_end(pid) do
    Stream.repeatedly(fn -> Episode.step(pid) end)
    |> Enum.reduce_while(nil, fn
      {:ok, _entry}, _ -> {:cont, nil}
      {:done, summary}, _ -> {:halt, summary}
      {:error, reason}, _ -> flunk("episode step failed: #{inspect(reason)}")
    end)
  end

  defp maze_bundle do
    world = Worlds.tiny_open_goal()
    blanket = Blanket.maze_default()

    walls =
      for {{c, r}, :wall} <- world.grid, do: r * world.width + c

    start_idx = elem(world.start, 1) * world.width + elem(world.start, 0)
    goal_idx = elem(world.goal, 1) * world.width + elem(world.goal, 0)

    bundle =
      BundleBuilder.for_maze(
        width: world.width,
        height: world.height,
        start_idx: start_idx,
        goal_idx: goal_idx,
        walls: walls,
        blanket: blanket,
        horizon: 3,
        policy_depth: 3,
        spec_id: "spec-issue-112"
      )

    %{world: world, blanket: blanket, bundle: bundle, goal_idx: goal_idx}
  end
end
