defmodule WorldModels.TestSupport.CrashWriter do
  @moduledoc false
  # Runs inside a child VM for the hard-crash durability test (#335). Compiled from
  # test/support so the child can load it from the code path.

  alias WorldModels.{Event, EventLog}
  alias WorldModels.EventLog.{Setup, Writer}

  @doc "Append `n` events, flush, then halt the VM with no clean shutdown."
  def write_and_crash(dir, n) do
    :ok = Application.put_env(:mnesia, :dir, String.to_charlist(dir))
    {:ok, _} = Application.ensure_all_started(:mnesia)
    :ok = Setup.ensure_schema!()
    {:ok, _} = Writer.start_link([])

    for i <- 1..n do
      EventLog.append(Event.new(type: "t.335", ts_usec: i, provenance: %{agent_id: "c335"}))
    end

    :ok = Writer.flush()
    :erlang.halt(1, flush: false)
  end
end
