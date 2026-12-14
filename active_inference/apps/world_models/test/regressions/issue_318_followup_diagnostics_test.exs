defmodule WorldModels.Regressions.Issue318FollowupDiagnosticsTest do
  @moduledoc """
  Follow-up to #318 (review): restarting a RAM-only Mnesia to load the disc schema
  throws away that instance's RAM tables, so it must say so; and an empty or garbage
  `schema.DAT` must raise a readable error, not a bare MatchError.
  """
  use WorldModels.MnesiaCase, async: false
  import ExUnit.CaptureLog

  @moduletag issue: [318]
  @moduletag :capture_log

  alias WorldModels.EventLog.Setup

  test "stopping a RAM-only Mnesia logs a warning that its RAM tables are dropped", %{
    mnesia_dir: dir
  } do
    :ok = Setup.ensure_schema!()
    :stopped = :mnesia.stop()

    empty = dir <> "-ram"
    File.mkdir_p!(empty)
    on_exit(fn -> File.rm_rf!(empty) end)
    Application.put_env(:mnesia, :dir, String.to_charlist(empty))
    :ok = :mnesia.start()
    {:atomic, :ok} = :mnesia.create_table(:other_app_ram, ram_copies: [node()])
    Application.put_env(:mnesia, :dir, String.to_charlist(dir))

    log = capture_log(fn -> :ok = Setup.ensure_schema!() end)

    assert log =~ "RAM-only"
    assert log =~ "other_app_ram"
  end

  for {label, content} <- [empty: "", garbage: "this is not a mnesia schema"] do
    test "a #{label} schema.DAT raises a readable error", %{mnesia_dir: dir} do
      File.write!(Path.join(dir, "schema.DAT"), unquote(content))

      error = assert_raise RuntimeError, fn -> Setup.ensure_schema!() end
      assert error.message =~ "schema.DAT"
      assert error.message =~ dir
    end
  end
end
