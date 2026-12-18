defmodule WorldModels.Regressions.Issue72WriterLossesTest do
  @moduledoc """
  Issue #72 leftovers.

    * `Writer.flush/0` answered `:ok` while no writer was registered (between a crash
      and the restart), so a caller was told its events were stored when nothing
      could know. It now answers `{:error, :writer_unavailable}`.
    * Killing the buffer's owner, or more than 3 writer crashes in 5 s (the writer
      supervisor gives up and takes the buffer with it), lost the buffered events
      without counting them. They are now counted as dropped when the buffer starts
      again and reported like shed events (`stats/0`, the next `flush/0`).
    * A synchronous write that failed (no writer started) was counted only when some
      writer had run before in the VM, and `flush/0` never reported it.

  A hard VM crash cannot be counted; the moduledoc says so (last test).
  """
  use WorldModels.MnesiaCase, async: false

  @moduletag issue: [72]
  @moduletag :capture_log

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Buffer, Setup, Writer}

  @sup WorldModels.EventLog.WriterSup

  setup do
    :ok = Setup.ensure_schema!()
    :ok
  end

  defp event(agent_id, i) do
    Event.new(%{
      type: "t.72l",
      ts_usec: 5_000 + i,
      provenance: %{agent_id: agent_id},
      data: %{i: i}
    })
  end

  defp stop_mnesia, do: :stopped = :mnesia.stop()

  defp start_mnesia do
    :ok = :mnesia.start()

    :ok =
      Setup.wait_for_tables!([Setup.table(), WorldModels.EventLog.Index.table()],
        timeout_ms: 5_000
      )
  end

  # Wait until the supervisor has handled the exit it was sent (a call is served after it).
  defp settle(sup), do: _ = Supervisor.which_children(sup)

  describe "flush/0 without a writer" do
    test "a buffer with no writer registered: {:error, :writer_unavailable}, not :ok" do
      start_supervised!(Writer)
      for i <- 1..3, do: EventLog.append(event("a-72u", i))

      :ok = Supervisor.terminate_child(@sup, :writer)
      assert Process.whereis(Writer) == nil
      assert Buffer.ready?()

      assert {:error, :writer_unavailable} = Writer.flush()

      {:ok, _} = Supervisor.restart_child(@sup, :writer)
      assert :ok = Writer.flush()
      assert length(EventLog.query(agent_id: "a-72u")) == 3
    end

    test "a writer that dies during the call: {:error, :writer_unavailable}" do
      start_supervised!(Writer)
      pid = Process.whereis(Writer)
      :sys.suspend(pid)

      caller = Task.async(fn -> Writer.flush() end)

      # The call is in the writer's mailbox (it is suspended, so it stays there).
      Stream.repeatedly(fn -> Process.info(pid, :messages) end)
      |> Enum.find(fn {:messages, ms} ->
        Enum.any?(ms, &match?({:"$gen_call", _, :flush}, &1))
      end)

      Process.exit(pid, :kill)
      assert {:error, :writer_unavailable} = Task.await(caller)

      settle(@sup)
      assert :ok = Writer.flush()
    end

    test "synchronous mode: a failed write is counted and reported once" do
      refute Buffer.ready?()
      # Earlier tests in this VM may have left failed writes to report; take them.
      _ = Writer.flush()
      assert :ok = Writer.flush()
      %{dropped: before} = Writer.stats()

      stop_mnesia()
      :ok = EventLog.append(event("a-72s", 1))
      start_mnesia()

      assert %{dropped: after_} = Writer.stats()
      assert after_ - before == 1
      assert {:error, {:dropped, 1}} = Writer.flush()
      assert :ok = Writer.flush()
    end
  end

  describe "events lost with the buffer are counted" do
    test "killing the buffer's owner counts and reports the events it held" do
      start_supervised!(Writer)
      %{dropped: before} = Writer.stats()

      # Persistence fails, so the events wait in the buffer.
      stop_mnesia()
      for i <- 1..300, do: EventLog.append(event("a-72b", i))
      assert Buffer.size() == 300

      buffer = Process.whereis(Buffer)
      ref = Process.monitor(buffer)
      Process.exit(buffer, :kill)
      assert_receive {:DOWN, ^ref, :process, ^buffer, :killed}, 5_000
      settle(@sup)
      refute Process.whereis(Buffer) in [nil, buffer]

      start_mnesia()
      %{dropped: after_} = Writer.stats()
      assert after_ - before == 300
      assert {:error, {:dropped, 300}} = Writer.flush()
      assert :ok = Writer.flush()
      assert EventLog.query(agent_id: "a-72b") == []
    end

    test "more than 3 writer crashes in 5 s: flush says it cannot know, the restart counts the loss" do
      start_supervised!(Writer, restart: :temporary)
      %{dropped: before} = Writer.stats()

      stop_mnesia()
      for i <- 1..7, do: EventLog.append(event("a-72c", i))
      assert Buffer.size() == 7

      sup = Process.whereis(@sup)
      sup_ref = Process.monitor(sup)

      # Three restarts are allowed; the fourth crash makes the supervisor give up and
      # shut the buffer down with it.
      for n <- 1..4 do
        pid = Process.whereis(Writer)
        ref = Process.monitor(pid)
        Process.exit(pid, :kill)
        assert_receive {:DOWN, ^ref, :process, ^pid, :killed}, 5_000
        if n < 4, do: settle(sup)
      end

      assert_receive {:DOWN, ^sup_ref, :process, ^sup, _}, 5_000
      refute Buffer.ready?()
      assert Process.whereis(Writer) == nil

      # The events are gone with the table; flush cannot claim they are stored.
      assert {:error, :writer_unavailable} = Writer.flush()

      start_mnesia()
      start_supervised!(Writer)

      %{dropped: after_} = Writer.stats()
      assert after_ - before == 7
      assert {:error, {:dropped, 7}} = Writer.flush()
      assert :ok = Writer.flush()
      assert EventLog.query(agent_id: "a-72c") == []
    end

    test "an append that finds no buffer table is not lost silently" do
      refute Buffer.ready?()
      assert Buffer.put(event("a-72p", 1)) == :error
    end
  end

  test "the moduledoc says a hard VM crash cannot be counted" do
    {:docs_v1, _, _, _, %{"en" => doc}, _, _} = Code.fetch_docs(Writer)
    assert doc =~ "hard VM crash"
    assert doc =~ "cannot be counted"
    assert doc =~ ":writer_unavailable"
  end
end
