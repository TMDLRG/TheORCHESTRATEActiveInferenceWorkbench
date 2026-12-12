defmodule WorldPlane.Regressions.Issue12BirdMeadowOccupancyTest do
  use ExUnit.Case, async: true
  @moduletag issue: [12, 16]

  alias SharedContracts.{ActionPacket, Blanket}
  alias WorldPlane.Worlds.BirdMeadow

  defp boot(birds) do
    {:ok, pid} = BirdMeadow.start_link(width: 5, height: 3)
    for {id, pos} <- birds, do: :ok = BirdMeadow.add_bird(pid, id, pos)
    pid
  end

  defp pkt(id, action),
    do: ActionPacket.new(%{t: 0, action: action, agent_id: id, blanket: Blanket.meadow_default()})

  defp positions(pid), do: BirdMeadow.peek(pid).positions

  defp assert_unique(pid) do
    ps = Map.values(positions(pid))

    assert length(ps) == length(Enum.uniq(ps)),
           "two birds share a tile: #{inspect(positions(pid))}"
  end

  test "mover cannot enter a tile held by a stationary bird" do
    pid = boot([{"a", {0, 0}}, {"b", {1, 0}}])
    {:ok, _} = BirdMeadow.multi_step(pid, %{"a" => pkt("a", :move_east), "b" => pkt("b", :stay)})
    assert positions(pid) == %{"a" => {0, 0}, "b" => {1, 0}}
  end

  test "collision loser is not written back onto a tile another bird just entered" do
    pid = boot([{"a", {0, 0}}, {"b", {1, 0}}, {"c", {2, 0}}])

    {:ok, _} =
      BirdMeadow.multi_step(pid, %{
        "a" => pkt("a", :move_east),
        "b" => pkt("b", :move_east),
        "c" => pkt("c", :move_west)
      })

    assert_unique(pid)
  end

  test "swapping two birds is refused" do
    pid = boot([{"a", {0, 0}}, {"b", {1, 0}}])

    {:ok, _} =
      BirdMeadow.multi_step(pid, %{"a" => pkt("a", :move_east), "b" => pkt("b", :move_west)})

    assert positions(pid) == %{"a" => {0, 0}, "b" => {1, 0}}
  end

  test "a bird may follow a bird that actually vacates its tile" do
    pid = boot([{"a", {0, 0}}, {"b", {1, 0}}])

    {:ok, _} =
      BirdMeadow.multi_step(pid, %{"a" => pkt("a", :move_east), "b" => pkt("b", :move_east)})

    assert positions(pid) == %{"a" => {1, 0}, "b" => {2, 0}}
  end

  test "occupancy invariant holds under random action storms" do
    :rand.seed(:exsss, {12, 12, 12})
    acts = [:stay, :move_north, :move_south, :move_east, :move_west]
    ids = ["a", "b", "c", "d", "e"]
    pid = boot(Enum.zip(ids, [{0, 0}, {1, 0}, {2, 0}, {3, 0}, {4, 0}]))

    for _ <- 1..60 do
      m = Map.new(ids, fn i -> {i, pkt(i, Enum.random(acts))} end)
      {:ok, _} = BirdMeadow.multi_step(pid, m)
      assert_unique(pid)
    end
  end

  # -- #16 ---------------------------------------------------------------

  test "sing_* decoder only accepts blanket song tokens" do
    pid = boot([{"a", {0, 0}}, {"b", {1, 1}}])
    before = BirdMeadow.peek(pid)

    for bogus <- [:sing_nil, :sing_stay, :sing_ok, :teleport, :sing_] do
      assert {:error, {:invalid_action, "a", ^bogus}} =
               BirdMeadow.multi_step(pid, %{"a" => forged(bogus)})
    end

    assert BirdMeadow.peek(pid) == before
  end

  defp forged(action),
    do: %ActionPacket{t: 0, action: action, agent_id: "a"}
end
