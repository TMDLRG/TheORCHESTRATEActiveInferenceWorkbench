defmodule WorldModels.EventLog.JanitorTest do
  @moduledoc "The retention worker purges old events, keeps recent ones, and reports each cycle (#75)."
  use WorldModels.MnesiaCase, async: false

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Janitor, Setup}

  setup %{mnesia_dir: _dir} do
    :ok = Setup.ensure_schema!()
    :ok
  end

  defp ev(ts_usec, agent) do
    Event.new(%{
      type: "janitor.test",
      ts_usec: ts_usec,
      provenance: %{
        agent_id: agent,
        spec_id: "s",
        bundle_id: "b",
        family_id: "POMDP",
        verification_status: :verified_against_source,
        primary_equation_ids: [],
        step_index: 0
      },
      payload: %{}
    })
  end

  test "purge cycle removes events older than retention and keeps newer ones" do
    now = System.system_time(:microsecond)
    :ok = EventLog.append(ev(now - 10_000_000, "janitor-old"))
    :ok = EventLog.append(ev(now, "janitor-new"))

    {:ok, pid} =
      Janitor.start_link(
        retention_ms: 1_000,
        interval_ms: 20,
        name: :janitor_test,
        notify: self()
      )

    assert_receive {:janitor_purge, :ok}, 5_000
    GenServer.stop(pid)

    assert EventLog.query(agent_id: "janitor-old") == []
    assert [_] = EventLog.query(agent_id: "janitor-new")
  end
end
