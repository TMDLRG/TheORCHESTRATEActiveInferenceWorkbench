defmodule WorldModels.Regressions.Issue335FlushDurabilityTest do
  @moduledoc """
  #335 -- `Writer.flush/0` answered `:ok` while the batch could still sit in the OS /
  disk_log buffers, so a hard BEAM crash lost acknowledged events. `:ok` now means the
  transaction log is synced: a child VM appends, flushes, then halts without any clean
  shutdown, and every event must be there when the directory is loaded again.
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [335]
  @moduletag :capture_log
  @moduletag timeout: 120_000

  alias WorldModels.EventLog
  alias WorldModels.EventLog.Setup
  alias WorldModels.TestSupport.CrashWriter

  # Fewer than the 200-event auto-flush watermark and small enough to sit entirely in
  # disk_log's write buffer: without a sync, all of them are lost (deterministic).
  @events 7

  test "events acknowledged by flush/0 survive an immediate hard crash", %{mnesia_dir: dir} do
    paths = Enum.flat_map(:code.get_path(), fn p -> [~c"-pa", p] end)

    {:ok, peer, _node} =
      :peer.start(%{connection: :standard_io, args: paths, peer_down: :continue})

    {:ok, _} = :peer.call(peer, :application, :ensure_all_started, [:elixir])
    ref = Process.monitor(peer)

    catch_exit(:peer.call(peer, CrashWriter, :write_and_crash, [dir, @events], 60_000))
    Process.demonitor(ref, [:flush])

    # load the directory the dead VM left behind
    :ok = Setup.ensure_schema!()
    assert EventLog.count() == @events
  end
end
