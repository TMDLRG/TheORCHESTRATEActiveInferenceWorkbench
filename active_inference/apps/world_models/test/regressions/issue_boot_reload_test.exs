defmodule WorldModels.Regressions.BootReloadTest do
  @moduledoc """
  Booting with an existing disc schema: Mnesia is auto-started (loading the tables from
  disc) before `Setup.ensure_schema!/0` runs. The old code stopped Mnesia in the middle
  of that load and re-created the schema, so the loader raised
  `ArgumentError :ets.insert(:world_models_events, ...)` on every later boot.
  """
  use WorldModels.MnesiaCase, async: false
  import ExUnit.CaptureLog

  @moduletag :capture_log

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Setup, Writer}

  test "a second boot over existing data neither errors nor loses rows" do
    :ok = Setup.ensure_schema!()
    start_supervised!(Writer)

    for i <- 1..4_000 do
      EventLog.append(
        Event.new(type: "t.boot", ts_usec: i, provenance: %{agent_id: "boot"}, data: %{i: i})
      )
    end

    :ok = Writer.flush()
    stop_supervised!(Writer)
    assert EventLog.count() == 4_000

    # what the OTP :mnesia application does on boot with a schema on disc
    :stopped = :mnesia.stop()
    :ok = :mnesia.start()

    log =
      capture_log([level: :error], fn ->
        assert :ok = Setup.ensure_schema!()
        # let the (possibly aborted) loader finish
        :mnesia.wait_for_tables([Setup.table()], 30_000)
      end)

    refute log =~ "ArgumentError"
    refute log =~ "insert_dcdchunk"
    assert EventLog.count() == 4_000
  end
end
