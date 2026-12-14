defmodule WorldModels.Regressions.Issue73AgentRegistryRaceTest do
  @moduledoc """
  Issue #73 — `AgentRegistry.delete_spec/1` checked for live agents outside its
  transaction and `attach_live/3` wrote outside any transaction, so a delete and
  an attach racing on a held lock could leave a live agent for a deleted spec.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [73]

  alias WorldModels.{AgentRegistry, Spec}
  alias WorldModels.EventLog.Setup

  setup do
    :ok = Setup.ensure_schema!()
    :ok
  end

  test "delete_spec and attach_live racing behind a held spec lock never leave a dangling agent" do
    spec = sample_spec("spec-73")
    {:ok, _} = AgentRegistry.register_spec(spec)
    specs = Setup.specs_table()

    # Hold the spec row's write lock from another process.
    test_pid = self()

    holder =
      spawn_link(fn ->
        :mnesia.transaction(fn ->
          :mnesia.write_lock_table(specs)
          send(test_pid, :locked)

          receive do
            :release -> :ok
          end
        end)
      end)

    assert_receive :locked, 5_000

    delete = Task.async(fn -> AgentRegistry.delete_spec("spec-73") end)
    wait_until(fn -> length(:mnesia.system_info(:transactions)) >= 2 end)

    # a process that stays alive: a row with a dead pid no longer blocks a delete (#325)
    attach = Task.async(fn -> AgentRegistry.attach_live("agent-race", "spec-73", test_pid) end)
    # Old code: attach is not transactional and completes at once while delete is blocked.
    attach_early = Task.yield(attach, 300)

    send(holder, :release)
    attach_result = if attach_early, do: elem(attach_early, 1), else: Task.await(attach, 10_000)
    delete_result = Task.await(delete, 10_000)

    spec_present? = AgentRegistry.fetch_spec("spec-73") != :error
    live = AgentRegistry.live_for_spec("spec-73")

    # Invariant: a live agent never outlives its spec.
    refute not spec_present? and live != [],
           "dangling live agent #{inspect(live)} for deleted spec " <>
             "(delete=#{inspect(delete_result)}, attach=#{inspect(attach_result)})"

    case {delete_result, attach_result} do
      {:ok, {:error, _}} -> :ok
      {{:error, {:live_agents, _}}, :ok} -> :ok
    end
  end

  defp wait_until(fun, tries \\ 500) do
    cond do
      fun.() ->
        :ok

      tries == 0 ->
        flunk("condition not reached")

      true ->
        receive do
        after
          2 -> wait_until(fun, tries - 1)
        end
    end
  end

  defp sample_spec(id) do
    Spec.new(%{
      id: id,
      archetype_id: "pomdp_maze",
      family_id: "Partially Observable Markov Decision Process (POMDP)",
      primary_equation_ids: ["eq_4_13_state_belief_update"],
      bundle_params: %{horizon: 3, policy_depth: 3, preference_strength: 4.0},
      blanket: %{observation_channels: [:goal_cue], action_vocabulary: [:move_east]}
    })
  end
end
