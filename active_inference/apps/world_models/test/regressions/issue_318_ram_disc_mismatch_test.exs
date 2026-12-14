defmodule WorldModels.Regressions.Issue318RamDiscMismatchTest do
  @moduledoc """
  #318 -- Mnesia running RAM-only while a disc schema exists in the configured dir
  (a late-mounted dir, a runtime re-point): `ensure_schema!` took the "schema on disk"
  branch, `:mnesia.start()` was a no-op and `create_table(disc_copies)` raised
  `bad_type`. It must load the disc schema and keep the rows already on disk.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [318]
  @moduletag :capture_log

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.Setup

  test "RAM-only Mnesia + disc schema on disk: boots and keeps the existing rows", %{
    mnesia_dir: dir
  } do
    :ok = Setup.ensure_schema!()

    for i <- 1..50 do
      :ok = EventLog.append(Event.new(type: "t.318", ts_usec: i, provenance: %{agent_id: "a318"}))
    end

    assert EventLog.count() == 50

    # bring Mnesia up RAM-only, then point it back at the directory holding the schema
    :stopped = :mnesia.stop()
    empty = dir <> "-ram"
    File.mkdir_p!(empty)
    on_exit(fn -> File.rm_rf!(empty) end)
    Application.put_env(:mnesia, :dir, String.to_charlist(empty))
    :ok = :mnesia.start()
    assert :mnesia.table_info(:schema, :storage_type) == :ram_copies
    Application.put_env(:mnesia, :dir, String.to_charlist(dir))

    assert :ok = Setup.ensure_schema!()

    assert :mnesia.table_info(:schema, :storage_type) == :disc_copies
    assert :mnesia.table_info(Setup.table(), :storage_type) == :disc_copies
    assert EventLog.count() == 50
  end
end
