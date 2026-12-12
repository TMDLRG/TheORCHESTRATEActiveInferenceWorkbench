defmodule WorkbenchWeb.Regressions.Issue124ActionPacketTest do
  @moduledoc "#124 a malformed action packet raised FunctionClauseError."
  use ExUnit.Case, async: true

  @moduletag issue: [124]

  test "a malformed action packet is an ArgumentError" do
    for bad <- [%{"t" => 0}, %{t: 0, action: :move_east, agent_id: "a"}, nil] do
      assert_raise ArgumentError, fn -> SharedContracts.ActionPacket.new(bad) end
    end
  end
end
