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
  @moduletag issue: [318, 339]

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

    # Deterministic witness for "Mnesia was not stopped under the loader": the ROWS of a
    # RAM-only table live exactly as long as the Mnesia that holds them (its definition
    # persists in the disc schema, its data does not). The loader race itself fires only
    # about 9 runs in 10 (issue #339).
    {:atomic, :ok} =
      :mnesia.create_table(:boot_witness, ram_copies: [node()], attributes: [:k, :v])

    :ok = :mnesia.dirty_write({:boot_witness, :up, true})

    log =
      capture_log([level: :error], fn ->
        assert :ok = Setup.ensure_schema!()
        :ok = :mnesia.wait_for_tables([Setup.table()], 30_000)
      end)

    :ok = :mnesia.wait_for_tables([:boot_witness], 5_000)

    assert :mnesia.dirty_read(:boot_witness, :up) == [{:boot_witness, :up, true}],
           "ensure_schema! restarted Mnesia while it was loading the disc schema"

    refute log =~ "ArgumentError"
    refute log =~ "insert_dcdchunk"
    assert EventLog.count() == 4_000
  end
end
